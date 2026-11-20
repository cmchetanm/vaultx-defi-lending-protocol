"""Liquidation amounts. Mirrors `LiquidationLib`.

    seize = floor(repay * pDebt * (BPS + bonus) * 10^dColl / (pColl * 10^dDebt * BPS))

If `seize` exceeds the borrower's collateral in that asset, the seize is capped at the
balance and the repay is recomputed (rounded up) so the liquidator never gets a better
rate than the configured bonus. The protocol fee is a share of the bonus portion only.
"""

from dataclasses import dataclass

from .health import value_up
from .mathlib import BPS, mul_div_down, mul_div_up


class LiquidationError(Exception):
    pass


@dataclass(frozen=True)
class LiquidationAmounts:
    repay: int  # debt-asset units taken from the liquidator
    seize: int  # collateral-asset units removed from the borrower
    protocol_fee: int  # collateral units to the treasury
    liquidator_collateral: int  # seize - protocol_fee
    capped_by_collateral: bool


def max_repay(debt: int, p_debt: int, d_debt: int, close_factor_bps: int, dust_usd: int) -> int:
    if value_up(debt, p_debt, d_debt) <= dust_usd:
        return debt
    return mul_div_down(debt, close_factor_bps, BPS)


def compute_liquidation(
    *,
    debt: int,
    requested_repay: int,
    p_debt: int,
    d_debt: int,
    p_coll: int,
    d_coll: int,
    collateral_balance: int,
    bonus_bps: int,
    protocol_fee_bps: int,
    close_factor_bps: int,
    dust_usd: int,
) -> LiquidationAmounts:
    if collateral_balance == 0:
        raise LiquidationError("NoCollateral")
    repay = min(requested_repay, max_repay(debt, p_debt, d_debt, close_factor_bps, dust_usd))
    if repay == 0:
        raise LiquidationError("ZeroAmount")

    num = (BPS + bonus_bps) * 10**d_coll
    den = p_coll * 10**d_debt * BPS
    seize = mul_div_down(repay * p_debt, num, den)
    capped = False
    if seize > collateral_balance:
        capped = True
        seize = collateral_balance
        new_repay = mul_div_up(collateral_balance * p_coll, 10**d_debt * BPS, p_debt * num)
        assert new_repay <= repay, "recomputed repay must not exceed the original"
        repay = new_repay
    if seize == 0:
        raise LiquidationError("ZeroSeize")

    base = mul_div_up(seize, BPS, BPS + bonus_bps)
    bonus_portion = seize - base
    fee = mul_div_down(bonus_portion, protocol_fee_bps, BPS)
    return LiquidationAmounts(repay, seize, fee, seize - fee, capped)
