"""Add Priority 5 Performance Indexes for Direct Expenses, Allocations, and Invitations

Revision ID: 0011_performance_indexes
Revises: 0010_admin_suspension_and_del
Create Date: 2026-12-11 10:05:00.000000

Additive non-destructive indexes only:
- ix_invitations_lower_email_status on invitations (lower(email), status)
- ix_expense_payers_user_expense on expense_payers (user_id, expense_id)
- ix_expense_splits_user_expense on expense_splits (user_id, expense_id)
- ix_expenses_direct_active partial index on expenses WHERE group_id IS NULL AND is_deleted = false
"""

from alembic import op
import sqlalchemy as sa


revision = "0011_performance_indexes"
down_revision = "0010_admin_suspension_and_del"
branch_labels = None
depends_on = None


def _ensure_index(
    inspector: sa.Inspector,
    index_name: str,
    table_name: str,
    columns: list[str],
) -> None:
    existing = {idx["name"] for idx in inspector.get_indexes(table_name)}
    if index_name not in existing:
        op.create_index(index_name, table_name, columns)


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)

    # 1. Expression index supporting `func.lower(GroupInvitation.email) == ... AND status = 'PENDING'`
    inv_indexes = {idx["name"] for idx in inspector.get_indexes("invitations")}
    if "ix_invitations_lower_email_status" not in inv_indexes:
        op.execute(
            sa.text(
                "CREATE INDEX IF NOT EXISTS ix_invitations_lower_email_status "
                "ON invitations (lower(email), status)"
            )
        )

    # 2. Composite covering lookup indexes for direct/user involvement & aggregation
    _ensure_index(
        inspector,
        "ix_expense_payers_user_expense",
        "expense_payers",
        ["user_id", "expense_id"],
    )
    _ensure_index(
        inspector,
        "ix_expense_splits_user_expense",
        "expense_splits",
        ["user_id", "expense_id"],
    )

    # 3. Partial index for active direct non-group expenses
    exp_indexes = {idx["name"] for idx in inspector.get_indexes("expenses")}
    if "ix_expenses_direct_active" not in exp_indexes:
        deleted_pred = "false" if is_pg else "0"
        op.execute(
            sa.text(
                "CREATE INDEX IF NOT EXISTS ix_expenses_direct_active "
                "ON expenses (expense_date DESC, created_at DESC, id, currency) "
                f"WHERE group_id IS NULL AND is_deleted = {deleted_pred}"
            )
        )


def downgrade() -> None:
    op.execute(sa.text("DROP INDEX IF EXISTS ix_expenses_direct_active"))
    op.execute(sa.text("DROP INDEX IF EXISTS ix_expense_splits_user_expense"))
    op.execute(sa.text("DROP INDEX IF EXISTS ix_expense_payers_user_expense"))
    op.execute(sa.text("DROP INDEX IF EXISTS ix_invitations_lower_email_status"))
