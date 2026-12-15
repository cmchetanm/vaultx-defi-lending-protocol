"""Reconciliation: compare the indexed projections with the contract's own view at one block.

For every indexed (user, asset) the pool's `getPosition` at the checkpoint block must equal the
`positions` row, and per-market sums of positions must equal `getMarket` totals. Any difference
is drift (a missed event, a bug, manual tampering): it is recorded in `reconciliation_runs`,
exported as a metric, and can be repaired with a backfill job.

The block is checked to still be canonical after the reads: a reconciliation that overlaps a reorg
the indexer has not yet repaired would otherwise report the orphaned fork as drift (F-028). It
raises ChainMovedError instead and records nothing; the worker retries it.

All database reads run in one REPEATABLE READ snapshot. Under Postgres' default READ COMMITTED each
statement sees the latest commit, so an indexer batch committed between reading the checkpoint
and reading the positions (or their sums) made rows from block N+k be compared with the chain at
block N, and reported as drift (F-040).
"""

from typing import Any

import structlog
from prometheus_client import Gauge
from sqlalchemy import func, select
from vaultx_db.models import IndexerCheckpoint, Position, ReconciliationRun

from .indexer import CHECKPOINT, ChainMovedError, Indexer

log = structlog.get_logger("vaultx.reconcile")
DRIFT = Gauge("vaultx_reconcile_mismatches", "Mismatches in the last reconciliation", ["chain_id"])
MAX_DETAILS = 100


def reconcile(ix: Indexer) -> ReconciliationRun:
    with ix.sessions.begin() as s:
        # must be the first use of the connection: it fixes the snapshot for every read below
        s.connection(execution_options={"isolation_level": "REPEATABLE READ"})
        block, block_hash = s.execute(
            select(IndexerCheckpoint.last_block, IndexerCheckpoint.last_block_hash).where(
                IndexerCheckpoint.chain_id == ix.cid, IndexerCheckpoint.name == CHECKPOINT
            )
        ).one()
        rows = s.execute(select(Position).where(Position.chain_id == ix.cid)).scalars().all()
        details: list[dict[str, Any]] = []
        mismatches = 0
        for p in rows:
            onchain = ix.chain.position(ix.dep.lending_pool, p.user_address, p.asset, block)
            indexed = (int(p.supply_shares), int(p.debt_shares), int(p.collateral))
            if onchain != indexed:
                mismatches += 1
                if len(details) < MAX_DETAILS:
                    details.append(_diff("position", p.user_address, p.asset, indexed, onchain))

        sums = s.execute(
            select(
                Position.asset,
                func.sum(Position.supply_shares),
                func.sum(Position.debt_shares),
                func.sum(Position.collateral),
            )
            .where(Position.chain_id == ix.cid)
            .group_by(Position.asset)
        ).all()
        for asset, sup, debt, coll in sums:
            m = ix.chain.preview_market(ix.dep.lending_pool, asset, block)
            onchain_totals = (m[0], m[2], m[6])
            indexed_totals = (int(sup), int(debt), int(coll))
            if onchain_totals != indexed_totals:
                mismatches += 1
                if len(details) < MAX_DETAILS:
                    details.append(_diff("market", None, asset, indexed_totals, onchain_totals))

        if block_hash is not None and ix.chain.block(block).hash != block_hash:
            raise ChainMovedError(f"block {block} was reorged out; retry after the indexer repairs")

        run = ReconciliationRun(
            chain_id=ix.cid,
            block_number=block,
            checked=len(rows) + len(sums),
            mismatches=mismatches,
            ok=mismatches == 0,
            details=details,
        )
        s.add(run)
        s.flush()
    DRIFT.labels(ix.cid).set(mismatches)
    if run.ok:
        log.info("reconciled", block=block, mismatches=0)
    else:
        log.error("reconciled", block=block, mismatches=mismatches, details=details[:5])
    return run


def _diff(
    kind: str, user: str | None, asset: str, indexed: tuple[int, ...], onchain: tuple[int, ...]
) -> dict[str, Any]:
    fields = (
        ("supplyShares", "debtShares", "collateral")
        if kind == "position"
        else ("totalSupplyShares", "totalDebtShares", "totalCollateral")
    )
    return {
        "kind": kind,
        "user": user,
        "asset": asset,
        "fields": {
            f: {"indexed": str(i), "onchain": str(o)}
            for f, i, o in zip(fields, indexed, onchain, strict=True)
            if i != o
        },
    }
