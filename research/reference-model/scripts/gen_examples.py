"""Generate docs/financial-model-examples.md from the reference model (reproducible numbers).

Usage: uv run python scripts/gen_examples.py <out_file>
"""

import math
import sys
from pathlib import Path

from vaultx_model.ideal import continuous_factor, linear_compounded_factor
from vaultx_model.mathlib import RAY, SECONDS_PER_YEAR, WAD
from vaultx_model.presets import demo_protocol, units
from vaultx_model.protocol import MAX, Revert

L: list[str] = []


def w(line: str = "") -> None:
    L.append(line)


def fmt(x: int, dec: int, places: int = 6) -> str:
    return f"{x / 10**dec:,.{places}f}"


def usd(x: int) -> str:
    return "$" + fmt(x, 18, 2)


def hf(x: int) -> str:
    return "∞" if x >= 2**255 else fmt(x, 18, 4)


def apr(rate: int) -> str:
    return f"{rate * SECONDS_PER_YEAR / RAY * 100:.4f}%"


def main() -> None:
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "../../docs/financial-model-examples.md")
    usdc = lambda x: units(x, 6)  # noqa: E731
    weth = lambda x: units(x, 18)  # noqa: E731

    w("# Financial model: worked examples")
    w()
    w("> **Generated** by `research/reference-model/scripts/gen_examples.py`. Do not edit by hand.")
    w("> Market parameters come from `vaultx_model/presets.py`: USDC (6 dec, LTV 80%, LT 85%),")
    w("> WETH (18 dec, LTV 75%, LT 80%, bonus 5%), WBTC (8 dec, LTV 70%, LT 75%, bonus 7.5%),")
    w("> close factor 50%, dust threshold $10, protocol liquidation fee 10% of the bonus.")
    w()

    # 1. normal borrowing
    p = demo_protocol()
    p.supply("bob", "USDC", usdc(100_000))
    p.deposit_collateral("alice", "alice", "WETH", weth(10))
    h = p.health("alice")
    w("## 1. Normal borrowing (Scenario 3)")
    w()
    w("Bob supplies 100,000 USDC. Alice deposits 10 WETH at $2,000.")
    w()
    w("| Quantity | Value |\n|---|---|")
    w(f"| Collateral value | {usd(h.collateral_value)} |")
    w(f"| Borrow limit (Σ value × LTV) | {usd(h.borrow_limit)} |")
    w(f"| Liquidation-adjusted collateral (Σ value × LT) | {usd(h.liq_adjusted_collateral)} |")
    try:
        p.borrow("alice", "USDC", usdc(15_000) + 1)
    except Revert as e:
        w(f"| Borrow 15,000.000001 USDC | reverts `{e}` |")
    p.borrow("alice", "USDC", usdc(15_000))
    h = p.health("alice")
    w(f"| Borrow 15,000 USDC (exactly at LTV) | succeeds; HF = {hf(h.health_factor)} |")
    m = p.markets["USDC"]
    w(f"| Utilization | {m.utilization / RAY * 100:.2f}% |")
    w(f"| Borrow APR at this utilization | {apr(p.configs['USDC'].irm.borrow_rate(m.utilization))} |")
    w()

    # 2. elapsed time
    w("## 2. Elapsed time and interest (Scenario 6)")
    w()
    w("| Elapsed | Alice debt (USDC) | Bob balance (USDC) | Reserves (USDC) | HF |")
    w("|---|---|---|---|---|")
    for label, dt in [("1 day", 86_400), ("30 days", 29 * 86_400), ("1 year", 335 * 86_400)]:
        p.warp(dt)
        pm = p.preview_market("USDC")
        w(f"| {label} | {fmt(p.debt_of('alice', 'USDC'), 6)} | "
          f"{fmt(p.supply_balance_of('bob', 'USDC'), 6)} | {fmt(pm.reserves, 6)} | "
          f"{hf(p.health('alice').health_factor)} |")
    w()
    w("Supplier interest plus reserves equals borrower interest, give or take a few wei of rounding dust,")
    w("which stays in the pool and only ever favours solvency.")
    w()

    # 3. repayment
    w("## 3. Repayment")
    w()
    paid = p.repay("alice", "alice", "USDC", usdc(5_000))
    w(f"- Partial repay of {fmt(paid, 6)} USDC leaves debt {fmt(p.debt_of('alice', 'USDC'), 6)}.")
    paid = p.repay("alice", "alice", "USDC", MAX)
    w(f"- `repay(type(uint256).max)` charges exactly {fmt(paid, 6)} USDC (rounded **up**) and "
      f"burns all debt shares. Debt afterwards: {p.debt_of('alice', 'USDC')}.")
    w()

    # 4. price movement & liquidation
    p = demo_protocol()
    p.supply("bob", "USDC", usdc(100_000))
    p.deposit_collateral("alice", "alice", "WETH", weth(10))
    p.borrow("alice", "USDC", usdc(15_000))
    w("## 4. Price movement (Scenario 4)")
    w()
    w("Alice holds 10 WETH of collateral and 15,000 USDC of debt.")
    w()
    w("| WETH price | HF | Liquidatable |\n|---|---|---|")
    for price in (2_000, 1_900, 1_875, 1_874, 1_800):
        p.set_price("WETH", price * WAD)
        hh = p.health("alice")
        w(f"| ${price:,} | {hf(hh.health_factor)} | {'yes' if hh.liquidatable else 'no'} |")
    w()
    w("HF = 1 exactly (at $1,875) is **not** liquidatable: the condition is `adjusted < debt`.")
    w()

    w("## 5. Partial liquidation (Scenario 5)")
    w()
    la = p.liquidate("liq", "alice", "USDC", "WETH", MAX)
    w("At $1,800, a liquidator calls `liquidate(alice, USDC, WETH, max)`:")
    w()
    w("| Quantity | Value |\n|---|---|")
    w(f"| Repay (50% close factor) | {fmt(la.repay, 6)} USDC |")
    w(f"| Seized collateral = 7,500 / 1,800 × 1.05 | {fmt(la.seize, 18, 9)} WETH |")
    w(f"| Protocol fee (10% of bonus portion) | {fmt(la.protocol_fee, 18, 9)} WETH |")
    w(f"| To liquidator | {fmt(la.liquidator_collateral, 18, 9)} WETH |")
    w(f"| Alice HF after | {hf(p.health('alice').health_factor)} |")
    w()

    w("## 6. Insufficient collateral and bad debt")
    w()
    p = demo_protocol()
    p.supply("bob", "USDC", usdc(100_000))
    p.deposit_collateral("alice", "alice", "WETH", weth(10))
    p.borrow("alice", "USDC", usdc(15_000))
    p.set_price("WETH", 1_000 * WAD)
    p.close_factor_bps = 10_000
    la = p.liquidate("liq", "alice", "USDC", "WETH", MAX)
    w("WETH crashes to $1,000, so the collateral is worth $10,000 against $15,000 of debt. With a 100% close factor:")
    w()
    w(f"- The seize is capped at the full balance, {fmt(la.seize, 18, 4)} WETH, and the repay is recomputed "
      f"(rounded up) to {fmt(la.repay, 6)} USDC = $10,000 / 1.05.")
    w(f"- The remaining debt of {fmt(p.debt_of('alice', 'USDC'), 6)} USDC has no collateral behind it, so the protocol emits "
      "`UnbackedDebt`. Governance can call `coverBadDebt` to write it off against reserves.")
    w()

    w("## 7. Rounding boundaries")
    w()
    p = demo_protocol()
    p.supply("bob", "USDC", usdc(1_000))
    p.deposit_collateral("alice", "alice", "WETH", weth(1))
    p.borrow("alice", "USDC", 1)
    w("- A 1-wei borrow mints `ceil(1·RAY/index)` debt shares, so the debt is 1 wei and never 0.")
    p.warp(SECONDS_PER_YEAR)
    w(f"- After 1 year the 1-wei debt is {p.debt_of('alice', 'USDC')} wei: ceil rounding means it can never "
      "accrue to zero.")
    try:
        p.repay("alice", "alice", "USDC", 1) if p.debt_of("alice", "USDC") > 1 else None
    except Revert as e:
        w(f"- Repaying 1 wei when it maps to 0 shares reverts with `{e}`, so a borrower cannot repay with "
          "dust that clears no debt.")
    w("- A supply that maps to 0 shares reverts with `ZeroShares`. Withdrawals burn `ceil` shares, so dust can "
      "never be withdrawn for free.")
    w()

    w("## 8. Compounding convention")
    w()
    w("Interest is linear within a single accrual and compounds every time the market is touched. "
      "The table shows the error against continuous compounding at 10% APR over one year:")
    w()
    w("| Accrual frequency | Growth factor | vs continuous |\n|---|---|---|")
    cont = continuous_factor(0.10, 1)
    for label, n in [("once a year", 1), ("daily", 365), ("hourly", 8760), ("every 12s block", 2_628_000)]:
        f = linear_compounded_factor(0.10, 1, n)
        w(f"| {label} | {f:.8f} | {(f - cont) / cont * 100:+.4f}% |")
    w(f"| continuous | {cont:.8f} | 0 |")
    w()
    w("A market left untouched for long periods charges slightly less than the nominal APR. This is "
      "documented and accepted; any user interaction re-compounds.")
    w()
    assert not math.isnan(cont)
    out.write_text("\n".join(L) + "\n")
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
