# Invariant catalogue

Each invariant names where it is enforced. Status values: **model** = checked in the Python reference model (passing now);
**foundry** = to be checked by the Foundry invariant suite (M6, not yet implemented).

| ID | Invariant | Model | Foundry |
|---|---|---|---|
| INV-1 | `balanceOf(pool) ≥ cash + totalCollateral` per asset (equality in the model, which has no donations) | ✅ `check_invariants` | M6 |
| INV-2 | Σ user supply shares == `totalSupplyShares` | ✅ | fuzz ✅ (`testFuzz_MultiUserSupplyWithdrawConservesShares`); M6 ghost sum |
| INV-3 | Σ user debt shares == `totalDebtShares` | ✅ | M6 |
| INV-4 | Σ user collateral == `totalCollateral` | ✅ | M6 |
| INV-5 | Solvency: `cash + totalDebtAssets ≥ totalSupplyAssets + reserves` | ✅ | M6 |
| INV-6 | `borrowIndex` and `supplyIndex` never decrease | ✅ `test_indices_monotonic` | fuzz ✅ (`testFuzz_AccrualPreservesSolvencyAndMonotonicity`); M6 |
| INV-7 | After a successful borrow or collateral withdrawal: `debtValue ≤ borrowLimit` | ✅ stateful rule | fuzz ✅ (`testFuzz_BorrowNeverExceedsLimit`); 400-step replay ✅; M6 handler |
| INV-8 | A liquidation succeeds only if the account was liquidatable before the call | ✅ stateful rule | unit ✅ (`test_S4_HealthFactorExactlyOneIsNotLiquidatable`); 400-step replay ✅; M6 handler |
| INV-9 | `seize ≤ borrower collateral` | ✅ property and stateful | fuzz ✅ (`LiquidationLib.testFuzz_Bounds`, `testFuzz_LiquidationBounds`); M6 handler |
| INV-10 | `repay ≤ closeFactor × debt` unless the debt value ≤ dust | ✅ property | fuzz ✅ (same two tests); M6 handler |
| INV-11 | Seized value ≤ repaid value × (1 + bonus) (exact rational bound) | ✅ property | fuzz ✅ (same two tests); M6 handler |
| INV-12 | Risk configuration only changes through authorized roles | n/a | unit ✅ (`RiskManager.t.sol`, `OracleAdapter.t.sol`); M6 handler |
| INV-13 | A second liquidation immediately after restoring HF ≥ 1 reverts | ✅ scenario S5 | unit ✅ (`test_S5_LiquidationMatchesWorkedExample`) |

The model and the contracts are developed separately: the Foundry handler keeps its own ghost accounting
(sums of deposits, withdrawals, borrows and repays per actor) and never reads the totals it is checking.
