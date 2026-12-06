"""Pure mapping from decoded pool events to position changes (no I/O; unit-tested alone).

Every LendingPool event that changes a position becomes one or more legs. `positions` is the
sum of these legs, so it can be recomputed for any (user, asset) from the event log alone.
This is why the Liquidation event carries the debt shares it burns.
"""

from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class Leg:
    leg: int
    user: str
    asset: str
    kind: str
    amount: int
    supply_shares_delta: int = 0
    debt_shares_delta: int = 0
    collateral_delta: int = 0


def position_legs(name: str, a: dict[str, Any]) -> list[Leg]:
    i = int
    match name:
        case "Supply":
            return [Leg(0, a["user"], a["asset"], "supply", i(a["amount"]), i(a["shares"]))]
        case "Withdraw":
            return [Leg(0, a["user"], a["asset"], "withdraw", i(a["amount"]), -i(a["shares"]))]
        case "CollateralDeposited":
            amt = i(a["amount"])
            return [Leg(0, a["user"], a["asset"], "collateral_deposit", amt, collateral_delta=amt)]
        case "CollateralWithdrawn":
            amt = i(a["amount"])
            return [
                Leg(0, a["user"], a["asset"], "collateral_withdraw", amt, collateral_delta=-amt)
            ]
        case "Borrow":
            shares = i(a["shares"])
            return [
                Leg(0, a["user"], a["asset"], "borrow", i(a["amount"]), debt_shares_delta=shares)
            ]
        case "Repay":
            shares = -i(a["shares"])
            return [
                Leg(0, a["user"], a["asset"], "repay", i(a["amount"]), debt_shares_delta=shares)
            ]
        case "Liquidation":
            return [
                Leg(0, a["borrower"], a["debtAsset"], "liquidated_debt", i(a["repaid"]),
                    debt_shares_delta=-i(a["debtShares"])),
                Leg(1, a["borrower"], a["collateralAsset"], "liquidated_collateral",
                    i(a["seized"]), collateral_delta=-i(a["seized"])),
            ]  # fmt: skip
        case "BadDebtCovered":
            shares = -i(a["shares"])
            return [Leg(0, a["borrower"], a["asset"], "bad_debt_cover", i(a["amount"]),
                        debt_shares_delta=shares)]  # fmt: skip
        case _:
            return []
