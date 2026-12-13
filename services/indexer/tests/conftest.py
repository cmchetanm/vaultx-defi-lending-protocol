"""Integration fixtures: a real Anvil chain with the protocol deployed by script/Deploy.s.sol, and a
fresh, migrated Postgres database. Every test starts from the same post-deployment chain snapshot
and empty tables.

Needs: anvil and forge on PATH (make bootstrap) and the compose Postgres (make up). Without them the
integration tests are skipped, never faked.
"""

import os
import shutil
import socket
import subprocess
import time
from collections.abc import Iterator
from pathlib import Path

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import Engine, create_engine, text
from vaultx_indexer.config import Deployment, IndexerSettings
from vaultx_indexer.indexer import Indexer

from .protocol import Protocol

ROOT = Path(__file__).resolve().parents[3]
CONTRACTS = ROOT / "contracts"
ADMIN_URL = os.environ.get(
    "VAULTX_TEST_DATABASE_URL", "postgresql+psycopg://vaultx:vaultx@localhost:5433/vaultx"
)
TEST_DB = "vaultx_test_indexer"
SENDER = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"  # Anvil account #0 (public test mnemonic)


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _db_url(admin_url: str, db: str) -> str:
    return admin_url.rsplit("/", 1)[0] + "/" + db


@pytest.fixture(scope="session")
def anvil() -> Iterator[str]:
    if shutil.which("anvil") is None or shutil.which("forge") is None:
        pytest.skip("anvil/forge not installed (make bootstrap)")
    port = _free_port()
    proc = subprocess.Popen(  # noqa: S603
        ["anvil", "--port", str(port), "--chain-id", "31337", "--silent"],  # noqa: S607
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    url = f"http://127.0.0.1:{port}"
    for _ in range(100):
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.1).close()
            break
        except OSError:
            time.sleep(0.05)
    yield url
    proc.terminate()
    proc.wait(timeout=10)


@pytest.fixture(scope="session")
def deployment(anvil: str) -> Iterator[Deployment]:
    name = f"test-{anvil.rsplit(':', 1)[1]}.json"
    subprocess.run(  # noqa: S603
        [  # noqa: S607
            "forge", "script", "script/Deploy.s.sol", "--rpc-url", anvil, "--broadcast",
            "--unlocked", "--sender", SENDER, "--slow",
        ],
        cwd=CONTRACTS,
        env={**os.environ, "DEPLOYMENT_FILE": name},
        check=True,
        capture_output=True,
    )  # fmt: skip
    path = CONTRACTS / "deployments" / name
    yield Deployment.load(path)
    path.unlink(missing_ok=True)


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
    url = _db_url(ADMIN_URL, TEST_DB)
    cfg = Config(str(ROOT / "packages/vaultx-db/alembic.ini"))
    os.environ["VAULTX_DATABASE_URL"] = url
    command.upgrade(cfg, "head")
    eng = create_engine(url)
    yield eng
    eng.dispose()


TABLES = (
    "reconciliation_runs, jobs, indexer_checkpoints, liquidations, position_events, positions, "
    "market_snapshots, markets, events, transactions, blocks, contracts, chains"
)


@pytest.fixture(scope="session")
def _baseline(anvil: str, deployment: Deployment) -> Protocol:
    return Protocol(anvil, deployment)


@pytest.fixture
def protocol(_baseline: Protocol, engine: Engine) -> Iterator[Protocol]:
    """The deployed protocol, reset to its post-deployment state, with empty index tables."""
    snap = _baseline.snapshot()
    with engine.begin() as c:
        c.execute(text(f"TRUNCATE {TABLES} RESTART IDENTITY CASCADE"))
    yield _baseline
    _baseline.revert(snap)


@pytest.fixture
def settings(anvil: str) -> IndexerSettings:
    return IndexerSettings(rpc_url=anvil, batch_blocks=7, snapshot_interval_blocks=5)


@pytest.fixture
def indexer(
    protocol: Protocol, settings: IndexerSettings, engine: Engine, deployment: Deployment
) -> Indexer:
    ix = Indexer(settings, engine, deployment=deployment)
    ix.bootstrap()
    return ix
