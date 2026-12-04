"""The ffi bridge only parses and encodes; check that it reports what the model computes."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import ffi  # noqa: E402

from vaultx_model.liquidation import compute_liquidation  # noqa: E402
from vaultx_model.presets import USDC_IRM  # noqa: E402

WAD = 10**18


def words(hexstr: str) -> list[int]:
    body = hexstr[2:]
    return [int(body[i : i + 64], 16) for i in range(0, len(body), 64)]


def test_liquidation_success_and_error_codes():
    args = [10_000 * 10**6, 2**256 - 1, WAD, 6, 1_800 * WAD, 18, 10 * WAD, 500, 1000, 5000, 10 * WAD]
    la = compute_liquidation(debt=args[0], requested_repay=args[1], p_debt=args[2], d_debt=6,
                             p_coll=args[4], d_coll=18, collateral_balance=args[6], bonus_bps=500,
                             protocol_fee_bps=1000, close_factor_bps=5000, dust_usd=10 * WAD)
    out = words(ffi.main(["liquidation", *map(str, args)]))
    assert out == [0, la.repay, la.seize, la.protocol_fee, 0]
    no_coll = args.copy()
    no_coll[6] = 0
    assert words(ffi.main(["liquidation", *map(str, no_coll)]))[0] == ffi.LIQUIDATION_ERRORS["NoCollateral"]


def test_irm_matches_model():
    i = USDC_IRM
    u = 9 * 10**26
    out = ffi.main(["irm", *map(str, [i.base_rate, i.slope1, i.slope2, i.optimal_util, i.max_rate, u])])
    assert words(out) == [i.borrow_rate(u)]
