# ADR-0009: Polling indexer with parent-hash reorg detection

**Status:** accepted

**Decision.** The indexer polls `eth_getLogs` over bounded ranges. It stores block hashes and parent hashes, inserts events idempotently keyed on (chain_id, tx_hash, log_index), and updates projections in the same database transaction as the checkpoint. On a parent-hash mismatch it rolls back to the common ancestor and replays. A reconciler compares projections with on-chain views. WebSockets are an optional optimization and never the only ingestion path.

**Consequences.** Simple and restart-safe. Latency of about one poll interval.
