# VaultX: DeFi lending protocol (testnet portfolio project)

> **Not for real funds. Not audited.** VaultX is a learning and portfolio project that targets Ethereum Sepolia.

VaultX is an overcollateralized lending protocol. It supports supply, withdrawal, collateral, borrowing,
repayment, utilization-based interest, oracle-validated health checks and permissionless liquidation, with a
reorg-aware indexer, a read API and a web app.

## Live on Sepolia

Deployed at block 12330852 and source-verified on Etherscan (14/14 contracts). All addresses:
[docs/deployment-sepolia.md](docs/deployment-sepolia.md).

| Contract | Address |
|---|---|
| LendingPool | [`0xEB8a9daf41BD88dDbDB92A4BF35C1c249c85924F`](https://sepolia.etherscan.io/address/0xEB8a9daf41BD88dDbDB92A4BF35C1c249c85924F) |
| RiskManager | [`0x92671B29565Dc4421721C8258da5c2186C0bb8E0`](https://sepolia.etherscan.io/address/0x92671B29565Dc4421721C8258da5c2186C0bb8E0) |
| OracleAdapter | [`0x948F07d70D6dF33bc49c0Ef5A64084Cb8B432C6a`](https://sepolia.etherscan.io/address/0x948F07d70D6dF33bc49c0Ef5A64084Cb8B432C6a) |
| VaultXGovernor | [`0x0BC545060e8f61FfFe2A641f3a5a287CA9bF8F73`](https://sepolia.etherscan.io/address/0x0BC545060e8f61FfFe2A641f3a5a287CA9bF8F73) |
| ProtocolTreasury | [`0x677334aFEc2fDd831964e7925bFEE6ad0C4E4948`](https://sepolia.etherscan.io/address/0x677334aFEc2fDd831964e7925bFEE6ad0C4E4948) |

A scripted demo (open a position, crash the price, liquidate, restore) ran on Sepolia; every transaction is
linked in [docs/demo-sepolia-run.md](docs/demo-sepolia-run.md). Tokens and price feeds are **mocks**, and one
key holds every governance role: see [what is real, mocked and unsafe](docs/known-limitations.md).

![Markets page of the web app on Sepolia](docs/screenshots/sepolia-markets.png)

Run the web app against Sepolia: `make up-sepolia && make web-sepolia` ([setup](docs/setup.md)). Presenting it:
[docs/demo-script.md](docs/demo-script.md).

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
| M10 Sepolia | **deployed to Sepolia and source-verified on Etherscan (14/14)**, all 29 deployment transactions checked on-chain ([deployment](docs/deployment-sepolia.md)); scripted demo run on Sepolia, 23 transactions, all succeeded ([run](docs/demo-sepolia-run.md)); web app, indexer and API run against Sepolia; final docs. **Not audited** |

Implemented, tested, deployed, verified and audited are tracked separately: everything above is implemented
and tested locally ([test report](docs/testing/test-report.md)); it is deployed and verified on Sepolia only;
**nothing is audited**. GitHub CI has not run yet because the repository has not been pushed.

## Documentation

| Topic | Document |
|---|---|
| Setup, local stack, Sepolia deployment and demo | [docs/setup.md](docs/setup.md) |
| What is real, mocked and unsafe; known limitations | [docs/known-limitations.md](docs/known-limitations.md) |
| Demo script (about 7 minutes) | [docs/demo-script.md](docs/demo-script.md) |
| Requirements, roles, supported tokens | [docs/requirements.md](docs/requirements.md) |
| System, contract and sequence diagrams; state machines | [docs/architecture/system-overview.md](docs/architecture/system-overview.md) |
| Financial model (normative math, rounding) and worked examples | [docs/financial-model.md](docs/financial-model.md), [examples](docs/financial-model-examples.md) |
| Threat model and trust assumptions | [docs/threat-model.md](docs/threat-model.md) |
| Security findings register | [docs/security/findings.md](docs/security/findings.md) |
| Test strategy and results | [docs/testing/test-report.md](docs/testing/test-report.md) |
| Invariant catalogue; end-to-end scenarios | [docs/testing/invariants.md](docs/testing/invariants.md), [docs/testing/e2e-scenarios.md](docs/testing/e2e-scenarios.md) |
| Gas and contract size | [docs/security/gas-and-size.md](docs/security/gas-and-size.md) |
| API reference | [docs/api.md](docs/api.md) |
| Runbooks: monitoring, incident response, reorgs | [docs/runbooks/](docs/runbooks/) |
| Architecture decisions | [docs/adr/](docs/adr/) |
| Sepolia deployment and demo run | [docs/deployment-sepolia.md](docs/deployment-sepolia.md), [docs/demo-sepolia-run.md](docs/demo-sepolia-run.md) |
| Screenshots | [docs/screenshots/](docs/screenshots/) |
| Changelog; contributing | [CHANGELOG.md](CHANGELOG.md), [CONTRIBUTING.md](CONTRIBUTING.md) |

## Repository map

| Path | Contents |
|---|---|
| `contracts/` | Foundry project: contracts, mocks, tests, deploy and demo scripts, Sepolia manifest |
| `research/reference-model/` | independent Python reference model, tests and vector generators |
| `contracts/test/vectors/` | JSON vectors generated from the model for Solidity differential tests |
| `services/indexer/` | reorg-aware indexer, reconciler and job worker (ADR-0011) |
| `apps/api/`, `packages/vaultx-db/` | FastAPI read API and the shared database layer (Alembic) |
| `apps/web/` | React and TypeScript web app (Vite, wagmi, viem) |
| `infra/` | Docker Compose |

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
