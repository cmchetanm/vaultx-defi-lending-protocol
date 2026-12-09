"""/api/v1 contract tests over the seeded database (seed.py). Expected numbers are hand-derived."""

from datetime import UTC, datetime, timedelta
from typing import Any

from fastapi.testclient import TestClient
from sqlalchemy import Engine, update
from sqlalchemy.orm import Session
from vaultx_db.models import IndexerCheckpoint

from .conftest import make_client
from .seed import ALICE, BOB, CAROL, HUGE, LAST_BLOCK, USDC, WBTC, WETH, seed, tx

UNKNOWN = "0x" + "99" * 20


def data(r: Any) -> Any:
    assert r.status_code == 200, r.text
    return r.json()["data"]


def pages(client: TestClient, url: str, limit: int) -> list[list[dict[str, Any]]]:
    out, cursor = [], None
    while True:
        r = client.get(url, params={"limit": limit, **({"cursor": cursor} if cursor else {})})
        body = r.json()
        out.append(body["data"])
        cursor = body["meta"]["nextCursor"]
        if cursor is None:
            return out


# ---------------------------------------------------------------------------- envelope and meta


def test_envelope_and_meta(client: TestClient):
    body = client.get("/api/v1/markets").json()
    assert set(body) == {"data", "meta"}
    meta = body["meta"]
    assert meta["chainId"] == 31337 and meta["blockNumber"] == LAST_BLOCK
    assert meta["headBlock"] == 112 and meta["stale"] is False
    assert datetime.fromisoformat(meta["indexedAt"]).tzinfo is not None


def test_stale_when_the_indexer_stops_checking_in(db: Engine):
    with Session(db) as s, s.begin():
        s.execute(
            update(IndexerCheckpoint).values(updated_at=datetime.now(UTC) - timedelta(hours=1))
        )
    assert make_client(db).get("/api/v1/markets").json()["meta"]["stale"] is True


def test_stale_when_the_indexer_lags_the_head(db: Engine):
    with Session(db) as s, s.begin():
        s.execute(update(IndexerCheckpoint).values(head_block=LAST_BLOCK + 11))
    assert make_client(db).get("/api/v1/markets").json()["meta"]["stale"] is True
    assert make_client(db, stale_blocks=11).get("/api/v1/markets").json()["meta"]["stale"] is False


def test_not_indexed_yet_is_503(empty_db: Engine):
    r = make_client(empty_db).get("/api/v1/markets")
    assert r.status_code == 503 and r.json()["error"]["code"] == "NOT_INDEXED"


def test_invalid_address_is_a_validation_error(client: TestClient):
    for url in (
        "/api/v1/positions/0x123",
        "/api/v1/health/alice",
        "/api/v1/markets/0xZZ" + "0" * 38,
    ):
        r = client.get(url)
        assert r.status_code == 422 and r.json()["error"]["code"] == "VALIDATION_ERROR", url
    r = client.get("/api/v1/transactions/0x1234")
    assert r.status_code == 422


# ---------------------------------------------------------------------------- markets


def test_markets_derive_assets_with_contract_rounding(client: TestClient):
    markets = {m["symbol"]: m for m in data(client.get("/api/v1/markets"))}
    assert set(markets) == {"USDC", "WETH", "WBTC"}
    usdc = markets["USDC"]
    assert usdc["id"] == USDC and usdc["decimals"] == 6
    assert usdc["config"]["ltvBps"] == 8000 and usdc["config"]["supplyCap"] == str(HUGE)
    st = usdc["state"]
    assert st["blockNumber"] == 110, "latest snapshot, not the older one"
    assert st["totalSupplyAssets"] == "2200000000"  # 2e9 shares * 1.1 index, rounded down
    assert st["totalDebtAssets"] == "15000000001"  # 1.5e10 shares * (1 + 1e-27), rounded UP
    assert st["cash"] == str(HUGE), "uint256 values survive as strings"
    assert st["borrowAprBps"] == 499 and st["supplyAprBps"] == 166
    assert markets["WBTC"]["state"]["priceWad"] is None


def test_market_detail_and_history(client: TestClient):
    m = data(client.get(f"/api/v1/markets/{USDC.upper().replace('0X', '0x')}"))
    assert m["asset"] == USDC, "addresses are case-insensitive and returned lowercase"
    assert [h["blockNumber"] for h in m["history"]] == [110, 105]
    assert data(client.get(f"/api/v1/markets/{USDC}", params={"history": 0}))["history"] == []
    r = client.get(f"/api/v1/markets/{UNKNOWN}")
    assert r.status_code == 404 and r.json()["error"]["code"] == "NOT_FOUND"
    assert client.get(f"/api/v1/markets/{USDC}", params={"history": 501}).status_code == 422


# ---------------------------------------------------------------------------- positions


def test_positions(client: TestClient):
    d = data(client.get(f"/api/v1/positions/{BOB}"))
    by = {p["symbol"]: p for p in d["positions"]}
    assert by["USDC"]["supplyAssets"] == "1100000000" and by["USDC"]["valuedAtBlock"] == 110
    assert by["USDC"]["debtAssets"] == "2", "1 debt share at index 1+1e-27 rounds up to 2"
    assert by["WBTC"]["collateral"] == "100000000"
    assert data(client.get(f"/api/v1/positions/{UNKNOWN}"))["positions"] == []


def test_position_history_pages_newest_first_without_gaps(client: TestClient):
    got = pages(client, f"/api/v1/positions/{ALICE}/history", limit=2)
    assert [len(p) for p in got] == [2, 2, 2]
    flat = [row for page in got for row in page]
    keys = [(r["blockNumber"], r["logIndex"], r["leg"]) for r in flat]
    assert keys == [(109, 3, 1), (109, 3, 0), (106, 2, 0), (104, 0, 0), (102, 1, 0), (101, 0, 0)]
    assert flat[0]["kind"] == "liquidated_collateral" and flat[0]["collateralDelta"] == str(
        -(10**18)
    )
    assert flat[0]["blockTimestamp"] == 1_700_000_000 + 12 * 109
    only_weth = data(client.get(f"/api/v1/positions/{ALICE}/history", params={"asset": WETH}))
    assert {r["asset"] for r in only_weth} == {WETH} and len(only_weth) == 2


def test_malformed_cursor_is_rejected(client: TestClient):
    for bad in ("not-base64!", "WzEsMl0", "WyJhIiwxLDJd"):  # garbage, [1,2] (arity), ["a",1,2]
        r = client.get(f"/api/v1/positions/{ALICE}/history", params={"cursor": bad})
        assert r.status_code == 400 and r.json()["error"]["code"] == "INVALID_CURSOR", bad
    assert client.get(f"/api/v1/positions/{ALICE}/history", params={"limit": 0}).status_code == 422
    assert (
        client.get(f"/api/v1/positions/{ALICE}/history", params={"limit": 201}).status_code == 422
    )


# ---------------------------------------------------------------------------- health


def test_health_matches_hand_computed_healthlib(client: TestClient):
    h = data(client.get(f"/api/v1/health/{ALICE}"))
    # 10 WETH @ $2000 = $20,000; LTV 75% -> $15,000; LT 80% -> $16,000
    # debt 15,000.000001 USDC (rounded up) @ $1 -> $15,000.000001
    assert h["collateralValueWad"] == str(20_000 * 10**18)
    assert h["borrowLimitWad"] == str(15_000 * 10**18)
    assert h["liqAdjustedCollateralWad"] == str(16_000 * 10**18)
    assert h["debtValueWad"] == "15000000001000000000000"
    assert h["healthFactorWad"] == "1066666666595555555"  # floor(16000 / 15000.000001 * 1e18)
    assert h["status"] == "healthy" and h["estimate"] is True and h["valuedAtBlock"] == 110


def test_health_without_a_price_is_not_guessed(client: TestClient):
    h = data(client.get(f"/api/v1/health/{BOB}"))
    assert h["status"] == "price_unavailable" and h["missingPrices"] == [WBTC]
    assert h["healthFactorWad"] is None and h["debtValueWad"] is None


def test_health_without_debt(client: TestClient):
    h = data(client.get(f"/api/v1/health/{CAROL}"))
    assert h["status"] == "no_debt" and h["healthFactorWad"] is None


# ---------------------------------------------------------------------------- liquidations, txs


def test_liquidations_filter_and_page(client: TestClient):
    got = pages(client, "/api/v1/liquidations", limit=1)
    assert [p[0]["borrower"] for p in got] == [CAROL, ALICE]
    alice = data(client.get("/api/v1/liquidations", params={"borrower": ALICE}))
    assert len(alice) == 1 and alice[0]["liquidator"] == BOB
    assert alice[0]["protocolFee"] == str(HUGE) and alice[0]["debtShares"] == "500000000"
    assert data(client.get("/api/v1/liquidations", params={"liquidator": CAROL})) == []
    assert client.get("/api/v1/liquidations", params={"borrower": "bob"}).status_code == 422


def test_transaction(client: TestClient):
    t = data(client.get(f"/api/v1/transactions/{tx(109)}"))
    assert t["from"] == BOB and t["blockNumber"] == 109
    assert [e["name"] for e in t["events"]] == ["Liquidation"]
    assert t["confirmations"] == 112 - 109 + 1 and t["final"] is True
    t = data(client.get(f"/api/v1/transactions/{tx(110)}"))
    assert t["confirmations"] == 3 and t["final"] is True
    r = client.get(f"/api/v1/transactions/{tx(999)}")
    assert r.status_code == 404 and r.json()["error"]["code"] == "NOT_FOUND"


def test_transaction_finality_follows_required_confirmations(db: Engine):
    with Session(db) as s, s.begin():
        s.execute(update(IndexerCheckpoint).values(head_block=110))
    t = data(make_client(db).get(f"/api/v1/transactions/{tx(110)}"))
    assert t["confirmations"] == 1 and t["final"] is False


def test_indexer_status(client: TestClient):
    st = data(client.get("/api/v1/indexer/status"))
    assert st["lastBlock"] == LAST_BLOCK and st["lagBlocks"] == 2 and st["finalizedBlock"] == 110
    assert st["reorgs"] == 1 and st["lastReorgDepth"] == 3
    assert st["lastReconciliation"]["blockNumber"] == 110 and st["lastReconciliation"]["ok"]
    assert st["jobs"] == {"queued": 2, "running": 0, "done": 0, "failed": 1}


# ---------------------------------------------------------------------------- rate limit


def test_rate_limit_per_client(db: Engine):
    client = make_client(db, rate_limit_per_minute=3)
    codes = [client.get("/api/v1/markets").status_code for _ in range(4)]
    assert codes == [200, 200, 200, 429]
    r = client.get("/api/v1/indexer/status", headers={"X-Request-ID": "rl-1"})
    assert r.status_code == 429 and int(r.headers["Retry-After"]) >= 1
    assert r.json()["error"] == {
        "code": "RATE_LIMITED",
        "message": "too many requests",
        "requestId": "rl-1",
    }
    assert client.get("/healthz").status_code == 200, "probes are never limited"


def test_forwarded_for_is_ignored_unless_trusted(db: Engine):
    spoof = make_client(db, rate_limit_per_minute=1)
    assert spoof.get("/api/v1/markets", headers={"X-Forwarded-For": "1.1.1.1"}).status_code == 200
    assert spoof.get("/api/v1/markets", headers={"X-Forwarded-For": "2.2.2.2"}).status_code == 429
    proxied = make_client(db, rate_limit_per_minute=1, trust_forwarded_for=True)
    assert proxied.get("/api/v1/markets", headers={"X-Forwarded-For": "1.1.1.1"}).status_code == 200
    assert proxied.get("/api/v1/markets", headers={"X-Forwarded-For": "2.2.2.2"}).status_code == 200


def test_seed_is_reusable(empty_db: Engine):
    # guards the fixture itself: a different indexed_at lands in meta
    at = datetime(2026, 1, 1, tzinfo=UTC)
    with Session(empty_db) as s, s.begin():
        seed(s, indexed_at=at)
    meta = make_client(empty_db).get("/api/v1/markets").json()["meta"]
    assert datetime.fromisoformat(meta["indexedAt"]) == at and meta["stale"] is True


def test_cors_is_off_by_default_and_exact_when_configured(db: Engine):
    origin = {"Origin": "https://app.example"}
    r = make_client(db).get("/api/v1/markets", headers=origin)
    assert "access-control-allow-origin" not in r.headers
    client = make_client(db, cors_origins="https://app.example, http://localhost:5173")
    r = client.get("/api/v1/markets", headers=origin)
    assert r.headers["access-control-allow-origin"] == "https://app.example"
    r = client.get("/api/v1/markets", headers={"Origin": "https://evil.example"})
    assert "access-control-allow-origin" not in r.headers
    pre = client.options(
        "/api/v1/markets",
        headers={**origin, "Access-Control-Request-Method": "POST"},
    )
    assert pre.status_code == 400, "only GET is allowed cross-origin"
