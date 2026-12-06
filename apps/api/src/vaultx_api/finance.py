"""Integer mirrors of the contract math the API needs (SharesLib, HealthLib).

Rounding matches the Solidity libraries exactly, so an estimate computed from indexed state at
block B equals `LendingPool.accountHealth` at block B, given the same positions, indices and
prices (checked against a live chain in services/indexer/tests/test_api_against_chain.py).
"""

from dataclasses import dataclass

WAD = 10**18
RAY = 10**27
BPS = 10_000
SECONDS_PER_YEAR = 365 * 24 * 3600
MAX_UINT256 = 2**256 - 1


def mul_div_down(a: int, b: int, d: int) -> int:
    return a * b // d


def mul_div_up(a: int, b: int, d: int) -> int:
    return -(-a * b // d)


def supply_assets_down(shares: int, supply_index: int) -> int:
    return mul_div_down(shares, supply_index, RAY)


def debt_assets_up(shares: int, borrow_index: int) -> int:
    return mul_div_up(shares, borrow_index, RAY)


def apr_bps(rate_per_second_ray: int) -> int:
    """Simple annualised rate in basis points (informational; accrual compounds per action)."""
    return rate_per_second_ray * SECONDS_PER_YEAR * BPS // RAY


@dataclass
class AccountHealth:
    collateral_value: int = 0
    borrow_limit: int = 0
    liq_adjusted_collateral: int = 0
    debt_value: int = 0

    def add(
        self, collateral: int, debt: int, price_wad: int, decimals: int, ltv_bps: int, lt_bps: int
    ) -> None:
        if collateral:
            cv = mul_div_down(collateral, price_wad, 10**decimals)
            self.collateral_value += cv
            self.borrow_limit += mul_div_down(cv, ltv_bps, BPS)
            self.liq_adjusted_collateral += mul_div_down(cv, lt_bps, BPS)
        if debt:
            self.debt_value += mul_div_up(debt, price_wad, 10**decimals)

    @property
    def health_factor(self) -> int:
        if self.debt_value == 0:
            return MAX_UINT256
        return mul_div_down(self.liq_adjusted_collateral, WAD, self.debt_value)

    @property
    def liquidatable(self) -> bool:
        return self.liq_adjusted_collateral < self.debt_value
