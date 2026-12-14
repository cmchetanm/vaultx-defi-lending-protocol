# Runbook: monitoring

What exists to watch VaultX, and what to alert on. **No alerting is deployed**: the endpoints, metrics and logs
below are what an operator would wire into Prometheus or a similar tool. Thresholds are starting points, not
tuned values.

## Endpoints

| Endpoint | Service | Meaning |
|---|---|---|
| `GET /healthz` | API | liveness: the process answers; never touches dependencies |
| `GET /readyz` | API | readiness: database reachable and migrated (503 otherwise) |
| `GET /metrics` | API (`:8000`, Sepolia stack `:8001`) | Prometheus metrics |
| `GET /api/v1/indexer/status` | API | indexed block vs head, reorgs, last reconciliation |
| `:9101/metrics`, `:9102/metrics` | indexer, worker (Sepolia stack: `:9111`, `:9112`) | Prometheus metrics; bound to 127.0.0.1 |

Every API response carries `meta.blockNumber`, `meta.indexedAt` and `meta.stale`, so stale data is visible
to clients without any monitoring.

## Metrics and suggested alerts

| Metric | Suggested alert | Action |
|---|---|---|
| `vaultx_indexer_lag_blocks` | > 20 blocks for 5 minutes (Sepolia) | check the indexer process and the RPC (logs: `iteration_failed`) |
| `vaultx_indexer_indexed_block` | not increasing for 5 minutes while the head moves | as above |
| `vaultx_indexer_reorgs_total` | any increase is informational; frequent increases mean an unstable RPC | [reorg.md](reorg.md) |
| `vaultx_reconcile_mismatches` | > 0 | [reorg.md](reorg.md), "Reconciliation mismatch" |
| `vaultx_worker_jobs_total{outcome="failed"}` | any increase | read `jobs.last_error` (RPC URLs are redacted, F-036) |
| `vaultx_indexer_market_utilization` | = 1.0 for a day | the F-018 condition: review the market's rate parameters |
| `vaultx_indexer_events_total{name="UnbackedDebt"}` | any increase | bad debt: [incident-response.md](incident-response.md), SEV-2 |
| `vaultx_api_requests_total{status=~"5.."}` | > 1% of requests for 5 minutes | API logs (request ID in each error body) |
| `vaultx_api_request_seconds` | p95 > 500 ms for 5 minutes | database load; check slow queries |

## Not covered by metrics yet

- **RPC errors and latency**: visible only as `iteration_failed` log lines from the indexer.
- **Database health** beyond `/readyz`: no connection-pool or disk metrics; use Postgres' own monitoring.
- **Oracle staleness**: no metric. Check with `cast call <oracleAdapter> "getPrice(address)" <token>`; a
  revert means the price is refused. On Sepolia the mock feeds go stale 1 hour after the last push.
- **Governance activity**: `OperationScheduled` events on the governor are not indexed. On a deployment
  holding real value they must be watched, because the execution delay is only useful if someone notices a
  scheduled change in time. On Sepolia, check the governor's events on Etherscan.

## Logs

All services log JSON lines to stderr (`docker compose logs`, `make logs-sepolia`). Useful events:
`batch` (indexer progress), `iteration_failed`, `chain_moved`, `deep_reorg` (critical; the indexer exits with
code 2), and the API's per-request lines with `request_id`.
