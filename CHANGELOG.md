# Changelog

One entry per milestone; the commits are in the git history. Dates are commit dates. Nothing here has been
audited.

## Unreleased: M10, Sepolia (2026-12-14)

- `make presenter-check`: read-only readiness check for presenting from another machine (tools, `.env`,
  network, ports, demo accounts' gas money, price freshness and feed ownership, leftover demo position), and
  the presenter checklist in `docs/setup.md`.
- Final documentation: known limitations, demo script, test report, monitoring and incident-response
  runbooks, changelog, contribution guide.
- Demo `unwind` phase: closes the borrower's position so the scripted demo can be repeated.
- Web app, indexer, worker and API against Sepolia (`make up-sepolia`, `make web-sepolia`,
  `make build-web-sepolia`). Indexer errors no longer carry RPC keys into logs or the database (F-036);
  sized for a free-tier RPC (F-037); the browser bundle is checked to contain no private RPC key (F-038).
- Scripted demo run on Sepolia: 23 transactions, all succeeded ([docs/demo-sepolia-run.md](docs/demo-sepolia-run.md)).
- Deployed to Sepolia at block 12330852: 29 transactions, all succeeded; 14 contracts source-verified on
  Etherscan ([docs/deployment-sepolia.md](docs/deployment-sepolia.md)). Testnet governance: ADMIN and
  RISK_MANAGER calls execute after 24 hours; GUARDIAN and TREASURER act immediately.
- Pre-push checks from a fresh clone: database tests can no longer skip silently under make and CI (F-032),
  database URLs follow `.env` (F-033), testnet settings no longer leak into local runs (F-034), gas snapshot
  tolerance and gitleaks configuration (F-035). MIT license.

## M9: end-to-end scenarios (2026-12-13)

Full-stack Playwright scenario (Anvil, indexer, worker, API, web app, three wallets) covering the 10-step flow
and its failure cases: RPC outage, oracle outage, pause during a borrow, reorg, backend outage. `Demo.s.sol` in
phases (`make demo-local`). Findings F-027 to F-030.

## M8: frontend (2026-12-11)

React and TypeScript app: markets, position, liquidations, activity and a read-only protocol view; health
preview that mirrors the contracts' math; transaction state machine with hashes and explorer links; Playwright
journey against Anvil.

## M7: indexer, worker, read API (2026-12-11)

Reorg-aware indexer with rollback and replay, reconciliation against contract views, a Postgres job worker,
and a FastAPI read API with freshness metadata on every response.

## M6: invariants, adversarial suite, differential fuzzing (2026-12-11)

Stateful invariants, adversarial tests (reentrancy, oracle attacks, role compromise, pause gaps, time), live
differential fuzzing against the Python model, Slither triage, gas and size report.

## M5: liquidation, reserves, treasury, bad debt (2026-12-11)

Liquidation with close factor, bonus and protocol fee; reserve sweeps to the treasury; bad-debt flagging and
cover from reserves.

## M4: collateral, borrow, repay, health (2026-12-11)

Collateral kept separate from supply, borrowing within the loan-to-value limit, repayment, and the health
factor across up to 8 assets.

## M3: supply side and interest accrual (2026-12-10)

Supply and withdraw with share accounting, per-second interest accrual and reserves.

## M2: configuration layer (2026-12-10)

Governor (OpenZeppelin AccessManager), risk manager, oracle adapter with full price validation, kink interest
rate model.

## M0 and M1: specification, reference model, toolchain (2026-12-10)

Requirements, financial model, threat model, ADRs, the Python reference model with test-vector generators,
Foundry project, mocks, Docker Compose, Makefile and CI workflow.
