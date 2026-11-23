from fractions import Fraction

import pytest
from hypothesis import given, strategies as st

from vaultx_model.irm import IrmError, KinkRateModel, utilization
from vaultx_model.mathlib import RAY, SECONDS_PER_YEAR, MathError, mul_div_down, mul_div_up
from vaultx_model.presets import USDC_IRM, WETH_IRM, pct_ray

U256 = st.integers(min_value=0, max_value=2**128)


@given(U256, U256, st.integers(min_value=1, max_value=2**128))
def test_rounding_brackets_exact(a, b, c):
    exact = Fraction(a * b, c)
    lo, hi = mul_div_down(a, b, c), mul_div_up(a, b, c)
    assert lo <= exact <= hi
    assert hi - lo == (0 if (a * b) % c == 0 else 1)


def test_math_rejects_overflow_and_zero_division():
    with pytest.raises(MathError):
        mul_div_down(2**256, 1, 1)
    with pytest.raises(MathError):
        mul_div_up(1, 1, 0)
    with pytest.raises(MathError):
        mul_div_down(2**255, 4, 1)  # result overflows uint256


def test_kink_points():
    irm = USDC_IRM
    assert irm.borrow_rate(0) == irm.base_rate
    assert irm.borrow_rate(irm.optimal_util) == irm.base_rate + irm.slope1
    assert irm.borrow_rate(RAY) == min(irm.base_rate + irm.slope1 + irm.slope2, irm.max_rate)
    # APR at kink ~ 4%: per-second rate floors, so annualised value is within 1 RAY-unit*year
    apr_at_kink = irm.borrow_rate(irm.optimal_util) * SECONDS_PER_YEAR
    assert pct_ray(4) - SECONDS_PER_YEAR <= apr_at_kink <= pct_ray(4)


@given(st.integers(0, RAY), st.integers(0, RAY))
def test_rate_monotonic_and_bounded(u1, u2):
    for irm in (USDC_IRM, WETH_IRM):
        lo, hi = sorted((u1, u2))
        assert irm.borrow_rate(lo) <= irm.borrow_rate(hi) <= irm.max_rate


def test_max_rate_cap_applies():
    irm = KinkRateModel(base_rate=10, slope1=100, slope2=10_000, optimal_util=RAY // 2,
                        max_rate=500)
    assert irm.borrow_rate(RAY) == 500


def test_invalid_irm():
    with pytest.raises(IrmError):
        KinkRateModel(0, 1, 1, 0, 1)
    with pytest.raises(IrmError):
        KinkRateModel(0, 1, 1, RAY, 1)
    with pytest.raises(IrmError):
        KinkRateModel(5, 1, 1, RAY // 2, 4)
    with pytest.raises(IrmError):
        USDC_IRM.borrow_rate(RAY + 1)
    with pytest.raises(IrmError):  # above the 1000% APR ceiling
        KinkRateModel(0, 1, 1, RAY // 2, 10 * RAY // SECONDS_PER_YEAR + 1)


@given(st.integers(0, 2**112), st.integers(0, 2**112))
def test_utilization_bounds(cash, debt):
    u = utilization(cash, debt)
    assert 0 <= u <= RAY
    if debt == 0:
        assert u == 0
    if cash == 0 and debt > 0:
        assert u == RAY


def test_supply_rate_below_borrow_rate():
    u = pct_ray(90)
    assert USDC_IRM.supply_rate(u, 1_000) < USDC_IRM.borrow_rate(u)
    assert USDC_IRM.supply_rate(0, 1_000) == 0
