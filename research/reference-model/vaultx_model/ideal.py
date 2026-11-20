"""Ideal (unrounded) model using exact rationals.

Used only to bound the integer model: the integer results must stay on the protocol-safe side
of these values, within a documented tolerance. Nothing here is ported to Solidity.
"""

from fractions import Fraction
import math

from .mathlib import BPS, RAY, SECONDS_PER_YEAR


def debt_after(principal: Fraction, rate_per_sec_ray: int, dt: int) -> Fraction:
    """Linear accrual for one interval (the protocol's convention)."""
    return principal * (1 + Fraction(rate_per_sec_ray * dt, RAY))


def continuous_factor(apr: float, years: float) -> float:
    return math.exp(apr * years)


def linear_compounded_factor(apr: float, years: float, intervals: int) -> float:
    """Growth factor when accrual happens `intervals` times over `years` (discrete compounding)."""
    return (1 + apr * years / intervals) ** intervals


def apr_of(rate_per_sec_ray: int) -> Fraction:
    return Fraction(rate_per_sec_ray * SECONDS_PER_YEAR, RAY)


def seize_exact(repay: int, p_debt: int, d_debt: int, p_coll: int, d_coll: int,
                bonus_bps: int) -> Fraction:
    return Fraction(repay * p_debt * (BPS + bonus_bps) * 10**d_coll,
                    p_coll * 10**d_debt * BPS)
