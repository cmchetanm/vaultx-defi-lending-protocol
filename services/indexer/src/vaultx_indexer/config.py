"""Indexer settings and the deployment manifest (contracts/deployments/<chainId>.json)."""

import json
from dataclasses import dataclass
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict


class IndexerSettings(BaseSettings):
    """Read from VAULTX_* environment variables; defaults suit the local Anvil + Compose stack."""

    model_config = SettingsConfigDict(env_prefix="VAULTX_", extra="ignore")

    rpc_url: str = "http://127.0.0.1:8545"
    deployment_manifest: Path = Path("contracts/deployments/31337.json")
    # blocks at or below head - confirmations count as final; newer blocks are indexed but may be
    # rolled back on a reorg. 0 locally, 12 or more on Sepolia.
    confirmations: int = 0
    # deepest reorg the indexer repairs by itself; anything deeper stops it for manual intervention
    max_reorg_depth: int = 64
    batch_blocks: int = 500
    poll_interval_s: float = 2.0
    snapshot_interval_blocks: int = 50
    rpc_timeout_s: float = 10.0
    metrics_port: int = 9101  # the worker serves on metrics_port + 1
    metrics_addr: str = "127.0.0.1"  # 0.0.0.0 inside a container (see infra/docker-compose.yml)
    worker_id: str = "worker-1"
    # the worker enqueues a reconciliation this often (seconds); 0 = only when enqueued by hand
    reconcile_interval_s: float = 0.0


@dataclass(frozen=True)
class AssetInfo:
    symbol: str
    token: str
    feed: str
    decimals: int


@dataclass(frozen=True)
class Deployment:
    chain_id: int
    start_block: int
    lending_pool: str
    risk_manager: str
    oracle_adapter: str
    treasury: str
    abi_version: str
    assets: dict[str, AssetInfo]

    @staticmethod
    def load(path: Path) -> "Deployment":
        d = json.loads(path.read_text())
        assets = {
            sym: AssetInfo(sym, a["token"].lower(), a["feed"].lower(), int(a["decimals"]))
            for sym, a in d["assets"].items()
        }
        return Deployment(
            chain_id=int(d["chainId"]),
            start_block=int(d["startBlock"]),
            lending_pool=d["lendingPool"].lower(),
            risk_manager=d["riskManager"].lower(),
            oracle_adapter=d["oracleAdapter"].lower(),
            treasury=d["treasury"].lower(),
            abi_version=str(d.get("abiVersion", "1")),
            assets=assets,
        )

    def symbol_of(self, token: str) -> str:
        for a in self.assets.values():
            if a.token == token.lower():
                return a.symbol
        return token.lower()[:10]
