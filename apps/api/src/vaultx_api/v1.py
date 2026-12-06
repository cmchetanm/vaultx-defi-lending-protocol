"""/api/v1: read-only views over the indexer's projections.

Conventions (docs/api.md):
- every response is `{"data": ..., "meta": {chainId, blockNumber, indexedAt, headBlock, stale}}`;
  `blockNumber` is the indexer checkpoint, i.e. the chain state the data reflects;
- token amounts, shares, indices, rates and USD values (WAD) are decimal strings;
- list endpoints page with an opaque `cursor` (`meta.nextCursor`, null on the last page);
- amounts derived from shares (supplyAssets, debtAssets, health) are estimates as of the latest
  market snapshot (`valuedAtBlock`); the UI reads live balances and health from the chain.
"""

import base64
import json
from collections.abc import Iterator
from datetime import UTC, datetime
from decimal import Decimal
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Path, Query, Request
from sqlalchemy import Engine, func, select, tuple_
from sqlalchemy.dialects.postgresql import distinct_on
from sqlalchemy.orm import Session
from vaultx_db.models import (
    Block,
    Chain,
    Event,
    IndexerCheckpoint,
    Job,
    Liquidation,
    Market,
    MarketSnapshot,
    Position,
    PositionEvent,
    ReconciliationRun,
    Transaction,
)

from .finance import (
    MAX_UINT256,
    AccountHealth,
    apr_bps,
    debt_assets_up,
    supply_assets_down,
)
from .settings import ApiSettings

ADDRESS = r"^0x[0-9a-fA-F]{40}$"
TX_HASH = r"^0x[0-9a-fA-F]{64}$"
Address = Annotated[str, Path(pattern=ADDRESS, description="20-byte hex address")]
Limit = Annotated[int, Query(ge=1, le=200)]
Cursor = Annotated[str | None, Query(max_length=200)]


class ApiError(Exception):
    def __init__(self, status: int, code: str, message: str) -> None:
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


def s(v: int | Decimal | None) -> str | None:
    """uint256-safe JSON: integers as decimal strings."""
    return None if v is None else str(int(v))


# ---------------------------------------------------------------------------- request context


class Ctx:
    def __init__(self, session: Session, settings: ApiSettings) -> None:
        self.s = session
        self.settings = settings
        cid = settings.chain_id
        if cid is None:
            ids = session.execute(select(Chain.chain_id).limit(2)).scalars().all()
            if len(ids) != 1:
                raise ApiError(503, "NOT_INDEXED", "no indexed chain (or several: set chain_id)")
            cid = ids[0]
        self.cid = cid
        cp = session.execute(
            select(IndexerCheckpoint).where(IndexerCheckpoint.chain_id == cid)
        ).scalar_one_or_none()
        if cp is None:
            raise ApiError(503, "NOT_INDEXED", f"chain {cid} has not been indexed")
        self.cp = cp

    def meta(self, **extra: Any) -> dict[str, Any]:
        cp = self.cp
        lag = (cp.head_block or cp.last_block) - cp.last_block
        age = (datetime.now(UTC) - cp.updated_at).total_seconds()
        stale = lag > self.settings.stale_blocks or age > self.settings.stale_seconds
        return {
            "chainId": self.cid,
            "blockNumber": cp.last_block,
            "indexedAt": cp.updated_at.isoformat(),
            "headBlock": cp.head_block,
            "stale": stale,
            **extra,
        }

    def ok(self, data: Any, **extra: Any) -> dict[str, Any]:
        return {"data": data, "meta": self.meta(**extra)}


def get_ctx(request: Request) -> Iterator[Ctx]:
    engine: Engine = request.app.state.engine
    with Session(engine) as session, session.begin():
        # one REPEATABLE READ snapshot per request: data and meta describe the same indexed state
        session.connection(execution_options={"isolation_level": "REPEATABLE READ"})
        yield Ctx(session, request.app.state.settings)


C = Annotated[Ctx, Depends(get_ctx)]


# ---------------------------------------------------------------------------- cursors


def encode_cursor(*key: int) -> str:
    return base64.urlsafe_b64encode(json.dumps(list(key)).encode()).decode().rstrip("=")


def decode_cursor(cursor: str | None, arity: int) -> tuple[int, ...] | None:
    if cursor is None:
        return None
    try:
        raw = base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4))
        key = json.loads(raw)
        if (
            isinstance(key, list)
            and len(key) == arity
            and all(type(k) is int and 0 <= k < 2**63 for k in key)
        ):
            return tuple(key)
    except ValueError:
        pass
    raise ApiError(400, "INVALID_CURSOR", "cursor is malformed; use meta.nextCursor as given")


# ---------------------------------------------------------------------------- shared reads


def latest_snapshots(c: Ctx) -> dict[str, MarketSnapshot]:
    rows = c.s.execute(
        select(MarketSnapshot)
        .where(MarketSnapshot.chain_id == c.cid)
        .order_by(MarketSnapshot.asset, MarketSnapshot.block_number.desc())
        .ext(distinct_on(MarketSnapshot.asset))
    ).scalars()
    return {r.asset: r for r in rows}


def markets_by_asset(c: Ctx) -> dict[str, Market]:
    rows = c.s.execute(select(Market).where(Market.chain_id == c.cid).order_by(Market.symbol))
    return {m.asset: m for m in rows.scalars()}


def market_config(m: Market) -> dict[str, Any]:
    cfg = m.config
    return {
        "listed": cfg["listed"],
        "borrowable": cfg["borrowable"],
        "collateralEnabled": cfg["collateralEnabled"],
        **{
            k: int(cfg[k])
            for k in (
                "ltvBps",
                "liqThresholdBps",
                "liqBonusBps",
                "reserveFactorBps",
                "liqProtocolFeeBps",
            )
        },
        "interestRateModel": cfg["interestRateModel"],
        **{k: str(cfg[k]) for k in ("supplyCap", "borrowCap", "collateralCap")},
    }


def market_state(snap: MarketSnapshot) -> dict[str, Any]:
    return {
        "blockNumber": snap.block_number,
        "blockTimestamp": snap.block_timestamp,
        "totalSupplyShares": s(snap.total_supply_shares),
        "totalSupplyAssets": s(
            supply_assets_down(int(snap.total_supply_shares), int(snap.supply_index))
        ),
        "totalDebtShares": s(snap.total_debt_shares),
        "totalDebtAssets": s(debt_assets_up(int(snap.total_debt_shares), int(snap.borrow_index))),
        "cash": s(snap.cash),
        "reserves": s(snap.reserves),
        "totalCollateral": s(snap.total_collateral),
        "supplyIndex": s(snap.supply_index),
        "borrowIndex": s(snap.borrow_index),
        "utilizationRay": s(snap.utilization_ray),
        "borrowRateRay": s(snap.borrow_rate_ray),
        "supplyRateRay": s(snap.supply_rate_ray),
        "borrowAprBps": apr_bps(int(snap.borrow_rate_ray)),
        "supplyAprBps": apr_bps(int(snap.supply_rate_ray)),
        "priceWad": s(snap.price_wad),
    }


def market_json(m: Market, snap: MarketSnapshot | None) -> dict[str, Any]:
    return {
        "id": m.asset,
        "asset": m.asset,
        "symbol": m.symbol,
        "decimals": m.decimals,
        "config": market_config(m),
        "state": market_state(snap) if snap else None,
    }


# ---------------------------------------------------------------------------- routes

router = APIRouter(prefix="/api/v1", tags=["v1"])


@router.get("/markets")
def list_markets(c: C) -> dict[str, Any]:
    snaps = latest_snapshots(c)
    return c.ok([market_json(m, snaps.get(a)) for a, m in markets_by_asset(c).items()])


@router.get("/markets/{market_id}")
def get_market(
    c: C, market_id: Address, history: Annotated[int, Query(ge=0, le=500)] = 50
) -> dict[str, Any]:
    asset = market_id.lower()
    m = c.s.get(Market, (c.cid, asset))
    if m is None:
        raise ApiError(404, "NOT_FOUND", f"no market for asset {asset}")
    rows = (
        c.s.execute(
            select(MarketSnapshot)
            .where(MarketSnapshot.chain_id == c.cid, MarketSnapshot.asset == asset)
            .order_by(MarketSnapshot.block_number.desc())
            .limit(max(history, 1))
        )
        .scalars()
        .all()
    )
    data = market_json(m, rows[0] if rows else None)
    data["history"] = [market_state(r) for r in rows[:history]]
    return c.ok(data)


@router.get("/positions/{address}")
def get_positions(c: C, address: Address) -> dict[str, Any]:
    user = address.lower()
    snaps, markets = latest_snapshots(c), markets_by_asset(c)
    rows = c.s.execute(
        select(Position)
        .where(Position.chain_id == c.cid, Position.user_address == user)
        .order_by(Position.asset)
    ).scalars()
    out = []
    for p in rows:
        snap, m = snaps.get(p.asset), markets.get(p.asset)
        out.append(
            {
                "asset": p.asset,
                "symbol": m.symbol if m else None,
                "decimals": m.decimals if m else None,
                "supplyShares": s(p.supply_shares),
                "supplyAssets": s(supply_assets_down(int(p.supply_shares), int(snap.supply_index)))
                if snap
                else None,
                "debtShares": s(p.debt_shares),
                "debtAssets": s(debt_assets_up(int(p.debt_shares), int(snap.borrow_index)))
                if snap
                else None,
                "collateral": s(p.collateral),
                "lastBlock": p.last_block,
                "valuedAtBlock": snap.block_number if snap else None,
            }
        )
    return c.ok({"address": user, "positions": out})


@router.get("/positions/{address}/history")
def get_position_history(
    c: C,
    address: Address,
    limit: Limit = 50,
    cursor: Cursor = None,
    asset: Annotated[str | None, Query(pattern=ADDRESS)] = None,
) -> dict[str, Any]:
    q = (
        select(PositionEvent, Block.timestamp)
        .join(
            Block,
            (Block.chain_id == PositionEvent.chain_id)
            & (Block.number == PositionEvent.block_number),
        )
        .where(PositionEvent.chain_id == c.cid, PositionEvent.user_address == address.lower())
    )
    if asset:
        q = q.where(PositionEvent.asset == asset.lower())
    key = tuple_(PositionEvent.block_number, PositionEvent.log_index, PositionEvent.leg)
    after = decode_cursor(cursor, 3)
    if after:
        q = q.where(key < tuple_(*after))
    order = (
        PositionEvent.block_number.desc(),
        PositionEvent.log_index.desc(),
        PositionEvent.leg.desc(),
    )
    rows = c.s.execute(q.order_by(*order).limit(limit + 1)).all()
    page = rows[:limit]
    items = [
        {
            "blockNumber": pe.block_number,
            "blockTimestamp": ts,
            "txHash": pe.tx_hash,
            "logIndex": pe.log_index,
            "leg": pe.leg,
            "kind": pe.kind,
            "asset": pe.asset,
            "amount": s(pe.amount),
            "supplySharesDelta": s(pe.supply_shares_delta),
            "debtSharesDelta": s(pe.debt_shares_delta),
            "collateralDelta": s(pe.collateral_delta),
        }
        for pe, ts in page
    ]
    nxt = None
    if len(rows) > limit:
        last = page[-1][0]
        nxt = encode_cursor(last.block_number, last.log_index, last.leg)
    return c.ok(items, nextCursor=nxt)


@router.get("/health/{address}")
def get_health(c: C, address: Address) -> dict[str, Any]:
    """HealthLib over indexed positions, valued at each market's latest snapshot (an estimate)."""
    user = address.lower()
    snaps, markets = latest_snapshots(c), markets_by_asset(c)
    rows = c.s.execute(
        select(Position).where(
            Position.chain_id == c.cid,
            Position.user_address == user,
            (Position.collateral > 0) | (Position.debt_shares > 0),
        )
    ).scalars()
    h, missing, valued_at = AccountHealth(), [], []
    for p in rows:
        snap, m = snaps.get(p.asset), markets.get(p.asset)
        if snap is None or m is None or snap.price_wad is None:
            missing.append(p.asset)
            continue
        valued_at.append(snap.block_number)
        debt = debt_assets_up(int(p.debt_shares), int(snap.borrow_index))
        h.add(
            int(p.collateral),
            debt,
            int(snap.price_wad),
            m.decimals,
            int(m.config["ltvBps"]),
            int(m.config["liqThresholdBps"]),
        )
    if missing:
        status = "price_unavailable"
    elif h.debt_value == 0:
        status = "no_debt"
    else:
        status = "liquidatable" if h.liquidatable else "healthy"
    hf = h.health_factor
    complete = not missing
    return c.ok(
        {
            "address": user,
            "status": status,
            "healthFactorWad": s(hf) if complete and hf != MAX_UINT256 else None,
            "collateralValueWad": s(h.collateral_value) if complete else None,
            "borrowLimitWad": s(h.borrow_limit) if complete else None,
            "liqAdjustedCollateralWad": s(h.liq_adjusted_collateral) if complete else None,
            "debtValueWad": s(h.debt_value) if complete else None,
            "missingPrices": missing,
            "valuedAtBlock": min(valued_at) if valued_at else None,
            "estimate": True,
        }
    )


@router.get("/liquidations")
def list_liquidations(
    c: C,
    limit: Limit = 50,
    cursor: Cursor = None,
    borrower: Annotated[str | None, Query(pattern=ADDRESS)] = None,
    liquidator: Annotated[str | None, Query(pattern=ADDRESS)] = None,
) -> dict[str, Any]:
    q = select(Liquidation, Block.timestamp).join(
        Block, (Block.chain_id == Liquidation.chain_id) & (Block.number == Liquidation.block_number)
    )
    q = q.where(Liquidation.chain_id == c.cid)
    if borrower:
        q = q.where(Liquidation.borrower == borrower.lower())
    if liquidator:
        q = q.where(Liquidation.liquidator == liquidator.lower())
    after = decode_cursor(cursor, 2)
    if after:
        q = q.where(tuple_(Liquidation.block_number, Liquidation.log_index) < tuple_(*after))
    rows = c.s.execute(
        q.order_by(Liquidation.block_number.desc(), Liquidation.log_index.desc()).limit(limit + 1)
    ).all()
    page = rows[:limit]
    items = [
        {
            "blockNumber": lq.block_number,
            "blockTimestamp": ts,
            "txHash": lq.tx_hash,
            "logIndex": lq.log_index,
            "liquidator": lq.liquidator,
            "borrower": lq.borrower,
            "debtAsset": lq.debt_asset,
            "collateralAsset": lq.collateral_asset,
            "repaid": s(lq.repaid),
            "debtShares": s(lq.debt_shares),
            "seized": s(lq.seized),
            "protocolFee": s(lq.protocol_fee),
        }
        for lq, ts in page
    ]
    nxt = (
        encode_cursor(page[-1][0].block_number, page[-1][0].log_index)
        if len(rows) > limit
        else None
    )
    return c.ok(items, nextCursor=nxt)


@router.get("/transactions/{tx_hash}")
def get_transaction(c: C, tx_hash: Annotated[str, Path(pattern=TX_HASH)]) -> dict[str, Any]:
    h = tx_hash.lower()
    tx = c.s.get(Transaction, (c.cid, h))
    if tx is None:
        raise ApiError(
            404,
            "NOT_FOUND",
            "transaction not indexed (not a VaultX transaction, not yet indexed, or reorged out)",
        )
    block = c.s.get(Block, (c.cid, tx.block_number))
    events = c.s.execute(
        select(Event).where(Event.chain_id == c.cid, Event.tx_hash == h).order_by(Event.log_index)
    ).scalars()
    required = c.s.execute(select(Chain.confirmations).where(Chain.chain_id == c.cid)).scalar_one()
    confirmations = (c.cp.head_block or c.cp.last_block) - tx.block_number + 1
    return c.ok(
        {
            "hash": tx.hash,
            "blockNumber": tx.block_number,
            "blockHash": block.hash if block else None,
            "blockTimestamp": block.timestamp if block else None,
            "txIndex": tx.tx_index,
            "from": tx.from_address,
            "to": tx.to_address,
            "confirmations": confirmations,
            "final": confirmations > required,
            "events": [
                {
                    "logIndex": e.log_index,
                    "contract": e.contract_address,
                    "name": e.name,
                    "args": e.args,
                }
                for e in events
            ],
        }
    )


@router.get("/indexer/status")
def indexer_status(c: C) -> dict[str, Any]:
    cp = c.cp
    chain = c.s.get(Chain, c.cid)
    run = c.s.execute(
        select(ReconciliationRun)
        .where(ReconciliationRun.chain_id == c.cid)
        .order_by(ReconciliationRun.id.desc())
        .limit(1)
    ).scalar_one_or_none()
    jobs = {st: n for st, n in c.s.execute(select(Job.status, func.count()).group_by(Job.status))}
    head = cp.head_block or cp.last_block
    return c.ok(
        {
            "name": cp.name,
            "lastBlock": cp.last_block,
            "lastBlockHash": cp.last_block_hash,
            "headBlock": cp.head_block,
            "lagBlocks": head - cp.last_block,
            "confirmations": chain.confirmations if chain else None,
            "finalizedBlock": head - chain.confirmations if chain else None,
            "reorgs": cp.reorgs,
            "lastReorgDepth": cp.last_reorg_depth,
            "lastReorgAt": cp.last_reorg_at.isoformat() if cp.last_reorg_at else None,
            "updatedAt": cp.updated_at.isoformat(),
            "lastReconciliation": None
            if run is None
            else {
                "id": run.id,
                "blockNumber": run.block_number,
                "checked": run.checked,
                "mismatches": run.mismatches,
                "ok": run.ok,
                "createdAt": run.created_at.isoformat(),
            },
            "jobs": {k: jobs.get(k, 0) for k in ("queued", "running", "done", "failed")},
        }
    )
