# ADR-0001: Consolidated contract architecture

**Status:** accepted (2026-12-10, decision D3)

**Context.** The proposal listed 10 contracts. Splitting custody and accounting across VaultManager, BorrowingManager and LiquidationEngine would require privileged cross-contract writes, add external calls, and make solvency invariants harder to reason about.

**Decision.** Deploy 6 contracts: LendingPool, RiskManager, InterestRateModel, OracleAdapter, ProtocolTreasury and VaultXGovernor. Implement HealthFactorCalculator, the liquidation math, share math and accrual as internal libraries linked into LendingPool. Only LendingPool holds user funds.

**Consequences.** Atomic state transitions, no trusted inter-contract write hooks, a simpler invariant suite. LendingPool is larger, and the contract-size check (24 KiB) is enforced in CI. If the limit is hit, the liquidation path moves into an external library, not a separate stateful contract.
