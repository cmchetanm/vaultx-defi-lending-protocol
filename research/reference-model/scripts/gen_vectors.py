"""Emit deterministic JSON test vectors for the Solidity differential tests.

Usage: uv run python scripts/gen_vectors.py <out_dir>
All integers are written as decimal strings (uint256-safe for vm.parseJson*).
"""

import json
import random
import sys
from pathlib import Path

from vaultx_model.health import AssetPosition, account_health
from vaultx_model.irm import KinkRateModel
from vaultx_model.liquidation import LiquidationError, compute_liquidation
from vaultx_model.market import MarketState, accrue
from vaultx_model.mathlib import RAY, SECONDS_PER_YEAR, WAD
from vaultx_model.presets import USDC_IRM, WBTC_IRM, WETH_IRM

SEED = 20261210
IRMS = {"USDC": USDC_IRM, "WETH": WETH_IRM, "WBTC": WBTC_IRM}


def s(x: int) -> str:
    return str(x)


def irm_dict(irm: KinkRateModel) -> dict:
    return {"baseRate": s(irm.base_rate), "slope1": s(irm.slope1), "slope2": s(irm.slope2),
            "optimalUtil": s(irm.optimal_util), "maxRate": s(irm.max_rate)}


def irm_vectors(rng: random.Random) -> list:
    out = []
    for name, irm in IRMS.items():
        o = irm.optimal_util
        utils = [0, 1, RAY // 100, RAY // 2, o - 1, o, o + 1, 9 * RAY // 10, RAY]
        utils += [rng.randint(0, RAY) for _ in range(20)]
        for u in utils:
            out.append({"irm": name, **irm_dict(irm), "util": s(u), "rate": s(irm.borrow_rate(u))})
    return out


def accrual_vectors(rng: random.Random) -> list:
    out = []
    dts = [1, 12, 3600, 86_400, SECONDS_PER_YEAR, 10 * SECONDS_PER_YEAR]
    for _ in range(60):
        name = rng.choice(list(IRMS))
        irm = IRMS[name]
        dec = {"USDC": 6, "WETH": 18, "WBTC": 8}[name]
        supply = rng.randint(1, 10**9) * 10**dec
        debt = rng.randint(0, supply)
        bi = rng.randint(RAY, 3 * RAY)
        si = rng.randint(RAY, 2 * RAY)
        m = MarketState(total_supply_shares=supply * RAY // si, supply_index=si,
                        total_debt_shares=debt * RAY // bi, borrow_index=bi,
                        cash=supply - debt, reserves=rng.randint(0, 10**dec), last_accrual=0)
        rf = rng.choice([0, 1000, 1500, 2000, 5000])
        dt = rng.choice(dts + [rng.randint(1, SECONDS_PER_YEAR)])
        r = accrue(m, irm, rf, dt)
        out.append({
            "irm": name, **irm_dict(irm), "reserveFactorBps": s(rf), "dt": s(dt),
            "totalSupplyShares": s(m.total_supply_shares), "supplyIndex": s(si),
            "totalDebtShares": s(m.total_debt_shares), "borrowIndex": s(bi), "cash": s(m.cash),
            "reserves": s(m.reserves),
            "expBorrowIndex": s(r.market.borrow_index), "expSupplyIndex": s(r.market.supply_index),
            "expReserves": s(r.market.reserves), "expInterest": s(r.interest),
        })
    return out


def health_vectors(rng: random.Random) -> list:
    out = []
    decs = [6, 8, 18]
    for _ in range(60):
        positions = []
        for _ in range(rng.randint(1, 4)):
            d = rng.choice(decs)
            lt = rng.randint(2_000, 9_000)
            positions.append(AssetPosition(
                collateral=rng.choice([0, rng.randint(1, 10**6 * 10**d)]),
                debt=rng.choice([0, rng.randint(1, 10**6 * 10**d)]),
                price=rng.randint(10**14, 10**23), decimals=d,
                ltv_bps=lt - rng.randint(1, 1_000), lt_bps=lt))
        h = account_health(positions)
        out.append({
            "positions": [{"collateral": s(p.collateral), "debt": s(p.debt), "price": s(p.price),
                           "decimals": s(p.decimals), "ltvBps": s(p.ltv_bps),
                           "ltBps": s(p.lt_bps)} for p in positions],
            "expCollateralValue": s(h.collateral_value), "expBorrowLimit": s(h.borrow_limit),
            "expLiqAdjusted": s(h.liq_adjusted_collateral), "expDebtValue": s(h.debt_value),
            "expHealthFactor": s(h.health_factor),
        })
    return out


def liquidation_vectors(rng: random.Random) -> list:
    out = []
    while len(out) < 80:
        dd, dc = rng.choice([6, 8, 18]), rng.choice([6, 8, 18])
        args = dict(
            debt=rng.randint(1, 10**7 * 10**dd), requested_repay=rng.randint(1, 10**7 * 10**dd),
            p_debt=rng.randint(10**15, 10**23), d_debt=dd, p_coll=rng.randint(10**15, 10**23),
            d_coll=dc, collateral_balance=rng.randint(1, 10**7 * 10**dc),
            bonus_bps=rng.randint(100, 1_500), protocol_fee_bps=rng.choice([0, 1000, 5000]),
            close_factor_bps=rng.choice([5_000, 10_000]), dust_usd=10 * WAD)
        try:
            la = compute_liquidation(**args)
        except LiquidationError:
            continue
        out.append({**{k: s(v) for k, v in args.items()}, "expRepay": s(la.repay),
                    "expSeize": s(la.seize), "expProtocolFee": s(la.protocol_fee),
                    "expCapped": la.capped_by_collateral})
    return out


def main() -> None:
    out_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "../../contracts/test/vectors")
    out_dir.mkdir(parents=True, exist_ok=True)
    rng = random.Random(SEED)
    for name, fn in [("irm", irm_vectors), ("accrual", accrual_vectors),
                     ("health", health_vectors), ("liquidation", liquidation_vectors)]:
        data = {"seed": SEED, "cases": fn(rng)}
        (out_dir / f"{name}.json").write_text(json.dumps(data, indent=1) + "\n")
        print(f"{name}: {len(data['cases'])} cases")


if __name__ == "__main__":
    main()
