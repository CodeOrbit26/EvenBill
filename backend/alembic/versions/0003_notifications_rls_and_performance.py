"""Notifications, Invitation & Profile RLS Hardening, and Query Performance Indexes

Revision ID: 0003_notifications_rls_and_performance
Revises: 0002_harden_rls_and_ledger
Create Date: 2026-11-26 23:15:00.000000
"""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

revision = "0003_notifications_rls_perf"
down_revision = "0002_harden_rls_and_ledger"
branch_labels = None
depends_on = None

UID_TYPE = sa.String(length=36).with_variant(postgresql.UUID(as_uuid=False), "postgresql")


def _ensure_index(inspector: sa.Inspector, index_name: str, table_name: str, columns: list[str]) -> None:
    existing = {idx["name"] for idx in inspector.get_indexes(table_name)}
    if index_name not in existing:
        op.create_index(index_name, table_name, columns)


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)

    # 1. Notifications Table for In-App Group & Invitation Notifications (idempotent)
    if not inspector.has_table("notifications"):
        op.create_table(
            "notifications",
            sa.Column("id", UID_TYPE, primary_key=True),
            sa.Column("recipient_user_id", UID_TYPE, sa.ForeignKey("profiles.id", ondelete="CASCADE"), nullable=False),
            sa.Column("actor_user_id", UID_TYPE, sa.ForeignKey("profiles.id", ondelete="SET NULL"), nullable=True),
            sa.Column("group_id", UID_TYPE, sa.ForeignKey("groups.id", ondelete="CASCADE"), nullable=True),
            sa.Column("invitation_id", UID_TYPE, sa.ForeignKey("invitations.id", ondelete="CASCADE"), nullable=True),
            sa.Column("notification_type", sa.String(length=64), nullable=False),
            sa.Column("title", sa.String(length=160), nullable=False),
            sa.Column("body", sa.Text(), nullable=False),
            sa.Column("deep_link", sa.String(length=255), nullable=True),
            sa.Column("metadata_json", sa.Text(), nullable=True),
            sa.Column("dedupe_key", sa.String(length=128), nullable=True),
            sa.Column("is_read", sa.Boolean(), server_default=sa.text("false"), nullable=False),
            sa.Column("read_at", sa.DateTime(timezone=True), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
            sa.UniqueConstraint("recipient_user_id", "dedupe_key", name="uq_notification_recipient_dedupe"),
        )
        inspector = sa.inspect(bind)

    _ensure_index(inspector, "ix_notifications_recipient_user_id", "notifications", ["recipient_user_id"])
    _ensure_index(inspector, "ix_notifications_group_id", "notifications", ["group_id"])
    _ensure_index(inspector, "ix_notifications_invitation_id", "notifications", ["invitation_id"])
    _ensure_index(inspector, "ix_notifications_notification_type", "notifications", ["notification_type"])
    _ensure_index(inspector, "ix_notifications_is_read", "notifications", ["is_read"])
    _ensure_index(inspector, "ix_notifications_created_at", "notifications", ["created_at"])
    _ensure_index(
        inspector,
        "ix_notifications_recipient_read_created",
        "notifications",
        ["recipient_user_id", "is_read", "created_at"],
    )

    # 2. Composite Query Performance Indexes (idempotent)
    _ensure_index(inspector, "ix_group_members_user_active_group", "group_members", ["user_id", "is_active", "group_id"])
    _ensure_index(inspector, "ix_group_members_group_active", "group_members", ["group_id", "is_active"])
    _ensure_index(inspector, "ix_invitations_email_status", "invitations", ["email", "status"])
    _ensure_index(inspector, "ix_invitations_group_status", "invitations", ["group_id", "status"])
    _ensure_index(
        inspector,
        "ix_expenses_group_deleted_date",
        "expenses",
        ["group_id", "is_deleted", "expense_date", "created_at"],
    )
    _ensure_index(
        inspector,
        "ix_expenses_creator_deleted_group",
        "expenses",
        ["created_by", "is_deleted", "group_id"],
    )
    _ensure_index(
        inspector,
        "ix_settlements_group_deleted_date",
        "settlements",
        ["group_id", "is_deleted", "settled_at"],
    )
    _ensure_index(inspector, "ix_settlements_payer_deleted", "settlements", ["payer_id", "is_deleted"])
    _ensure_index(inspector, "ix_settlements_recipient_deleted", "settlements", ["recipient_id", "is_deleted"])

    if is_pg:
        # Functional case-insensitive lookup indexes for verified email resolution
        op.execute("CREATE INDEX IF NOT EXISTS ix_profiles_lower_email ON public.profiles (pg_catalog.lower(email));")
        op.execute("CREATE INDEX IF NOT EXISTS ix_invitations_lower_email_status ON public.invitations (pg_catalog.lower(email), status);")

        # 3. RLS on notifications (recipient-only select & read-state update, backend-only insert/delete)
        op.execute("ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;")
        op.execute('DROP POLICY IF EXISTS "notifications_select" ON public.notifications;')
        op.execute("""
            CREATE POLICY "notifications_select" ON public.notifications
            FOR SELECT USING (recipient_user_id = auth.uid());
        """)
        op.execute('DROP POLICY IF EXISTS "notifications_update" ON public.notifications;')
        op.execute("""
            CREATE POLICY "notifications_update" ON public.notifications
            FOR UPDATE USING (recipient_user_id = auth.uid())
            WITH CHECK (recipient_user_id = auth.uid());
        """)
        op.execute("""
            DO $$
            BEGIN
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN
                    REVOKE INSERT, UPDATE, DELETE ON public.notifications FROM anon;
                END IF;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN
                    REVOKE INSERT, DELETE ON public.notifications FROM authenticated;
                END IF;
            END $$;
        """)

        # 4. Harden profiles_select to active memberships only
        op.execute('DROP POLICY IF EXISTS "profiles_select" ON public.profiles;')
        op.execute("""
            CREATE POLICY "profiles_select" ON public.profiles
            FOR SELECT USING (
                auth.uid() = id OR
                EXISTS (
                    SELECT 1 FROM public.group_members gm1
                    JOIN public.group_members gm2 ON gm1.group_id = gm2.group_id
                    WHERE gm1.user_id = auth.uid()
                      AND gm1.is_active = true
                      AND gm2.user_id = profiles.id
                      AND gm2.is_active = true
                ) OR
                EXISTS (
                    SELECT 1 FROM public.friendships f
                    WHERE (f.user_id = auth.uid() AND f.friend_id = profiles.id)
                       OR (f.friend_id = auth.uid() AND f.user_id = profiles.id)
                )
            );
        """)

        # 5. Case-insensitive & verified-email invitation policies
        op.execute('DROP POLICY IF EXISTS "invitations_select" ON public.invitations;')
        op.execute("""
            CREATE POLICY "invitations_select" ON public.invitations
            FOR SELECT USING (
                invited_by = auth.uid() OR
                public.is_group_admin(group_id, auth.uid()) OR
                EXISTS (
                    SELECT 1 FROM public.profiles p
                    WHERE p.id = auth.uid()
                      AND p.is_verified = true
                      AND pg_catalog.lower(p.email) = pg_catalog.lower(invitations.email)
                )
            );
        """)
        op.execute('DROP POLICY IF EXISTS "invitations_update" ON public.invitations;')
        op.execute("""
            CREATE POLICY "invitations_update" ON public.invitations
            FOR UPDATE USING (
                public.is_group_admin(group_id, auth.uid()) OR
                EXISTS (
                    SELECT 1 FROM public.profiles p
                    WHERE p.id = auth.uid()
                      AND p.is_verified = true
                      AND pg_catalog.lower(p.email) = pg_catalog.lower(invitations.email)
                )
            );
        """)

        # 6. Require verified email in can_join_group() before self-joining via invitation/claim
        op.execute("""
            CREATE OR REPLACE FUNCTION public.can_join_group(check_group_id pg_catalog.uuid, check_user_id pg_catalog.uuid)
            RETURNS pg_catalog.bool
            LANGUAGE sql
            SECURITY DEFINER
            STABLE
            SET search_path = ''
            AS $$
              SELECT EXISTS (
                SELECT 1 FROM public.invitations inv
                JOIN public.profiles p ON p.id = check_user_id
                WHERE inv.group_id = check_group_id
                  AND p.is_verified = true
                  AND pg_catalog.lower(inv.email) = pg_catalog.lower(p.email)
                  AND inv.status = 'PENDING'
                  AND inv.expires_at > pg_catalog.now()
              ) OR EXISTS (
                SELECT 1 FROM public.pending_participants pp
                JOIN public.profiles p ON p.id = check_user_id
                WHERE pp.group_id = check_group_id
                  AND pp.status = 'ACTIVE'
                  AND (
                    (p.is_verified = true AND pp.email IS NOT NULL AND pg_catalog.lower(pp.email) = pg_catalog.lower(p.email)) OR
                    (pp.phone_number IS NOT NULL AND p.phone_number IS NOT NULL AND pp.phone_number = p.phone_number)
                  )
              );
            $$;
        """)

        # 7. Normalize email and sync email verification on auth.users creation trigger
        op.execute("""
            CREATE OR REPLACE FUNCTION public.handle_new_user()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            DECLARE
              email_verified_flag pg_catalog.bool;
            BEGIN
              email_verified_flag := (
                new.email_confirmed_at IS NOT NULL
                OR COALESCE((new.raw_app_meta_data->>'provider') IN ('google', 'apple'), false)
              );
              INSERT INTO public.profiles (id, email, full_name, is_active, is_verified, created_at, updated_at)
              VALUES (
                new.id,
                pg_catalog.lower(pg_catalog.btrim(new.email)),
                COALESCE(NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'full_name'), ''), pg_catalog.split_part(new.email, '@', 1)),
                true,
                email_verified_flag,
                pg_catalog.now(),
                pg_catalog.now()
              )
              ON CONFLICT (id) DO UPDATE SET
                is_verified = (public.profiles.is_verified OR EXCLUDED.is_verified),
                email = pg_catalog.lower(pg_catalog.btrim(EXCLUDED.email));
              RETURN new;
            END;
            $$;
        """)

        # Backfill existing Supabase-confirmed profiles whose trigger row missed is_verified
        op.execute("""
            DO $$
            DECLARE
                has_app_meta boolean;
            BEGIN
                IF to_regclass('auth.users') IS NOT NULL THEN
                    SELECT EXISTS (
                        SELECT 1
                        FROM information_schema.columns
                        WHERE table_schema = 'auth'
                          AND table_name = 'users'
                          AND column_name = 'raw_app_meta_data'
                    ) INTO has_app_meta;

                    IF has_app_meta THEN
                        EXECUTE $q$
                            UPDATE public.profiles p
                            SET is_verified = true,
                                email = pg_catalog.lower(pg_catalog.btrim(p.email))
                            FROM auth.users au
                            WHERE p.id = au.id
                              AND p.is_verified = false
                              AND (
                                au.email_confirmed_at IS NOT NULL
                                OR COALESCE((au.raw_app_meta_data->>'provider') IN ('google', 'apple'), false)
                              );
                        $q$;
                    ELSE
                        EXECUTE $q$
                            UPDATE public.profiles p
                            SET is_verified = true,
                                email = pg_catalog.lower(pg_catalog.btrim(p.email))
                            FROM auth.users au
                            WHERE p.id = au.id
                              AND p.is_verified = false
                              AND au.email_confirmed_at IS NOT NULL;
                        $q$;
                    END IF;
                END IF;
            END $$;
        """)


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"

    if is_pg:
        op.execute("DROP INDEX IF EXISTS public.ix_invitations_lower_email_status;")
        op.execute("DROP INDEX IF EXISTS public.ix_profiles_lower_email;")
        op.execute('DROP POLICY IF EXISTS "notifications_update" ON public.notifications;')
        op.execute('DROP POLICY IF EXISTS "notifications_select" ON public.notifications;')

    op.drop_index("ix_settlements_recipient_deleted", table_name="settlements")
    op.drop_index("ix_settlements_payer_deleted", table_name="settlements")
    op.drop_index("ix_settlements_group_deleted_date", table_name="settlements")
    op.drop_index("ix_expenses_creator_deleted_group", table_name="expenses")
    op.drop_index("ix_expenses_group_deleted_date", table_name="expenses")
    op.drop_index("ix_invitations_group_status", table_name="invitations")
    op.drop_index("ix_invitations_email_status", table_name="invitations")
    op.drop_index("ix_group_members_group_active", table_name="group_members")
    op.drop_index("ix_group_members_user_active_group", table_name="group_members")

    op.drop_index("ix_notifications_recipient_read_created", table_name="notifications")
    op.drop_index("ix_notifications_created_at", table_name="notifications")
    op.drop_index("ix_notifications_is_read", table_name="notifications")
    op.drop_index("ix_notifications_notification_type", table_name="notifications")
    op.drop_index("ix_notifications_invitation_id", table_name="notifications")
    op.drop_index("ix_notifications_group_id", table_name="notifications")
    op.drop_index("ix_notifications_recipient_user_id", table_name="notifications")
    op.drop_table("notifications")
