"""Daily INR Free-Plan Limit Index & User Timezone Support

Revision ID: 0006_daily_inr_limit_tz
Revises: 0005_push_device_tokens
Create Date: 2026-12-02 12:00:00.000000

Includes:
- profiles.timezone column (default 'Asia/Kolkata') for calendar-day resets
- Composite index ix_expenses_creator_daily_usage on expenses for fast daily INR aggregation
"""

from alembic import op
import sqlalchemy as sa


revision = "0006_daily_inr_limit_tz"
down_revision = "0005_push_device_tokens"
branch_labels = None
depends_on = None


def _column_exists(bind, table_name: str, column_name: str) -> bool:
    inspector = sa.inspect(bind)
    cols = [c["name"] for c in inspector.get_columns(table_name)]
    return column_name in cols


def _index_exists(bind, table_name: str, index_name: str) -> bool:
    inspector = sa.inspect(bind)
    indexes = [i["name"] for i in inspector.get_indexes(table_name)]
    return index_name in indexes


def upgrade() -> None:
    bind = op.get_bind()

    if not _column_exists(bind, "profiles", "timezone"):
        op.add_column(
            "profiles",
            sa.Column(
                "timezone",
                sa.String(length=64),
                server_default="Asia/Kolkata",
                nullable=True,
            ),
        )
        op.execute("UPDATE profiles SET timezone = 'Asia/Kolkata' WHERE timezone IS NULL")

    if not _index_exists(bind, "expenses", "ix_expenses_creator_daily_usage"):
        op.create_index(
            "ix_expenses_creator_daily_usage",
            "expenses",
            ["created_by", "is_deleted", "transaction_type", "created_at"],
        )


def downgrade() -> None:
    bind = op.get_bind()

    if _index_exists(bind, "expenses", "ix_expenses_creator_daily_usage"):
        op.drop_index("ix_expenses_creator_daily_usage", table_name="expenses")

    if _column_exists(bind, "profiles", "timezone"):
        op.drop_column("profiles", "timezone")
