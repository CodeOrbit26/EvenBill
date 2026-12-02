"""Super Admin Subscription Grants, Audit Logs, and Profile Identity Hardening

Revision ID: 0007_super_admin_panel
Revises: 0006_daily_inr_limit_tz
Create Date: 2026-12-02 15:00:00.000000

Includes:
- admin_subscription_grants table (manual Pro entitlements separate from payment-provider billing)
- admin_audit_logs table (append-only immutable audit ledger for Super Admin actions)
- PostgreSQL Row Level Security (RLS) lockdown blocking anon/authenticated PostgREST access
- Append-only immutability trigger on admin_audit_logs
- Hardened check_profile_immutable_fields() protecting email & is_active alongside is_pro/is_verified/id/created_at
"""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


revision = "0007_super_admin_panel"
down_revision = "0006_daily_inr_limit_tz"
branch_labels = None
depends_on = None


def _uid_type(is_pg: bool):
    return postgresql.UUID(as_uuid=False) if is_pg else sa.String(36)


def upgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    uid = _uid_type(is_pg)
    inspector = sa.inspect(bind)

    if not inspector.has_table("admin_subscription_grants"):
        op.create_table(
            "admin_subscription_grants",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "user_id",
                uid,
                sa.ForeignKey("profiles.id", ondelete="CASCADE"),
                nullable=False,
            ),
            sa.Column(
                "entitlement_source",
                sa.String(length=32),
                nullable=False,
                server_default="ADMIN_MANUAL",
            ),
            sa.Column(
                "tier",
                sa.String(length=32),
                nullable=False,
                server_default="PRO_ADMIN",
            ),
            sa.Column(
                "is_lifetime",
                sa.Boolean(),
                nullable=False,
                server_default=sa.text("false"),
            ),
            sa.Column("starts_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("expires_at", sa.DateTime(timezone=True), nullable=True),
            sa.Column(
                "granted_by",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("granted_by_email", sa.String(length=255), nullable=False),
            sa.Column("grant_reason", sa.Text(), nullable=False),
            sa.Column("revoked_at", sa.DateTime(timezone=True), nullable=True),
            sa.Column(
                "revoked_by",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("revoked_by_email", sa.String(length=255), nullable=True),
            sa.Column("revoke_reason", sa.Text(), nullable=True),
            sa.Column("idempotency_key", sa.String(length=128), nullable=True, unique=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        )
        inspector = sa.inspect(bind)

    grant_indexes = {
        idx["name"] for idx in inspector.get_indexes("admin_subscription_grants")
    }
    if "ix_admin_subscription_grants_user_id" not in grant_indexes:
        op.create_index(
            "ix_admin_subscription_grants_user_id",
            "admin_subscription_grants",
            ["user_id"],
        )
    if "ix_admin_subscription_grants_granted_by" not in grant_indexes:
        op.create_index(
            "ix_admin_subscription_grants_granted_by",
            "admin_subscription_grants",
            ["granted_by"],
        )
    if "ix_admin_grants_user_active" not in grant_indexes:
        op.create_index(
            "ix_admin_grants_user_active",
            "admin_subscription_grants",
            ["user_id", "revoked_at", "is_lifetime", "expires_at"],
        )

    if not inspector.has_table("admin_audit_logs"):
        op.create_table(
            "admin_audit_logs",
            sa.Column("id", uid, primary_key=True),
            sa.Column(
                "acting_admin_id",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("acting_admin_email", sa.String(length=255), nullable=False),
            sa.Column(
                "target_user_id",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("target_email_snapshot", sa.String(length=255), nullable=False),
            sa.Column("action_type", sa.String(length=64), nullable=False),
            sa.Column("previous_state_json", sa.Text(), nullable=True),
            sa.Column("new_state_json", sa.Text(), nullable=True),
            sa.Column("reason", sa.Text(), nullable=False),
            sa.Column("idempotency_key", sa.String(length=128), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        )
        inspector = sa.inspect(bind)

    audit_indexes = {idx["name"] for idx in inspector.get_indexes("admin_audit_logs")}
    for col_name, idx_name in (
        ("acting_admin_id", "ix_admin_audit_logs_acting_admin_id"),
        ("target_user_id", "ix_admin_audit_logs_target_user_id"),
        ("action_type", "ix_admin_audit_logs_action_type"),
        ("idempotency_key", "ix_admin_audit_logs_idempotency_key"),
        ("created_at", "ix_admin_audit_logs_created_at"),
    ):
        if idx_name not in audit_indexes:
            op.create_index(idx_name, "admin_audit_logs", [col_name])

    if not inspector.has_table("plan_configurations"):
        op.create_table(
            "plan_configurations",
            sa.Column("id", sa.String(length=64), primary_key=True),
            sa.Column(
                "free_daily_expense_limit_inr",
                sa.Numeric(12, 2),
                nullable=False,
                server_default=sa.text("1500.00"),
            ),
            sa.Column(
                "pro_daily_expense_limit_inr",
                sa.Numeric(12, 2),
                nullable=True,
            ),
            sa.Column(
                "free_ocr_limit_monthly",
                sa.Integer(),
                nullable=False,
                server_default=sa.text("3"),
            ),
            sa.Column("pro_ocr_limit_monthly", sa.Integer(), nullable=True),
            sa.Column("free_features_json", sa.Text(), nullable=False),
            sa.Column("pro_features_json", sa.Text(), nullable=False),
            sa.Column(
                "default_grant_duration_preset",
                sa.String(length=16),
                nullable=False,
                server_default="30d",
            ),
            sa.Column("duration_presets_json", sa.Text(), nullable=False),
            sa.Column(
                "pro_price_monthly_usd",
                sa.Numeric(10, 2),
                nullable=False,
                server_default=sa.text("4.99"),
            ),
            sa.Column(
                "pro_price_annual_usd",
                sa.Numeric(10, 2),
                nullable=False,
                server_default=sa.text("39.99"),
            ),
            sa.Column(
                "updated_by",
                uid,
                sa.ForeignKey("profiles.id", ondelete="SET NULL"),
                nullable=True,
            ),
            sa.Column("updated_by_email", sa.String(length=255), nullable=True),
            sa.Column("last_update_reason", sa.Text(), nullable=True),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        )
        inspector = sa.inspect(bind)

    if is_pg:
        # 1. Fail-closed PostgreSQL RLS: zero direct PostgREST access for anon/authenticated
        op.execute("ALTER TABLE public.admin_subscription_grants ENABLE ROW LEVEL SECURITY;")
        op.execute("ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;")
        op.execute("ALTER TABLE public.plan_configurations ENABLE ROW LEVEL SECURITY;")
        op.execute("""
            DO $$
            BEGIN
                REVOKE ALL ON public.admin_subscription_grants, public.admin_audit_logs, public.plan_configurations FROM PUBLIC;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN
                    REVOKE ALL ON public.admin_subscription_grants, public.admin_audit_logs, public.plan_configurations FROM anon;
                END IF;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN
                    REVOKE ALL ON public.admin_subscription_grants, public.admin_audit_logs, public.plan_configurations FROM authenticated;
                END IF;
            END $$;
        """)

        # 2. Append-only immutability trigger on admin_audit_logs
        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_admin_audit_log_immutable()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            BEGIN
              RAISE EXCEPTION 'admin_audit_logs is append-only; UPDATE and DELETE operations are strictly forbidden.';
            END;
            $$;
        """)
        op.execute("DROP TRIGGER IF EXISTS trg_protect_admin_audit_logs_immutable ON public.admin_audit_logs;")
        op.execute("""
            CREATE TRIGGER trg_protect_admin_audit_logs_immutable
            BEFORE UPDATE OR DELETE ON public.admin_audit_logs
            FOR EACH ROW EXECUTE FUNCTION public.check_admin_audit_log_immutable();
        """)

        # 3. Harden profile field protection so ordinary clients cannot tamper with email or is_active either
        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_profile_immutable_fields()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            BEGIN
              IF (NEW.is_pro IS DISTINCT FROM OLD.is_pro) OR
                 (NEW.is_verified IS DISTINCT FROM OLD.is_verified) OR
                 (NEW.is_active IS DISTINCT FROM OLD.is_active) OR
                 (NEW.email IS DISTINCT FROM OLD.email) OR
                 (NEW.id IS DISTINCT FROM OLD.id) OR
                 (NEW.created_at IS DISTINCT FROM OLD.created_at) THEN

                IF (pg_catalog.current_setting('role', true) IN ('authenticated', 'anon')) OR
                   (pg_catalog.current_setting('request.jwt.claim.role', true) IN ('authenticated', 'anon')) OR
                   (session_user IN ('authenticated', 'anon')) THEN
                  RAISE EXCEPTION 'Modification of protected profile fields (email, is_active, is_pro, is_verified, id, created_at) is strictly forbidden for ordinary clients.';
                END IF;

                IF (NEW.id IS DISTINCT FROM OLD.id) OR (NEW.created_at IS DISTINCT FROM OLD.created_at) THEN
                  RAISE EXCEPTION 'Profile id and created_at are strictly immutable.';
                END IF;

                IF (NEW.is_pro IS DISTINCT FROM OLD.is_pro) OR
                   (NEW.is_verified IS DISTINCT FROM OLD.is_verified) THEN
                  INSERT INTO public.financial_audit_logs (
                      id, entity_type, entity_id, action,
                      performed_by, previous_state, new_state, occurred_at
                  ) VALUES (
                      pg_catalog.gen_random_uuid(),
                      'PROFILE',
                      NEW.id,
                      'PRIVILEGE_UPDATE',
                      COALESCE(NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid, NEW.id),
                      pg_catalog.jsonb_build_object(
                          'caller_role', pg_catalog.current_setting('role', true),
                          'is_pro', OLD.is_pro,
                          'is_verified', OLD.is_verified
                      )::text,
                      pg_catalog.jsonb_build_object(
                          'caller_role', pg_catalog.current_setting('role', true),
                          'is_pro', NEW.is_pro,
                          'is_verified', NEW.is_verified
                      )::text,
                      pg_catalog.now()
                  );
                END IF;
              END IF;
              RETURN NEW;
            END;
            $$;
        """)


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)

    if is_pg:
        op.execute("DROP TRIGGER IF EXISTS trg_protect_admin_audit_logs_immutable ON public.admin_audit_logs;")
        op.execute("DROP FUNCTION IF EXISTS public.check_admin_audit_log_immutable();")

        # Restore 0002 check_profile_immutable_fields definition
        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_profile_immutable_fields()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            BEGIN
              IF (NEW.is_pro IS DISTINCT FROM OLD.is_pro) OR
                 (NEW.is_verified IS DISTINCT FROM OLD.is_verified) OR
                 (NEW.id IS DISTINCT FROM OLD.id) OR
                 (NEW.created_at IS DISTINCT FROM OLD.created_at) THEN

                IF (pg_catalog.current_setting('role', true) IN ('authenticated', 'anon')) OR
                   (pg_catalog.current_setting('request.jwt.claim.role', true) IN ('authenticated', 'anon')) OR
                   (session_user IN ('authenticated', 'anon')) THEN
                  RAISE EXCEPTION 'Modification of protected profile fields (is_pro, is_verified, id, created_at) is strictly forbidden for ordinary clients.';
                END IF;

                IF (NEW.id IS DISTINCT FROM OLD.id) OR (NEW.created_at IS DISTINCT FROM OLD.created_at) THEN
                  RAISE EXCEPTION 'Profile id and created_at are strictly immutable.';
                END IF;

                INSERT INTO public.financial_audit_logs (
                    id, entity_type, entity_id, action,
                    performed_by, previous_state, new_state, occurred_at
                ) VALUES (
                    pg_catalog.gen_random_uuid(),
                    'PROFILE',
                    NEW.id,
                    'PRIVILEGE_UPDATE',
                    COALESCE(NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid, NEW.id),
                    pg_catalog.jsonb_build_object(
                        'caller_role', pg_catalog.current_setting('role', true),
                        'is_pro', OLD.is_pro,
                        'is_verified', OLD.is_verified
                    )::text,
                    pg_catalog.jsonb_build_object(
                        'caller_role', pg_catalog.current_setting('role', true),
                        'is_pro', NEW.is_pro,
                        'is_verified', NEW.is_verified
                    )::text,
                    pg_catalog.now()
                );
              END IF;
              RETURN NEW;
            END;
            $$;
        """)

    if inspector.has_table("plan_configurations"):
        op.drop_table("plan_configurations")
        inspector = sa.inspect(bind)

    if inspector.has_table("admin_audit_logs"):
        for idx_name in (
            "ix_admin_audit_logs_created_at",
            "ix_admin_audit_logs_idempotency_key",
            "ix_admin_audit_logs_action_type",
            "ix_admin_audit_logs_target_user_id",
            "ix_admin_audit_logs_acting_admin_id",
        ):
            existing = {idx["name"] for idx in inspector.get_indexes("admin_audit_logs")}
            if idx_name in existing:
                op.drop_index(idx_name, table_name="admin_audit_logs")
        op.drop_table("admin_audit_logs")
        inspector = sa.inspect(bind)

    if inspector.has_table("admin_subscription_grants"):
        for idx_name in (
            "ix_admin_grants_user_active",
            "ix_admin_subscription_grants_granted_by",
            "ix_admin_subscription_grants_user_id",
        ):
            existing = {
                idx["name"] for idx in inspector.get_indexes("admin_subscription_grants")
            }
            if idx_name in existing:
                op.drop_index(idx_name, table_name="admin_subscription_grants")
        op.drop_table("admin_subscription_grants")
