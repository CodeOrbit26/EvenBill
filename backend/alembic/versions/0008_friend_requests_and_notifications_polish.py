"""Friend Requests Notification Column & Trigger Hardening Migration

Revision ID: 0008_friend_requests_notif
Revises: 0007_super_admin_panel
Create Date: 2026-12-02 15:50:00.000000

Includes:
- notification_preferences.friend_requests boolean column (default true)
- PostgreSQL handle_new_user() trigger enrichment supporting Google/OAuth metadata
  ('name', 'avatar_url', 'picture') and idempotent default preferences/subscription rows.
"""

from alembic import op
import sqlalchemy as sa


revision = "0008_friend_requests_notif"
down_revision = "0007_super_admin_panel"
branch_labels = None
depends_on = None


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)
    existing_cols = {
        col["name"] for col in inspector.get_columns("notification_preferences")
    }
    if "friend_requests" not in existing_cols:
        op.add_column(
            "notification_preferences",
            sa.Column(
                "friend_requests",
                sa.Boolean(),
                server_default=sa.text("true"),
                nullable=False,
            ),
        )

    if is_pg:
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


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)
    existing_cols = {
        col["name"] for col in inspector.get_columns("notification_preferences")
    }
    if "friend_requests" in existing_cols:
        op.drop_column("notification_preferences", "friend_requests")

    if is_pg:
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
