# ADR-0012: Frontend architecture

**Status:** accepted (M8)

## Decisions

1. **On-chain first.** Markets, balances, positions and health are read from the contracts. The indexer API
   supplies only history (activity, past liquidations) and indexer status, and every indexed view carries a
   freshness badge (`meta.blockNumber`, `stale`). With the API down, the app keeps working and says so.
2. **One block per refresh.** Each refresh reads every value pinned to the same block number, so a screen never
   combines state from two blocks (e.g. a debt from block N with a price from N+1). Refreshes follow new blocks.
3. **Integer math only.** Amounts, prices and health use `bigint`. `lib/health.ts` mirrors `HealthLib` and is
   tested against the same 60 vectors as the Solidity library. Display formatting truncates (never rounds up a
   balance), and amount parsing rejects extra decimals instead of rounding them.
4. **Preview, then simulate, then sign.** The post-action health factor is shown as an estimate. Conditions
   the contract would reject (over the borrow limit, liquidity, caps, pauses, missing prices) are explained
   before signing. Every write is then simulated against the chain; a simulated revert is shown, decoded from the
   combined error ABI of all protocol contracts, and nothing is sent.
5. **Transaction state machine.** `lib/tx.ts` is a pure reducer: simulating, signing, pending, confirmed,
   failed (by stage), rejected, replaced. The hash and an explorer link are shown from the moment a transaction is
   sent. A repriced (sped-up) replacement keeps its outcome; a replaced or cancelled one is surfaced with both
   hashes instead of being reported as success.
6. **Least-privilege approvals.** Approvals are for the exact amount, never unlimited. A full repay approves
   the debt plus 0.05% and treats debt plus 0.01% as sufficient (F-024).
7. **Wrong-network guard.** Writes are disabled unless the wallet is on the deployment's chain, with a switch
   prompt.
8. **wagmi 3, not 2.** The plan named wagmi v2, but its last release (2.19.5) was in November 2025. Wallet code
   should be on a maintained line, so this uses wagmi 3.7.12 with viem 2.58.13. Only the injected connector ships;
   there is no WalletConnect dependency or project id.
9. **E2E wallet.** Browser tests use wagmi's mock connector backed by Anvil's unlocked account. It is compiled in
   only when `VITE_E2E_MOCK_WALLET=true` and the chain is 31337; production bundles were checked not to contain
   it.
10. **Small dependency surface.** Hash routing instead of a router package; plain CSS. Runtime dependencies:
    react, react-dom, wagmi, viem, @tanstack/react-query.
11. **Build-time deployment.** The deployment manifest (`contracts/deployments/<chainId>.json`) is compiled in
    (`VITE_DEPLOYMENT_MANIFEST`). Typed ABIs are generated from the CI-checked ABI exports (`npm run gen:abi`).

## Open items

- A Content-Security-Policy must be set by whatever hosts the production build (M10). The dev server needs
  inline scripts for hot reload, so it is not set in `index.html`.
- Statically hosted builds call the API cross-origin: set `VITE_API_URL` and the API's
  `VAULTX_API_CORS_ORIGINS` (GET only, explicit origins).
