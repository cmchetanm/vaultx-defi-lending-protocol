"""Per-asset market accounting: shares, indices, accrual. Mirrors `InterestLib` / `SharesLib`.

Balances are represented as shares against an index:
    supplyAssets = floor(supplyShares * supplyIndex / RAY)
    debtAssets   = ceil(debtShares   * borrowIndex / RAY)

Rounding rule of thumb: whatever the protocol owes users rounds down, and whatever users owe
the protocol rounds up.
"""

from dataclasses import dataclass, replace

from .irm import KinkRateModel, utilization
from .mathlib import BPS, RAY, mul_div_down, mul_div_up


@dataclass(frozen=True)
class MarketState:
    total_supply_shares: int = 0
    supply_index: int = RAY
    total_debt_shares: int = 0
    borrow_index: int = RAY
    cash: int = 0  # internally tracked liquidity (never balanceOf)
    reserves: int = 0  # protocol claim on the market, in asset units
    total_collateral: int = 0  # idle collateral custody, never lent
    last_accrual: int = 0

    @property
    def total_supply_assets(self) -> int:
        return mul_div_down(self.total_supply_shares, self.supply_index, RAY)

    @property
    def total_debt_assets(self) -> int:
        return mul_div_up(self.total_debt_shares, self.borrow_index, RAY)

    @property
    def utilization(self) -> int:
        return utilization(self.cash, self.total_debt_assets)


@dataclass(frozen=True)
class AccrualResult:
    market: MarketState
    interest: int
    reserve_cut: int
    borrow_rate: int


def accrue(m: MarketState, irm: KinkRateModel, reserve_factor_bps: int, now: int) -> AccrualResult:
    """Advance indices to `now`. Linear within one accrual, compounding across accruals."""
    if now < m.last_accrual:
        raise ValueError("time went backwards")
    dt = now - m.last_accrual
    if dt == 0:
        return AccrualResult(m, 0, 0, 0)
    if m.total_debt_shares == 0:
        return AccrualResult(replace(m, last_accrual=now), 0, 0, 0)

    debt_old = m.total_debt_assets
    rate = irm.borrow_rate(utilization(m.cash, debt_old))
    new_borrow_index = m.borrow_index + mul_div_up(m.borrow_index, rate * dt, RAY)
    debt_new = mul_div_up(m.total_debt_shares, new_borrow_index, RAY)
    interest = debt_new - debt_old

    if m.total_supply_shares > 0:
        reserve_cut = mul_div_up(interest, reserve_factor_bps, BPS)
        supplier_interest = interest - reserve_cut
        new_supply_index = m.supply_index + mul_div_down(
            supplier_interest, RAY, m.total_supply_shares
        )
    else:  # unreachable in normal operation; all interest becomes reserves
        reserve_cut = interest
        new_supply_index = m.supply_index

    nm = replace(
        m,
        borrow_index=new_borrow_index,
        supply_index=new_supply_index,
        reserves=m.reserves + reserve_cut,
        last_accrual=now,
    )
    return AccrualResult(nm, interest, reserve_cut, rate)


# ---- share conversions (explicit rounding) ----


def supply_shares_for_deposit(amount: int, supply_index: int) -> int:
    return mul_div_down(amount, RAY, supply_index)


def supply_shares_for_withdraw(amount: int, supply_index: int) -> int:
    return mul_div_up(amount, RAY, supply_index)


def supply_assets_of(shares: int, supply_index: int) -> int:
    return mul_div_down(shares, supply_index, RAY)


def debt_shares_for_borrow(amount: int, borrow_index: int) -> int:
    return mul_div_up(amount, RAY, borrow_index)


def debt_shares_for_repay(amount: int, borrow_index: int) -> int:
    return mul_div_down(amount, RAY, borrow_index)


def debt_assets_of(shares: int, borrow_index: int) -> int:
    return mul_div_up(shares, borrow_index, RAY)
