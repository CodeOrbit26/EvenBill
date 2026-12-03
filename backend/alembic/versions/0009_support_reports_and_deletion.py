"""Support Reports, Private Attachments, Durable Account Deletion & Identity Hardening

Revision ID: 0009_support_and_deletion
Revises: 0008_friend_requests_notif
Create Date: 2026-12-03 00:25:00.000000

Includes:
- profiles.google_avatar_url, profiles.avatar_storage_key, profiles.session_valid_after
- PostgreSQL drop of fk_profiles_auth_users (ON DELETE CASCADE) so deleting auth.users
  never cascades destructively into shared financial ledger rows preserved under "Former Member"
- PostgreSQL handle_new_user() update recording Google picture metadata in google_avatar_url
- support_reports & support_report_attachments tables for issue reporting with private screenshots
- account_deletion_jobs non-PII durable cleanup queue for external storage & Supabase Auth retries
- Fail-closed PostgreSQL RLS lockdown on support_reports, support_report_attachments, account_deletion_jobs
"""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


revision = "0009_support_and_deletion"
down_revision = "0008_friend_requests_notif"
branch_labels = None
depends_on = None


def _uid_type(is_pg: bool):
    return postgresql.UUID(as_uuid=False) if is_pg else sa.String(36)


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    uid = _uid_type(is_pg)
    inspector = sa.inspect(bind)

    profile_cols = {col["name"] for col in inspector.get_columns("profiles")}
    if "google_avatar_url" not in profile_cols:
        op.add_column(
            "profiles",
            sa.Column("google_avatar_url", sa.String(length=512), nullable=True),
        )
    if "avatar_storage_key" not in profile_cols:
        op.add_column(
            "profiles",
            sa.Column("avatar_storage_key", sa.String(length=512), nullable=True),
        )
    if "session_valid_after" not in profile_cols:
        op.add_column(
            "profiles",
            sa.Column("session_valid_after", sa.DateTime(timezone=True), nullable=True),
        )

    if not inspector.has_table("support_reports"):
        op.create_table(
            "support_reports",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "user_id",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("category", sa.String(length=64), nullable=False),
            sa.Column("title", sa.String(length=200), nullable=False),
            sa.Column("description", sa.Text(), nullable=False),
            sa.Column("reproduction_steps", sa.Text(), nullable=True),
            sa.Column("expected_behavior", sa.Text(), nullable=True),
            sa.Column("actual_behavior", sa.Text(), nullable=True),
            sa.Column(
                "status",
                sa.String(length=32),
                nullable=False,
                server_default="OPEN",
            ),
            sa.Column("support_response", sa.Text(), nullable=True),
            sa.Column("app_version", sa.String(length=64), nullable=True),
            sa.Column("platform", sa.String(length=32), nullable=True),
            sa.Column("device_os_version", sa.String(length=64), nullable=True),
            sa.Column("diagnostics_json", sa.Text(), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        )
        op.create_index("ix_support_reports_user_id", "support_reports", ["user_id"])
        op.create_index("ix_support_reports_category", "support_reports", ["category"])
        op.create_index("ix_support_reports_status", "support_reports", ["status"])
        op.create_index("ix_support_reports_created_at", "support_reports", ["created_at"])
        op.create_index(
            "ix_support_reports_user_created",
            "support_reports",
            ["user_id", "created_at"],
        )

    if not inspector.has_table("support_report_attachments"):
        op.create_table(
            "support_report_attachments",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "report_id",
                uid,
                sa.ForeignKey("support_reports.id", ondelete="CASCADE"),
                nullable=False,
            ),
            sa.Column(
                "user_id",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("storage_bucket", sa.String(length=128), nullable=False),
            sa.Column("storage_key", sa.String(length=512), nullable=False),
            sa.Column("file_name", sa.String(length=255), nullable=False),
            sa.Column("mime_type", sa.String(length=64), nullable=False),
            sa.Column("file_size_bytes", sa.Integer(), nullable=False),
            sa.Column("content_sha256", sa.String(length=64), nullable=False),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        )
        op.create_index(
            "ix_support_report_attachments_report_id",
            "support_report_attachments",
            ["report_id"],
        )
        op.create_index(
            "ix_support_report_attachments_user_id",
            "support_report_attachments",
            ["user_id"],
        )

    if not inspector.has_table("account_deletion_jobs"):
        op.create_table(
            "account_deletion_jobs",
            sa.Column("id", uid, primary_key=True),
            sa.Column("subject_hash", sa.String(length=64), nullable=False),
            sa.Column("target_user_id", uid, nullable=True),
            sa.Column(
                "status",
                sa.String(length=32),
                nullable=False,
                server_default="PENDING",
            ),
            sa.Column("storage_keys_json", sa.Text(), nullable=False, server_default="[]"),
            sa.Column(
                "auth_deleted",
                sa.Boolean(),
                nullable=False,
                server_default=sa.text("false"),
            ),
            sa.Column(
                "retry_count",
                sa.Integer(),
                nullable=False,
                server_default=sa.text("0"),
            ),
            sa.Column("last_error", sa.Text(), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("completed_at", sa.DateTime(timezone=True), nullable=True),
        )
        op.create_index(
            "ix_account_deletion_jobs_subject_hash",
            "account_deletion_jobs",
            ["subject_hash"],
        )
        op.create_index(
            "ix_account_deletion_jobs_target_user_id",
            "account_deletion_jobs",
            ["target_user_id"],
        )
        op.create_index(
            "ix_account_deletion_jobs_status",
            "account_deletion_jobs",
            ["status"],
        )

    if is_pg:
        # 1. Remove CASCADE FK from public.profiles -> auth.users so deleting Supabase Auth
        # identities never fails against shared NO ACTION ledger rows ("Former Member").
        op.execute(
            "ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS fk_profiles_auth_users;"
        )

        # 2. Fail-closed PostgreSQL RLS on support and deletion tables
        op.execute("ALTER TABLE public.support_reports ENABLE ROW LEVEL SECURITY;")
        op.execute("ALTER TABLE public.support_report_attachments ENABLE ROW LEVEL SECURITY;")
        op.execute("ALTER TABLE public.account_deletion_jobs ENABLE ROW LEVEL SECURITY;")
        op.execute("""
            DO $$
            BEGIN
                REVOKE ALL ON public.support_reports, public.support_report_attachments, public.account_deletion_jobs FROM PUBLIC;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN
                    REVOKE ALL ON public.support_reports, public.support_report_attachments, public.account_deletion_jobs FROM anon;
                END IF;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN
                    REVOKE ALL ON public.support_reports, public.support_report_attachments, public.account_deletion_jobs FROM authenticated;
                END IF;
            END $$;
        """)

        # 3. Enrich handle_new_user() to populate google_avatar_url separately when OAuth provider is Google
        op.execute("""
            CREATE OR REPLACE FUNCTION public.handle_new_user()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            DECLARE
              clean_email pg_catalog.text;
              derived_name pg_catalog.text;
              derived_avatar pg_catalog.text;
              derived_google_avatar pg_catalog.text;
              is_google_provider pg_catalog.bool;
              email_verified_flag pg_catalog.bool;
            BEGIN
              clean_email := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(new.email, ''))), '');
              IF clean_email IS NULL THEN
                RETURN new;
              END IF;

              is_google_provider := COALESCE((new.raw_app_meta_data->>'provider') = 'google', false);
              email_verified_flag := (
                new.email_confirmed_at IS NOT NULL
                OR COALESCE((new.raw_app_meta_data->>'provider') IN ('google', 'apple'), false)
              );

              derived_name := COALESCE(
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'full_name'), ''),
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'name'), ''),
                pg_catalog.split_part(clean_email, '@', 1)
              );

              derived_avatar := COALESCE(
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'avatar_url'), ''),
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'picture'), '')
              );
              derived_google_avatar := CASE WHEN is_google_provider THEN derived_avatar ELSE NULL END;

              INSERT INTO public.profiles (
                id, email, full_name, avatar_url, google_avatar_url, is_active, is_verified, created_at, updated_at
              )
              VALUES (
                new.id,
                clean_email,
                pg_catalog.left(derived_name, 120),
                CASE WHEN derived_avatar IS NOT NULL THEN pg_catalog.left(derived_avatar, 512) ELSE NULL END,
                CASE WHEN derived_google_avatar IS NOT NULL THEN pg_catalog.left(derived_google_avatar, 512) ELSE NULL END,
                true,
                email_verified_flag,
                pg_catalog.now(),
                pg_catalog.now()
              )
              ON CONFLICT (id) DO UPDATE SET
                is_verified = (public.profiles.is_verified OR EXCLUDED.is_verified),
                email = EXCLUDED.email,
                google_avatar_url = COALESCE(EXCLUDED.google_avatar_url, public.profiles.google_avatar_url),
                avatar_url = COALESCE(NULLIF(public.profiles.avatar_url, ''), EXCLUDED.avatar_url);

              INSERT INTO public.notification_preferences (
                id, user_id, email_enabled, push_enabled, expense_added, settlement_recorded,
                group_invitations, friend_requests, weekly_digest, updated_at
              )
              VALUES (
                extensions.uuid_generate_v4(),
                new.id,
                true, true, true, true, true, true, true,
                pg_catalog.now()
              )
              ON CONFLICT (user_id) DO NOTHING;

              IF NOT EXISTS (SELECT 1 FROM public.subscriptions s WHERE s.user_id = new.id) THEN
                INSERT INTO public.subscriptions (id, user_id, tier, status, created_at, updated_at)
                VALUES (
                  extensions.uuid_generate_v4(),
                  new.id,
                  'FREE',
                  'ACTIVE',
                  pg_catalog.now(),
                  pg_catalog.now()
                );
              END IF;

              RETURN new;
            END;
            $$;
        """)


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)

    if is_pg:
        # Restore 0008 handle_new_user() definition
        op.execute("""
            CREATE OR REPLACE FUNCTION public.handle_new_user()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            DECLARE
              clean_email pg_catalog.text;
              derived_name pg_catalog.text;
              derived_avatar pg_catalog.text;
              email_verified_flag pg_catalog.bool;
            BEGIN
              clean_email := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(new.email, ''))), '');
              IF clean_email IS NULL THEN
                RETURN new;
              END IF;

              email_verified_flag := (
                new.email_confirmed_at IS NOT NULL
                OR COALESCE((new.raw_app_meta_data->>'provider') IN ('google', 'apple'), false)
              );

              derived_name := COALESCE(
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'full_name'), ''),
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'name'), ''),
                pg_catalog.split_part(clean_email, '@', 1)
              );

              derived_avatar := COALESCE(
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'avatar_url'), ''),
                NULLIF(pg_catalog.btrim(new.raw_user_meta_data->>'picture'), '')
              );

              INSERT INTO public.profiles (id, email, full_name, avatar_url, is_active, is_verified, created_at, updated_at)
              VALUES (
                new.id,
                clean_email,
                pg_catalog.left(derived_name, 120),
                CASE WHEN derived_avatar IS NOT NULL THEN pg_catalog.left(derived_avatar, 512) ELSE NULL END,
                true,
                email_verified_flag,
                pg_catalog.now(),
                pg_catalog.now()
              )
              ON CONFLICT (id) DO UPDATE SET
                is_verified = (public.profiles.is_verified OR EXCLUDED.is_verified),
                email = EXCLUDED.email,
                avatar_url = COALESCE(NULLIF(public.profiles.avatar_url, ''), EXCLUDED.avatar_url);

              INSERT INTO public.notification_preferences (
                id, user_id, email_enabled, push_enabled, expense_added, settlement_recorded,
                group_invitations, friend_requests, weekly_digest, updated_at
              )
              VALUES (
                extensions.uuid_generate_v4(),
                new.id,
                true, true, true, true, true, true, true,
                pg_catalog.now()
              )
              ON CONFLICT (user_id) DO NOTHING;

              IF NOT EXISTS (SELECT 1 FROM public.subscriptions s WHERE s.user_id = new.id) THEN
                INSERT INTO public.subscriptions (id, user_id, tier, status, created_at, updated_at)
                VALUES (
                  extensions.uuid_generate_v4(),
                  new.id,
                  'FREE',
                  'ACTIVE',
                  pg_catalog.now(),
                  pg_catalog.now()
                );
              END IF;

              RETURN new;
            END;
            $$;
        """)

    if inspector.has_table("account_deletion_jobs"):
        op.drop_table("account_deletion_jobs")
    if inspector.has_table("support_report_attachments"):
        op.drop_table("support_report_attachments")
    if inspector.has_table("support_reports"):
        op.drop_table("support_reports")

    profile_cols = {col["name"] for col in inspector.get_columns("profiles")}
    if "session_valid_after" in profile_cols:
        op.drop_column("profiles", "session_valid_after")
    if "avatar_storage_key" in profile_cols:
        op.drop_column("profiles", "avatar_storage_key")
    if "google_avatar_url" in profile_cols:
        op.drop_column("profiles", "google_avatar_url")
