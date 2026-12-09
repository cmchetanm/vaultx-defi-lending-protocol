# VaultX read API (v1)

Read-only views over the indexer's database (ADR-0011). The chain is the source of truth: anything a user acts
on (balances, health before a transaction) should be read from the contracts. Base path: `/api/v1`.

## Conventions

- **Envelope.** `{"data": ..., "meta": {"chainId", "blockNumber", "indexedAt", "headBlock", "stale"}}`.
  `blockNumber` is the indexer checkpoint, the chain state the data reflects. `stale` is true when the indexer
  lags the head by more than `VAULTX_API_STALE_BLOCKS` (10) or has not checked in for
  `VAULTX_API_STALE_SECONDS` (60).
- **Numbers.** Token amounts, shares, indices (RAY), rates (RAY per second) and USD values (WAD) are decimal
  strings. Small integers (block numbers, basis points, decimals) are JSON numbers. Addresses and hashes are
  lowercase hex; address parameters are accepted in any case.
- **Estimates.** `supplyAssets`, `debtAssets` and `/health` are computed at the latest market snapshot
  (`valuedAtBlock`) with the contracts' rounding (supply down, debt up), so at that block they equal the
  contract views exactly (tested end to end). They are not live.
- **Paging.** List endpoints take `limit` (1–200, default 50) and `cursor`; pass `meta.nextCursor` back as
  given (null on the last page). Order is newest first. A malformed cursor is a 400.
- **Errors.** `{"error": {"code", "message", "requestId", "details"?}}` with codes `VALIDATION_ERROR` (422),
  `INVALID_CURSOR` (400), `NOT_FOUND` (404), `RATE_LIMITED` (429, with `Retry-After`), `NOT_INDEXED` (503).
- **CORS.** Off by default (same-origin, e.g. behind the web app's proxy). `VAULTX_API_CORS_ORIGINS` lists
  explicit origins allowed to read cross-origin; GET only, no credentials.
- **Rate limit.** `VAULTX_API_RATE_LIMIT_PER_MINUTE` (120) per client IP on `/api/*`. Probes and metrics are not
  limited. `X-Forwarded-For` is used only with `VAULTX_API_TRUST_FORWARDED_FOR=true` (behind your own proxy).

## Endpoints

| Endpoint | Returns |
|---|---|
| `GET /markets` | Every listed market: config (LTV, LT, bonus, caps, IRM) and latest state (totals, cash, reserves, utilization, borrow/supply rate and simple APR in bps, oracle price or null) |
| `GET /markets/{asset}?history=50` | One market plus up to 500 past snapshots |
| `GET /positions/{address}` | Per asset: supply/debt shares, estimated assets, collateral |
| `GET /positions/{address}/history?asset=&limit=&cursor=` | Position changes (supply, withdraw, collateral, borrow, repay, liquidation legs, bad-debt cover) with tx hash and block time |
| `GET /health/{address}` | HealthLib estimate: collateral value, borrow limit, liquidation-adjusted collateral, debt value, health factor; `status` is `healthy`, `liquidatable`, `no_debt` or `price_unavailable` (no value is guessed when a price is missing) |
| `GET /liquidations?borrower=&liquidator=&limit=&cursor=` | Liquidations with repaid, debt shares burned, seized and protocol fee |
| `GET /transactions/{hash}` | An indexed VaultX transaction, its decoded events, confirmations and `final` |
| `GET /indexer/status` | Checkpoint, head, lag, finalized block, reorg count, last reconciliation, job counts |

Operational: `GET /healthz` (liveness), `GET /readyz` (database migrated), `GET /metrics` (Prometheus).
