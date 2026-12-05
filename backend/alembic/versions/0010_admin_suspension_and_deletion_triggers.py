"""Admin Account Suspension Columns and Safe Group Ownership/Deletion Triggers

Revision ID: 0010_admin_suspension_and_del
Revises: 0009_support_and_deletion
Create Date: 2026-12-04 18:00:00.000000

Includes:
- profiles.suspended_at, profiles.suspended_by, profiles.suspension_reason (+ index)
- Updated PostgreSQL trigger functions check_groups_immutable_fields() and
  check_group_members_immutable_fields() preserving full client/RLS safety while
  permitting trusted backend ownership transfers and solo/archived group teardown
  under transaction-local app.evenbill_system_mutation = 'true'.
"""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


revision = "0010_admin_suspension_and_del"
down_revision = "0009_support_and_deletion"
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
    if "suspended_at" not in profile_cols:
        op.add_column(
            "profiles",
            sa.Column("suspended_at", sa.DateTime(timezone=True), nullable=True),
        )
    if "suspended_by" not in profile_cols:
        if is_pg:
            op.add_column(
                "profiles",
                sa.Column(
                    "suspended_by",
                    uid,
                    sa.ForeignKey(
                        "profiles.id",
                        name="fk_profiles_suspended_by_profiles",
                        ondelete="SET NULL",
                    ),
                    nullable=True,
                ),
            )
        else:
            with op.batch_alter_table("profiles", schema=None) as batch_op:
                batch_op.add_column(sa.Column("suspended_by", uid, nullable=True))
                batch_op.create_foreign_key(
                    "fk_profiles_suspended_by_profiles",
                    "profiles",
                    ["suspended_by"],
                    ["id"],
                    ondelete="SET NULL",
                )
    if "suspension_reason" not in profile_cols:
        op.add_column(
            "profiles",
            sa.Column("suspension_reason", sa.Text(), nullable=True),
        )

    existing_indexes = {idx["name"] for idx in inspector.get_indexes("profiles")}
    if "ix_profiles_suspended_at" not in existing_indexes:
        op.create_index("ix_profiles_suspended_at", "profiles", ["suspended_at"])

    if is_pg:
        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_groups_immutable_fields()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            DECLARE
              caller_is_client pg_catalog.bool;
              allow_system_mutation pg_catalog.bool;
            BEGIN
              caller_is_client := (
                pg_catalog.current_setting('role', true) IN ('authenticated', 'anon') OR
                pg_catalog.current_setting('request.jwt.claim.role', true) IN ('authenticated', 'anon') OR
                session_user IN ('authenticated', 'anon')
              );
              allow_system_mutation := (
                NOT caller_is_client AND
                pg_catalog.current_setting('app.evenbill_system_mutation', true) = 'true'
              );

              IF (NEW.created_by IS DISTINCT FROM OLD.created_by) AND NOT allow_system_mutation THEN
                RAISE EXCEPTION 'Changing group creator (created_by) is strictly forbidden.';
              END IF;
              IF (NEW.id IS DISTINCT FROM OLD.id) THEN
                RAISE EXCEPTION 'Group id is strictly immutable.';
              END IF;
              IF (NEW.created_at IS DISTINCT FROM OLD.created_at) THEN
                RAISE EXCEPTION 'Group created_at is strictly immutable.';
              END IF;
              RETURN NEW;
            END;
            $$;
        """)

        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_group_members_immutable_fields()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            DECLARE
              target_group_id pg_catalog.uuid;
              caller_sub pg_catalog.uuid;
              caller_is_client pg_catalog.bool;
              allow_system_mutation pg_catalog.bool;
              remaining_owners pg_catalog.int4;
              group_is_archived pg_catalog.bool;
              other_active_members pg_catalog.int4;
            BEGIN
              target_group_id := COALESCE(NEW.group_id, OLD.group_id);
              caller_sub := NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::pg_catalog.uuid;
              caller_is_client := (
                pg_catalog.current_setting('role', true) IN ('authenticated', 'anon') OR
                pg_catalog.current_setting('request.jwt.claim.role', true) IN ('authenticated', 'anon') OR
                session_user IN ('authenticated', 'anon')
              );
              allow_system_mutation := (
                NOT caller_is_client AND
                pg_catalog.current_setting('app.evenbill_system_mutation', true) = 'true'
              );

              IF TG_OP = 'UPDATE' THEN
                IF (NEW.group_id IS DISTINCT FROM OLD.group_id) THEN
                  RAISE EXCEPTION 'Transferring group membership between groups is strictly forbidden.';
                END IF;
                IF (NEW.user_id IS DISTINCT FROM OLD.user_id) THEN
                  RAISE EXCEPTION 'Changing user_id on group membership is strictly forbidden.';
                END IF;
                IF (NEW.id IS DISTINCT FROM OLD.id) THEN
                  RAISE EXCEPTION 'Membership id is strictly immutable.';
                END IF;
                IF (NEW.joined_at IS DISTINCT FROM OLD.joined_at) THEN
                  RAISE EXCEPTION 'Membership joined_at is strictly immutable.';
                END IF;
              END IF;

              IF (TG_OP = 'UPDATE' AND (OLD.role = 'OWNER' OR NEW.role = 'OWNER')) OR
                 (TG_OP = 'DELETE' AND OLD.role = 'OWNER') THEN
                PERFORM 1 FROM public.groups WHERE id = target_group_id FOR UPDATE;
              END IF;

              IF TG_OP = 'UPDATE' AND (OLD.role != 'OWNER' AND NEW.role = 'OWNER') THEN
                IF caller_is_client AND NOT EXISTS (
                  SELECT 1 FROM public.group_members gm
                  WHERE gm.group_id = target_group_id
                    AND gm.user_id = caller_sub
                    AND gm.role = 'OWNER'
                    AND gm.is_active = true
                ) THEN
                  RAISE EXCEPTION 'Only an existing group OWNER can promote a member to OWNER.';
                END IF;
              END IF;

              IF (TG_OP = 'UPDATE' AND OLD.role = 'OWNER' AND (NEW.role != 'OWNER' OR NEW.is_active = false)) OR
                 (TG_OP = 'DELETE' AND OLD.role = 'OWNER') THEN

                IF caller_is_client AND NOT EXISTS (
                  SELECT 1 FROM public.group_members gm
                  WHERE gm.group_id = target_group_id
                    AND gm.user_id = caller_sub
                    AND gm.role = 'OWNER'
                    AND gm.is_active = true
                ) THEN
                  RAISE EXCEPTION 'Only a group OWNER can demote an existing OWNER.';
                END IF;

                SELECT count(*) INTO remaining_owners
                FROM public.group_members gm
                WHERE gm.group_id = target_group_id
                  AND gm.role = 'OWNER'
                  AND gm.is_active = true
                  AND gm.id != OLD.id;

                IF remaining_owners = 0 THEN
                  SELECT COALESCE(g.is_archived, false) INTO group_is_archived
                  FROM public.groups g
                  WHERE g.id = target_group_id;

                  SELECT count(*) INTO other_active_members
                  FROM public.group_members gm2
                  WHERE gm2.group_id = target_group_id
                    AND gm2.is_active = true
                    AND gm2.id != OLD.id;

                  -- Even trusted backend system teardown can ONLY remove the last OWNER
                  -- when the group is archived OR no other active members remain in the group.
                  IF NOT (allow_system_mutation AND (COALESCE(group_is_archived, true) OR other_active_members = 0)) THEN
                    RAISE EXCEPTION 'Cannot demote or remove the last active OWNER: group must have at least one active OWNER.';
                  END IF;
                END IF;
              END IF;

              IF TG_OP = 'DELETE' THEN
                RETURN OLD;
              ELSE
                RETURN NEW;
              END IF;
            END;
            $$;
        """)


def downgrade() -> None:
    bind = op.get_bind()
    is_pg = bind.dialect.name == "postgresql"
    inspector = sa.inspect(bind)

    if is_pg:
        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_groups_immutable_fields()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            BEGIN
              IF (NEW.created_by IS DISTINCT FROM OLD.created_by) THEN
                RAISE EXCEPTION 'Changing group creator (created_by) is strictly forbidden.';
              END IF;
              IF (NEW.id IS DISTINCT FROM OLD.id) THEN
                RAISE EXCEPTION 'Group id is strictly immutable.';
              END IF;
              IF (NEW.created_at IS DISTINCT FROM OLD.created_at) THEN
                RAISE EXCEPTION 'Group created_at is strictly immutable.';
              END IF;
              RETURN NEW;
            END;
            $$;
        """)

        op.execute("""
            CREATE OR REPLACE FUNCTION public.check_group_members_immutable_fields()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY DEFINER
            SET search_path = ''
            AS $$
            DECLARE
              target_group_id pg_catalog.uuid;
              caller_sub pg_catalog.uuid;
              caller_is_client pg_catalog.bool;
              remaining_owners pg_catalog.int4;
            BEGIN
              target_group_id := COALESCE(NEW.group_id, OLD.group_id);
              caller_sub := NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::pg_catalog.uuid;
              caller_is_client := (
                pg_catalog.current_setting('role', true) IN ('authenticated', 'anon') OR
                pg_catalog.current_setting('request.jwt.claim.role', true) IN ('authenticated', 'anon') OR
                session_user IN ('authenticated', 'anon')
              );

              IF TG_OP = 'UPDATE' THEN
                IF (NEW.group_id IS DISTINCT FROM OLD.group_id) THEN
                  RAISE EXCEPTION 'Transferring group membership between groups is strictly forbidden.';
                END IF;
                IF (NEW.user_id IS DISTINCT FROM OLD.user_id) THEN
                  RAISE EXCEPTION 'Changing user_id on group membership is strictly forbidden.';
                END IF;
                IF (NEW.id IS DISTINCT FROM OLD.id) THEN
                  RAISE EXCEPTION 'Membership id is strictly immutable.';
                END IF;
                IF (NEW.joined_at IS DISTINCT FROM OLD.joined_at) THEN
                  RAISE EXCEPTION 'Membership joined_at is strictly immutable.';
                END IF;
              END IF;

              IF (TG_OP = 'UPDATE' AND (OLD.role = 'OWNER' OR NEW.role = 'OWNER')) OR
                 (TG_OP = 'DELETE' AND OLD.role = 'OWNER') THEN
                PERFORM 1 FROM public.groups WHERE id = target_group_id FOR UPDATE;
              END IF;

              IF TG_OP = 'UPDATE' AND (OLD.role != 'OWNER' AND NEW.role = 'OWNER') THEN
                IF caller_is_client AND NOT EXISTS (
                  SELECT 1 FROM public.group_members gm
                  WHERE gm.group_id = target_group_id
                    AND gm.user_id = caller_sub
                    AND gm.role = 'OWNER'
                    AND gm.is_active = true
                ) THEN
                  RAISE EXCEPTION 'Only an existing group OWNER can promote a member to OWNER.';
                END IF;
              END IF;

              IF (TG_OP = 'UPDATE' AND OLD.role = 'OWNER' AND (NEW.role != 'OWNER' OR NEW.is_active = false)) OR
                 (TG_OP = 'DELETE' AND OLD.role = 'OWNER') THEN
                IF caller_is_client AND NOT EXISTS (
                  SELECT 1 FROM public.group_members gm
                  WHERE gm.group_id = target_group_id
                    AND gm.user_id = caller_sub
                    AND gm.role = 'OWNER'
                    AND gm.is_active = true
                ) THEN
                  RAISE EXCEPTION 'Only a group OWNER can demote an existing OWNER.';
                END IF;

                SELECT count(*) INTO remaining_owners
                FROM public.group_members gm
                WHERE gm.group_id = target_group_id
                  AND gm.role = 'OWNER'
                  AND gm.is_active = true
                  AND gm.id != OLD.id;

                IF remaining_owners = 0 THEN
                  RAISE EXCEPTION 'Cannot demote or remove the last active OWNER: group must have at least one active OWNER.';
                END IF;
              END IF;

              IF TG_OP = 'DELETE' THEN
                RETURN OLD;
              ELSE
                RETURN NEW;
              END IF;
            END;
            $$;
        """)

    existing_indexes = {idx["name"] for idx in inspector.get_indexes("profiles")}
    if "ix_profiles_suspended_at" in existing_indexes:
        op.drop_index("ix_profiles_suspended_at", table_name="profiles")

    profile_cols = {col["name"] for col in inspector.get_columns("profiles")}
    if is_pg:
        if "suspension_reason" in profile_cols:
            op.drop_column("profiles", "suspension_reason")
        if "suspended_by" in profile_cols:
            op.drop_column("profiles", "suspended_by")
        if "suspended_at" in profile_cols:
            op.drop_column("profiles", "suspended_at")
    else:
        fk_names = {fk["name"] for fk in inspector.get_foreign_keys("profiles") if fk.get("name")}
        with op.batch_alter_table("profiles", schema=None) as batch_op:
            if "fk_profiles_suspended_by_profiles" in fk_names:
                batch_op.drop_constraint("fk_profiles_suspended_by_profiles", type_="foreignkey")
            if "suspension_reason" in profile_cols:
                batch_op.drop_column("suspension_reason")
            if "suspended_by" in profile_cols:
                batch_op.drop_column("suspended_by")
            if "suspended_at" in profile_cols:
                batch_op.drop_column("suspended_at")
