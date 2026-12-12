# ADR-0011: Indexer storage, projections, jobs and read API

**Status:** accepted (M7). Refines ADR-0009.

## Context

The UI needs history (activity, liquidations) and market overviews that are expensive or impossible to read
from the chain directly. Indexed data can be wrong: logs can be missed, duplicated, or reorged out. The chain
stays the source of truth; the indexer must be able to prove or repair what it stores.

## Decisions

1. **Everything derived hangs off `blocks`.** `events`, `transactions` and `market_snapshots` reference
   `blocks(chain_id, number)` with `ON DELETE CASCADE`. `position_events` and `liquidations` reference `events`
   with cascade. Rolling back a reorg is one statement: delete the blocks above the common ancestor.
2. **Positions are a sum, not a running update.** `positions` = `SUM` of `position_events` deltas per
   (user, asset), recomputed for the keys a batch or rollback touched. Any position can be rebuilt from the
   event log alone. This required the `Liquidation` event to carry the debt shares it burns (F-019).
3. **Idempotent ingestion.** Events are unique on `(chain_id, tx_hash, log_index)` and inserted with
   `ON CONFLICT DO NOTHING`. Re-ingesting a range, or a log delivered twice, changes nothing.
4. **One transaction per batch.** The blocks, events, projections, snapshots and the checkpoint of a batch
   commit together, so a crash leaves the database at the previous checkpoint and never half a batch.
5. **Consistency checks before writing.** Each batch checks that the first header's parent is the stored
   checkpoint hash and that every log's block hash matches the header fetched for it. A mismatch raises
   `ChainMovedError` and the batch is retried. On the next poll, reorg detection compares stored hashes with
   the chain, finds the common ancestor and rolls back. A reorg deeper than `max_reorg_depth` (default 64)
   raises `DeepReorgError`: the indexer stops (exit code 2) instead of guessing (runbook:
   `docs/runbooks/reorg.md`).
6. **Indexed up to the head; finality reported, not waited for.** Blocks newer than `head - confirmations` are
   indexed and may be rolled back. The API reports `confirmations`, `final` and `finalizedBlock` so clients
   can tell the difference.
7. **Reconciliation.** `reconcile` compares every indexed position with `getPosition`, and market totals with
   `previewMarket`, at the checkpoint block. It records a `reconciliation_runs` row and a drift gauge. It
   detects, it does not repair; repair is a `backfill` job (idempotent, never moves the checkpoint). After its
   reads it checks the checkpoint block is still canonical; if a reorg overtook it, nothing is recorded and the
   job is retried (F-028). The worker can schedule it (`VAULTX_RECONCILE_INTERVAL_S`; Compose default 600 s).
8. **Jobs in Postgres.** `jobs` claimed with `FOR UPDATE SKIP LOCKED`; failures retry with exponential backoff
   (`min(300 s, 2^attempts)`) up to `max_attempts`, then `failed`. No Redis or broker for this scale.
9. **Market snapshots** (`previewMarket`, oracle price, IRM utilization and rates) are taken at a batch tip
   whenever pool events occurred, and at least every `snapshot_interval_blocks`. A rejected oracle price is
   stored as null, never as a guess.
10. **Read API is a view, not an authority.** Every response carries `meta.blockNumber` (the checkpoint) and
    `meta.stale`. Share-derived amounts and `/health` are estimates at the latest snapshot that mirror the
    contract's rounding exactly; the UI reads balances and health from the chain for anything it acts on.
11. **Rate limit in process.** A token bucket per client IP; `X-Forwarded-For` is trusted only when configured.
    This is correct for one API replica. Several replicas would need a shared store (accepted limitation).

## Consequences

- Restart-safe, reorg-safe and auditable: every stored row can be re-derived from the chain.
- Per-batch cost: one `eth_getBlockByNumber` per block in the batch (for hash checks), plus view calls for
  snapshots. Acceptable for one protocol on one chain; a high-volume chain would batch the header calls.
- `web3.py` is pinned to 7.16.0 (8.x was available) for API stability during the project.
