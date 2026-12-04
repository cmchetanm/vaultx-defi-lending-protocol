# Invariant catalogue

Each invariant names where it is enforced. **Model** = checked by the Python reference model
(`Protocol.check_invariants` and property tests). **Foundry** = checked against the contracts.
The stateful suite is `contracts/test/invariant/` (Handler with 13 actions, 3 users plus a single-collateral
"risky" account, 3 assets, a liquidator and the treasurer). Global invariants are asserted after every call;
per-call properties are asserted inside the Handler and surface through `invariant_NoPerCallViolation`.

| ID | Invariant | Model | Foundry |
|---|---|---|---|
| INV-1 | `balanceOf(pool) == cash + totalCollateral` per asset (the handler makes no donations; with donations it is `≥`), and equals the ghost sum of inflows minus outflows | ✅ `check_invariants` | ✅ `invariant_Custody` |
| INV-2 | Σ user supply shares == `totalSupplyShares` | ✅ | ✅ `invariant_SumsMatchTotals`; fuzz `testFuzz_MultiUserSupplyWithdrawConservesShares` |
| INV-3 | Σ user debt shares == `totalDebtShares` | ✅ | ✅ `invariant_SumsMatchTotals` |
| INV-4 | Σ user collateral == `totalCollateral` == ghost collateral in − out | ✅ | ✅ `invariant_SumsMatchTotals` |
| INV-5 | Solvency: `cash + totalDebtAssets ≥ totalSupplyAssets + reserves` | ✅ | ✅ `invariant_Solvency`; adversarial `assertSound` |
| INV-6 | `borrowIndex` and `supplyIndex` never decrease | ✅ `test_indices_monotonic` | ✅ handler (after every action); fuzz `testFuzz_AccrualPreservesSolvencyAndMonotonicity` |
| INV-7 | After a successful borrow or collateral withdrawal: `debtValue ≤ borrowLimit` | ✅ stateful rule | ✅ handler; fuzz `testFuzz_BorrowNeverExceedsLimit`; 400-step replay |
| INV-8 | A liquidation succeeds only if the account was liquidatable before the call | ✅ stateful rule | ✅ handler; unit `test_S4_HealthFactorExactlyOneIsNotLiquidatable` |
| INV-9 | `seize ≤ borrower collateral` | ✅ property and stateful | ✅ handler; fuzz `LiquidationLib.testFuzz_Bounds`, `testFuzz_LiquidationBounds` |
| INV-10 | `repay ≤ closeFactor × debt` unless the debt value ≤ dust | ✅ property | ✅ handler; same fuzz tests |
| INV-11 | Seized value ≤ repaid value × (1 + bonus) (exact rational bound) | ✅ property | ✅ handler; same fuzz tests |
| INV-12 | Risk configuration and protocol funds only change through authorized roles | n/a | ✅ handler `unauthorized` action; `test/adversarial/RoleCompromise.t.sol` |
| INV-13 | A second liquidation immediately after restoring HF ≥ 1 reverts | ✅ scenario S5 | ✅ handler; unit `test_S5_LiquidationMatchesWorkedExample` |

**Non-vacuity.** `test_HandlerReachesEveryAction` drives the Handler through 3,000 deterministic calls and
requires every action to succeed at least once, including liquidation and bad-debt cover. It caught a real
gap while the suite was being written: without a single-collateral account, bad debt never arose and
`coverBadDebt` was only ever exercised on its revert paths.

**Campaigns run (2026-12-11, local).** Default profile: 128 runs × 64 calls (8,192 calls). CI profile:
256 × 128 (32,768 calls). Intense profile, random seed: 1,024 × 256 (262,144 calls). All passed.

The model and the contracts are developed separately: the Foundry handler keeps its own ghost accounting
(per-asset sums of every token flow into and out of the pool, taken from call arguments and return values)
and never reads the totals it is checking.
