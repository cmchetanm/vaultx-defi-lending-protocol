"""indexer schema: chains, contracts, blocks, events, transactions, markets, snapshots, positions,
position events, liquidations, checkpoints, jobs, reconciliation runs (ADR-0011)

Revision ID: 0002
Revises: 0001
Create Date: 2026-12-11 14:23:32.751160
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "0002"
down_revision: str | None = "0001"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "chains",
        sa.Column("chain_id", sa.BigInteger(), autoincrement=False, nullable=False),
        sa.Column("name", sa.String(length=64), nullable=False),
        sa.Column("confirmations", sa.Integer(), nullable=False),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.PrimaryKeyConstraint("chain_id", name=op.f("pk_chains")),
    )
    op.create_table(
        "jobs",
        sa.Column("id", sa.BigInteger(), nullable=False),
        sa.Column("kind", sa.String(length=32), nullable=False),
        sa.Column("payload", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("status", sa.String(length=16), server_default="queued", nullable=False),
        sa.Column("attempts", sa.Integer(), server_default="0", nullable=False),
        sa.Column("max_attempts", sa.Integer(), server_default="5", nullable=False),
        sa.Column(
            "run_after", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False
        ),
        sa.Column("locked_by", sa.String(length=64), nullable=True),
        sa.Column("locked_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("last_error", sa.Text(), nullable=True),
        sa.Column("result", postgresql.JSONB(astext_type=sa.Text()), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.Column("finished_at", sa.DateTime(timezone=True), nullable=True),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_jobs")),
    )
    op.create_index("ix_jobs_ready", "jobs", ["status", "run_after"], unique=False)
    op.create_table(
        "positions",
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("user_address", sa.String(length=42), nullable=False),
        sa.Column("asset", sa.String(length=42), nullable=False),
        sa.Column("supply_shares", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("debt_shares", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("collateral", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("last_block", sa.BigInteger(), nullable=False),
        sa.PrimaryKeyConstraint("chain_id", "user_address", "asset", name=op.f("pk_positions")),
    )
    op.create_table(
        "reconciliation_runs",
        sa.Column("id", sa.BigInteger(), nullable=False),
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("block_number", sa.BigInteger(), nullable=False),
        sa.Column("checked", sa.Integer(), nullable=False),
        sa.Column("mismatches", sa.Integer(), nullable=False),
        sa.Column("ok", sa.Boolean(), nullable=False),
        sa.Column("details", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_reconciliation_runs")),
    )
    op.create_table(
        "blocks",
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("number", sa.BigInteger(), nullable=False),
        sa.Column("hash", sa.String(length=66), nullable=False),
        sa.Column("parent_hash", sa.String(length=66), nullable=False),
        sa.Column("timestamp", sa.BigInteger(), nullable=False),
        sa.Column(
            "indexed_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.ForeignKeyConstraint(
            ["chain_id"], ["chains.chain_id"], name=op.f("fk_blocks_chain_id_chains")
        ),
        sa.PrimaryKeyConstraint("chain_id", "number", name=op.f("pk_blocks")),
        sa.UniqueConstraint("chain_id", "hash", name=op.f("uq_blocks_chain_id")),
    )
    op.create_table(
        "contracts",
        sa.Column("id", sa.Integer(), nullable=False),
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("name", sa.String(length=64), nullable=False),
        sa.Column("address", sa.String(length=42), nullable=False),
        sa.Column("start_block", sa.BigInteger(), nullable=False),
        sa.Column("abi_version", sa.String(length=16), nullable=False),
        sa.ForeignKeyConstraint(
            ["chain_id"], ["chains.chain_id"], name=op.f("fk_contracts_chain_id_chains")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_contracts")),
        sa.UniqueConstraint("chain_id", "address", name=op.f("uq_contracts_chain_id")),
    )
    op.create_table(
        "indexer_checkpoints",
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("name", sa.String(length=64), nullable=False),
        sa.Column("last_block", sa.BigInteger(), nullable=False),
        sa.Column("last_block_hash", sa.String(length=66), nullable=True),
        sa.Column("head_block", sa.BigInteger(), nullable=True),
        sa.Column("reorgs", sa.Integer(), server_default="0", nullable=False),
        sa.Column("last_reorg_depth", sa.Integer(), nullable=True),
        sa.Column("last_reorg_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.ForeignKeyConstraint(
            ["chain_id"], ["chains.chain_id"], name=op.f("fk_indexer_checkpoints_chain_id_chains")
        ),
        sa.PrimaryKeyConstraint("chain_id", "name", name=op.f("pk_indexer_checkpoints")),
    )
    op.create_table(
        "markets",
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("asset", sa.String(length=42), nullable=False),
        sa.Column("symbol", sa.String(length=32), nullable=False),
        sa.Column("decimals", sa.Integer(), nullable=False),
        sa.Column("config", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("updated_block", sa.BigInteger(), nullable=False),
        sa.ForeignKeyConstraint(
            ["chain_id"], ["chains.chain_id"], name=op.f("fk_markets_chain_id_chains")
        ),
        sa.PrimaryKeyConstraint("chain_id", "asset", name=op.f("pk_markets")),
    )
    op.create_table(
        "events",
        sa.Column("id", sa.BigInteger(), nullable=False),
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("block_number", sa.BigInteger(), nullable=False),
        sa.Column("block_hash", sa.String(length=66), nullable=False),
        sa.Column("tx_hash", sa.String(length=66), nullable=False),
        sa.Column("log_index", sa.Integer(), nullable=False),
        sa.Column("contract_address", sa.String(length=42), nullable=False),
        sa.Column("name", sa.String(length=64), nullable=False),
        sa.Column("args", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.ForeignKeyConstraint(
            ["chain_id", "block_number"],
            ["blocks.chain_id", "blocks.number"],
            name=op.f("fk_events_chain_id_blocks"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_events")),
        sa.UniqueConstraint("chain_id", "tx_hash", "log_index", name="uq_events_identity"),
    )
    op.create_index(
        "ix_events_block", "events", ["chain_id", "block_number", "log_index"], unique=False
    )
    op.create_table(
        "market_snapshots",
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("asset", sa.String(length=42), nullable=False),
        sa.Column("block_number", sa.BigInteger(), nullable=False),
        sa.Column("block_timestamp", sa.BigInteger(), nullable=False),
        sa.Column("total_supply_shares", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("supply_index", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("total_debt_shares", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("borrow_index", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("cash", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("reserves", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("total_collateral", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("utilization_ray", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("borrow_rate_ray", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("supply_rate_ray", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("price_wad", sa.Numeric(precision=78, scale=0), nullable=True),
        sa.ForeignKeyConstraint(
            ["chain_id", "block_number"],
            ["blocks.chain_id", "blocks.number"],
            name=op.f("fk_market_snapshots_chain_id_blocks"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint(
            "chain_id", "asset", "block_number", name=op.f("pk_market_snapshots")
        ),
    )
    op.create_table(
        "transactions",
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("hash", sa.String(length=66), nullable=False),
        sa.Column("block_number", sa.BigInteger(), nullable=False),
        sa.Column("tx_index", sa.Integer(), nullable=False),
        sa.Column("from_address", sa.String(length=42), nullable=False),
        sa.Column("to_address", sa.String(length=42), nullable=True),
        sa.ForeignKeyConstraint(
            ["chain_id", "block_number"],
            ["blocks.chain_id", "blocks.number"],
            name=op.f("fk_transactions_chain_id_blocks"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("chain_id", "hash", name=op.f("pk_transactions")),
    )
    op.create_table(
        "liquidations",
        sa.Column("event_id", sa.BigInteger(), nullable=False),
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("block_number", sa.BigInteger(), nullable=False),
        sa.Column("log_index", sa.Integer(), nullable=False),
        sa.Column("tx_hash", sa.String(length=66), nullable=False),
        sa.Column("liquidator", sa.String(length=42), nullable=False),
        sa.Column("borrower", sa.String(length=42), nullable=False),
        sa.Column("debt_asset", sa.String(length=42), nullable=False),
        sa.Column("collateral_asset", sa.String(length=42), nullable=False),
        sa.Column("repaid", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("debt_shares", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("seized", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("protocol_fee", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.ForeignKeyConstraint(
            ["event_id"],
            ["events.id"],
            name=op.f("fk_liquidations_event_id_events"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("event_id", name=op.f("pk_liquidations")),
    )
    op.create_index(
        "ix_liquidations_block",
        "liquidations",
        ["chain_id", "block_number", "log_index"],
        unique=False,
    )
    op.create_index(op.f("ix_liquidations_borrower"), "liquidations", ["borrower"], unique=False)
    op.create_table(
        "position_events",
        sa.Column("event_id", sa.BigInteger(), nullable=False),
        sa.Column("leg", sa.Integer(), autoincrement=False, nullable=False),
        sa.Column("chain_id", sa.BigInteger(), nullable=False),
        sa.Column("user_address", sa.String(length=42), nullable=False),
        sa.Column("asset", sa.String(length=42), nullable=False),
        sa.Column("block_number", sa.BigInteger(), nullable=False),
        sa.Column("log_index", sa.Integer(), nullable=False),
        sa.Column("tx_hash", sa.String(length=66), nullable=False),
        sa.Column("kind", sa.String(length=32), nullable=False),
        sa.Column("amount", sa.Numeric(precision=78, scale=0), nullable=False),
        sa.Column("supply_shares_delta", sa.Numeric(precision=79, scale=0), nullable=False),
        sa.Column("debt_shares_delta", sa.Numeric(precision=79, scale=0), nullable=False),
        sa.Column("collateral_delta", sa.Numeric(precision=79, scale=0), nullable=False),
        sa.ForeignKeyConstraint(
            ["event_id"],
            ["events.id"],
            name=op.f("fk_position_events_event_id_events"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("event_id", "leg", name=op.f("pk_position_events")),
    )
    op.create_index(
        "ix_position_events_user",
        "position_events",
        ["chain_id", "user_address", "block_number"],
        unique=False,
    )


def downgrade() -> None:
    op.drop_index("ix_position_events_user", table_name="position_events")
    op.drop_table("position_events")
    op.drop_index(op.f("ix_liquidations_borrower"), table_name="liquidations")
    op.drop_index("ix_liquidations_block", table_name="liquidations")
    op.drop_table("liquidations")
    op.drop_table("transactions")
    op.drop_table("market_snapshots")
    op.drop_index("ix_events_block", table_name="events")
    op.drop_table("events")
    op.drop_table("markets")
    op.drop_table("indexer_checkpoints")
    op.drop_table("contracts")
    op.drop_table("blocks")
    op.drop_table("reconciliation_runs")
    op.drop_table("positions")
    op.drop_index("ix_jobs_ready", table_name="jobs")
    op.drop_table("jobs")
    op.drop_table("chains")
