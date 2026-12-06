"""Known database contents for the API contract tests. Expected values are derived by hand in
test_v1.py from these numbers (not by calling the code under test)."""

from datetime import UTC, datetime, timedelta

from sqlalchemy.orm import Session
from vaultx_db.models import (
    Block,
    Chain,
    Event,
    IndexerCheckpoint,
    Job,
    Liquidation,
    Market,
    MarketSnapshot,
    Position,
    PositionEvent,
    ReconciliationRun,
    Transaction,
)

CHAIN = 31337
RAY = 10**27
WAD = 10**18

POOL = "0x" + "70" * 20
USDC = "0x" + "c1" * 20
WETH = "0x" + "e1" * 20
WBTC = "0x" + "b1" * 20
ALICE = "0x" + "a1" * 20
BOB = "0x" + "b0" * 20
CAROL = "0x" + "ca" * 20

LAST_BLOCK = 110
HEAD_BLOCK = 112
T0 = 1_700_000_000
BORROW_RATE = 1_585_489_599_188_229_325  # ~5% simple APR per second, RAY
HUGE = 2**200  # does not fit a double: must round-trip as a string


def tx(n: int) -> str:
    return "0x" + f"{n:064x}"


def bhash(n: int) -> str:
    return "0x" + f"{n:062x}bb"


def config(ltv: int, lt: int) -> dict[str, object]:
    # stored as the indexer stores it: integers as strings
    return {
        "listed": True,
        "borrowable": True,
        "collateralEnabled": True,
        "decimals": "0",
        "ltvBps": str(ltv),
        "liqThresholdBps": str(lt),
        "liqBonusBps": "500",
        "reserveFactorBps": "1000",
        "liqProtocolFeeBps": "1000",
        "interestRateModel": "0x" + "1e" * 20,
        "supplyCap": str(HUGE),
        "borrowCap": "1000",
        "collateralCap": "0",
    }


def snapshot(asset: str, block: int, **kw: object) -> MarketSnapshot:
    base: dict[str, object] = dict(
        chain_id=CHAIN,
        asset=asset,
        block_number=block,
        block_timestamp=T0 + 12 * block,
        total_supply_shares=0,
        supply_index=RAY,
        total_debt_shares=0,
        borrow_index=RAY,
        cash=0,
        reserves=0,
        total_collateral=0,
        utilization_ray=0,
        borrow_rate_ray=0,
        supply_rate_ray=0,
        price_wad=None,
    )
    return MarketSnapshot(**{**base, **kw})


def seed(s: Session, *, indexed_at: datetime | None = None) -> None:
    s.add(Chain(chain_id=CHAIN, name="anvil", confirmations=2))
    s.flush()
    for n in range(100, LAST_BLOCK + 1):
        s.add(
            Block(
                chain_id=CHAIN,
                number=n,
                hash=bhash(n),
                parent_hash=bhash(n - 1),
                timestamp=T0 + 12 * n,
            )
        )
    s.flush()
    s.add_all(
        [
            Market(
                chain_id=CHAIN,
                asset=USDC,
                symbol="USDC",
                decimals=6,
                config=config(8000, 8500),
                updated_block=100,
            ),
            Market(
                chain_id=CHAIN,
                asset=WETH,
                symbol="WETH",
                decimals=18,
                config=config(7500, 8000),
                updated_block=100,
            ),
            Market(
                chain_id=CHAIN,
                asset=WBTC,
                symbol="WBTC",
                decimals=8,
                config=config(7000, 7500),
                updated_block=100,
            ),
        ]
    )
    s.add_all(
        [
            snapshot(USDC, 105, total_supply_shares=10, price_wad=WAD),
            snapshot(
                USDC,
                110,
                total_supply_shares=2_000_000_000,
                supply_index=RAY * 11 // 10,
                total_debt_shares=15_000_000_000,
                borrow_index=RAY + 1,
                cash=HUGE,
                reserves=7,
                total_collateral=0,
                utilization_ray=RAY // 2,
                borrow_rate_ray=BORROW_RATE,
                supply_rate_ray=BORROW_RATE // 3,
                price_wad=WAD,
            ),
            snapshot(WETH, 110, total_collateral=10 * WAD, price_wad=2_000 * WAD),
            snapshot(WBTC, 110, total_collateral=10**8, price_wad=None),  # oracle rejected
        ]
    )
    s.add_all(
        [
            Position(
                chain_id=CHAIN,
                user_address=ALICE,
                asset=WETH,
                supply_shares=0,
                debt_shares=0,
                collateral=10 * WAD,
                last_block=101,
            ),
            Position(
                chain_id=CHAIN,
                user_address=ALICE,
                asset=USDC,
                supply_shares=0,
                debt_shares=15_000_000_000,
                collateral=0,
                last_block=109,
            ),
            Position(
                chain_id=CHAIN,
                user_address=BOB,
                asset=USDC,
                supply_shares=1_000_000_000,
                debt_shares=1,
                collateral=0,
                last_block=102,
            ),
            Position(
                chain_id=CHAIN,
                user_address=BOB,
                asset=WBTC,
                supply_shares=0,
                debt_shares=0,
                collateral=10**8,
                last_block=103,
            ),
            Position(
                chain_id=CHAIN,
                user_address=CAROL,
                asset=USDC,
                supply_shares=5,
                debt_shares=0,
                collateral=0,
                last_block=104,
            ),
        ]
    )

    # Alice's history: 4 single-leg events, then a two-leg liquidation (6 rows in all)
    history = [
        (101, 0, "CollateralDeposited", [(WETH, "collateral_deposit", 11 * WAD, 0, 0, 11 * WAD)]),
        (102, 1, "Borrow", [(USDC, "borrow", 10_000_000_000, 0, 10_000_000_000, 0)]),
        (104, 0, "Borrow", [(USDC, "borrow", 6_000_000_000, 0, 6_000_000_000, 0)]),
        (106, 2, "Repay", [(USDC, "repay", 500_000_000, 0, -500_000_000, 0)]),
        (
            109,
            3,
            "Liquidation",
            [
                (USDC, "liquidated_debt", 500_000_000, 0, -500_000_000, 0),
                (WETH, "liquidated_collateral", WAD, 0, 0, -WAD),
            ],
        ),
    ]
    for block, log, name, legs in history:
        ev = Event(
            chain_id=CHAIN,
            block_number=block,
            block_hash=bhash(block),
            tx_hash=tx(block),
            log_index=log,
            contract_address=POOL,
            name=name,
            args={"user": ALICE},
        )
        s.add(ev)
        s.flush()
        for i, (asset, kind, amount, sd, dd, cd) in enumerate(legs):
            s.add(
                PositionEvent(
                    event_id=ev.id,
                    leg=i,
                    chain_id=CHAIN,
                    user_address=ALICE,
                    asset=asset,
                    block_number=block,
                    log_index=log,
                    tx_hash=tx(block),
                    kind=kind,
                    amount=amount,
                    supply_shares_delta=sd,
                    debt_shares_delta=dd,
                    collateral_delta=cd,
                )
            )
        s.add(
            Transaction(
                chain_id=CHAIN,
                hash=tx(block),
                block_number=block,
                tx_index=0,
                from_address=BOB if name == "Liquidation" else ALICE,
                to_address=POOL,
            )
        )
        if name == "Liquidation":
            s.add(
                Liquidation(
                    event_id=ev.id,
                    chain_id=CHAIN,
                    block_number=block,
                    log_index=log,
                    tx_hash=tx(block),
                    liquidator=BOB,
                    borrower=ALICE,
                    debt_asset=USDC,
                    collateral_asset=WETH,
                    repaid=500_000_000,
                    debt_shares=500_000_000,
                    seized=WAD,
                    protocol_fee=HUGE,
                )
            )
    # a second liquidation of someone else, for filters and paging
    ev = Event(
        chain_id=CHAIN,
        block_number=110,
        block_hash=bhash(110),
        tx_hash=tx(110),
        log_index=0,
        contract_address=POOL,
        name="Liquidation",
        args={},
    )
    s.add(ev)
    s.flush()
    s.add(
        Transaction(
            chain_id=CHAIN,
            hash=tx(110),
            block_number=110,
            tx_index=0,
            from_address=ALICE,
            to_address=POOL,
        )
    )
    s.add(
        Liquidation(
            event_id=ev.id,
            chain_id=CHAIN,
            block_number=110,
            log_index=0,
            tx_hash=tx(110),
            liquidator=ALICE,
            borrower=CAROL,
            debt_asset=USDC,
            collateral_asset=WETH,
            repaid=1,
            debt_shares=1,
            seized=2,
            protocol_fee=0,
        )
    )

    s.add(
        IndexerCheckpoint(
            chain_id=CHAIN,
            name="main",
            last_block=LAST_BLOCK,
            last_block_hash=bhash(LAST_BLOCK),
            head_block=HEAD_BLOCK,
            reorgs=1,
            last_reorg_depth=3,
        )
    )
    s.flush()
    if indexed_at is not None:
        s.query(IndexerCheckpoint).update({"updated_at": indexed_at})
    s.add_all(
        [
            Job(kind="backfill", payload={}, status="queued"),
            Job(kind="backfill", payload={}, status="queued"),
            Job(
                kind="reconcile",
                payload={},
                status="failed",
                run_after=datetime.now(UTC) - timedelta(minutes=1),
            ),
            ReconciliationRun(
                chain_id=CHAIN, block_number=108, checked=4, mismatches=1, ok=False, details=[]
            ),
            ReconciliationRun(
                chain_id=CHAIN, block_number=110, checked=5, mismatches=0, ok=True, details=[]
            ),
        ]
    )
