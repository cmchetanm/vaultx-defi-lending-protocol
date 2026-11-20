from fractions import Fraction

from hypothesis import given, settings, strategies as st

from vaultx_model.ideal import debt_after
from vaultx_model.market import (
    MarketState,
    accrue,
    debt_assets_of,
    debt_shares_for_borrow,
    debt_shares_for_repay,
    supply_assets_of,
    supply_shares_for_deposit,
    supply_shares_for_withdraw,
)
from vaultx_model.mathlib import RAY, SECONDS_PER_YEAR
from vaultx_model.presets import USDC_IRM

AMT = st.integers(min_value=1, max_value=10**30)
IDX = st.integers(min_value=RAY, max_value=1000 * RAY)


@given(AMT, IDX)
def test_supply_conversions_never_favour_user(amount, idx):
    minted = supply_shares_for_deposit(amount, idx)
    assert supply_assets_of(minted, idx) <= amount  # deposit cannot create value
    burned = supply_shares_for_withdraw(amount, idx)
    assert Fraction(burned * idx, RAY) >= amount  # withdraw burns at least the value removed


@given(AMT, IDX)
def test_debt_conversions_never_understate(amount, idx):
    minted = debt_shares_for_borrow(amount, idx)
    assert debt_assets_of(minted, idx) >= amount  # borrowed debt is never understated
    burned = debt_shares_for_repay(amount, idx)
    assert Fraction(burned * idx, RAY) <= amount  # repay never erases more than paid


def _market(cash, debt_shares, supply_shares, idx=RAY):
    return MarketState(total_supply_shares=supply_shares, total_debt_shares=debt_shares,
                       cash=cash, borrow_index=idx, supply_index=idx)


@settings(max_examples=300)
@given(st.integers(10**6, 10**24), st.integers(1, 10**24), st.integers(1, 10 * SECONDS_PER_YEAR),
       st.integers(0, 5000))
def test_accrual_solvency_and_ideal_bound(cash, debt, dt, rf):
    supply = cash + debt
    m = _market(cash, debt, supply)
    r = accrue(m, USDC_IRM, rf, dt)
    nm = r.market
    # interest = new debt - old debt, reserve cut <= interest
    assert r.interest == nm.total_debt_assets - m.total_debt_assets
    assert 0 <= r.reserve_cut <= r.interest
    # solvency holds after accrual
    assert nm.cash + nm.total_debt_assets >= nm.total_supply_assets + nm.reserves
    # integer debt >= ideal linear accrual, and within 2 units (index ceil + asset ceil)
    ideal = debt_after(Fraction(debt), r.borrow_rate, dt)
    assert ideal <= nm.total_debt_assets <= ideal + 2


def test_accrual_noop_cases():
    m = _market(100, 0, 100)
    assert accrue(m, USDC_IRM, 1000, 0).market == m
    r = accrue(m, USDC_IRM, 1000, 50)
    assert r.interest == 0 and r.market.last_accrual == 50


def test_indices_monotonic_over_many_accruals():
    m = _market(10**12, 9 * 10**12, 10**13)
    bi, si = m.borrow_index, m.supply_index
    t = 0
    for step in (1, 12, 3600, 86400, SECONDS_PER_YEAR):
        t += step
        m = accrue(m, USDC_IRM, 1000, t).market
        assert m.borrow_index >= bi and m.supply_index >= si
        bi, si = m.borrow_index, m.supply_index
