"""Group Icon & Accent Color Customization Columns

Revision ID: 0004_group_customization
Revises: 0003_notifications_rls_perf
Create Date: 2026-11-27 14:00:00.000000
"""

from alembic import op
import sqlalchemy as sa

revision = "0004_group_customization"
down_revision = "0003_notifications_rls_perf"
branch_labels = None
depends_on = None


def upgrade() -> None:
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    existing_cols = {col["name"] for col in inspector.get_columns("groups")}
    if "icon_key" not in existing_cols:
        op.add_column("groups", sa.Column("icon_key", sa.String(length=48), nullable=True))
    if "accent_color" not in existing_cols:
        op.add_column("groups", sa.Column("accent_color", sa.String(length=16), nullable=True))


def downgrade() -> None:
    op.drop_column("groups", "accent_color")
    op.drop_column("groups", "icon_key")
