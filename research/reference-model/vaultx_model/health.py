"""Position valuation and health. Mirrors `HealthLib` (HealthFactorCalculator).

Prices are WAD USD per one whole token, already normalised by the OracleAdapter.
Collateral value rounds down and debt value rounds up.

Three different quantities, which are not interchangeable:
  borrow_limit      = sum(collValue_i * LTV_i)  -> new borrows / collateral withdrawals must stay <= this
  liq_adjusted_coll = sum(collValue_i * LT_i)   -> liquidation boundary
  HF                = liq_adjusted_coll / debt  -> liquidatable iff liq_adjusted_coll < debt (HF < 1)
"""

from dataclasses import dataclass

from .mathlib import BPS, UINT256_MAX, WAD, mul_div_down, mul_div_up


def value_down(amount: int, price_wad: int, decimals: int) -> int:
    return mul_div_down(amount, price_wad, 10**decimals)


def value_up(amount: int, price_wad: int, decimals: int) -> int:
    return mul_div_up(amount, price_wad, 10**decimals)


@dataclass(frozen=True)
class AssetPosition:
    collateral: int  # token units
    debt: int  # token units (already ceil(shares * index))
    price: int | None  # WAD; may be None only if collateral == debt == 0
    decimals: int
    ltv_bps: int
    lt_bps: int


@dataclass(frozen=True)
class AccountHealth:
    collateral_value: int
    borrow_limit: int
    liq_adjusted_collateral: int
    debt_value: int

    @property
    def health_factor(self) -> int:
        if self.debt_value == 0:
            return UINT256_MAX
        return mul_div_down(self.liq_adjusted_collateral, WAD, self.debt_value)

    @property
    def liquidatable(self) -> bool:
        return self.liq_adjusted_collateral < self.debt_value

    @property
    def within_borrow_limit(self) -> bool:
        return self.debt_value <= self.borrow_limit


class MissingPrice(Exception):
    pass


def account_health(positions: list[AssetPosition]) -> AccountHealth:
    coll = limit = adj = debt = 0
    for p in positions:
        if p.collateral == 0 and p.debt == 0:
            continue  # no oracle read for unused assets
        if p.price is None:
            raise MissingPrice()
        if p.collateral:
            cv = value_down(p.collateral, p.price, p.decimals)
            coll += cv
            limit += mul_div_down(cv, p.ltv_bps, BPS)
            adj += mul_div_down(cv, p.lt_bps, BPS)
        if p.debt:
            debt += value_up(p.debt, p.price, p.decimals)
    return AccountHealth(coll, limit, adj, debt)
