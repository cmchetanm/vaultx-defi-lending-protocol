"""The six business scenarios plus oracle-outage and pause behaviour, end-to-end on the model."""

import pytest

from vaultx_model.mathlib import SECONDS_PER_YEAR, WAD
from vaultx_model.protocol import MAX, Revert
from vaultx_model.presets import demo_protocol, units


def usdc(x):
    return units(x, 6)


def weth(x):
    return units(x, 18)


@pytest.fixture
def p():
    return demo_protocol()


def test_s1_supply(p):
    shares = p.supply("alice", "WETH", weth(10))
    assert shares == weth(10)  # index starts at 1.0
    assert p.supply_balance_of("alice", "WETH") == weth(10)
    assert p.markets["WETH"].cash == weth(10)
    p.check_invariants()


def test_s2_supplier_earns_interest(p):
    p.supply("bob", "USDC", usdc(100_000))
    p.deposit_collateral("carol", "carol", "WETH", weth(50))
    p.borrow("carol", "USDC", usdc(60_000))
    p.warp(SECONDS_PER_YEAR)
    m = p.preview_market("USDC")
    debt = p.debt_of("carol", "USDC")
    bob = p.supply_balance_of("bob", "USDC")
    interest = debt - usdc(60_000)
    assert bob > usdc(100_000)
    # supplier gain + reserves == interest, up to rounding dust that stays in the pool
    assert 0 <= interest - (bob - usdc(100_000)) - m.reserves <= 2
    # utilization 60% < 80% kink: borrow APR ~ 4% * 0.6/0.8 = 3%
    assert usdc(60_000 * 0.0299) < interest < usdc(60_000 * 0.0301)
    p.check_invariants()


def test_s3_borrow_against_collateral(p):
    p.supply("bob", "USDC", usdc(100_000))
    p.deposit_collateral("alice", "alice", "WETH", weth(10))  # $20,000
    h = p.health("alice")
    assert h.borrow_limit == 15_000 * WAD  # 75% LTV
    with pytest.raises(Revert, match="InsufficientCollateralValue"):
        p.borrow("alice", "USDC", usdc(15_000) + 1)
    p.borrow("alice", "USDC", usdc(15_000))  # exactly at the LTV boundary is allowed
    assert p.debt_of("alice", "USDC") == usdc(15_000)
    assert p.health("alice").health_factor == 1_066_666_666_666_666_666  # 16000/15000
    p.check_invariants()


def _alice_at_limit(p):
    p.supply("bob", "USDC", usdc(100_000))
    p.deposit_collateral("alice", "alice", "WETH", weth(10))
    p.borrow("alice", "USDC", usdc(15_000))


def test_s4_price_drop_makes_position_liquidatable(p):
    _alice_at_limit(p)
    p.set_price("WETH", 1_875 * WAD)  # 10 * 1875 * 0.8 = 15,000 -> HF exactly 1
    assert p.health("alice").health_factor == WAD
    assert not p.health("alice").liquidatable
    with pytest.raises(Revert, match="PositionHealthy"):
        p.liquidate("liq", "alice", "USDC", "WETH", usdc(1))
    p.set_price("WETH", 1_800 * WAD)
    assert p.health("alice").liquidatable
    assert p.health("alice").health_factor == 960_000_000_000_000_000


def test_s5_liquidation(p):
    _alice_at_limit(p)
    p.set_price("WETH", 1_800 * WAD)
    la = p.liquidate("liq", "alice", "USDC", "WETH", MAX)
    assert la.repay == usdc(7_500)  # close factor 50%
    assert la.seize == 4_375_000_000_000_000_000  # 7500 / 1800 * 1.05 WETH
    assert la.protocol_fee == 20_833_333_333_333_333  # 10% of the 5% bonus portion
    assert p.users["alice"].collateral["WETH"] == weth(10) - la.seize
    assert p.debt_of("alice", "USDC") == usdc(7_500)
    assert p.health("alice").health_factor == 1_080_000_000_000_000_000
    assert p.treasury_balance["WETH"] == la.protocol_fee
    with pytest.raises(Revert, match="PositionHealthy"):
        p.liquidate("liq", "alice", "USDC", "WETH", MAX)  # cannot liquidate twice
    p.check_invariants()


def test_s6_interest_accrual_and_fees(p):
    _alice_at_limit(p)
    p.warp(SECONDS_PER_YEAR // 2)
    before = p.markets["USDC"].reserves
    p.repay("alice", "alice", "USDC", usdc(1_000))
    m = p.markets["USDC"]
    assert m.reserves > before
    p.sweep_reserves("USDC", m.reserves)
    assert p.treasury_balance["USDC"] > 0 and p.markets["USDC"].reserves == 0
    p.repay("alice", "alice", "USDC", MAX)
    assert p.debt_of("alice", "USDC") == 0
    p.withdraw("bob", "USDC", MAX)
    assert p.supply_balance_of("bob", "USDC") == 0
    p.check_invariants()


def test_oracle_outage_fails_closed_but_keeps_exits_open(p):
    _alice_at_limit(p)
    p.supply("dave", "WETH", weth(1))
    p.set_price("WETH", None)
    for call in (lambda: p.borrow("alice", "USDC", 1),
                 lambda: p.withdraw_collateral("alice", "WETH", 1),
                 lambda: p.liquidate("liq", "alice", "USDC", "WETH", 1)):
        with pytest.raises(Revert, match="OracleUnavailable"):
            call()
    p.repay("alice", "alice", "USDC", usdc(100))
    p.deposit_collateral("alice", "alice", "WETH", weth(1))
    p.withdraw("dave", "WETH", MAX)  # supply exits never need a price
    p.deposit_collateral("erin", "erin", "WETH", weth(1))
    p.withdraw_collateral("erin", "WETH", MAX)  # debt-free: no price needed
    p.check_invariants()


def test_pause_keeps_repay_collateral_and_liquidation_open(p):
    _alice_at_limit(p)
    p.paused = True
    for call in (lambda: p.supply("x", "USDC", 1), lambda: p.withdraw("bob", "USDC", 1),
                 lambda: p.borrow("alice", "USDC", 1),
                 lambda: p.withdraw_collateral("alice", "WETH", 1)):
        with pytest.raises(Revert, match="ProtocolPaused"):
            call()
    p.repay("alice", "alice", "USDC", usdc(10))
    p.deposit_collateral("alice", "alice", "WETH", 1)
    p.set_price("WETH", 1_500 * WAD)
    p.liquidate("liq", "alice", "USDC", "WETH", usdc(100))
    p.check_invariants()


def test_bad_debt_is_flagged_and_coverable(p):
    _alice_at_limit(p)
    p.warp(SECONDS_PER_YEAR)
    p.set_price("WETH", 100 * WAD)  # collateral worth $1,000 vs ~$15k debt
    p.close_factor_bps = 10_000
    p.liquidate("liq", "alice", "USDC", "WETH", MAX)
    assert p.users["alice"].collateral["WETH"] == 0
    assert p.events[-1].name == "UnbackedDebt"
    remaining = p.debt_of("alice", "USDC")
    covered = p.cover_bad_debt("USDC", "alice")
    assert 0 < covered <= remaining
    p.check_invariants()


def test_multi_collateral_multi_debt(p):
    p.supply("bob", "USDC", usdc(1_000_000))
    p.supply("bob", "WETH", weth(100))
    p.deposit_collateral("alice", "alice", "WETH", weth(5))  # $10,000 @75%
    p.deposit_collateral("alice", "alice", "WBTC", units(0.5, 8))  # $30,000 @70%
    h = p.health("alice")
    assert h.borrow_limit == (7_500 + 21_000) * WAD
    p.borrow("alice", "USDC", usdc(20_000))
    p.borrow("alice", "WETH", weth(4))  # $8,000 -> $28,000 total
    with pytest.raises(Revert, match="InsufficientCollateralValue"):
        p.borrow("alice", "USDC", usdc(501))
    with pytest.raises(Revert, match="InsufficientCollateralValue"):
        p.withdraw_collateral("alice", "WBTC", units(0.02, 8))  # -$840 limit
    p.withdraw_collateral("alice", "WBTC", units(0.01, 8))  # -$420 limit: still allowed
    p.check_invariants()


def test_supply_and_borrow_caps(p):
    p.configs["USDC"].supply_cap = usdc(1_000)
    p.supply("bob", "USDC", usdc(1_000))
    with pytest.raises(Revert, match="SupplyCapExceeded"):
        p.supply("bob", "USDC", 1)
    p.configs["USDC"].borrow_cap = usdc(100)
    p.deposit_collateral("alice", "alice", "WETH", weth(1))
    with pytest.raises(Revert, match="BorrowCapExceeded"):
        p.borrow("alice", "USDC", usdc(101))


def test_config_validation_matches_risk_manager():
    from dataclasses import replace as dc_replace

    from vaultx_model.presets import WETH
    from vaultx_model.protocol import validate_config

    validate_config(WETH)
    for bad in (dict(ltv_bps=8_000), dict(bonus_bps=0), dict(bonus_bps=2_001),
                dict(ltv_bps=9_400, lt_bps=9_500, bonus_bps=527), dict(reserve_factor_bps=5_001)):
        with pytest.raises(Revert, match="InvalidRiskParameters"):
            validate_config(dc_replace(WETH, **bad))
    validate_config(dc_replace(WETH, ltv_bps=9_400, lt_bps=9_500, bonus_bps=526))  # boundary ok
    # non-collateral asset: zero params required; a frozen collateral asset keeps valid params
    validate_config(dc_replace(WETH, collateral_enabled=False, ltv_bps=0, lt_bps=0, bonus_bps=0))
    validate_config(dc_replace(WETH, collateral_enabled=False))
    with pytest.raises(Revert, match="InvalidRiskParameters"):
        validate_config(dc_replace(WETH, collateral_enabled=False, ltv_bps=100, lt_bps=0, bonus_bps=0))
    with pytest.raises(Revert, match="InvalidCap"):
        validate_config(dc_replace(WETH, borrow_cap=0))


def test_reverted_calls_leave_no_trace_including_accrual(p):
    """Regression: a reverting call must not persist the accrual it performed first (EVM atomicity)."""
    from vaultx_model.protocol import Revert as R

    _alice_at_limit(p)
    p.warp(86_400)
    before = p.markets["USDC"]
    with pytest.raises(R, match="InsufficientCollateralValue"):
        p.borrow("alice", "USDC", usdc(10_000))
    assert p.markets["USDC"] == before  # last_accrual and indices unchanged


def test_liquidation_math_errors_are_reverts_and_atomic(p):
    """LiquidationError surfaces as Revert with the Solidity error name, and the debt accrual is rolled back."""
    _alice_at_limit(p)
    p.set_price("WETH", 1_800 * WAD)
    p.warp(3_600)
    p.set_price("WETH", 1_800 * WAD)
    before = p.markets["USDC"]
    with pytest.raises(Revert, match="NoCollateral"):
        p.liquidate("liq", "alice", "USDC", "WBTC", usdc(1))
    assert p.markets["USDC"] == before


def test_sweep_and_cover_bad_debt(p):
    _alice_at_limit(p)
    with pytest.raises(Revert, match="ZeroAmount"):
        p.sweep_reserves("USDC", 0)
    p.set_price("WETH", 100 * WAD)
    la = p.liquidate("liq", "alice", "USDC", "WETH", MAX)
    assert la.capped_by_collateral and la.seize == weth(10)
    assert any(e.name == "UnbackedDebt" for e in p.events)
    with pytest.raises(Revert, match="InsufficientReserves"):
        p.cover_bad_debt("USDC", "alice")
    p.warp(SECONDS_PER_YEAR)
    reserves = p.preview_market("USDC").reserves
    assert p.cover_bad_debt("USDC", "alice") == reserves
    assert p.markets["USDC"].reserves == 0
    p.check_invariants()
