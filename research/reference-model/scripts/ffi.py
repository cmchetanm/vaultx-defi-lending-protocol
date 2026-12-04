"""Foundry ffi bridge: evaluate the reference model on fuzzer-chosen inputs.

Usage (called by contracts/test/differential/*.t.sol under FOUNDRY_PROFILE=diff):
    python scripts/ffi.py irm         <base> <slope1> <slope2> <optimal> <max> <util>
    python scripts/ffi.py accrual     <base> <slope1> <slope2> <optimal> <max>
                                      <supplyShares> <supplyIndex> <debtShares> <borrowIndex>
                                      <cash> <reserves> <reserveFactorBps> <dt>
    python scripts/ffi.py liquidation <debt> <requested> <pDebt> <dDebt> <pColl> <dColl>
                                      <collateral> <bonusBps> <feeBps> <closeFactorBps> <dustUsd>
    python scripts/ffi.py health      <n> then n x (<collateral> <debt> <price> <decimals> <ltv> <lt>)

Prints one 0x-prefixed ABI encoding of uint256 words (Foundry decodes hex stdout to bytes). The model is
imported, never re-implemented here: this file only parses and encodes.
"""

import sys

from vaultx_model.health import AssetPosition, account_health
from vaultx_model.irm import KinkRateModel
from vaultx_model.liquidation import LiquidationError, compute_liquidation
from vaultx_model.market import MarketState, accrue

LIQUIDATION_ERRORS = {"NoCollateral": 1, "ZeroAmount": 2, "ZeroSeize": 3}


def encode(*words: int) -> str:
    for w in words:
        if not 0 <= w < 2**256:
            raise ValueError(f"word out of uint256 range: {w}")
    return "0x" + "".join(f"{w:064x}" for w in words)


def irm_from(a: list[int]) -> KinkRateModel:
    return KinkRateModel(a[0], a[1], a[2], a[3], a[4])


def main(argv: list[str]) -> str:
    cmd, a = argv[0], [int(x) for x in argv[1:]]
    if cmd == "irm":
        return encode(irm_from(a).borrow_rate(a[5]))
    if cmd == "accrual":
        m = MarketState(total_supply_shares=a[5], supply_index=a[6], total_debt_shares=a[7],
                        borrow_index=a[8], cash=a[9], reserves=a[10], last_accrual=0)
        r = accrue(m, irm_from(a), a[11], a[12])
        return encode(r.market.borrow_index, r.market.supply_index, r.market.reserves, r.interest,
                      r.reserve_cut, r.borrow_rate)
    if cmd == "liquidation":
        try:
            la = compute_liquidation(debt=a[0], requested_repay=a[1], p_debt=a[2], d_debt=a[3],
                                     p_coll=a[4], d_coll=a[5], collateral_balance=a[6],
                                     bonus_bps=a[7], protocol_fee_bps=a[8], close_factor_bps=a[9],
                                     dust_usd=a[10])
        except LiquidationError as e:
            return encode(LIQUIDATION_ERRORS[str(e)], 0, 0, 0, 0)
        return encode(0, la.repay, la.seize, la.protocol_fee, int(la.capped_by_collateral))
    if cmd == "health":
        n, rest = a[0], a[1:]
        ps = [AssetPosition(rest[6 * i], rest[6 * i + 1], rest[6 * i + 2], rest[6 * i + 3],
                            rest[6 * i + 4], rest[6 * i + 5]) for i in range(n)]
        h = account_health(ps)
        return encode(h.collateral_value, h.borrow_limit, h.liq_adjusted_collateral, h.debt_value,
                      h.health_factor)
    raise SystemExit(f"unknown command {cmd}")


if __name__ == "__main__":
    print(main(sys.argv[1:]))
