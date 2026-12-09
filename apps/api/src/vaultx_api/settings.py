from pydantic_settings import BaseSettings, SettingsConfigDict


class ApiSettings(BaseSettings):
    """Read from VAULTX_API_* environment variables."""

    model_config = SettingsConfigDict(env_prefix="VAULTX_API_", extra="ignore")

    # chain to serve; None = the only chain the indexer has bootstrapped
    chain_id: int | None = None
    # data is flagged stale when the indexer is this far behind the head it last saw...
    stale_blocks: int = 10
    # ...or has not checked in (indexer heartbeat) for this long
    stale_seconds: int = 60
    # per-client-IP request budget for /api/v1 (token bucket); 0 disables
    rate_limit_per_minute: int = 120
    # browser origins allowed to read cross-origin (comma-separated); empty = same-origin only
    cors_origins: str = ""
    # trust the first X-Forwarded-For hop for the client IP (only behind a proxy you control)
    trust_forwarded_for: bool = False
