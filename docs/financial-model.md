# VaultX financial model

This document is the normative specification. The Solidity contracts and the Python reference model
(`research/reference-model/vaultx_model`) both implement it. Worked numbers are in
[financial-model-examples.md](financial-model-examples.md), which is generated from the model.

## 1. Units and precision

| Quantity | Representation |
|---|---|
| Token amounts | token-native decimals (≤ 18) |
| Prices | **WAD** (1e18) USD per one whole token, normalized by `OracleAdapter` |
| USD values | WAD |
| Indices, utilization, per-second rates | **RAY** (1e27) |
| Risk parameters (LTV, LT, bonus, fees, close factor) | basis points (BPS = 10,000) |
| Time | `block.timestamp`, seconds; 1 year = 365 days = 31,536,000 s |

Every multiplication followed by a division uses `mulDiv` with an explicit direction (`Down` or `Up`).
Amounts are bounded by `uint128` (via caps) and prices by `uint128`, so products such as `amount × price`
always fit in `uint256`.

**Rounding policy.** Anything the protocol owes users rounds **down**. Anything users owe the protocol rounds **up**.

| Conversion | Direction | Reason |
|---|---|---|
| supply → shares minted | down | a deposit cannot create value |
| withdraw → shares burned | up | a withdrawal cannot take more than its shares are worth |
| shares → supply balance | down | supplier claims are never overstated |
| borrow → debt shares minted | up | debt is never understated |
| repay → debt shares burned | down | repaying cannot erase more debt than was paid |
| debt shares → debt balance | up | debt is never understated |
| collateral value | down | collateral is never overstated |
| debt value | up | debt is never understated |
| reserve cut | up | protocol share |
| supply-index increment | down | supplier credit is never overstated |
| seized collateral | down | the liquidator never gets more than the bonus |
| recomputed repay when the seize is capped | up | same reason |

## 2. Market state (per asset)

```
totalSupplyShares, supplyIndex (RAY, starts 1.0)
totalDebtShares,  borrowIndex (RAY, starts 1.0)
cash            internal liquidity counter (never balanceOf; donations are ignored)
reserves        protocol claim, asset units
totalCollateral idle collateral custody (never lent)
lastAccrual     timestamp

supplyAssets(user) = floor(supplyShares × supplyIndex / RAY)
debtAssets(user)   = ceil(debtShares × borrowIndex / RAY)
totalSupplyAssets  = floor(totalSupplyShares × supplyIndex / RAY)
totalDebtAssets    = ceil(totalDebtShares × borrowIndex / RAY)
```

Collateral is stored as a raw token amount per user and per asset. It earns no yield and is never part of
`cash`, so it is always available to be seized (ADR-005).

## 3. Utilization and interest-rate model

```
U = totalDebt / (cash + totalDebt)            (RAY; 0 when totalDebt = 0; always in [0, 1])
```
*Deviation from the plan text:* the plan wrote `cash + debt − reserves` as the denominator. Reserves are a claim
on `cash + debt`, not a deduction from liquidity. Excluding them would let U exceed 1 once reserves exceed cash,
so the simpler, bounded definition is used.

Kink model (per-second RAY rates, converted from APR at deployment by floor division by 31,536,000):
```
U ≤ Uopt : r = base + slope1 × U / Uopt
U > Uopt : r = base + slope1 + slope2 × (U − Uopt) / (1 − Uopt)
r = min(r, maxRate)
supplyRate = r × U × (1 − reserveFactor)       (informational view)
```
Constraints: `0 < Uopt < 1`, `base ≤ maxRate ≤ 1000% APR` (`MAX_BORROW_RATE`). The rate is monotonic non-decreasing in U.

**Relationship between the rates.** Borrowers pay `r` on debt. That interest is split: `reserveFactor` goes to
reserves (protocol revenue) and the rest goes to suppliers pro rata. Suppliers therefore earn
`r × U × (1 − RF)` on supplied assets, which is always below `r`.

## 4. Accrual

`_accrue(asset)` runs before every state change that touches the asset. It is a no-op when `dt = 0`.
```
debtOld   = totalDebtAssets
r         = IRM.borrowRate(U(cash, debtOld))
borrowIndex' = borrowIndex + ceil(borrowIndex × r × dt / RAY)        (linear within one accrual)
interest  = ceil(totalDebtShares × borrowIndex' / RAY) − debtOld
reserveCut = ceil(interest × RF / BPS)
supplyIndex' = supplyIndex + floor((interest − reserveCut) × RAY / totalSupplyShares)
reserves += reserveCut
```
If `totalSupplyShares = 0` while debt exists (unreachable in normal operation), all interest goes to reserves.

**Compounding.** Interest is linear inside one accrual interval and compounds across intervals. A market that is
touched every block is within 1e-6 of continuous compounding. One left idle for a year under-charges by about
0.47% of the interest at 10% APR (examples §8). This is accepted and documented.

**Overflow bounds.** `r ≤ maxRate`, which is at most about 1e21 per second for a 200% APR cap. `r × dt` for
`dt ≤ 100 years` is at most about 3e30. The index grows at most by `(1 + maxAPR × dt)` per accrual. All products
are taken via `mulDiv`, so `uint256` holds for centuries.

## 5. Health and borrowing capacity

For each listed asset *i* (at most 8, so loops are bounded) with nonzero collateral or debt, with price `Pᵢ`
(WAD) and decimals `dᵢ`:
```
collValueᵢ   = floor(collateralᵢ × Pᵢ / 10^dᵢ)
debtValueᵢ   = ceil(debtAssetsᵢ × Pᵢ / 10^dᵢ)
borrowLimit  = Σ floor(collValueᵢ × LTVᵢ / BPS)
liqAdjusted  = Σ floor(collValueᵢ × LTᵢ  / BPS)
debtValue    = Σ debtValueᵢ
HF           = debtValue = 0 ? type(uint256).max : floor(liqAdjusted × WAD / debtValue)
```
Assets with zero collateral and zero debt are **not priced**, so an outage on an unrelated feed does not block
the user.

| Check | Rule | Used by |
|---|---|---|
| Borrow capacity | `debtValue ≤ borrowLimit` after the action | `borrow`, `withdrawCollateral` |
| Liquidation eligibility | `liqAdjusted < debtValue` (strictly; HF = 1 is safe) | `liquidate` |

These are separate parameters. `LTV < LT` is enforced, so a freshly opened position at its borrow limit
always has HF ≥ LT/LTV > 1.

## 6. Liquidation

`liquidate(borrower, debtAsset, collateralAsset, repayAmount)`, where `type(uint256).max` means the maximum allowed:
```
require !liquidationPaused, borrower liquidatable (after accruing debtAsset)
debt      = debtAssets(borrower, debtAsset)
maxRepay  = debtValue(debt) ≤ dustUsd ? debt : floor(debt × closeFactor / BPS)
repay     = min(repayAmount, maxRepay)
seize     = floor(repay × Pd × (BPS + bonus) × 10^dc / (Pc × 10^dd × BPS))
if seize > collateral(borrower, collateralAsset):
    seize = collateral
    repay = ceil(seize × Pc × 10^dd × BPS / (Pd × (BPS + bonus) × 10^dc))   (≤ previous repay)
base        = ceil(seize × BPS / (BPS + bonus))
protocolFee = floor((seize − base) × liqProtocolFee / BPS)      → ProtocolTreasury
liquidator receives seize − protocolFee
debt shares burned = repay == debt ? all : floor(repay × RAY / borrowIndex)   (must be > 0)
```
`bonus` and `liqProtocolFee` are those of the **collateral** asset. The dust rule lets small positions be
closed completely, so no unliquidatable dust is left behind.

**Parameter safety.** `LT × (BPS + bonus) < BPS²` ensures that liquidating at HF just below 1 removes less
liquidation-adjusted value than the debt it clears, so a liquidation never makes the position less healthy.

**Bad debt.** If the borrower's collateral is exhausted and debt remains, the pool emits
`UnbackedDebt(borrower)`. The residual debt keeps accruing. `coverBadDebt(asset, borrower)` (TREASURER role)
writes it off against reserves: `debt −= x`, `reserves −= x`, with `x ≤ min(debt, reserves)`. There is no automatic
socialization to suppliers in the MVP (known limitation).

## 7. Operations: state transitions

| Operation | Market effect | User effect | Rounding |
|---|---|---|---|
| supply(a) | cash += a, supplyShares += s | shares += s, s = ⌊a·RAY/SI⌋ > 0 | down |
| withdraw(a) | cash −= a, supplyShares −= s | s = ⌈a·RAY/SI⌉; `max` means all shares and a = ⌊s·SI/RAY⌋ | up |
| depositCollateral(a) | totalCollateral += a | collateral += a | n/a |
| withdrawCollateral(a) | totalCollateral −= a | collateral −= a; then `debtValue ≤ borrowLimit` (skipped, and no price read, when the account has no debt) | n/a |
| borrow(a) | cash −= a, debtShares += s | s = ⌈a·RAY/BI⌉; then `debtValue ≤ borrowLimit` | up |
| repay(a) | cash += a′, debtShares −= s | a ≥ debt means a′ = debt and s = all; else s = ⌊a·RAY/BI⌋ > 0 | down |
| liquidate | debt market as repay; coll market totalCollateral −= seize | §6 | §6 |
| sweepReserves(x) | reserves −= x, cash −= x (x ≤ both) | to Treasury | n/a |
| coverBadDebt | reserves −= x, debtShares −= s | §6 | down |

## 8. Accounting invariants

For every asset, at every point between transactions:

1. **Custody:** `token.balanceOf(pool) ≥ cash + totalCollateral`. Equality holds without donations; donations only add surplus.
2. **Share conservation:** Σ user supply shares = `totalSupplyShares`, Σ user debt shares = `totalDebtShares`,
   Σ user collateral = `totalCollateral`.
3. **Solvency:** `cash + totalDebtAssets ≥ totalSupplyAssets + reserves`.
4. **Monotonic indices:** `borrowIndex` and `supplyIndex` never decrease.
5. **Borrow safety:** after any successful `borrow` or `withdrawCollateral`, the actor's `debtValue ≤ borrowLimit`.
6. **Liquidation safety:** liquidations succeed only when `liqAdjusted < debtValue`; `seize ≤ collateral`;
   `repay ≤ closeFactor × debt` unless dust.

Proof sketch for (3): supply and withdraw change the left side by exactly ±a and the right side by at most ±a
(by the rounding directions). Borrow adds ≥ a of debt for a of cash. Repay removes ≤ a of debt for a of cash.
Accrual adds `interest` to debt and at most `interest − reserveCut` to supply plus `reserveCut` to reserves.
`sweepReserves` and `coverBadDebt` reduce both sides equally or the right side more. The Python model checks
all six invariants after every step of random multi-actor sequences (`tests/test_stateful.py`). The Foundry
invariant suite (M6) re-checks them against the contracts.
