from fractions import Fraction

import pytest
from hypothesis import assume, given, strategies as st

from vaultx_model.health import AssetPosition, MissingPrice, account_health, value_up
from vaultx_model.ideal import seize_exact
from vaultx_model.liquidation import LiquidationError, compute_liquidation
from vaultx_model.mathlib import BPS, UINT256_MAX, WAD

DEC = st.sampled_from([6, 8, 18])
PRICE = st.integers(min_value=10**10, max_value=10**26)  # 1e-8 USD .. 1e8 USD


def test_health_factor_example_from_spec():
    # adjusted collateral $8,000 and debt $6,000 -> HF = 1.333...
    pos = [
        AssetPosition(collateral=10_000 * 10**6, debt=0, price=WAD, decimals=6, ltv_bps=7_500,
                      lt_bps=8_000),
        AssetPosition(collateral=0, debt=3 * 10**18, price=2_000 * WAD, decimals=18,
                      ltv_bps=7_500, lt_bps=8_000),
    ]
    h = account_health(pos)
    assert h.liq_adjusted_collateral == 8_000 * WAD
    assert h.debt_value == 6_000 * WAD
    assert h.health_factor == 1_333_333_333_333_333_333
    assert not h.liquidatable


def test_zero_debt_and_unused_assets():
    h = account_health([AssetPosition(5, 0, WAD, 6, 7000, 8000),
                        AssetPosition(0, 0, None, 18, 7000, 8000)])  # no price needed
    assert h.health_factor == UINT256_MAX and not h.liquidatable


def test_missing_price_for_used_asset_fails_closed():
    with pytest.raises(MissingPrice):
        account_health([AssetPosition(0, 1, None, 18, 7000, 8000)])


def test_exact_boundary_is_not_liquidatable():
    # liq-adjusted collateral exactly equals debt -> HF == 1 -> not liquidatable
    pos = [AssetPosition(10_000 * 10**6, 0, WAD, 6, 7_500, 8_000),
           AssetPosition(0, 8_000 * 10**6, WAD, 6, 7_500, 8_000)]
    h = account_health(pos)
    assert h.health_factor == WAD and not h.liquidatable
    pos[1] = AssetPosition(0, 8_000 * 10**6 + 1, WAD, 6, 7_500, 8_000)
    assert account_health(pos).liquidatable


@given(debt=st.integers(1, 10**30), req=st.integers(1, 2**128), pd=PRICE, dd=DEC, pc=PRICE,
       dc=DEC, coll=st.integers(1, 10**30), bonus=st.integers(1, 2000), fee=st.integers(0, 5000),
       cf=st.integers(1, BPS))
def test_liquidation_properties(debt, req, pd, dd, pc, dc, coll, bonus, fee, cf):
    try:
        la = compute_liquidation(debt=debt, requested_repay=req, p_debt=pd, d_debt=dd, p_coll=pc,
                                 d_coll=dc, collateral_balance=coll, bonus_bps=bonus,
                                 protocol_fee_bps=fee, close_factor_bps=cf, dust_usd=10 * WAD)
    except LiquidationError:
        return
    # never seize more than the borrower owns
    assert 0 < la.seize <= coll
    # never repay more than requested, the debt, or the close-factor limit (unless dust)
    assert 0 < la.repay <= min(req, debt)
    if value_up(debt, pd, dd) > 10 * WAD:
        assert la.repay * BPS <= debt * cf
    # the liquidator never gets more than the configured bonus on what was repaid
    assert la.seize <= seize_exact(la.repay, pd, dd, pc, dc, bonus)
    # fee is a part of the bonus only
    assert la.protocol_fee + la.liquidator_collateral == la.seize
    assert la.protocol_fee <= la.seize - Fraction(la.seize * BPS, BPS + bonus)


def test_capped_by_collateral_recomputes_repay():
    # $1,000 debt in USDC, only 0.4 WETH ($800) collateral left, bonus 5%
    la = compute_liquidation(debt=1_000 * 10**6, requested_repay=10**30, p_debt=WAD, d_debt=6,
                             p_coll=2_000 * WAD, d_coll=18, collateral_balance=4 * 10**17,
                             bonus_bps=500, protocol_fee_bps=1_000, close_factor_bps=10_000,
                             dust_usd=10 * WAD)
    assert la.capped_by_collateral and la.seize == 4 * 10**17
    # 800 / 1.05 = 761.904761... USDC, rounded up
    assert la.repay == 761_904_762
    assert la.protocol_fee == 1_904_761_904_761_904  # 10% of the bonus portion


def test_zero_collateral_reverts():
    with pytest.raises(LiquidationError):
        compute_liquidation(debt=1, requested_repay=1, p_debt=WAD, d_debt=6, p_coll=WAD, d_coll=6,
                            collateral_balance=0, bonus_bps=500, protocol_fee_bps=0,
                            close_factor_bps=5000, dust_usd=0)


@given(debt=st.integers(10**6, 10**12))
def test_dust_positions_can_be_closed_fully(debt):
    assume(value_up(debt, WAD, 6) <= 10 * WAD)
    la = compute_liquidation(debt=debt, requested_repay=2**200, p_debt=WAD, d_debt=6, p_coll=WAD,
                             d_coll=6, collateral_balance=10**18, bonus_bps=500,
                             protocol_fee_bps=0, close_factor_bps=5000, dust_usd=10 * WAD)
    assert la.repay == debt
