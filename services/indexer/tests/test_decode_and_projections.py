"""Pure decoding and projection logic: no chain, no database."""

from eth_abi import encode
from vaultx_indexer.chain import RawLog, abi, event_topics
from vaultx_indexer.decode import Decoder, _type_str
from vaultx_indexer.projections import position_legs

POOL = "0x" + "11" * 20
ALICE = "0x" + "aa" * 20
BOB = "0x" + "bb" * 20
USDC = "0x" + "cc" * 20
WETH = "0x" + "ee" * 20

# Events that move funds but not any user's position; the guard test forces a decision for new ones.
NON_POSITION_EVENTS = {"Accrued", "AuthorityUpdated", "ReservesSwept", "UnbackedDebt"}


def make_log(contract: str, name: str, args: dict, address: str = POOL) -> RawLog:
    topic0, ev = next((t, e) for t, e in event_topics(contract).items() if e["name"] == name)
    topics = [topic0]
    plain_types, plain_values = [], []
    for inp in ev["inputs"]:
        if inp["indexed"]:
            topics.append("0x" + encode([inp["type"]], [args[inp["name"]]]).hex())
        else:
            plain_types.append(_type_str(inp))
            plain_values.append(args[inp["name"]])
    return RawLog(
        address,
        1,
        "0x" + "00" * 32,
        "0x" + "01" * 32,
        0,
        0,
        tuple(topics),
        encode(plain_types, plain_values),
    )


def test_decoder_round_trips_a_liquidation_with_json_safe_values():
    big = 2**255 + 7  # does not fit a float or a JSON number
    log = make_log(
        "LendingPool",
        "Liquidation",
        {
            "liquidator": BOB,
            "borrower": ALICE,
            "debtAsset": USDC,
            "collateralAsset": WETH,
            "repaid": big,
            "debtShares": 5,
            "seized": 6,
            "protocolFee": 1,
        },
    )
    ev = Decoder({POOL: "LendingPool"}).decode(log)
    assert ev is not None and ev.name == "Liquidation"
    assert ev.args["borrower"] == ALICE and ev.args["repaid"] == str(big)
    assert all(isinstance(v, str) for v in ev.args.values())


def test_decoder_ignores_unknown_addresses_and_topics():
    d = Decoder({POOL: "LendingPool"})
    supply = make_log(
        "LendingPool", "Supply", {"user": ALICE, "asset": USDC, "amount": 1, "shares": 1}
    )
    assert d.decode(RawLog(**{**vars(supply), "address": "0x" + "99" * 20})) is None
    assert d.decode(RawLog(**{**vars(supply), "topics": ("0x" + "ff" * 32,)})) is None
    assert d.decode(RawLog(**{**vars(supply), "topics": ()})) is None


def test_every_pool_event_is_either_projected_or_explicitly_not():
    names = {e["name"] for e in abi("LendingPool") if e["type"] == "event"}
    projected = {
        "Supply",
        "Withdraw",
        "CollateralDeposited",
        "CollateralWithdrawn",
        "Borrow",
        "Repay",
        "Liquidation",
        "BadDebtCovered",
    }
    assert names == projected | NON_POSITION_EVENTS, "a new pool event needs a projection decision"
    for n in NON_POSITION_EVENTS:
        assert position_legs(n, {}) == []


def test_position_legs_signs():
    sup = position_legs("Supply", {"user": ALICE, "asset": USDC, "amount": "100", "shares": "99"})
    assert sup[0].supply_shares_delta == 99 and sup[0].amount == 100
    assert (
        position_legs("Withdraw", {"user": ALICE, "asset": USDC, "amount": "1", "shares": "2"})[
            0
        ].supply_shares_delta
        == -2
    )
    assert (
        position_legs("Borrow", {"user": ALICE, "asset": USDC, "amount": "5", "shares": "4"})[
            0
        ].debt_shares_delta
        == 4
    )
    assert (
        position_legs("Repay", {"user": ALICE, "asset": USDC, "amount": "5", "shares": "4"})[
            0
        ].debt_shares_delta
        == -4
    )
    assert (
        position_legs("CollateralDeposited", {"user": ALICE, "asset": WETH, "amount": "7"})[
            0
        ].collateral_delta
        == 7
    )
    assert (
        position_legs("CollateralWithdrawn", {"user": ALICE, "asset": WETH, "amount": "7"})[
            0
        ].collateral_delta
        == -7
    )
    cover = position_legs(
        "BadDebtCovered", {"borrower": ALICE, "asset": USDC, "amount": "3", "shares": "2"}
    )
    assert cover[0].user == ALICE and cover[0].debt_shares_delta == -2


def test_liquidation_touches_the_borrower_not_the_liquidator():
    legs = position_legs(
        "Liquidation",
        {
            "liquidator": BOB,
            "borrower": ALICE,
            "debtAsset": USDC,
            "collateralAsset": WETH,
            "repaid": "100",
            "debtShares": "90",
            "seized": "50",
            "protocolFee": "1",
        },
    )
    assert [(lg.leg, lg.user, lg.asset) for lg in legs] == [(0, ALICE, USDC), (1, ALICE, WETH)]
    assert legs[0].debt_shares_delta == -90 and legs[1].collateral_delta == -50
    assert legs[1].supply_shares_delta == 0, "the protocol fee is not the borrower's supply"
