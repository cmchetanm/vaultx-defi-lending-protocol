"""Reorg-aware ingestion (ADR-0011).

One iteration (`run_once`), all inside one database transaction:

1. Lock the checkpoint row (one indexer per chain; backfills serialize behind it).
2. Reorg check: the stored hash of the last indexed block must still be the chain's hash at
   that height. If not, walk back through stored blocks to the newest one the chain still
   agrees with (the common ancestor), delete every block above it (derived rows cascade),
   recompute the affected positions and move the checkpoint back. The next iteration replays.
3. Ingest the next bounded range: logs, the headers of every block with logs plus the range
   tip, and transactions. Every log's block hash must match the header fetched for its height,
   and the range must extend the checkpoint's block (parent hash); otherwise the chain moved
   under us and the batch is retried.
4. Insert idempotently (events keyed by (chain_id, tx_hash, log_index)), derive position legs
   and liquidations for new events only, recompute positions for touched keys, refresh market
   config and snapshot market state at the tip block.
5. Advance the checkpoint to the tip in the same transaction. A crash anywhere leaves the
   previous checkpoint, and re-running is harmless because every insert is idempotent.
"""

from dataclasses import dataclass, field
from datetime import UTC, datetime

import structlog
from prometheus_client import Counter, Gauge
from sqlalchemy import Engine, delete, func, select, tuple_
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Session
from vaultx_db import make_session_factory
from vaultx_db.models import (
    Block,
    Contract,
    Event,
    IndexerCheckpoint,
    Liquidation,
    Market,
    MarketSnapshot,
    Position,
    PositionEvent,
    Transaction,
)
from vaultx_db.models import (
    Chain as ChainRow,
)

from .chain import BlockHeader, Chain
from .config import Deployment, IndexerSettings
from .decode import Decoder
from .projections import position_legs

RAY = 10**27

CHECKPOINT = "main"
log = structlog.get_logger("vaultx.indexer")

INDEXED_BLOCK = Gauge("vaultx_indexer_indexed_block", "Last indexed block", ["chain_id"])
HEAD_BLOCK = Gauge("vaultx_indexer_head_block", "Chain head seen by the indexer", ["chain_id"])
UTILIZATION = Gauge(
    "vaultx_indexer_market_utilization",
    "Market utilization (0..1) at the latest snapshot; sustained 1.0 is the F-018 condition",
    ["chain_id", "symbol"],
)
LAG = Gauge("vaultx_indexer_lag_blocks", "head - indexed block", ["chain_id"])
REORGS = Counter("vaultx_indexer_reorgs_total", "Reorgs handled", ["chain_id"])
EVENTS = Counter("vaultx_indexer_events_total", "New events stored", ["chain_id", "name"])


class DeepReorgError(RuntimeError):
    """A reorg deeper than max_reorg_depth: stop for an operator (docs/runbooks/reorg.md)."""


class ChainMovedError(RuntimeError):
    """The chain changed while a batch was being read; nothing is committed, the batch retries."""


@dataclass
class BatchResult:
    from_block: int = 0
    to_block: int = 0
    new_events: int = 0
    touched_positions: int = 0
    reorg_depth: int | None = None
    at_head: bool = False  # nothing left to index after this call (the poll loop may sleep)
    tip_hash: str | None = None
    keys: set[tuple[str, str]] = field(default_factory=set)


class Indexer:
    def __init__(
        self,
        settings: IndexerSettings,
        engine: Engine,
        chain: Chain | None = None,
        deployment: Deployment | None = None,
    ) -> None:
        self.s = settings
        self.dep = deployment or Deployment.load(settings.deployment_manifest)
        self.chain = chain or Chain(settings.rpc_url, settings.rpc_timeout_s)
        self.cid = self.dep.chain_id
        self.sessions = make_session_factory(engine)
        self.decoder = Decoder(
            {self.dep.lending_pool: "LendingPool", self.dep.risk_manager: "RiskManager"}
        )

    # ================================================================== setup

    def bootstrap(self) -> None:
        """Idempotent: register chain, contracts and checkpoint. Refuses a mismatched RPC chain."""
        actual = self.chain.chain_id()
        if actual != self.cid:
            raise RuntimeError(f"RPC chain id {actual} != manifest chain id {self.cid}")
        with self.sessions.begin() as s:
            s.execute(
                insert(ChainRow)
                .values(
                    chain_id=self.cid,
                    name=_chain_name(self.cid),
                    confirmations=self.s.confirmations,
                )
                .on_conflict_do_update(
                    index_elements=["chain_id"], set_={"confirmations": self.s.confirmations}
                )
            )
            for name, addr in (
                ("LendingPool", self.dep.lending_pool),
                ("RiskManager", self.dep.risk_manager),
                ("OracleAdapter", self.dep.oracle_adapter),
                ("ProtocolTreasury", self.dep.treasury),
            ):
                s.execute(
                    insert(Contract)
                    .values(
                        chain_id=self.cid,
                        name=name,
                        address=addr,
                        start_block=self.dep.start_block,
                        abi_version=self.dep.abi_version,
                    )
                    .on_conflict_do_nothing()
                )
            s.execute(
                insert(IndexerCheckpoint)
                .values(chain_id=self.cid, name=CHECKPOINT, last_block=self.dep.start_block - 1)
                .on_conflict_do_nothing()
            )

    # ================================================================== main loop

    def run_once(self) -> BatchResult:
        head = self.chain.head()
        with self.sessions.begin() as s:
            cp = self._checkpoint(s)
            cp.head_block = head
            cp.updated_at = func.now()  # heartbeat: an idle but healthy indexer is not stale
            HEAD_BLOCK.labels(self.cid).set(head)

            depth = self._detect_reorg(s, cp, head)
            if depth is not None:
                return BatchResult(
                    from_block=cp.last_block, to_block=cp.last_block, reorg_depth=depth
                )

            if cp.last_block >= head:
                self._gauges(cp.last_block, head)
                return BatchResult(from_block=cp.last_block, to_block=cp.last_block, at_head=True)

            a = cp.last_block + 1
            b = min(head, cp.last_block + self.s.batch_blocks)
            result = self._ingest(s, a, b, expected_parent=cp.last_block_hash)
            cp.last_block = b
            cp.last_block_hash = result.tip_hash
            result.at_head = b >= head
            self._gauges(b, head)
        log.info("batch", **{k: v for k, v in vars(result).items() if k != "keys"})
        return result

    def run_until_caught_up(self, max_iterations: int = 1000) -> int:
        """Loop until the checkpoint reaches the head. Returns the number of iterations used."""
        for i in range(max_iterations):
            r = self.run_once()
            if r.reorg_depth is None and r.to_block >= self.chain.head():
                return i + 1
        raise RuntimeError("indexer did not catch up")

    def backfill(self, from_block: int, to_block: int) -> BatchResult:
        """Re-ingest an already-indexed range to repair missed events.

        Never moves the checkpoint: the range must lie at or below it, and the stored block
        hashes must still match the chain.
        """
        total = BatchResult(from_block=from_block, to_block=to_block)
        start = from_block
        while start <= to_block:
            end = min(to_block, start + self.s.batch_blocks - 1)
            with self.sessions.begin() as s:
                cp = self._checkpoint(s)
                if end > cp.last_block:
                    raise ValueError(
                        f"backfill range end {end} is above the checkpoint {cp.last_block}"
                    )
                r = self._ingest(s, start, end, expected_parent=None)
            total.new_events += r.new_events
            total.touched_positions += r.touched_positions
            total.keys |= r.keys
            start = end + 1
        log.info("backfill", **{k: v for k, v in vars(total).items() if k != "keys"})
        return total

    # ================================================================== reorgs

    def _detect_reorg(self, s: Session, cp: IndexerCheckpoint, head: int) -> int | None:
        if cp.last_block_hash is None or cp.last_block < self.dep.start_block:
            return None
        if cp.last_block <= head and self.chain.block(cp.last_block).hash == cp.last_block_hash:
            return None
        ancestor, ancestor_hash = self._common_ancestor(s, cp.last_block, head)
        depth = cp.last_block - ancestor
        if depth > self.s.max_reorg_depth:
            raise DeepReorgError(f"reorg of depth {depth} exceeds max_reorg_depth")
        self._rollback(s, ancestor)
        cp.last_block = ancestor
        cp.last_block_hash = ancestor_hash
        cp.reorgs = (cp.reorgs or 0) + 1
        cp.last_reorg_depth = depth
        cp.last_reorg_at = datetime.now(UTC)
        REORGS.labels(self.cid).inc()
        log.warning("reorg", depth=depth, ancestor=ancestor)
        return depth

    def _common_ancestor(self, s: Session, last: int, head: int) -> tuple[int, str | None]:
        floor = max(self.dep.start_block - 1, last - self.s.max_reorg_depth - 1)
        stored = s.execute(
            select(Block.number, Block.hash)
            .where(Block.chain_id == self.cid, Block.number <= last, Block.number > floor)
            .order_by(Block.number.desc())
        ).all()
        for number, h in stored:
            if number <= head and self.chain.block(number).hash == h:
                return number, h
        if floor < self.dep.start_block:  # nothing indexed survives: restart from the beginning
            return self.dep.start_block - 1, None
        raise DeepReorgError("no common ancestor within max_reorg_depth")

    def _rollback(self, s: Session, ancestor: int) -> None:
        keys = {
            (u, a)
            for u, a in s.execute(
                select(PositionEvent.user_address, PositionEvent.asset)
                .where(PositionEvent.chain_id == self.cid, PositionEvent.block_number > ancestor)
                .distinct()
            ).all()
        }
        s.execute(delete(Block).where(Block.chain_id == self.cid, Block.number > ancestor))
        self.recompute_positions(s, keys)
        if ancestor >= self.dep.start_block:
            self._refresh_markets(s, ancestor)

    # ================================================================== ingestion

    def _ingest(self, s: Session, a: int, b: int, expected_parent: str | None) -> BatchResult:
        r = BatchResult(from_block=a, to_block=b)
        logs = self.chain.logs(a, b, [self.dep.lending_pool, self.dep.risk_manager])
        numbers = {lg.block_number for lg in logs} | {b}
        headers = {n: self.chain.block(n) for n in sorted(numbers)}
        r.tip_hash = headers[b].hash
        if expected_parent is not None:
            first = headers.get(a) or self.chain.block(a)
            if first.parent_hash != expected_parent:
                raise ChainMovedError(f"block {a} does not extend the indexed chain")
        for lg in logs:
            if headers[lg.block_number].hash != lg.block_hash:
                raise ChainMovedError(f"log in block {lg.block_number} is from another fork")
        self._store_blocks(s, headers)

        markets_dirty = False
        pool_events = 0
        new_txs: set[str] = set()
        for lg in logs:
            ev = self.decoder.decode(lg)
            if ev is None:
                continue
            event_id = s.execute(
                insert(Event)
                .values(
                    chain_id=self.cid,
                    block_number=lg.block_number,
                    block_hash=lg.block_hash,
                    tx_hash=lg.tx_hash,
                    log_index=lg.log_index,
                    contract_address=lg.address,
                    name=ev.name,
                    args=ev.args,
                )
                .on_conflict_do_nothing(constraint="uq_events_identity")
                .returning(Event.id)
            ).scalar()
            if lg.address == self.dep.risk_manager:
                markets_dirty = True
            else:
                pool_events += 1
            if event_id is None:  # duplicate log: already stored and projected
                continue
            r.new_events += 1
            EVENTS.labels(self.cid, ev.name).inc()
            new_txs.add(lg.tx_hash)
            for leg in position_legs(ev.name, ev.args):
                s.execute(
                    insert(PositionEvent).values(
                        event_id=event_id,
                        leg=leg.leg,
                        chain_id=self.cid,
                        user_address=leg.user,
                        asset=leg.asset,
                        block_number=lg.block_number,
                        log_index=lg.log_index,
                        tx_hash=lg.tx_hash,
                        kind=leg.kind,
                        amount=leg.amount,
                        supply_shares_delta=leg.supply_shares_delta,
                        debt_shares_delta=leg.debt_shares_delta,
                        collateral_delta=leg.collateral_delta,
                    )
                )
                r.keys.add((leg.user, leg.asset))
            if ev.name == "Liquidation":
                x = ev.args
                s.execute(
                    insert(Liquidation).values(
                        event_id=event_id,
                        chain_id=self.cid,
                        block_number=lg.block_number,
                        log_index=lg.log_index,
                        tx_hash=lg.tx_hash,
                        liquidator=x["liquidator"],
                        borrower=x["borrower"],
                        debt_asset=x["debtAsset"],
                        collateral_asset=x["collateralAsset"],
                        repaid=int(x["repaid"]),
                        debt_shares=int(x["debtShares"]),
                        seized=int(x["seized"]),
                        protocol_fee=int(x["protocolFee"]),
                    )
                )

        for h in sorted(new_txs):
            t = self.chain.transaction(h)
            s.execute(
                insert(Transaction)
                .values(
                    chain_id=self.cid,
                    hash=h,
                    block_number=t.block_number,
                    tx_index=t.tx_index,
                    from_address=t.from_address,
                    to_address=t.to_address,
                )
                .on_conflict_do_nothing()
            )

        r.touched_positions = self.recompute_positions(s, r.keys)
        # Backfilling from the deployment block, early batches can end before the pool (deployed
        # last) has code: there are no markets to read yet.
        if not self.chain.has_code(self.dep.lending_pool, b):
            return r
        has_markets = s.execute(select(Market.asset).where(Market.chain_id == self.cid)).first()
        if markets_dirty or has_markets is None:
            self._refresh_markets(s, b)
        last_snap = s.execute(
            select(func.max(MarketSnapshot.block_number)).where(MarketSnapshot.chain_id == self.cid)
        ).scalar()
        due = last_snap is None or b - last_snap >= self.s.snapshot_interval_blocks
        if pool_events or markets_dirty or due:
            self._snapshot_markets(s, headers[b])
        return r

    def _store_blocks(self, s: Session, headers: dict[int, BlockHeader]) -> None:
        for h in headers.values():
            stored = s.execute(
                insert(Block)
                .values(
                    chain_id=self.cid,
                    number=h.number,
                    hash=h.hash,
                    parent_hash=h.parent_hash,
                    timestamp=h.timestamp,
                )
                .on_conflict_do_nothing(index_elements=["chain_id", "number"])
                .returning(Block.number)
            ).scalar()
            if stored is None:  # already known: it must be the same block (else a reorg is pending)
                known = s.execute(
                    select(Block.hash).where(Block.chain_id == self.cid, Block.number == h.number)
                ).scalar()
                if known != h.hash:
                    raise ChainMovedError(f"stored block {h.number} differs from the chain")

    # ================================================================== projections

    def recompute_positions(self, s: Session, keys: set[tuple[str, str]]) -> int:
        """positions := SUM(position_events) for each key; keys without events are removed."""
        if not keys:
            return 0
        key_list = sorted(keys)
        rows = s.execute(
            select(
                PositionEvent.user_address,
                PositionEvent.asset,
                func.sum(PositionEvent.supply_shares_delta),
                func.sum(PositionEvent.debt_shares_delta),
                func.sum(PositionEvent.collateral_delta),
                func.max(PositionEvent.block_number),
            )
            .where(
                PositionEvent.chain_id == self.cid,
                tuple_(PositionEvent.user_address, PositionEvent.asset).in_(key_list),
            )
            .group_by(PositionEvent.user_address, PositionEvent.asset)
        ).all()
        s.execute(
            delete(Position).where(
                Position.chain_id == self.cid,
                tuple_(Position.user_address, Position.asset).in_(key_list),
            )
        )
        for user, asset, sup, debt, coll, last in rows:
            s.add(
                Position(
                    chain_id=self.cid,
                    user_address=user,
                    asset=asset,
                    supply_shares=sup,
                    debt_shares=debt,
                    collateral=coll,
                    last_block=last,
                )
            )
        s.flush()
        return len(rows)

    def _refresh_markets(self, s: Session, block: int) -> None:
        listed = self.chain.listed_assets(self.dep.risk_manager, block)
        s.execute(delete(Market).where(Market.chain_id == self.cid, Market.asset.not_in(listed)))
        for asset in listed:
            cfg = self.chain.asset_config(self.dep.risk_manager, asset, block)
            symbol = self.dep.symbol_of(asset)
            if symbol == asset[:10]:
                symbol = self.chain.token_symbol(asset)
            config = {k: (str(v) if isinstance(v, int) and not isinstance(v, bool) else v)
                      for k, v in cfg.items()}  # fmt: skip
            s.execute(
                insert(Market)
                .values(
                    chain_id=self.cid,
                    asset=asset,
                    symbol=symbol,
                    decimals=int(cfg["decimals"]),
                    config=config,
                    updated_block=block,
                )
                .on_conflict_do_update(
                    index_elements=["chain_id", "asset"],
                    set_={"config": config, "symbol": symbol, "updated_block": block},
                )
            )

    def _snapshot_markets(self, s: Session, tip: BlockHeader) -> None:
        markets = s.execute(select(Market).where(Market.chain_id == self.cid)).scalars().all()
        for mk in markets:
            asset = mk.asset
            m = self.chain.preview_market(self.dep.lending_pool, asset, tip.number)
            debt = -(-m[2] * m[3] // RAY)  # SharesLib.toDebtAssetsUp, as InterestLib uses it
            util, borrow_rate, supply_rate = self.chain.rates(
                mk.config["interestRateModel"],
                m[4],
                debt,
                int(mk.config["reserveFactorBps"]),
                tip.number,
            )
            UTILIZATION.labels(self.cid, mk.symbol).set(util / RAY)
            price = self.chain.price(self.dep.oracle_adapter, asset, tip.number)
            s.execute(
                insert(MarketSnapshot)
                .values(
                    chain_id=self.cid,
                    asset=asset,
                    block_number=tip.number,
                    block_timestamp=tip.timestamp,
                    total_supply_shares=m[0],
                    supply_index=m[1],
                    total_debt_shares=m[2],
                    borrow_index=m[3],
                    cash=m[4],
                    reserves=m[5],
                    total_collateral=m[6],
                    utilization_ray=util,
                    borrow_rate_ray=borrow_rate,
                    supply_rate_ray=supply_rate,
                    price_wad=price,
                )
                .on_conflict_do_nothing()
            )

    # ================================================================== helpers

    def _checkpoint(self, s: Session) -> IndexerCheckpoint:
        cp = s.execute(
            select(IndexerCheckpoint)
            .where(IndexerCheckpoint.chain_id == self.cid, IndexerCheckpoint.name == CHECKPOINT)
            .with_for_update()
        ).scalar_one()
        return cp

    def _gauges(self, indexed: int, head: int) -> None:
        INDEXED_BLOCK.labels(self.cid).set(indexed)
        LAG.labels(self.cid).set(max(0, head - indexed))


def _chain_name(chain_id: int) -> str:
    return {31337: "anvil", 11155111: "sepolia"}.get(chain_id, f"chain-{chain_id}")
