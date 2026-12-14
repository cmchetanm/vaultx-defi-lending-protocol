# VaultX system overview

## Components

```mermaid
flowchart LR
  subgraph OnChain[EVM chain: authoritative]
    GOV[VaultXGovernor<br/>AccessManager]
    RM[RiskManager<br/>asset registry and params]
    IRM[InterestRateModel<br/>kink curve per asset]
    OA[OracleAdapter]
    FEEDS[(Chainlink-compatible feeds<br/>mocks on testnet)]
    POOL[LendingPool<br/>custody and all accounting<br/>libs: Math, Shares, Interest,<br/>Health, Liquidation, Token]
    TR[ProtocolTreasury]
  end
  GOV -- authority --> RM & POOL & OA & TR
  POOL -- view --> RM
  RM -. pointer .-> IRM
  POOL -- view --> IRM
  POOL -- view --> OA --> FEEDS
  POOL -- reserves / liq fee --> TR
  RM -. accrue hook before IRM/RF change .-> POOL
  subgraph OffChain
    IDX[Indexer + reconciler] --> DB[(PostgreSQL)]
    API[FastAPI] --> DB
    WEB[React + wagmi/viem]
  end
  IDX -- eth_getLogs / eth_call --> POOL
  WEB -- reads + signed txs --> POOL
  WEB -- history --> API
```

The dependency graph is acyclic except for one edge: RiskManager calls the pool's permissionless `accrue` before an IRM or reserve-factor change (ADR-0010). `LendingPool` is the only contract that holds user funds.

| Contract | Responsibility | Absorbs from the proposal |
|---|---|---|
| `LendingPool` | supply/withdraw, collateral, borrow/repay, liquidation, accrual, custody | VaultManager, BorrowingManager, LiquidationEngine (library), PositionManager |
| `RiskManager` | listing (≤8 assets), risk parameters with validation, caps, pause flags, IRM pointer | MarketRegistry |
| `InterestRateModel` | pure kink-curve math, immutable parameters | n/a |
| `OracleAdapter` | feed config, validation, WAD normalization, sequencer check | n/a |
| `ProtocolTreasury` | holds swept reserves and liquidation fees | n/a |
| `VaultXGovernor` | roles, execution delays, scheduling | ProtocolConfig |
| `HealthLib` (library) | health factor and borrow-limit math | HealthFactorCalculator |

## Supply and withdraw

```mermaid
sequenceDiagram
  actor U as Supplier
  participant P as LendingPool
  participant R as RiskManager
  participant I as IRM
  U->>P: supply(asset, amount)
  P->>R: config(asset), paused?
  P->>I: borrowRate(U) (accrue)
  P->>P: shares = floor(amount·RAY/supplyIndex); cap check; cash += amount
  P->>U: transferFrom(user → pool), check balance delta == amount
  P-->>U: event Supply
  U->>P: withdraw(asset, amount | max)
  P->>P: accrue; shares = ceil(amount·RAY/SI); amount ≤ cash
  P->>U: transfer(pool → user); event Withdraw
```

## Borrow and repay

```mermaid
sequenceDiagram
  actor B as Borrower
  participant P as LendingPool
  participant O as OracleAdapter
  B->>P: depositCollateral(WETH, 10)
  B->>P: borrow(USDC, 15,000)
  P->>P: accrue(USDC); debtShares += ceil(a·RAY/BI); cap; cash ≥ a
  loop each listed asset with collateral or debt (≤8)
    P->>O: getPrice(asset) (reverts if invalid)
  end
  P->>P: require debtValue ≤ Σ collValue·LTV
  P->>B: transfer USDC; event Borrow
  B->>P: repay(USDC, amount | max, onBehalf)
  P->>P: accrue; burn floor(a·RAY/BI) or all; cash += paid
```

## Interest accrual

```mermaid
flowchart TD
  A[any action on an asset] --> B{dt > 0?}
  B -- no --> Z[skip]
  B -- yes --> C{debt > 0?}
  C -- no --> D[lastAccrual = now]
  C -- yes --> E["r = IRM(U = debt/(cash+debt))"]
  E --> F["BI += ceil(BI·r·dt)"]
  F --> G["interest = newDebt − oldDebt"]
  G --> H["reserves += ceil(interest·RF)"]
  H --> I["SI += floor((interest − cut)·RAY/supplyShares)"]
```

## Liquidation

```mermaid
sequenceDiagram
  actor L as Liquidator
  participant P as LendingPool
  participant O as OracleAdapter
  participant T as Treasury
  L->>P: liquidate(borrower, USDC, WETH, amount | max)
  P->>P: accrue(USDC)
  P->>O: prices for the borrower's assets
  P->>P: require liqAdjusted < debtValue
  P->>P: repay = min(amount, closeFactor·debt or full if dust)
  P->>P: seize = repay·Pd·(1+bonus)/Pc, capped to collateral (repay recomputed up)
  P->>P: burn debt shares; collateral −= seize; cash += repay
  L->>P: transferFrom repay (balance delta checked)
  P->>L: transfer seize − fee
  P->>T: transfer protocol fee
  P-->>L: event Liquidation (+ UnbackedDebt if collateral is exhausted)
```

## Position states

```mermaid
stateDiagram-v2
  [*] --> NoDebt: depositCollateral / supply
  NoDebt --> Healthy: borrow (debt ≤ collateral × LTV)
  Healthy --> NoDebt: repay all
  Healthy --> Liquidatable: price falls or interest accrues (HF < 1)
  Liquidatable --> Healthy: repay, add collateral, price recovers, or partial liquidation
  Liquidatable --> Liquidatable: partial liquidation (still HF < 1)
  Liquidatable --> BadDebt: collateral exhausted, debt remains (UnbackedDebt)
  BadDebt --> NoDebt: TREASURER coverBadDebt from reserves
  NoDebt --> [*]: withdraw everything
```
HF is the health factor: collateral value × liquidation threshold / debt value. Borrowing and collateral
withdrawal must keep debt within the LTV limit, which is stricter than the liquidation threshold, so a fresh
position always starts with a margin above HF = 1.

## Transaction states (web app)

```mermaid
stateDiagram-v2
  [*] --> simulating: user submits
  simulating --> failed: simulation reverts (nothing sent)
  simulating --> signing
  signing --> rejected: user rejects in wallet
  signing --> pending: hash known
  pending --> confirmed: mined, success
  pending --> failed: mined, reverted
  pending --> replaced: wallet sped up or cancelled
  pending --> failed: receipt unavailable (check explorer)
```
Every state after `signing` shows the transaction hash and an explorer link (ADR-0012).

## Oracle failure

```mermaid
flowchart LR
  Q[getPrice asset] --> F{feed set?}
  F -- no --> X1[revert FeedNotSet]
  F -- yes --> S{sequencer up and past grace?}
  S -- no --> X2[revert SequencerDown]
  S -- yes --> R{latestRoundData call ok?}
  R -- no --> X3[revert OracleUnavailable]
  R -- yes --> V{"answer>0, updatedAt≠0, not future,<br/>age ≤ heartbeat, round complete"}
  V -- no --> X4[revert InvalidPrice / StalePrice]
  V -- yes --> N[normalize to WAD]
```
Effect on the pool: borrow, withdrawCollateral and liquidate revert. Supply, withdraw, repay and depositCollateral do not need prices.

## Indexer reorganization handling

```mermaid
flowchart TD
  S[checkpoint N] --> H[fetch header N+1]
  H --> P{parentHash == stored hash N?}
  P -- yes --> L[getLogs N+1..N+k bounded] --> T[DB tx: insert events ON CONFLICT DO NOTHING,<br/>update projections, store block hashes] --> C[advance checkpoint] --> S
  P -- no --> W[walk back to the common ancestor A] --> D[delete events and projection deltas with block > A] --> R[set checkpoint = A] --> S
  C --> REC[periodic reconciler: compare projections to pool views; report drift]
```
Projections are rebuilt deterministically from events, so a rollback deletes derived rows above the fork point and replays from there.
