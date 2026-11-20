from sqlalchemy import Engine, create_engine
from sqlalchemy.orm import Session, sessionmaker

from .settings import DatabaseSettings


def make_engine(settings: DatabaseSettings | None = None) -> Engine:
    s = settings or DatabaseSettings()
    return create_engine(
        s.database_url,
        pool_size=s.db_pool_size,
        pool_pre_ping=True,
        connect_args={"connect_timeout": s.db_connect_timeout_s},
    )


def make_session_factory(engine: Engine) -> sessionmaker[Session]:
    return sessionmaker(engine, expire_on_commit=False)
