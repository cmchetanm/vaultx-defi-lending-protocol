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
from vaultx_model.presets import PRICES, USDC_IRM, WBTC_IRM, WETH_IRM, demo_protocol
from vaultx_model.protocol import MAX, Revert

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


ACTORS = ["a", "b", "c"]
ASSETS = ["USDC", "WETH", "WBTC"]
DEC = {"USDC": 6, "WETH": 18, "WBTC": 8}


def _snapshot(p) -> dict:
    markets = []
    for a in ASSETS:
        m = p.preview_market(a)
        markets.append([s(m.total_supply_shares), s(m.supply_index), s(m.total_debt_shares),
                        s(m.borrow_index), s(m.cash), s(m.reserves), s(m.total_collateral)])
    positions, health = [], []
    for u in ACTORS:
        user = p._user(u)
        positions.append([[s(user.supply_shares.get(a, 0)), s(user.debt_shares.get(a, 0)),
                           s(user.collateral.get(a, 0))] for a in ASSETS])
        h = p.health(u)
        health.append([s(h.collateral_value), s(h.borrow_limit), s(h.liq_adjusted_collateral),
                       s(h.debt_value)])
    treasury = [s(p.treasury_balance[a]) for a in ASSETS]
    return {"markets": markets, "positions": positions, "health": health, "treasury": treasury}


def _amount(rng: random.Random, asset: str, allow_max: bool) -> int:
    if allow_max and rng.random() < 0.15:
        return MAX
    return rng.randint(1, 10 ** rng.randint(0, DEC[asset] + 6))


def scenario_vectors(rng: random.Random) -> list:
    """Deterministic multi-actor action sequence with the expected outcome and full state after each step.

    Includes liquidations (biased towards accounts that are actually liquidatable), reserve sweeps and bad-debt
    cover. Prices stay valid; oracle failures are unit-tested.
    """
    p = demo_protocol()
    steps = []

    def run(step: dict, fn) -> None:
        try:
            fn()
            step["expect"] = "ok"
        except Revert as e:
            step["expect"] = str(e)
        step["post"] = _snapshot(p)
        steps.append(step)

    seed = [("supply", "b", "USDC", 500_000 * 10**6), ("supply", "b", "WETH", 200 * 10**18),
            ("supply", "b", "WBTC", 5 * 10**8), ("deposit", "a", "WETH", 50 * 10**18),
            ("deposit", "c", "WBTC", 2 * 10**8)]
    for op, u, a, amt in seed:
        step = {"op": op, "actor": u, "onBehalf": u, "asset": a, "amount": s(amt)}
        if op == "supply":
            run(step, lambda u=u, a=a, amt=amt: p.supply(u, a, amt))
        else:
            run(step, lambda u=u, a=a, amt=amt: p.deposit_collateral(u, u, a, amt))

    ops = ["supply"] * 3 + ["withdraw"] * 2 + ["deposit"] * 3 + ["withdrawCollateral"] * 2 \
        + ["borrow"] * 5 + ["repay"] * 3 + ["warp"] * 2 + ["price"] * 2 + ["liquidate"] * 3 \
        + ["sweep", "cover"]
    for _ in range(395):
        op = rng.choice(ops)
        u, other, a = rng.choice(ACTORS), rng.choice(ACTORS), rng.choice(ASSETS)
        step = {"op": op, "actor": u, "onBehalf": u, "asset": a, "amount": "0"}
        if op == "supply":
            amt = _amount(rng, a, False)
            step["amount"] = s(amt)
            run(step, lambda: p.supply(u, a, amt))
        elif op == "withdraw":
            amt = _amount(rng, a, True)
            step["amount"] = s(amt)
            run(step, lambda: p.withdraw(u, a, amt))
        elif op == "deposit":
            amt = _amount(rng, a, False)
            step.update(onBehalf=other, amount=s(amt))
            run(step, lambda: p.deposit_collateral(u, other, a, amt))
        elif op == "withdrawCollateral":
            amt = _amount(rng, a, True)
            step["amount"] = s(amt)
            run(step, lambda: p.withdraw_collateral(u, a, amt))
        elif op == "borrow":
            amt = _amount(rng, a, False)
            h = p.health(u)
            if h.borrow_limit > h.debt_value and rng.random() < 0.5:  # aim near the limit
                room = (h.borrow_limit - h.debt_value) * rng.randint(90, 100) // 100
                amt = max(1, room * 10**DEC[a] // p._price(a))
            step["amount"] = s(amt)
            run(step, lambda: p.borrow(u, a, amt))
        elif op == "repay":
            amt = _amount(rng, a, True)
            step.update(onBehalf=other, amount=s(amt))
            run(step, lambda: p.repay(u, other, a, amt))
        elif op == "warp":
            secs = rng.choice([1, 12, 3600, 86_400, 30 * 86_400, 365 * 86_400])
            step["amount"] = s(secs)
            run(step, lambda: p.warp(secs))
        elif op == "liquidate":
            liquidatable = [x for x in ACTORS if p.health(x).liquidatable]
            if liquidatable and rng.random() < 0.8:
                other = rng.choice(liquidatable)
                owed = [x for x in ASSETS if p.debt_of(other, x)]
                held = [x for x in ASSETS if p._user(other).collateral.get(x, 0)]
                a = rng.choice(owed)
                c = rng.choice(held) if held else rng.choice(ASSETS)
            else:
                c = rng.choice(ASSETS)
            amt = _amount(rng, a, True)
            step.update(onBehalf=other, asset=a, collateral=c, amount=s(amt))
            run(step, lambda: p.liquidate(u, other, a, c, amt))
        elif op == "sweep":  # executed by the treasurer role
            r = p.preview_market(a).reserves
            amt = rng.choice([r, r // 2, r + 1, 0]) if r else rng.choice([0, 1])
            step["amount"] = s(amt)
            run(step, lambda: p.sweep_reserves(a, amt))
        elif op == "cover":  # executed by the treasurer role
            step["onBehalf"] = other
            run(step, lambda: p.cover_bad_debt(a, other))
        else:  # price move on a volatile asset, kept a multiple of 1e10 (8-decimal feeds)
            a = rng.choice(["WETH", "WBTC"])
            price = PRICES[a] * rng.randint(40, 160) // 100
            step.update(asset=a, amount=s(price))
            run(step, lambda: p.set_price(a, price))
        p.check_invariants()
    return steps


def main() -> None:
    out_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "../../contracts/test/vectors")
    out_dir.mkdir(parents=True, exist_ok=True)
    rng = random.Random(SEED)
    for name, fn in [("irm", irm_vectors), ("accrual", accrual_vectors),
                     ("health", health_vectors), ("liquidation", liquidation_vectors),
                     ("scenario", scenario_vectors)]:
        cases = fn(rng)
        if name == "scenario":
            # JSON Lines: the Foundry replay reads one small step at a time (vm.readLine) instead of re-parsing
            # a ~1 MB document per field, which exhausts EVM memory
            lines = [json.dumps(c, separators=(",", ":")) for c in cases]
            (out_dir / "scenario.jsonl").write_text("\n".join(lines) + "\n")
        else:
            (out_dir / f"{name}.json").write_text(json.dumps({"seed": SEED, "cases": cases}, indent=1) + "\n")
        print(f"{name}: {len(cases)} cases")


if __name__ == "__main__":
    main()
