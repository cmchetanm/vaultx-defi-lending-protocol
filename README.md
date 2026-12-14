# VaultX: an overcollateralized lending protocol

> **Testnet only. Not audited. Not for real funds.** VaultX runs on Ethereum Sepolia with mock tokens and mock
> price feeds.

VaultX is a full-stack DeFi lending protocol:

- **Smart contracts** that hold deposits and loans.
- **An indexer and a read API** that record the protocol's history.
- **A web app** where people supply assets, borrow against collateral and liquidate unsafe loans.

It is deployed on Sepolia, and Etherscan shows the verified source of every contract.

![Markets page of the web app on Sepolia](docs/screenshots/sepolia-markets.png)

## What it does

VaultX lets people lend and borrow tokens without trusting each other. Every loan is backed by more
collateral than it is worth.

| Who | What they do | What they get |
|---|---|---|
| **Supplier** | Deposits tokens such as USDC into a market | Interest paid by borrowers; can withdraw at any time if the market has cash |
| **Borrower** | Deposits collateral (such as WETH), then borrows against it | A loan of up to 75–80% of the collateral's value, depending on the asset |
| **Liquidator** | Repays part of an unsafe loan | The borrower's collateral at a discount (the liquidation bonus) |
| **Protocol** | Keeps a share of the interest and of each liquidation bonus | Reserves that can cover bad debt; swept to a treasury |

A typical flow:
1. A supplier lends 20,000 USDC.
2. A borrower deposits 5 WETH worth $10,000 and borrows 7,000 USDC.
3. WETH falls to $1,700, so the loan is no longer safely covered.
4. Anyone can now repay half of the debt and receive the matching WETH plus a 5% bonus. This brings the
   position back to health.

The protocol ran this exact flow on Sepolia. Every transaction is linked in
[docs/demo-sepolia-run.md](docs/demo-sepolia-run.md).

## Goals

- **Correct accounting first.** Every balance, interest charge and liquidation follows explicit rounding rules
  that favour the protocol. An independent model then checks the math.
- **Fail safe.** A missing, stale or invalid price stops every action that needs a price. Users can still
  repay, add collateral and withdraw supplied funds.
- **Least privilege.** Each administrative power belongs to a separate role. Risky changes wait 24 hours, and an
  emergency pause can stop activity but cannot restart it.
- **The chain is the source of truth.** The web app reads balances and health from the contracts. The indexer
  supplies only history, and it labels anything that may be out of date.
- **Honest scope.** What is real, what is mocked and what would be unsafe in production is documented in
  [docs/known-limitations.md](docs/known-limitations.md).

**Out of scope:** flash loans, leverage loops, native ETH (WETH is used instead), fee-on-transfer or rebasing
tokens, upgradeable contracts, token-holder governance and mainnet deployment.

## How it works

### Architecture

```mermaid
flowchart LR
  subgraph Chain["Ethereum (on-chain, authoritative)"]
    GOV[VaultXGovernor<br/>roles and delays]
    RM[RiskManager<br/>listings, risk parameters, pauses]
    IRM[InterestRateModel<br/>kink curve]
    OA[OracleAdapter<br/>validated prices]
    FEEDS[(Price feeds)]
    POOL[LendingPool<br/>all funds and accounting]
    TR[ProtocolTreasury]
  end
  subgraph OffChain["Off-chain"]
    IDX[Indexer and reconciler] --> DB[(PostgreSQL)]
    API[Read API] --> DB
    WEB[Web app]
  end
  GOV -- authorizes --> RM & POOL & OA & TR
  POOL -- reads --> RM & IRM & OA
  OA --> FEEDS
  POOL -- reserves --> TR
  IDX -- events and views --> POOL
  WEB -- balances and transactions --> POOL
  WEB -- history --> API
```

| Contract | Role |
|---|---|
| `LendingPool` | Holds every token and all accounting: supply, collateral, borrowing, repayment, interest accrual and liquidation. It is the only contract that moves user funds |
| `RiskManager` | The list of assets (at most 8) and their risk parameters, caps and pause switches. It validates every parameter change |
| `InterestRateModel` | A fixed utilization-based rate curve, one instance per market |
| `OracleAdapter` | Reads Chainlink-compatible price feeds and refuses invalid prices |
| `ProtocolTreasury` | Receives the protocol's reserves and liquidation fees |
| `VaultXGovernor` | OpenZeppelin `AccessManager`: grants roles and enforces delays on every restricted function |

The math lives in internal libraries: `MathLib`, `SharesLib`, `InterestLib`, `HealthLib`, `LiquidationLib` and
`TokenLib`. The contracts are not upgradeable.

### The core mechanics

**Supplying and interest.**
- A supplier receives *shares* in a market. Each share is worth more over time, as a supply index grows with
  the interest that borrowers pay.
- A borrower's debt grows the same way, through a borrow index.
- Interest accrues per second. Each market's rate depends on its *utilization*, the share of supplied funds
  that is lent out.
- The rate curve has a kink. Rates rise gently up to an optimal utilization, then steeply above it, which
  draws suppliers in and borrowers back.
- Suppliers earn the borrow rate × utilization × (1 − reserve factor). The reserve factor is the protocol's
  share.

**Collateral and borrowing.**
- Collateral is held separately from supplied funds and is never lent out, so it can always be seized if
  needed.
- One account can hold collateral and debt in several assets. All of them count towards a single
  **health factor**:

  ```
  health factor = Σ (collateral value × liquidation threshold) / Σ debt value
  ```

- A borrow is allowed only while the debt stays within the *loan-to-value* limit, which is stricter than the
  liquidation threshold.
- A position with a health factor below 1 can be liquidated. A health factor of exactly 1 is still safe.

**Liquidation.**
- Anyone can repay up to 50% of an unsafe account's debt in one call (the close factor).
- In return, they receive collateral worth the repayment plus the asset's liquidation bonus. One tenth of the
  bonus goes to the protocol.
- If the debt left after a partial liquidation would be below a small dust amount ($10), the whole debt can be
  repaid at once.
- If the collateral runs out, the debt that remains is flagged on-chain as bad debt. Governance can cover it
  from reserves.

**Prices.**
- The oracle adapter rejects zero or negative prices, stale prices (older than each feed's heartbeat),
  prices from the future, incomplete rounds and feeds that revert. It can also check an L2 sequencer.
- Without a valid price, borrowing, collateral withdrawal and liquidation stop.
- Supplying, withdrawing supplied funds, repaying and adding collateral keep working.

**Governance and pauses.**

| Role | Can do | Delay on Sepolia |
|---|---|---|
| ADMIN | List assets, swap the rate model or price feeds, unpause | 24 hours |
| RISK_MANAGER | Change risk parameters, caps, reserve factor | 24 hours |
| GUARDIAN | Pause the protocol or liquidations; pause supply or borrowing for one asset | none |
| TREASURER | Sweep reserves to the treasury, cover bad debt, withdraw from the treasury | none |

A pause never traps a borrower: repaying, adding collateral and liquidation stay open. On Sepolia, one testnet
account holds all four roles, which would be unsafe in production.

**Safety measures in the code.**
- Every state-changing function is protected against reentrancy.
- The pool tracks its cash internally, so tokens sent to it directly change nothing.
- Tokens that deliver less than the amount sent (fee-on-transfer tokens) are rejected.
- Every loop is bounded by the 8-asset limit.
- Rate changes accrue interest first, so a new rate never applies to past time.

### Off-chain services

- **Indexer** (Python):
  - Reads the pool's events in block ranges and stores them in PostgreSQL. A duplicate event is never stored
    twice.
  - Detects chain reorganizations by comparing block hashes, rolls back the affected data and re-reads it.
  - A reconciler compares the stored positions with the contracts' own views and reports any difference.
- **Read API** (FastAPI): markets, positions, position history, health, liquidations, transactions and indexer
  status.
  - Every response carries the chain, block number, indexing time and a `stale` flag.
  - It also has rate limiting, request IDs, health checks and Prometheus metrics.
- **Web app** (React, TypeScript, wagmi, viem):
  - Reads balances and health directly from the chain, pinned to one block per refresh.
  - Simulates each transaction before asking the wallet to sign.
  - Shows every transaction from signing to confirmation, with its hash and an Etherscan link.
  - Previews the health factor after an action.
  - Warns about a wrong network, an unreachable RPC, stale prices or a stale indexer.

## Market parameters on Sepolia

| Asset | Decimals | Loan-to-value | Liquidation threshold | Liquidation bonus | Reserve factor | Rate curve (base / slope below kink / slope above kink / kink) |
|---|---|---|---|---|---|---|
| USDC | 6 | 80% | 85% | 4% | 10% | 0% / 4% / 75% / 80% utilization |
| WETH | 18 | 75% | 80% | 5% | 15% | 1% / 3.5% / 80% / 80% utilization |
| WBTC | 8 | 70% | 75% | 7.5% | 20% | 0% / 4% / 100% / 65% utilization |

The protocol's share of each liquidation bonus is 10%. The close factor is 50%.

## Live on Sepolia

All 14 contracts, including the mock tokens and feeds, are source-verified on Etherscan. They were deployed at
block 12330852. Every address, transaction and compiler setting is in
[docs/deployment-sepolia.md](docs/deployment-sepolia.md).

| Contract | Address |
|---|---|
| LendingPool | [`0xEB8a9daf41BD88dDbDB92A4BF35C1c249c85924F`](https://sepolia.etherscan.io/address/0xEB8a9daf41BD88dDbDB92A4BF35C1c249c85924F) |
| RiskManager | [`0x92671B29565Dc4421721C8258da5c2186C0bb8E0`](https://sepolia.etherscan.io/address/0x92671B29565Dc4421721C8258da5c2186C0bb8E0) |
| OracleAdapter | [`0x948F07d70D6dF33bc49c0Ef5A64084Cb8B432C6a`](https://sepolia.etherscan.io/address/0x948F07d70D6dF33bc49c0Ef5A64084Cb8B432C6a) |
| VaultXGovernor | [`0x0BC545060e8f61FfFe2A641f3a5a287CA9bF8F73`](https://sepolia.etherscan.io/address/0x0BC545060e8f61FfFe2A641f3a5a287CA9bF8F73) |
| ProtocolTreasury | [`0x677334aFEc2fDd831964e7925bFEE6ad0C4E4948`](https://sepolia.etherscan.io/address/0x677334aFEc2fDd831964e7925bFEE6ad0C4E4948) |

## Tech stack

| Layer | Tools |
|---|---|
| Contracts | Solidity 0.8.28 (Cancun), Foundry 1.10.1, OpenZeppelin Contracts 5.7 |
| Reference model | Python 3.12, exact integer and fraction arithmetic, pytest and Hypothesis |
| Indexer and API | Python 3.12, web3.py, SQLAlchemy 2 and Alembic, FastAPI, PostgreSQL 16 |
| Web app | React, TypeScript, Vite, wagmi, viem, TanStack Query; Vitest and Playwright |
| Tooling | uv, npm, Docker Compose, Make, Slither, gitleaks, GitHub Actions |

## Getting started

### Prerequisites

| Tool | Version |
|---|---|
| Foundry (forge, anvil, cast) | 1.10.1 (`foundryup --install v1.10.1`) |
| uv | 0.13 or later (it installs Python 3.12) |
| Node.js | 24 (22 or later) |
| Docker with Compose v2 | any recent version |
| make and bash | on Windows, use WSL2 |

### Install

```bash
git clone --recurse-submodules <repository-url>
cd vaultx-defi-lending-protocol
cp .env.example .env      # optional locally: the defaults work
make bootstrap            # submodules, Python environments, npm packages
make build                # compile the contracts
```

### Run everything locally

Use one terminal for each long-running process:

```bash
make anvil                # 1: a local chain (chain id 31337)
make deploy-local         # 2: deploy mocks, governance, oracle, pool and three markets
make up                   #    Postgres (:5433), database migrations, API (:8000)
make indexer              # 3: index the local deployment
make worker               # 4: optional, runs backfill and reconciliation jobs
make web                  # 5: the web app on http://localhost:5173
```

In your browser wallet (for example MetaMask), add the network `http://127.0.0.1:8545` with chain id 31337 and
import an Anvil test account. In the app, the **Get test …** buttons mint mock tokens.

To watch a full scenario without clicking, run `make demo-local`. Positions open, 30 days of interest pass,
WETH crashes and the position is liquidated. Then `curl -s localhost:8000/api/v1/markets` shows the result
through the API.

### Run the web app against Sepolia

The contracts are already deployed, so you only need an RPC endpoint. Set `SEPOLIA_RPC_URL` in `.env`, then:

```bash
make up-sepolia           # Postgres, API (:8001), indexer and worker for the Sepolia deployment
make web-sepolia          # the web app on http://localhost:5174
```

Connect a wallet on Sepolia with a little Sepolia ETH for gas. The mock price feeds count as stale an hour after
their last update (USDC: a day), so whoever owns the feeds must refresh them before a session
(`make refresh-prices-sepolia`). Without that, actions that need a price are refused, as designed.

The scripted demo on Sepolia (`make demo-sepolia STEP=open|crash|liquidate|restore|unwind`), the deployment
commands and the presenter checklist are in [docs/setup.md](docs/setup.md) and
[docs/demo-script.md](docs/demo-script.md).

### Tests and checks

```bash
make test                 # reference model, contracts, API, indexer, web unit tests
make test-e2e             # browser journey against its own local chain
make test-e2e-full        # full stack in the browser: chain, indexer, API, web app, three wallets
make diff-fuzz            # fuzz the contracts against the Python model, live
make lint                 # formatting, linters, type checks
make slither              # static analysis
make gas                  # gas snapshot regression check
make ci                   # all of the above
```

The tests that need Postgres expect `make up` to be running. The GitHub Actions workflow
(`.github/workflows/ci.yml`) runs the same checks, and also runs dependency audits, a container scan and a
secret scan.

### Ports

| Service | Local | Sepolia stack |
|---|---|---|
| Web app | 5173 | 5174 (build preview: 4174) |
| API | 8000 | 8001 |
| PostgreSQL | 5433 | 5435 |
| Anvil | 8545 | n/a |
| Indexer and worker metrics | 9101, 9102 | 9111, 9112 |

`make down` stops the containers and keeps the data. `make reset` also deletes the local database.

## How it is verified

- **An independent reference model.** The protocol's math is written a second time in Python
  (`research/reference-model/`), with exact integers and exact fractions.
  - It generates test vectors that the Solidity tests must match.
  - It replays a 400-step scenario against the contracts.
  - A differential fuzzer calls it live for random inputs.
- **Contract tests**: unit and fuzz tests that cover the specification's business scenarios, plus integration
  tests.
- **Stateful invariants** with independent ghost accounting, checked over random sequences of actions by many
  users:
  - the pool stays solvent;
  - shares sum to the totals;
  - the tokens held match the books;
  - no borrow exceeds its limit;
  - no liquidation of a healthy account;
  - no over-seizure;
  - indices never decrease.
- **An adversarial suite**:
  - reentrant, non-standard and fee-on-transfer tokens;
  - stale and manipulated prices;
  - extreme time jumps;
  - compromised roles;
  - gaps in pause coverage.
- **Service tests** against a real local chain and Postgres:
  - duplicate logs;
  - forced reorgs;
  - restart from a checkpoint;
  - reconciliation drift.
- **Browser tests**:
  - a 12-step user journey;
  - a full-stack scenario covering an RPC outage, an oracle outage, a pause during a borrow, a reorg and an
    API outage.

Results and coverage gaps are in [docs/testing/test-report.md](docs/testing/test-report.md).

## Security and limitations

VaultX has **not been audited**. Passing tests show the properties that were checked; they do not show that
there are no bugs. The main limitations:

- On Sepolia, the tokens and price feeds are mocks, and one account holds every governance role.
- An oracle outage stops liquidations, so bad debt could grow while prices are unavailable.
- A global pause also stops withdrawals until an admin unpauses, which takes 24 hours on Sepolia.
- Bad debt is not shared out automatically. It can only be covered from reserves.
- The contracts are not upgradeable: a fix means a new deployment.

The full list is in [docs/known-limitations.md](docs/known-limitations.md). The threat model is in
[docs/threat-model.md](docs/threat-model.md), and every issue found during development, with its fix and
regression test, is in [docs/security/findings.md](docs/security/findings.md).

## Repository layout

| Path | Contents |
|---|---|
| `contracts/` | Foundry project: contracts, libraries, mocks, tests, deploy and demo scripts, deployment manifests |
| `research/reference-model/` | Independent Python model, its tests and the vector generators |
| `services/indexer/` | Indexer, reconciler and job worker |
| `apps/api/` | FastAPI read API |
| `packages/vaultx-db/` | Shared database models and Alembic migrations |
| `apps/web/` | React web app and its browser tests |
| `infra/` | Docker Compose |
| `scripts/` | Helper scripts, such as the presenter readiness check |
| `docs/` | Requirements, architecture, financial model, security, testing, runbooks and decision records |

## Documentation

| Topic | Document |
|---|---|
| Setup, deployment and all commands | [docs/setup.md](docs/setup.md) |
| What is real, mocked and unsafe | [docs/known-limitations.md](docs/known-limitations.md) |
| Requirements, roles and supported tokens | [docs/requirements.md](docs/requirements.md) |
| Architecture, sequence diagrams and state machines | [docs/architecture/system-overview.md](docs/architecture/system-overview.md) |
| Financial model (formulas and rounding) and worked examples | [docs/financial-model.md](docs/financial-model.md), [examples](docs/financial-model-examples.md) |
| Threat model | [docs/threat-model.md](docs/threat-model.md) |
| Security findings | [docs/security/findings.md](docs/security/findings.md) |
| Gas and contract size | [docs/security/gas-and-size.md](docs/security/gas-and-size.md) |
| Test strategy and results | [docs/testing/test-report.md](docs/testing/test-report.md) |
| Invariants and end-to-end scenarios | [docs/testing/invariants.md](docs/testing/invariants.md), [docs/testing/e2e-scenarios.md](docs/testing/e2e-scenarios.md) |
| API reference | [docs/api.md](docs/api.md) |
| Runbooks: monitoring, incidents, reorgs | [docs/runbooks/](docs/runbooks/) |
| Architecture decision records | [docs/adr/](docs/adr/) |
| Sepolia deployment and demo run | [docs/deployment-sepolia.md](docs/deployment-sepolia.md), [docs/demo-sepolia-run.md](docs/demo-sepolia-run.md) |
| Demo script | [docs/demo-script.md](docs/demo-script.md) |
| Changelog and contributing | [CHANGELOG.md](CHANGELOG.md), [CONTRIBUTING.md](CONTRIBUTING.md) |

## License

[MIT](LICENSE). Provided without warranty. Not audited and not for real funds.
