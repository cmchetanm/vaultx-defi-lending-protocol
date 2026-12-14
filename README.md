# VaultX: DeFi lending protocol (testnet portfolio project)

> **Not for real funds. Not audited.** VaultX is a learning and portfolio project that targets Ethereum Sepolia.

VaultX is an overcollateralized lending protocol. It supports supply, withdrawal, collateral, borrowing,
repayment, utilization-based interest, oracle-validated health checks and permissionless liquidation.

## Status

| Milestone | State |
|---|---|
| M0 Specification and reference model | implemented and tested (Python model, 40 tests) |
| M1 Toolchain and mocks | implemented and tested locally (`make ci` passes); GitHub CI not yet run (no remote) |
| M2 Configuration layer (governor, risk manager, oracle, rate model) | implemented and tested locally |
| M3 Pool supply side and accrual | implemented and tested locally |
| M4 Collateral, borrow, repay, health | implemented and tested locally: 60 health vectors, differential replay against the reference model (`test/integration/ScenarioReplay.t.sol`) |
| M5 Liquidation and treasury | implemented and tested locally: 80 liquidation vectors, 400-step replay including liquidations, reserve sweeps and bad-debt cover |
| M6 Fuzz, invariants, adversarial, security | implemented and run locally: stateful invariants (up to 262,144 random calls), 26 adversarial tests, live differential fuzzing against the Python model (`make diff-fuzz`); Slither clean; gas and size report in `docs/security/gas-and-size.md` |
| M7 Indexer, worker, API | implemented and tested locally: reorg-aware indexer (rollback and replay, duplicate and missed logs, crash and restart), reconciliation against contract views, Postgres job worker, 8 read endpoints; end-to-end test compares API health with `accountHealth` on Anvil. Docs: `docs/api.md`, ADR-0011, `docs/runbooks/reorg.md` |
| M8 Frontend | implemented and tested locally: markets, position, liquidations, activity, read-only protocol view; health preview mirrors HealthLib (60 shared vectors); transaction state machine with hashes and explorer links; Playwright journey (12 steps) against Anvil. Design: ADR-0012 |
| M9 End-to-end scenarios | implemented and tested locally: full-stack Playwright scenario (Anvil, indexer, worker, API, web app; three wallets) covering the 10-step flow plus RPC outage, oracle outage, pause during a borrow, reorg and backend outage; `Demo.s.sol` in phases with `make demo-local`. Mapping: `docs/testing/e2e-scenarios.md` |
| M10 Sepolia | in progress: **deployed to Sepolia and source-verified on Etherscan (14/14)**, all 29 transactions checked on-chain; addresses in [docs/deployment-sepolia.md](docs/deployment-sepolia.md). **Scripted demo run on Sepolia** (open, crash, liquidate, restore: all transactions succeeded, links in [docs/demo-sepolia-run.md](docs/demo-sepolia-run.md)). **Web app and indexer run against Sepolia** (`make up-sepolia`, `make web-sepolia`). Remaining: final docs. Not audited |

Implemented, tested, deployed, verified and audited are tracked separately. Nothing has been deployed,
verified or audited yet.

## Repository map

| Path | Contents |
|---|---|
| `docs/requirements.md` | functional requirements, roles, supported tokens |
| `docs/financial-model.md` | normative math, rounding and invariants |
| `docs/financial-model-examples.md` | worked examples (generated) |
| `docs/threat-model.md` | threats, mitigations, residual risks |
| `docs/architecture/system-overview.md` | component and sequence diagrams |
| `docs/adr/` | architecture decision records |
| `docs/testing/invariants.md` | invariant catalogue |
| `docs/setup.md` | setup, local reset, deployment commands |
| `docs/security/findings.md` | security findings register |
| `contracts/` | Foundry project: mocks, tests, scripts |
| `apps/api/`, `packages/vaultx-db/` | FastAPI read API (`docs/api.md`) and shared DB layer (Alembic) |
| `services/indexer/` | Reorg-aware indexer, reconciler and job worker (ADR-0011) |
| `apps/web/` | React + TypeScript (Vite) app |
| `infra/` | Docker Compose |
| `research/reference-model/` | independent Python reference model, tests and vector generators |
| `contracts/test/vectors/` | JSON vectors generated from the model for Solidity differential tests |

## Quick start

See [docs/setup.md](docs/setup.md): `make bootstrap && make up && make test`.

## Reference model

```bash
cd research/reference-model
uv sync
uv run pytest -q                                              # unit, property, scenario and stateful tests
uv run python scripts/gen_vectors.py ../../contracts/test/vectors
uv run python scripts/gen_examples.py ../../docs/financial-model-examples.md
```

## License

[MIT](LICENSE). Testnet portfolio project: not audited, provided without warranty, not for real funds.
