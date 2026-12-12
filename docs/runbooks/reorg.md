# Runbook: reorgs and indexer drift

## Signals

| Signal | Where | Meaning |
|---|---|---|
| `vaultx_indexer_reorgs_total` increases | indexer metrics (:9101) | A reorg within `max_reorg_depth` was rolled back and replayed automatically. No action. |
| `chain_moved` warning in logs | indexer logs | The chain changed during a batch; the batch was discarded and retried. No action unless it repeats for minutes (unstable RPC). |
| `deep_reorg` critical log, process exits with code 2 | indexer logs | The stored chain and the RPC disagree below `max_reorg_depth`. The indexer refuses to guess. **Action below.** |
| `/api/v1/indexer/status` `lastReconciliation.ok == false` | API | Indexed positions or market totals differ from the contracts. **Action below.** |
| `meta.stale == true` | every API response | The indexer has not checked in for `stale_seconds` or lags the head by more than `stale_blocks`. Check the indexer process and the RPC. |

## Deep reorg (`DeepReorgError`)

1. Confirm the RPC is on the right chain and synced: `cast chain-id` and `cast block-number` against
   `VAULTX_RPC_URL`. A misconfigured or lagging RPC looks like a deep reorg. Fix the RPC first if so.
2. **Local Anvil restarted?** A new Anvil reuses chain id 31337 with different block hashes. This is expected:
   reset the indexed data (`make reset && make up`, or truncate the indexer tables) and redeploy.
3. Genuine deep reorg on a public network: stop the indexer, then roll back by deleting the blocks above a
   block you have verified is canonical (cascades to all derived rows), and set the checkpoint to it:

   ```sql
   BEGIN;
   DELETE FROM blocks WHERE chain_id = :chain AND number > :safe_block;
   UPDATE indexer_checkpoints SET last_block = :safe_block,
          last_block_hash = (SELECT hash FROM blocks WHERE chain_id = :chain AND number = :safe_block)
    WHERE chain_id = :chain;
   COMMIT;
   ```

   Positions are a sum of events; after the delete, recompute them by restarting the indexer and enqueueing
   a reconcile (step 4 below), or run a backfill over the affected range.
4. Restart the indexer, let it catch up, then `vaultx-indexer enqueue reconcile` and check
   `/api/v1/indexer/status` for `lastReconciliation.ok == true`.

## Reconciliation mismatch

A reconciliation that overlaps a reorg is not recorded as drift: it fails with "reorged out" and the worker
retries it after the indexer repairs the fork (F-028). A recorded mismatch is therefore real drift.

1. Read the run details: `SELECT details FROM reconciliation_runs ORDER BY id DESC LIMIT 1;` Each entry names
   the user, asset and field with indexed vs on-chain values.
2. Most likely a missed log (RPC returned an incomplete `eth_getLogs`). Repair with an idempotent backfill over
   the range since the position's first activity (or from the deployment block):
   `vaultx-indexer enqueue backfill <from> <to>` (`to` ≤ the checkpoint), then let the worker run it.
3. Enqueue a reconcile again. If the mismatch persists after a full backfill, the projection logic is wrong:
   file a finding (docs/security/findings.md) with the run details; the UI is unaffected for balances and
   health, which it reads from the chain.
