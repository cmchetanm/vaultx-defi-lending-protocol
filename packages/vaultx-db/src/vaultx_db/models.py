"""ORM models for the indexer, worker and API.

Design (ADR-0011):
- Raw facts: `blocks` (number, hash, parent hash) and `events` keyed by
  (chain_id, tx_hash, log_index).
- Derived rows (`transactions`, `events`, `position_events`, `liquidations`,
  `market_snapshots`) cascade from `blocks`, so rolling back a reorg is one DELETE of the
  blocks above the common ancestor.
- `positions` is a projection: always equal to the per-(user, asset) sum of
  `position_events` deltas, so it can be recomputed exactly for any key after a rollback
  or a backfill.
- uint256 values are NUMERIC(78, 0); signed deltas NUMERIC(79, 0). Addresses are lowercase.
"""

from datetime import datetime
from decimal import Decimal
from typing import Any

from sqlalchemy import (
    BigInteger,
    Boolean,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    Integer,
    MetaData,
    Numeric,
    String,
    Text,
    UniqueConstraint,
    func,
)
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column

NAMING_CONVENTION = {
    "ix": "ix_%(column_0_label)s",
    "uq": "uq_%(table_name)s_%(column_0_name)s",
    "ck": "ck_%(table_name)s_%(constraint_name)s",
    "fk": "fk_%(table_name)s_%(column_0_name)s_%(referred_table_name)s",
    "pk": "pk_%(table_name)s",
}

U256 = Numeric(78, 0)
I256 = Numeric(79, 0)
ADDR = String(42)
HASH = String(66)


class Base(DeclarativeBase):
    metadata = MetaData(naming_convention=NAMING_CONVENTION)


def _now() -> Any:
    return mapped_column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class Chain(Base):
    __tablename__ = "chains"
    chain_id: Mapped[int] = mapped_column(BigInteger, primary_key=True, autoincrement=False)
    name: Mapped[str] = mapped_column(String(64))
    confirmations: Mapped[int] = mapped_column(Integer)
    created_at: Mapped[datetime] = _now()


class Contract(Base):
    __tablename__ = "contracts"
    __table_args__ = (UniqueConstraint("chain_id", "address"),)
    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    chain_id: Mapped[int] = mapped_column(ForeignKey("chains.chain_id"))
    name: Mapped[str] = mapped_column(String(64))
    address: Mapped[str] = mapped_column(ADDR)
    start_block: Mapped[int] = mapped_column(BigInteger)
    abi_version: Mapped[str] = mapped_column(String(16))


class Block(Base):
    __tablename__ = "blocks"
    __table_args__ = (UniqueConstraint("chain_id", "hash"),)
    chain_id: Mapped[int] = mapped_column(ForeignKey("chains.chain_id"), primary_key=True)
    number: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    hash: Mapped[str] = mapped_column(HASH)
    parent_hash: Mapped[str] = mapped_column(HASH)
    timestamp: Mapped[int] = mapped_column(BigInteger)
    indexed_at: Mapped[datetime] = _now()


def _block_fk() -> ForeignKeyConstraint:
    return ForeignKeyConstraint(
        ["chain_id", "block_number"], ["blocks.chain_id", "blocks.number"], ondelete="CASCADE"
    )


class Transaction(Base):
    __tablename__ = "transactions"
    __table_args__ = (_block_fk(),)
    chain_id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    hash: Mapped[str] = mapped_column(HASH, primary_key=True)
    block_number: Mapped[int] = mapped_column(BigInteger)
    tx_index: Mapped[int] = mapped_column(Integer)
    from_address: Mapped[str] = mapped_column(ADDR)
    to_address: Mapped[str | None] = mapped_column(ADDR)


class Event(Base):
    __tablename__ = "events"
    __table_args__ = (
        UniqueConstraint("chain_id", "tx_hash", "log_index", name="uq_events_identity"),
        _block_fk(),
        Index("ix_events_block", "chain_id", "block_number", "log_index"),
    )
    id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    chain_id: Mapped[int] = mapped_column(BigInteger)
    block_number: Mapped[int] = mapped_column(BigInteger)
    block_hash: Mapped[str] = mapped_column(HASH)
    tx_hash: Mapped[str] = mapped_column(HASH)
    log_index: Mapped[int] = mapped_column(Integer)
    contract_address: Mapped[str] = mapped_column(ADDR)
    name: Mapped[str] = mapped_column(String(64))
    args: Mapped[dict[str, Any]] = mapped_column(JSONB)


class Market(Base):
    __tablename__ = "markets"
    chain_id: Mapped[int] = mapped_column(ForeignKey("chains.chain_id"), primary_key=True)
    asset: Mapped[str] = mapped_column(ADDR, primary_key=True)
    symbol: Mapped[str] = mapped_column(String(32))
    decimals: Mapped[int] = mapped_column(Integer)
    config: Mapped[dict[str, Any]] = mapped_column(JSONB)
    updated_block: Mapped[int] = mapped_column(BigInteger)


class MarketSnapshot(Base):
    """Market state read from `previewMarket` (and the oracle price) as of a block."""

    __tablename__ = "market_snapshots"
    __table_args__ = (_block_fk(),)
    chain_id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    asset: Mapped[str] = mapped_column(ADDR, primary_key=True)
    block_number: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    block_timestamp: Mapped[int] = mapped_column(BigInteger)
    total_supply_shares: Mapped[Decimal] = mapped_column(U256)
    supply_index: Mapped[Decimal] = mapped_column(U256)
    total_debt_shares: Mapped[Decimal] = mapped_column(U256)
    borrow_index: Mapped[Decimal] = mapped_column(U256)
    cash: Mapped[Decimal] = mapped_column(U256)
    reserves: Mapped[Decimal] = mapped_column(U256)
    total_collateral: Mapped[Decimal] = mapped_column(U256)
    # per-second rates and utilization (RAY) from the market's IRM at this block (informational)
    utilization_ray: Mapped[Decimal] = mapped_column(U256)
    borrow_rate_ray: Mapped[Decimal] = mapped_column(U256)
    supply_rate_ray: Mapped[Decimal] = mapped_column(U256)
    # null when the oracle rejected the feed at that block
    price_wad: Mapped[Decimal | None] = mapped_column(U256)


class PositionEvent(Base):
    """One change to one (user, asset) position. A liquidation has two legs: debt and collateral."""

    __tablename__ = "position_events"
    __table_args__ = (Index("ix_position_events_user", "chain_id", "user_address", "block_number"),)
    event_id: Mapped[int] = mapped_column(
        ForeignKey("events.id", ondelete="CASCADE"), primary_key=True
    )
    leg: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=False)
    chain_id: Mapped[int] = mapped_column(BigInteger)
    user_address: Mapped[str] = mapped_column(ADDR)
    asset: Mapped[str] = mapped_column(ADDR)
    block_number: Mapped[int] = mapped_column(BigInteger)
    log_index: Mapped[int] = mapped_column(Integer)
    tx_hash: Mapped[str] = mapped_column(HASH)
    kind: Mapped[str] = mapped_column(String(32))
    amount: Mapped[Decimal] = mapped_column(U256)
    supply_shares_delta: Mapped[Decimal] = mapped_column(I256)
    debt_shares_delta: Mapped[Decimal] = mapped_column(I256)
    collateral_delta: Mapped[Decimal] = mapped_column(I256)


class Position(Base):
    """Projection: SUM of position_events deltas per (chain, user, asset)."""

    __tablename__ = "positions"
    chain_id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    user_address: Mapped[str] = mapped_column(ADDR, primary_key=True)
    asset: Mapped[str] = mapped_column(ADDR, primary_key=True)
    supply_shares: Mapped[Decimal] = mapped_column(U256)
    debt_shares: Mapped[Decimal] = mapped_column(U256)
    collateral: Mapped[Decimal] = mapped_column(U256)
    last_block: Mapped[int] = mapped_column(BigInteger)


class Liquidation(Base):
    __tablename__ = "liquidations"
    __table_args__ = (Index("ix_liquidations_block", "chain_id", "block_number", "log_index"),)
    event_id: Mapped[int] = mapped_column(
        ForeignKey("events.id", ondelete="CASCADE"), primary_key=True
    )
    chain_id: Mapped[int] = mapped_column(BigInteger)
    block_number: Mapped[int] = mapped_column(BigInteger)
    log_index: Mapped[int] = mapped_column(Integer)
    tx_hash: Mapped[str] = mapped_column(HASH)
    liquidator: Mapped[str] = mapped_column(ADDR)
    borrower: Mapped[str] = mapped_column(ADDR, index=True)
    debt_asset: Mapped[str] = mapped_column(ADDR)
    collateral_asset: Mapped[str] = mapped_column(ADDR)
    repaid: Mapped[Decimal] = mapped_column(U256)
    debt_shares: Mapped[Decimal] = mapped_column(U256)
    seized: Mapped[Decimal] = mapped_column(U256)
    protocol_fee: Mapped[Decimal] = mapped_column(U256)


class IndexerCheckpoint(Base):
    __tablename__ = "indexer_checkpoints"
    chain_id: Mapped[int] = mapped_column(ForeignKey("chains.chain_id"), primary_key=True)
    name: Mapped[str] = mapped_column(String(64), primary_key=True)
    last_block: Mapped[int] = mapped_column(BigInteger)
    last_block_hash: Mapped[str | None] = mapped_column(HASH)
    head_block: Mapped[int | None] = mapped_column(BigInteger)
    reorgs: Mapped[int] = mapped_column(Integer, server_default="0")
    last_reorg_depth: Mapped[int | None] = mapped_column(Integer)
    last_reorg_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )


class Job(Base):
    __tablename__ = "jobs"
    __table_args__ = (Index("ix_jobs_ready", "status", "run_after"),)
    id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    kind: Mapped[str] = mapped_column(String(32))
    payload: Mapped[dict[str, Any]] = mapped_column(JSONB)
    status: Mapped[str] = mapped_column(
        String(16), server_default="queued"
    )  # queued|running|done|failed
    attempts: Mapped[int] = mapped_column(Integer, server_default="0")
    max_attempts: Mapped[int] = mapped_column(Integer, server_default="5")
    run_after: Mapped[datetime] = _now()
    locked_by: Mapped[str | None] = mapped_column(String(64))
    locked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_error: Mapped[str | None] = mapped_column(Text)
    result: Mapped[dict[str, Any] | None] = mapped_column(JSONB)
    created_at: Mapped[datetime] = _now()
    finished_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class ReconciliationRun(Base):
    __tablename__ = "reconciliation_runs"
    id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    chain_id: Mapped[int] = mapped_column(BigInteger)
    block_number: Mapped[int] = mapped_column(BigInteger)
    checked: Mapped[int] = mapped_column(Integer)
    mismatches: Mapped[int] = mapped_column(Integer)
    ok: Mapped[bool] = mapped_column(Boolean)
    details: Mapped[list[Any]] = mapped_column(JSONB)
    created_at: Mapped[datetime] = _now()
