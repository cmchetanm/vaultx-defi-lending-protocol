"""Kink (piecewise-linear) interest-rate model. Mirrors `InterestRateModel.sol`.

All rates are per-second, RAY-scaled. Annual inputs are converted once at construction with
floor division by SECONDS_PER_YEAR (365 days), so the stored per-second rate never overstates
the configured APR.
"""

from dataclasses import dataclass

from .mathlib import BPS, RAY, SECONDS_PER_YEAR, mul_div_down


class IrmError(Exception):
    pass


MAX_BORROW_RATE = 10 * RAY // SECONDS_PER_YEAR  # 1000% APR ceiling, as InterestRateModel.MAX_BORROW_RATE


@dataclass(frozen=True)
class KinkRateModel:
    base_rate: int  # per second, RAY
    slope1: int  # per second, RAY: added across [0, optimal]
    slope2: int  # per second, RAY: added across (optimal, 1]
    optimal_util: int  # RAY, 0 < optimal < RAY
    max_rate: int  # per second, RAY: hard cap

    def __post_init__(self) -> None:
        if not 0 < self.optimal_util < RAY:
            raise IrmError("InvalidOptimalUtilization")
        if self.max_rate < self.base_rate or self.max_rate > MAX_BORROW_RATE:
            raise IrmError("InvalidMaxRate")

    @classmethod
    def from_annual(
        cls, base_apr: int, slope1_apr: int, slope2_apr: int, optimal_util: int, max_apr: int
    ) -> "KinkRateModel":
        """All APR arguments are RAY-scaled annual rates (e.g. 4% = 4 * RAY // 100)."""
        return cls(
            base_apr // SECONDS_PER_YEAR,
            slope1_apr // SECONDS_PER_YEAR,
            slope2_apr // SECONDS_PER_YEAR,
            optimal_util,
            max_apr // SECONDS_PER_YEAR,
        )

    def borrow_rate(self, util: int) -> int:
        if util > RAY:
            raise IrmError("UtilizationAboveOne")
        if util <= self.optimal_util:
            r = self.base_rate + mul_div_down(self.slope1, util, self.optimal_util)
        else:
            r = (
                self.base_rate
                + self.slope1
                + mul_div_down(self.slope2, util - self.optimal_util, RAY - self.optimal_util)
            )
        return min(r, self.max_rate)

    def supply_rate(self, util: int, reserve_factor_bps: int) -> int:
        """Informational: the rate suppliers earn on their assets, per second, RAY."""
        gross = mul_div_down(self.borrow_rate(util), util, RAY)
        return mul_div_down(gross, BPS - reserve_factor_bps, BPS)


def utilization(cash: int, total_debt: int) -> int:
    """U = debt / (cash + debt), RAY. Zero when there is no debt. Always within [0, RAY]."""
    if total_debt == 0:
        return 0
    return mul_div_down(total_debt, RAY, cash + total_debt)
