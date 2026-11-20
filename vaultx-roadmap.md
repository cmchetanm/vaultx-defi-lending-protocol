# VaultX --- DeFi Lending and Borrowing Protocol

## Production-oriented roadmap: scratch to testnet release and portfolio presentation

**Scope:** Overcollateralized lending with supply, withdrawal,
collateral, borrowing, repayment, interest accrual, oracle-based health
checks, and liquidation. This is a testnet portfolio project, not a
protocol approved for real funds.

## 1. Product definition and boundaries

VaultX demonstrates DeFi engineering beyond token transfers: debt
accounting, liquidity, utilization, interest indices, collateral
valuation, oracle dependencies, liquidation incentives, and solvency
invariants. Blockchain is justified for shared, verifiable execution of
lending positions and collateral. Analytics, notifications, user
preferences, and historical charts remain off-chain.

### MVP

-   Allowlisted mock ERC-20 markets with known decimals.
-   Supply, withdraw, deposit collateral, borrow, repay.
-   Utilization-based interest-rate model and accrued indices.
-   Oracle adapter with stale/invalid-price protection.
-   Health-factor calculation and permissionless liquidation.
-   Role-separated market configuration and emergency pause.
-   Reorg-aware indexer, FastAPI, PostgreSQL, React dashboard.
-   Local deployment, testnet deployment, verified source, reproducible
    demo.

### Non-goals

No flash loans, leverage loops, cross-margin, arbitrary market creation,
real deposits, mainnet claims, yield strategies, or unrestricted
governance in the MVP.

### Roles

Supplier, borrower, liquidator, risk manager, guardian, and read-only
observer. Define each role's allowed actions and the consequences of
compromised credentials.

## 2. Research and specification

Before coding, study ERC-20 behavior, token decimals, fixed-point
arithmetic, lending share accounting, interest indices, utilization,
collateral factors, oracle feeds, and liquidation mechanics. Compare
established lending protocols conceptually; do not copy code blindly.

Create: - `docs/requirements.md` - `docs/financial-model.md` -
`docs/threat-model.md` - `docs/architecture/system-overview.md` -
`docs/adr/` - `docs/testing/invariants.md`

Write a Python reference model for interest accrual, share conversions,
health factors, and liquidation amounts. Include worked examples for
normal borrowing, repayment, elapsed time, price movement, partial
liquidation, insufficient collateral, and rounding boundaries.

### Financial model decisions

For each market define supplied shares, debt shares, supply index,
borrow index, available liquidity, reserves, caps, and pause status. A
share/index model can represent balances as:

``` text
supplyAssets = supplyShares * supplyIndex
debtAssets  = debtShares * borrowIndex
```

Use a documented fixed-point scale. Define rounding direction for every
conversion: debt must not be understated, collateral must not be
overstated, and withdrawals must not exceed redeemable assets.

Define utilization, kink, base rate, slopes, reserve factor, maximum
rate, and timestamp convention. Document zero-liquidity behavior, long
elapsed periods, compounding assumptions, and overflow bounds.

Define collateral price normalization, token decimals, LTV, liquidation
threshold, bonus, close factor, debt ceiling, supply cap, and borrow
cap. Document exact health-factor boundary behavior and
partial-liquidation rules.

## 3. Architecture and contract boundaries

### On-chain contracts

1.  `MarketRegistry`: approved assets, oracle feeds, risk parameters,
    caps, and pause state.
2.  `LendingPool`: supply, withdrawal, borrow, repayment, liquidity and
    market accounting.
3.  `PositionManager`: collateral/debt shares and health checks.
4.  `InterestRateModel`: utilization and rate calculations.
5.  `OracleAdapter`: normalized prices, staleness checks, invalid-price
    rejection.
6.  `LiquidationEngine`: eligibility, repay amount, collateral seizure,
    atomic settlement.
7.  `ProtocolConfig`: role separation, treasury, guardian, and
    administrative controls.

Avoid needless fragmentation. Each contract must have one clear
state-ownership responsibility.

### Off-chain services

-   FastAPI for market, position, transaction, and liquidation queries.
-   PostgreSQL for markets, events, blocks, positions, snapshots, and
    checkpoints.
-   Indexer for event ingestion, backfill, reorg handling, and
    reconciliation.
-   Worker for asynchronous backfills and notifications.
-   React UI for markets, positions, actions, and history.
-   Monitoring for RPC, API, worker, and indexer lag.

Create Mermaid diagrams for supply/withdraw, borrow/repay, interest
accrual, liquidation, oracle failure, and indexer reorganization.

## 4. Phase 1 --- Repository and toolchain

1.  Create `vaultx-defi-lending-protocol`.
2.  Initialize Foundry; pin Solidity, OpenZeppelin, and dependency
    versions.
3.  Configure optimizer, compiler, remappings, formatting, gas
    snapshots, and test profiles.
4.  Add mock ERC-20s with 6, 8, and 18 decimals.
5.  Add malicious token mocks: reentrant, false-return, no-return,
    fee-on-transfer, and pausable.
6.  Explicitly define supported token behavior; reject unsupported
    fee-on-transfer assets.
7.  Add FastAPI, PostgreSQL, Alembic, React, Docker Compose, and
    Makefile.
8.  Add CI for formatting, compilation, tests, static analysis, backend,
    and frontend.
9.  Document clean setup, local reset, and deployment commands.

**Exit gate:** a clean clone builds, Anvil starts deterministically,
mock assets deploy, and CI passes.

## 5. Phase 2 --- Core smart contracts

### MarketRegistry

Implement market registration, allowlisting, oracle configuration, caps,
risk parameter validation, pause controls, role checks, and events. Test
unauthorized changes, invalid addresses, invalid LTV/threshold
relationships, invalid decimals, cap violations, and role revocation.

### OracleAdapter

Normalize feed and token decimals; reject missing feeds, stale
timestamps, zero/negative prices, failed calls, and unsupported assets.
Test boundary timestamps, decimal mismatches, and oracle outages.
Consider sequencer uptime checks when deploying on an L2.

### InterestRateModel

Implement utilization and a kink-based rate curve. Test monotonicity
where expected, maximum bounds, zero debt, zero liquidity, and scaling.
Keep calculations pure/view where practical.

### LendingPool and PositionManager

Implement incrementally: 1. Supply and mint shares. 2. Withdraw and burn
shares. 3. Accrue interest and update indices. 4. Borrow and mint debt
shares. 5. Repay and burn debt shares. 6. Deposit collateral. 7.
Withdraw collateral with post-withdraw health check. 8. Borrow with
health check. 9. Read-only views.

For every action: validate, accrue, calculate shares and rounding,
update state, transfer safely, emit events, and preserve atomicity. Use
safe token primitives, checks-effects-interactions, and explicit
reentrancy review.

### LiquidationEngine

Read validated prices, calculate health, verify eligibility, apply close
factor, calculate repayment and seizure with bonus, enforce collateral
availability, transfer repayment, reduce debt, transfer collateral, and
emit event. Test exact threshold, partial/full close, insufficient
collateral, rounding, decimal combinations, and transfer failures.

### Roles and emergency controls

Separate guardian, risk manager, admin, and treasury permissions. Define
which functions pause, who can unpause, how roles transfer, and what
remains available during pause. Use multisig-style control on testnet
where feasible.

## 6. Phase 3 --- Testing and security

### Unit tests

Supply, withdraw, borrow, repay, collateral, interest, liquidation,
oracle, access control, pause, and token compatibility. Cover valid,
unauthorized, zero, boundary, repeated, over-cap,
insufficient-liquidity, and external-call-failure paths.

### Fuzz and invariant testing

Build a handler that performs realistic sequences of deposits,
withdrawals, borrows, repayments, time changes, price changes, and
liquidations. Candidate invariants: - Aggregate debt shares equal the
sum of user debt shares in an independent model. - Aggregate collateral
equals user collateral balances. - Borrowing cannot exceed permitted
collateral value. - Collateral cannot be withdrawn into an unhealthy
state. - Liquidation requires corresponding debt repayment. - A debt
position cannot be liquidated twice for the same repaid amount. -
Accounting remains solvent under documented token assumptions. -
Unauthorized users cannot change risk configuration.

The reference model must be independent of contract storage. Account for
interest, reserves, rounding, and assets in transit.

### Adversarial tests

Reentrant token, malicious callback, stale/manipulated oracle, invalid
decimals, rounding dust, extreme timestamps, role compromise, pause
gaps, and unbounded loops.

Run Foundry unit/fuzz/invariant tests, Slither, optional Echidna, gas
snapshots, and contract-size checks. Maintain a findings register with
severity, impact, reproduction, fix, regression test, and residual risk.
Do not claim an audit unless an independent audit occurred.

## 7. Phase 4 --- Backend and indexer

### Tables

`chains`, `contracts`, `blocks`, `events`, `transactions`, `markets`,
`market_snapshots`, `positions`, `position_events`, `liquidations`,
`indexer_checkpoints`.

Use unique event identity `(chain_id, tx_hash, log_index)` and store
block hash/number.

### Indexer

-   Load chain and contract configuration.
-   Backfill logs in bounded ranges.
-   Decode using ABI version and contract address.
-   Insert idempotently.
-   Update projections in transactions.
-   Advance checkpoint only after complete commit.
-   Track confirmations.
-   Detect parent-hash mismatch.
-   Roll back unfinalized derived data and replay.
-   Reconcile indexed balances against contract views.

WebSockets are an optimization, not the only ingestion mechanism.

### APIs

-   `GET /api/v1/markets`
-   `GET /api/v1/markets/{marketId}`
-   `GET /api/v1/positions/{address}`
-   `GET /api/v1/positions/{address}/history`
-   `GET /api/v1/health/{address}`
-   `GET /api/v1/liquidations`
-   `GET /api/v1/transactions/{hash}`
-   `GET /api/v1/indexer/status`

Return chain ID, block number, indexed timestamp, and freshness
metadata. Add pagination, validation, rate limits, request IDs, and
consistent errors.

## 8. Phase 5 --- Frontend

Build Markets, Supply, Borrow, Position, Liquidations, Admin, and
Activity views. Show token decimals, allowance, transaction preview,
collateral value, post-borrow health factor, liquidity, and liquidation
risk.

Handle wrong chain, rejected signatures,
pending/confirmed/failed/replaced transactions, RPC failures, stale
indexed values, and explorer links. Label estimates and timestamps.
Never imply an estimate guarantees future safety.

## 9. Phase 6 --- End-to-end scenarios

Automate: 1. Deploy mock assets and feeds. 2. Register a market. 3.
Supplier deposits liquidity. 4. Borrower deposits collateral. 5.
Borrower borrows within limits. 6. Accrue interest. 7. Change mock price
to make position unhealthy. 8. Liquidator repays and receives
collateral. 9. Indexer records events. 10. UI displays updated state.

Also test RPC outage, duplicate logs, pre-finality reorg, oracle outage,
token transfer revert, pause during borrow, and backend outage while
direct contract reads remain available.

## 10. Phase 7 --- Deployment and operations

Deploy to one EVM testnet after confirming RPC, explorer, faucet, and
oracle availability. Deploy mocks, adapter, registry, rate model, pool,
position manager, and liquidation engine. Configure roles and
conservative parameters; verify source; publish addresses, hashes,
compiler settings, and deployment block.

Production-readiness gates before real funds: independent audit,
economic/oracle review, formal accounting review, multisig/timelock,
incident response, monitoring, pause/recovery drill, token listing
governance, bug bounty/disclosure, and legal review as applicable.
Testnet success is not evidence of safety.

Monitor oracle freshness, utilization, caps, liquidations, privileged
changes, indexer lag, RPC errors, worker retries, API latency, and
database health. Document alert thresholds and runbooks.

## 11. Documentation and presentation

Publish system and contract diagrams, financial model with worked
examples, sequence diagrams, oracle threat model, invariant catalogue,
test report, gas benchmark, deployment manifest, API docs, indexer reorg
runbook, security findings, residual risks, ADRs, and known limitations.

### Demo (5--8 minutes)

Show market liquidity; supply from one wallet; deposit collateral and
borrow from another; show debt and health factor; move the mock price;
liquidate from a third wallet; inspect explorer transactions and indexed
history; open invariant tests and explain the main accounting
properties.

## 12. Milestones and acceptance

  ----------------------------------------------------------------------------
  Milestone                                     Estimate Exit criterion
  ------------------------- ---------------------------- ---------------------
  Specification/reference                         1 week Equations and threat
  model                                                  model complete

  Toolchain/mocks                                 1 week Reproducible local
                                                         setup

  Registry/oracle/rate                            1 week Configuration and
  model                                                  price tests pass

  Pool/accounting                                2 weeks Supply, withdraw,
                                                         borrow, repay work

  Interest/liquidation                           2 weeks Model and liquidation
                                                         tests pass

  Fuzz/security                               1--2 weeks Critical invariants
                                                         pass

  Indexer/API                                 1--2 weeks Reorg-aware views
                                                         work

  Frontend/E2E                                1--2 weeks Complete user journey
                                                         works

  Testnet/presentation                            1 week Verified deployment
                                                         and demo
  ----------------------------------------------------------------------------

Release checklist: - \[ \] Financial model and rounding documented. - \[
\] Token assumptions explicit. - \[ \] Roles and pause coverage
tested. - \[ \] Oracle failure paths tested. - \[ \] Interest matches
reference model. - \[ \] Health checks and liquidation pass boundary
tests. - \[ \] Unit, integration, fuzz, invariant, and static analysis
pass. - \[ \] Indexer handles duplicate events and reorgs. - \[ \] API
freshness metadata and UI transaction states work. - \[ \] Testnet
source verified and deployment manifest published. - \[ \] Threat model,
runbooks, limitations, demo video, and explorer links published.

## 13. Interview outcomes

Be prepared to explain debt shares and indices, utilization, rate
curves, rounding risk, oracle staleness, liquidation incentives, token
compatibility, reorg-aware indexing, and why a passing test suite is not
an audit.

## 14. Shared engineering standards

### Repository structure

``` text
apps/web/                 # React + TypeScript
apps/api/                 # FastAPI
contracts/src/            # Solidity contracts
contracts/test/           # unit, fuzz, invariant, adversarial tests
contracts/script/         # deployment scripts
services/indexer/         # event ingestion and reconciliation
services/workers/         # asynchronous jobs
packages/sdk/             # typed client
infra/                    # Docker, monitoring, deployment
docs/                     # architecture, ADRs, security, operations
.github/workflows/        # CI/CD
```

### Engineering requirements

-   Pin compiler, Foundry, OpenZeppelin, Python, Node, and dependency
    versions.
-   Use `.env.example` with placeholders only; never commit keys.
-   Use Docker Compose for reproducible local infrastructure.
-   Add structured logs, request IDs, metrics, health checks, and
    readiness checks.
-   Use PostgreSQL migrations and deterministic seed data.
-   Make API writes idempotent where clients may retry.
-   Keep on-chain state authoritative for balances and permissions;
    label indexed/cached data with block and freshness metadata.
-   Separate local, testnet, and production configurations.
-   Require manual approval and controlled signer authorization for
    privileged deployments.

### CI pipeline

Run formatting, compilation, unit/integration tests, fuzz/invariant
smoke tests, Slither, gas and contract-size regression checks, backend
lint/type/tests, frontend lint/type/build, dependency scanning,
container scanning, and secret scanning. Pin GitHub Actions to reviewed
commit SHAs in hardened workflows and use least-privilege permissions.

### Operations

Document incident severity, escalation, pause authority, evidence
preservation, user communication, recovery, reconciliation, and
postmortem. A pause cannot reverse finalized transactions. Monitor API
latency/error rates, worker queue/retries, database health, RPC
latency/errors, indexer lag, and domain-specific protocol events.

### Documentation package

Include README, setup guide, system diagram, contract diagram, state
machine, API reference, threat model, trust assumptions, test strategy,
invariant catalogue, gas report, deployment guide, monitoring runbook,
incident response, ADRs, changelog, contribution guide, license, and
known limitations.

### Final presentation package

Publish a 5--8 minute demo, screenshots, verified testnet addresses,
explorer links, test output, gas report, architecture diagrams, and a
short explanation of what is mocked, what is real, and what remains
unsafe for production.
