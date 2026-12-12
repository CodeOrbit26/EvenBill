"""Add Historical CSV Import Provenance & Audited Balance Adjustment Tables

Revision ID: 0012_historical_csv_imports
Revises: 0011_performance_indexes
Create Date: 2026-12-12 15:00:00.000000

Adds:
- historical_import_batches (deterministic batch idempotency + reconciliation snapshot)
- historical_import_rows (deterministic source-row keys + entity provenance)
- historical_balance_adjustments + historical_balance_entries (exact signed net delta records
  when historical CSV rows cannot unambiguously resolve original multi-payer/split structure)
- expenses.import_batch_id / expenses.reconstruction_mode
- settlements.import_batch_id / settlements.reconstruction_mode
- Fail-closed PostgreSQL RLS and direct client write revocation
"""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


revision = "0012_historical_csv_imports"
down_revision = "0011_performance_indexes"
branch_labels = None
depends_on = None


def _uid_type(is_pg: bool):
    return postgresql.UUID(as_uuid=False) if is_pg else sa.String(36)


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    uid = _uid_type(is_pg)
    inspector = sa.inspect(bind)

    if not inspector.has_table("historical_import_batches"):
        op.create_table(
            "historical_import_batches",
            sa.Column("id", uid, primary_key=True),
            sa.Column("group_id", uid, sa.ForeignKey("groups.id", ondelete="CASCADE"), nullable=False),
            sa.Column("created_by", uid, sa.ForeignKey("profiles.id"), nullable=False),
            sa.Column("source_provider", sa.String(length=32), nullable=False, server_default="SPLITWISE_CSV"),
            sa.Column("batch_key", sa.String(length=128), nullable=False),
            sa.Column("source_file_name", sa.String(length=255), nullable=True),
            sa.Column("source_file_sha256", sa.String(length=64), nullable=False),
            sa.Column("currency", sa.String(length=3), nullable=False),
            sa.Column("status", sa.String(length=32), nullable=False, server_default="COMPLETED"),
            sa.Column("total_rows_parsed", sa.Integer(), nullable=False),
            sa.Column("expense_rows_count", sa.Integer(), nullable=False),
            sa.Column("payment_rows_count", sa.Integer(), nullable=False),
            sa.Column("reconstructed_expense_count", sa.Integer(), nullable=False),
            sa.Column("adjustment_expense_count", sa.Integer(), nullable=False),
            sa.Column("imported_expense_amount", sa.Numeric(18, 4), nullable=False),
            sa.Column("imported_payment_amount", sa.Numeric(18, 4), nullable=False),
            sa.Column("date_start", sa.Date(), nullable=True),
            sa.Column("date_end", sa.Date(), nullable=True),
            sa.Column("member_mapping_json", sa.Text(), nullable=False),
            sa.Column("reconciliation_json", sa.Text(), nullable=False),
            sa.Column("error_message", sa.Text(), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("completed_at", sa.DateTime(timezone=True), nullable=True),
            sa.UniqueConstraint("group_id", "batch_key", name="uq_import_batch_group_key"),
        )
        op.create_index("ix_historical_import_batches_group_id", "historical_import_batches", ["group_id"])
        op.create_index("ix_historical_import_batches_created_by", "historical_import_batches", ["created_by"])
        op.create_index("ix_import_batches_group_created", "historical_import_batches", ["group_id", "created_at"])

    if not inspector.has_table("historical_import_rows"):
        op.create_table(
            "historical_import_rows",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "batch_id",
                uid,
                sa.ForeignKey("historical_import_batches.id", ondelete="CASCADE"),
                nullable=False,
            ),
            sa.Column("group_id", uid, sa.ForeignKey("groups.id", ondelete="CASCADE"), nullable=False),
            sa.Column("source_row_index", sa.Integer(), nullable=False),
            sa.Column("source_row_key", sa.String(length=128), nullable=False),
            sa.Column("row_kind", sa.String(length=32), nullable=False),
            sa.Column("reconstruction_mode", sa.String(length=48), nullable=False),
            sa.Column("target_entity_type", sa.String(length=32), nullable=False),
            sa.Column("target_entity_id", uid, nullable=False),
            sa.Column("transaction_date", sa.Date(), nullable=False),
            sa.Column("description", sa.String(length=255), nullable=False),
            sa.Column("category", sa.String(length=64), nullable=False),
            sa.Column("amount", sa.Numeric(18, 4), nullable=False),
            sa.Column("currency", sa.String(length=3), nullable=False),
            sa.Column("contributions_json", sa.Text(), nullable=False),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.UniqueConstraint("group_id", "source_row_key", name="uq_import_row_group_source_key"),
        )
        op.create_index("ix_historical_import_rows_batch_id", "historical_import_rows", ["batch_id"])
        op.create_index("ix_historical_import_rows_group_id", "historical_import_rows", ["group_id"])
        op.create_index("ix_historical_import_rows_target_entity_id", "historical_import_rows", ["target_entity_id"])
        op.create_index("ix_import_rows_batch_idx", "historical_import_rows", ["batch_id", "source_row_index"])

    if not inspector.has_table("historical_balance_adjustments"):
        op.create_table(
            "historical_balance_adjustments",
            sa.Column("id", uid, primary_key=True),
            sa.Column("idempotency_key", sa.String(length=128), nullable=True, unique=True),
            sa.Column(
                "batch_id",
                uid,
                sa.ForeignKey("historical_import_batches.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("group_id", uid, sa.ForeignKey("groups.id", ondelete="CASCADE"), nullable=False),
            sa.Column("created_by", uid, sa.ForeignKey("profiles.id"), nullable=False),
            sa.Column("description", sa.String(length=255), nullable=False),
            sa.Column("category", sa.String(length=64), nullable=False, server_default="GENERAL"),
            sa.Column("original_amount", sa.Numeric(18, 4), nullable=False),
            sa.Column("currency", sa.String(length=3), nullable=False),
            sa.Column("base_currency_amount", sa.Numeric(18, 4), nullable=False),
            sa.Column("exchange_rate", sa.Numeric(18, 8), nullable=False, server_default=sa.text("1.0")),
            sa.Column("adjustment_date", sa.Date(), nullable=False),
            sa.Column("source_provider", sa.String(length=32), nullable=False, server_default="SPLITWISE_CSV"),
            sa.Column("notes", sa.Text(), nullable=True),
            sa.Column("is_deleted", sa.Boolean(), nullable=False, server_default=sa.text("false")),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        )
        op.create_index("ix_historical_balance_adjustments_idempotency_key", "historical_balance_adjustments", ["idempotency_key"], unique=True)
        op.create_index("ix_historical_balance_adjustments_batch_id", "historical_balance_adjustments", ["batch_id"])
        op.create_index("ix_historical_balance_adjustments_group_id", "historical_balance_adjustments", ["group_id"])
        op.create_index("ix_historical_balance_adjustments_created_by", "historical_balance_adjustments", ["created_by"])
        op.create_index("ix_historical_balance_adjustments_is_deleted", "historical_balance_adjustments", ["is_deleted"])
        op.create_index(
            "ix_hist_adj_group_deleted_date",
            "historical_balance_adjustments",
            ["group_id", "is_deleted", "adjustment_date", "created_at"],
        )

    if not inspector.has_table("historical_balance_entries"):
        op.create_table(
            "historical_balance_entries",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "adjustment_id",
                uid,
                sa.ForeignKey("historical_balance_adjustments.id", ondelete="CASCADE"),
                nullable=False,
            ),
            sa.Column("user_id", uid, sa.ForeignKey("profiles.id"), nullable=False),
            sa.Column("net_amount", sa.Numeric(18, 4), nullable=False),
            sa.UniqueConstraint("adjustment_id", "user_id", name="uq_hist_adj_user"),
        )
        op.create_index("ix_historical_balance_entries_adjustment_id", "historical_balance_entries", ["adjustment_id"])
        op.create_index("ix_historical_balance_entries_user_id", "historical_balance_entries", ["user_id"])
        op.create_index("ix_hist_entries_user_adj", "historical_balance_entries", ["user_id", "adjustment_id"])

    expense_cols = {c["name"] for c in inspector.get_columns("expenses")}
    if "import_batch_id" not in expense_cols:
        if is_pg:
            op.add_column(
                "expenses",
                sa.Column(
                    "import_batch_id",
                    uid,
                    sa.ForeignKey("historical_import_batches.id", ondelete="SET NULL"),
                    nullable=True,
                ),
            )
        else:
            with op.batch_alter_table("expenses", schema=None) as batch_op:
                batch_op.add_column(sa.Column("import_batch_id", uid, nullable=True))
                batch_op.create_foreign_key(
                    "fk_expenses_import_batch_id",
                    "historical_import_batches",
                    ["import_batch_id"],
                    ["id"],
                    ondelete="SET NULL",
                )
        op.create_index("ix_expenses_import_batch_id", "expenses", ["import_batch_id"])
    if "reconstruction_mode" not in expense_cols:
        op.add_column("expenses", sa.Column("reconstruction_mode", sa.String(length=48), nullable=True))

    settlement_cols = {c["name"] for c in inspector.get_columns("settlements")}
    if "import_batch_id" not in settlement_cols:
        if is_pg:
            op.add_column(
                "settlements",
                sa.Column(
                    "import_batch_id",
                    uid,
                    sa.ForeignKey("historical_import_batches.id", ondelete="SET NULL"),
                    nullable=True,
                ),
            )
        else:
            with op.batch_alter_table("settlements", schema=None) as batch_op:
                batch_op.add_column(sa.Column("import_batch_id", uid, nullable=True))
                batch_op.create_foreign_key(
                    "fk_settlements_import_batch_id",
                    "historical_import_batches",
                    ["import_batch_id"],
                    ["id"],
                    ondelete="SET NULL",
                )
        op.create_index("ix_settlements_import_batch_id", "settlements", ["import_batch_id"])
    if "reconstruction_mode" not in settlement_cols:
        op.add_column("settlements", sa.Column("reconstruction_mode", sa.String(length=48), nullable=True))

    if is_pg:
        op.execute("ALTER TABLE public.settlements ALTER COLUMN idempotency_key TYPE VARCHAR(128);")
        for tbl in (
            "historical_import_batches",
            "historical_import_rows",
            "historical_balance_adjustments",
            "historical_balance_entries",
        ):
            op.execute(f"ALTER TABLE public.{tbl} ENABLE ROW LEVEL SECURITY;")
        op.execute("""
            DO $$
            BEGIN
                REVOKE ALL ON
                    public.historical_import_batches,
                    public.historical_import_rows,
                    public.historical_balance_adjustments,
                    public.historical_balance_entries
                FROM PUBLIC;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN
                    REVOKE ALL ON
                        public.historical_import_batches,
                        public.historical_import_rows,
                        public.historical_balance_adjustments,
                        public.historical_balance_entries
                    FROM anon;
                END IF;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN
                    REVOKE ALL ON
                        public.historical_import_batches,
                        public.historical_import_rows,
                        public.historical_balance_adjustments,
                        public.historical_balance_entries
                    FROM authenticated;
                END IF;
            END $$;
        """)


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)

    settlement_cols = {c["name"] for c in inspector.get_columns("settlements")}
    if "reconstruction_mode" in settlement_cols:
        op.drop_column("settlements", "reconstruction_mode")
    if "import_batch_id" in settlement_cols:
        if is_pg:
            op.drop_index("ix_settlements_import_batch_id", table_name="settlements")
            op.drop_column("settlements", "import_batch_id")
        else:
            with op.batch_alter_table("settlements", schema=None) as batch_op:
                batch_op.drop_index("ix_settlements_import_batch_id")
                batch_op.drop_constraint("fk_settlements_import_batch_id", type_="foreignkey")
                batch_op.drop_column("import_batch_id")

    expense_cols = {c["name"] for c in inspector.get_columns("expenses")}
    if "reconstruction_mode" in expense_cols:
        op.drop_column("expenses", "reconstruction_mode")
    if "import_batch_id" in expense_cols:
        if is_pg:
            op.drop_index("ix_expenses_import_batch_id", table_name="expenses")
            op.drop_column("expenses", "import_batch_id")
        else:
            with op.batch_alter_table("expenses", schema=None) as batch_op:
                batch_op.drop_index("ix_expenses_import_batch_id")
                batch_op.drop_constraint("fk_expenses_import_batch_id", type_="foreignkey")
                batch_op.drop_column("import_batch_id")

    if inspector.has_table("historical_balance_entries"):
        op.drop_table("historical_balance_entries")
    if inspector.has_table("historical_balance_adjustments"):
        op.drop_table("historical_balance_adjustments")
    if inspector.has_table("historical_import_rows"):
        op.drop_table("historical_import_rows")
    if inspector.has_table("historical_import_batches"):
        op.drop_table("historical_import_batches")
