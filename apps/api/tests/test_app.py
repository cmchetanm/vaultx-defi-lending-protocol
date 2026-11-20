import os

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from vaultx_api.main import create_app


@pytest.fixture
def offline_client() -> TestClient:
    # points at a port nothing listens on: the DB is "down"
    engine = create_engine(
        "postgresql+psycopg://x:x@127.0.0.1:1/x", connect_args={"connect_timeout": 1}
    )
    return TestClient(create_app(engine))


def test_healthz_does_not_need_db(offline_client: TestClient) -> None:
    r = offline_client.get("/healthz")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_request_id_is_generated_and_echoed(offline_client: TestClient) -> None:
    r = offline_client.get("/healthz")
    assert len(r.headers["X-Request-ID"]) == 36
    r = offline_client.get("/healthz", headers={"X-Request-ID": "abc-123"})
    assert r.headers["X-Request-ID"] == "abc-123"
    r = offline_client.get("/healthz", headers={"X-Request-ID": "x" * 65})
    assert r.headers["X-Request-ID"] != "x" * 65


def test_error_envelope(offline_client: TestClient) -> None:
    r = offline_client.get("/nope", headers={"X-Request-ID": "rid-1"})
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "NOT_FOUND"
    assert r.json()["error"]["requestId"] == "rid-1"


def test_readyz_reports_503_when_db_down(offline_client: TestClient) -> None:
    r = offline_client.get("/readyz")
    assert r.status_code == 503
    assert r.json()["error"]["code"] == "NOT_READY"


def test_metrics_exposed(offline_client: TestClient) -> None:
    offline_client.get("/healthz")
    body = offline_client.get("/metrics").text
    assert "vaultx_api_requests_total" in body


@pytest.mark.skipif("VAULTX_TEST_DATABASE_URL" not in os.environ, reason="needs Postgres")
def test_readyz_ok_against_migrated_db() -> None:
    engine = create_engine(os.environ["VAULTX_TEST_DATABASE_URL"])
    r = TestClient(create_app(engine)).get("/readyz")
    assert r.status_code == 200
    assert r.json() == {"status": "ready", "schemaVersion": "0001"}
