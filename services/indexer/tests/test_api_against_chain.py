"""End to end: chain -> indexer -> Postgres -> API, compared with the contracts' own views."""

from fastapi.testclient import TestClient
from sqlalchemy import Engine
from vaultx_api.main import create_app
from vaultx_api.settings import ApiSettings
from vaultx_indexer.indexer import Indexer

from .protocol import Protocol
from .test_indexer_integration import activity


def test_api_matches_contract_views_at_the_valued_block(
    indexer: Indexer, protocol: Protocol, engine: Engine
):
    activity(protocol)
    indexer.run_until_caught_up()
    api = TestClient(create_app(engine, ApiSettings(rate_limit_per_minute=0)))

    status = api.get("/api/v1/indexer/status").json()
    assert status["data"]["lastBlock"] == protocol.head()
    assert status["meta"]["stale"] is False

    checked_debt = False
    for user in (protocol.alice, protocol.bob, protocol.carol):
        h = api.get(f"/api/v1/health/{user}").json()["data"]
        if h["status"] == "no_debt" and h["valuedAtBlock"] is None:
            continue  # supplier only: nothing priced
        block = h["valuedAtBlock"]
        coll, limit, liq, debt = protocol.account_health(user, block)
        assert (
            h["collateralValueWad"],
            h["borrowLimitWad"],
            h["liqAdjustedCollateralWad"],
            h["debtValueWad"],
        ) == (str(coll), str(limit), str(liq), str(debt)), user
        if debt:
            checked_debt = True
            onchain_hf = protocol.pool.functions.healthFactor(user).call(block_identifier=block)
            assert h["healthFactorWad"] == str(onchain_hf)
            assert (h["status"] == "liquidatable") == (liq < debt)
        for p in api.get(f"/api/v1/positions/{user}").json()["data"]["positions"]:
            sym = p["symbol"]
            assert (int(p["supplyShares"]), int(p["debtShares"]), int(p["collateral"])) == (
                protocol.position(user, sym, block)
            )
    assert checked_debt, "no borrower was compared"

    liqs = api.get("/api/v1/liquidations").json()["data"]
    assert len(liqs) == 1 and liqs[0]["borrower"] == protocol.alice.lower()
    tx = api.get(f"/api/v1/transactions/{liqs[0]['txHash']}").json()["data"]
    assert "Liquidation" in [e["name"] for e in tx["events"]]
    assert tx["from"] == protocol.liquidator.lower()
