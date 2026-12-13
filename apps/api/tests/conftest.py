"""API contract tests run against a freshly migrated database seeded with known rows.

The database is created next to the one VAULTX_TEST_DATABASE_URL names (default: the Compose
Postgres). Tests that need it are skipped when Postgres is unreachable.
"""

import os
from collections.abc import Iterator
from pathlib import Path

import pytest
from alembic import command
from alembic.config import Config
from alembic.script import ScriptDirectory
from fastapi.testclient import TestClient
from sqlalchemy import Engine, create_engine, text
from sqlalchemy.orm import Session
from vaultx_api.main import create_app
from vaultx_api.settings import ApiSettings

from .seed import seed

ROOT = Path(__file__).resolve().parents[3]
ADMIN_URL = os.environ.get(
    "VAULTX_TEST_DATABASE_URL", "postgresql+psycopg://vaultx:vaultx@localhost:5433/vaultx"
)
TEST_DB = "vaultx_test_api"
ALEMBIC = Config(str(ROOT / "packages/vaultx-db/alembic.ini"))

TABLES = (
    "reconciliation_runs, jobs, indexer_checkpoints, liquidations, position_events, positions, "
    "market_snapshots, markets, events, transactions, blocks, contracts, chains"
)


def schema_head() -> str:
    head = ScriptDirectory.from_config(ALEMBIC).get_current_head()
    assert head is not None
    return head


@pytest.fixture(scope="session")
def engine() -> Iterator[Engine]:
    admin = create_engine(ADMIN_URL, isolation_level="AUTOCOMMIT")
    try:
        with admin.connect() as c:
            c.execute(text(f"DROP DATABASE IF EXISTS {TEST_DB} WITH (FORCE)"))
            c.execute(text(f"CREATE DATABASE {TEST_DB}"))
    except Exception as exc:  # noqa: BLE001
        reason = f"Postgres not reachable at the test URL (make up, .env): {type(exc).__name__}"
        if os.environ.get("VAULTX_REQUIRE_DB") == "1":
            pytest.fail(reason, pytrace=False)  # make, CI: skipped DB tests must not pass
        pytest.skip(reason)
    finally:
        admin.dispose()
    url = ADMIN_URL.rsplit("/", 1)[0] + "/" + TEST_DB
    previous = os.environ.get("VAULTX_DATABASE_URL")
    os.environ["VAULTX_DATABASE_URL"] = url
    try:
        command.upgrade(ALEMBIC, "head")
    finally:
        if previous is None:
            os.environ.pop("VAULTX_DATABASE_URL")
        else:
            os.environ["VAULTX_DATABASE_URL"] = previous
    eng = create_engine(url)
    yield eng
    eng.dispose()


@pytest.fixture
def empty_db(engine: Engine) -> Engine:
    with engine.begin() as c:
        c.execute(text(f"TRUNCATE {TABLES} RESTART IDENTITY CASCADE"))
    return engine


@pytest.fixture
def db(empty_db: Engine) -> Engine:
    with Session(empty_db) as s, s.begin():
        seed(s)
    return empty_db


def make_client(engine: Engine, **settings: object) -> TestClient:
    return TestClient(create_app(engine, ApiSettings(**{"rate_limit_per_minute": 0, **settings})))


@pytest.fixture
def client(db: Engine) -> TestClient:
    return make_client(db)
