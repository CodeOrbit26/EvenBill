"""Push Device Tokens Table and Supabase RLS

Revision ID: 0005_push_device_tokens
Revises: 0004_group_customization
Create Date: 2026-11-29 12:00:00.000000
"""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

revision = "0005_push_device_tokens"
down_revision = "0004_group_customization"
branch_labels = None
depends_on = None


def _uid_type(is_pg: bool):
    return postgresql.UUID(as_uuid=False) if is_pg else sa.String(36)


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    uid = _uid_type(is_pg)
    inspector = sa.inspect(bind)

    if not inspector.has_table("push_device_tokens"):
        op.create_table(
            "push_device_tokens",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "user_id",
                uid,
                sa.ForeignKey("profiles.id", ondelete="CASCADE"),
                nullable=False,
            ),
            sa.Column("token", sa.String(length=512), nullable=False, unique=True),
            sa.Column("platform", sa.String(length=24), nullable=False),
            sa.Column("device_id", sa.String(length=128), nullable=True),
            sa.Column("app_version", sa.String(length=32), nullable=True),
            sa.Column(
                "is_active",
                sa.Boolean(),
                nullable=False,
                server_default=sa.text("true"),
            ),
            sa.Column("last_seen_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("last_failure_reason", sa.String(length=255), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        )
        inspector = sa.inspect(bind)

    existing_indexes = {idx["name"] for idx in inspector.get_indexes("push_device_tokens")}
    if "ix_push_device_tokens_user_id" not in existing_indexes:
        op.create_index("ix_push_device_tokens_user_id", "push_device_tokens", ["user_id"])
    if "ix_push_device_tokens_token" not in existing_indexes:
        op.create_index("ix_push_device_tokens_token", "push_device_tokens", ["token"])
    if "ix_push_device_tokens_user_active" not in existing_indexes:
        op.create_index(
            "ix_push_device_tokens_user_active",
            "push_device_tokens",
            ["user_id", "is_active"],
        )

    if is_pg:
        op.execute("ALTER TABLE public.push_device_tokens ENABLE ROW LEVEL SECURITY;")
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_select" ON public.push_device_tokens;')
        op.execute("""
            CREATE POLICY "push_device_tokens_select" ON public.push_device_tokens
            FOR SELECT TO authenticated
            USING ((select auth.uid()) = user_id);
        """)
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_insert" ON public.push_device_tokens;')
        op.execute("""
            CREATE POLICY "push_device_tokens_insert" ON public.push_device_tokens
            FOR INSERT TO authenticated
            WITH CHECK ((select auth.uid()) = user_id);
        """)
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_update" ON public.push_device_tokens;')
        op.execute("""
            CREATE POLICY "push_device_tokens_update" ON public.push_device_tokens
            FOR UPDATE TO authenticated
            USING ((select auth.uid()) = user_id)
            WITH CHECK ((select auth.uid()) = user_id);
        """)
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_delete" ON public.push_device_tokens;')
        op.execute("""
            CREATE POLICY "push_device_tokens_delete" ON public.push_device_tokens
            FOR DELETE TO authenticated
            USING ((select auth.uid()) = user_id);
        """)


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    if is_pg:
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_delete" ON public.push_device_tokens;')
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_update" ON public.push_device_tokens;')
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_insert" ON public.push_device_tokens;')
        op.execute('DROP POLICY IF EXISTS "push_device_tokens_select" ON public.push_device_tokens;')

    op.drop_index("ix_push_device_tokens_user_active", table_name="push_device_tokens")
    op.drop_index("ix_push_device_tokens_token", table_name="push_device_tokens")
    op.drop_index("ix_push_device_tokens_user_id", table_name="push_device_tokens")
    op.drop_table("push_device_tokens")
