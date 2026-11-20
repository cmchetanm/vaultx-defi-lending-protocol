from pydantic_settings import BaseSettings, SettingsConfigDict


class DatabaseSettings(BaseSettings):
    """Read from the environment (see .env.example); defaults match local Docker Compose."""

    model_config = SettingsConfigDict(env_prefix="VAULTX_", extra="ignore")

    database_url: str = "postgresql+psycopg://vaultx:vaultx@localhost:5433/vaultx"
    db_pool_size: int = 5
    db_connect_timeout_s: int = 3
