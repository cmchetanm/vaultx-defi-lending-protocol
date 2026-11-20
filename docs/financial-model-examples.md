# Financial model: worked examples

> **Generated** by `research/reference-model/scripts/gen_examples.py`. Do not edit by hand.
> Market parameters come from `vaultx_model/presets.py`: USDC (6 dec, LTV 80%, LT 85%),
> WETH (18 dec, LTV 75%, LT 80%, bonus 5%), WBTC (8 dec, LTV 70%, LT 75%, bonus 7.5%),
> close factor 50%, dust threshold $10, protocol liquidation fee 10% of the bonus.

## 1. Normal borrowing (Scenario 3)

Bob supplies 100,000 USDC. Alice deposits 10 WETH at $2,000.

| Quantity | Value |
|---|---|
| Collateral value | $20,000.00 |
| Borrow limit (Σ value × LTV) | $15,000.00 |
| Liquidation-adjusted collateral (Σ value × LT) | $16,000.00 |
| Borrow 15,000.000001 USDC | reverts `InsufficientCollateralValue` |
| Borrow 15,000 USDC (exactly at LTV) | succeeds; HF = 1.0667 |
| Utilization | 15.00% |
| Borrow APR at this utilization | 0.7500% |

## 2. Elapsed time and interest (Scenario 6)

| Elapsed | Alice debt (USDC) | Bob balance (USDC) | Reserves (USDC) | HF |
|---|---|---|---|---|
| 1 day | 15,000.308220 | 100,000.277398 | 0.030822 | 1.0666 |
| 30 days | 15,009.246576 | 100,008.321918 | 0.924658 | 1.0660 |
| 1 year | 15,112.500000 | 100,101.250000 | 11.250000 | 1.0587 |

Supplier interest plus reserves equals borrower interest, give or take a few wei of rounding dust,
which stays in the pool and only ever favours solvency.

## 3. Repayment

- Partial repay of 5,000.000000 USDC leaves debt 10,112.500001.
- `repay(type(uint256).max)` charges exactly 10,112.500001 USDC (rounded **up**) and burns all debt shares. Debt afterwards: 0.

## 4. Price movement (Scenario 4)

Alice holds 10 WETH of collateral and 15,000 USDC of debt.

| WETH price | HF | Liquidatable |
|---|---|---|
| $2,000 | 1.0667 | no |
| $1,900 | 1.0133 | no |
| $1,875 | 1.0000 | no |
| $1,874 | 0.9995 | yes |
| $1,800 | 0.9600 | yes |

HF = 1 exactly (at $1,875) is **not** liquidatable: the condition is `adjusted < debt`.

## 5. Partial liquidation (Scenario 5)

At $1,800, a liquidator calls `liquidate(alice, USDC, WETH, max)`:

| Quantity | Value |
|---|---|
| Repay (50% close factor) | 7,500.000000 USDC |
| Seized collateral = 7,500 / 1,800 × 1.05 | 4.375000000 WETH |
| Protocol fee (10% of bonus portion) | 0.020833333 WETH |
| To liquidator | 4.354166667 WETH |
| Alice HF after | 1.0800 |

## 6. Insufficient collateral and bad debt

WETH crashes to $1,000, so the collateral is worth $10,000 against $15,000 of debt. With a 100% close factor:

- The seize is capped at the full balance, 10.0000 WETH, and the repay is recomputed (rounded up) to 9,523.809524 USDC = $10,000 / 1.05.
- The remaining debt of 5,476.190476 USDC has no collateral behind it, so the protocol emits `UnbackedDebt`. Governance can call `coverBadDebt` to write it off against reserves.

## 7. Rounding boundaries

- A 1-wei borrow mints `ceil(1·RAY/index)` debt shares, so the debt is 1 wei and never 0.
- After 1 year the 1-wei debt is 2 wei: ceil rounding means it can never accrue to zero.
- Repaying 1 wei when it maps to 0 shares reverts with `ZeroShares`, so a borrower cannot repay with dust that clears no debt.
- A supply that maps to 0 shares reverts with `ZeroShares`. Withdrawals burn `ceil` shares, so dust can never be withdrawn for free.

## 8. Compounding convention

Interest is linear within a single accrual and compounds every time the market is touched. The table shows the error against continuous compounding at 10% APR over one year:

| Accrual frequency | Growth factor | vs continuous |
|---|---|---|
| once a year | 1.10000000 | -0.4679% |
| daily | 1.10515578 | -0.0014% |
| hourly | 1.10517029 | -0.0001% |
| every 12s block | 1.10517092 | -0.0000% |
| continuous | 1.10517092 | 0 |

A market left untouched for long periods charges slightly less than the nominal APR. This is documented and accepted; any user interaction re-compounds.

