"""
Integration Tests for Phase 4 & Phase 5 Production Lifecycle Controls:
- Alembic 0010 migration upgrade/downgrade on SQLite + PG trigger SQL safety checks
- Super Admin self-protection on self-delete, suspend, and force-remove
- Manual Pro grant creates PRO_GRANTED in-app notification + one-time popup claim on /subscriptions/me
- Account suspend/reactivate with token/session invalidation & financial mutation protection
- Forced user removal preview & execution preserving historical unsettled ledger + transferring group ownership
"""

from pathlib import Path
import time
import uuid

import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.admin import AdminAuditLog
from app.models.group import Group, GroupMember
from app.models.notification import Notification
from app.models.user import User
from tests.integration.test_super_admin_security_and_subscriptions import (
    SUPER_ADMIN_EMAIL,
    _forge_supabase_hs256_token,
    _register_and_login,
)


async def _create_verified_super_admin(
    client: AsyncClient,
) -> dict:
    uid = str(uuid.uuid4())
    tok = _forge_supabase_hs256_token(
        sub=uid,
        email=SUPER_ADMIN_EMAIL,
        email_verified=True,
        user_metadata={"full_name": "Abhay Super Admin"},
    )
    me_res = await client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert me_res.status_code == 200, me_res.text
    assert me_res.json()["data"]["is_super_admin"] is True
    return {
        "id": uid,
        "email": SUPER_ADMIN_EMAIL,
        "token": tok,
        "headers": {"Authorization": f"Bearer {tok}"},
    }


def test_alembic_0010_upgrade_and_downgrade_sqlite_and_pg_trigger_sql(
    tmp_path: Path,
    monkeypatch,
):
    from alembic import command
    from alembic.config import Config
    import sqlalchemy as sa

    db_file = tmp_path / "alembic_0010.db"
    monkeypatch.setattr(settings, "DATABASE_URL", f"sqlite+aiosqlite:///{db_file}")
    backend_dir = Path(__file__).resolve().parents[2]
    cfg = Config(str(backend_dir / "alembic.ini"))
    cfg.set_main_option("script_location", str(backend_dir / "alembic"))
    cfg.set_main_option("sqlalchemy.url", f"sqlite+pysqlite:///{db_file}")

    command.upgrade(cfg, "head")
    eng = sa.create_engine(f"sqlite+pysqlite:///{db_file}")
    insp = sa.inspect(eng)
    profile_cols = {c["name"] for c in insp.get_columns("profiles")}
    assert {"suspended_at", "suspended_by", "suspension_reason"}.issubset(profile_cols)
    profile_indexes = {i["name"] for i in insp.get_indexes("profiles")}
    assert "ix_profiles_suspended_at" in profile_indexes

    command.downgrade(cfg, "0009_support_and_deletion")
    insp_after = sa.inspect(eng)
    cols_after = {c["name"] for c in insp_after.get_columns("profiles")}
    assert "suspended_at" not in cols_after
    assert "suspended_by" not in cols_after
    assert "suspension_reason" not in cols_after

    command.upgrade(cfg, "head")
    eng.dispose()

    # Inspect migration 0010 PostgreSQL trigger hardening to confirm client roles stay blocked
    mig_src = (
        backend_dir / "alembic" / "versions" / "0010_admin_suspension_and_deletion_triggers.py"
    ).read_text(encoding="utf-8")
    assert "caller_is_client" in mig_src
    assert "NOT caller_is_client" in mig_src
    assert "app.evenbill_system_mutation" in mig_src


@pytest.mark.asyncio
async def test_super_admin_self_protection_on_delete_suspend_and_force_remove(
    client: AsyncClient,
):
    admin = await _create_verified_super_admin(client)

    elig_res = await client.get(
        "/api/v1/users/me/deletion-eligibility",
        headers=admin["headers"],
    )
    assert elig_res.status_code == 200
    elig_data = elig_res.json()["data"]
    assert elig_data["eligible"] is False
    assert any(
        b["code"] == "SUPER_ADMIN_SELF_DELETE_FORBIDDEN" for b in elig_data["blockers"]
    )

    del_post = await client.post(
        "/api/v1/users/me/delete",
        headers=admin["headers"],
        json={"confirmation_text": "DELETE"},
    )
    assert del_post.status_code == 403
    assert del_post.json()["detail"]["code"] == "SUPER_ADMIN_SELF_DELETE_FORBIDDEN"

    del_direct = await client.delete("/api/v1/users/me", headers=admin["headers"])
    assert del_direct.status_code == 403

    suspend_self = await client.post(
        f"/api/v1/admin/users/{admin['id']}/suspend",
        headers=admin["headers"],
        json={"reason": "Attempt self suspend"},
    )
    assert suspend_self.status_code == 403

    force_remove_self = await client.post(
        f"/api/v1/admin/users/{admin['id']}/force-remove",
        headers=admin["headers"],
        json={"confirmation_text": "REMOVE", "reason": "Attempt self remove"},
    )
    assert force_remove_self.status_code == 403


@pytest.mark.asyncio
async def test_admin_pro_grant_notification_and_one_time_popup_claim(
    client: AsyncClient,
    db_session: AsyncSession,
):
    admin = await _create_verified_super_admin(client)
    user = await _register_and_login(
        client,
        db_session,
        email="pro.popup@evenbill.app",
        full_name="Pro Popup User",
    )

    grant_res = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/grant",
        headers={**admin["headers"], "Idempotency-Key": "pro-popup-grant-1"},
        json={"duration_preset": "30d", "reason": "Reward loyal tester"},
    )
    assert grant_res.status_code == 200, grant_res.text

    notifs_res = await client.get("/api/v1/notifications/", headers=user["headers"])
    assert notifs_res.status_code == 200
    pro_notifs = [
        n
        for n in notifs_res.json()["data"]["items"]
        if n["notification_type"] == "PRO_GRANTED"
    ]
    assert len(pro_notifs) == 1
    assert pro_notifs[0]["is_read"] is False
    notif_id = pro_notifs[0]["id"]

    # Entitlement summary carries pending_pro_grant_notice until acknowledged
    ent_1 = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent_1.status_code == 200
    ent_data_1 = ent_1.json()["data"]
    assert ent_data_1["is_pro"] is True
    assert ent_data_1["pending_pro_grant_notice"] is not None
    assert ent_data_1["pending_pro_grant_notice"]["notification_id"] == notif_id

    # Mark notification read -> subsequent fetch must NOT repeat the popup
    read_res = await client.post(
        f"/api/v1/notifications/{notif_id}/read",
        headers=user["headers"],
    )
    assert read_res.status_code == 200
    assert read_res.json()["data"]["is_read"] is True

    ent_2 = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent_2.status_code == 200
    assert ent_2.json()["data"]["pending_pro_grant_notice"] is None


@pytest.mark.asyncio
async def test_admin_suspend_and_reactivate_enforces_access_and_financial_blocks(
    client: AsyncClient,
    db_session: AsyncSession,
):
    admin = await _create_verified_super_admin(client)
    alice = await _register_and_login(
        client,
        db_session,
        email="suspend.alice@evenbill.app",
        full_name="Suspend Alice",
    )
    bob = await _register_and_login(
        client,
        db_session,
        email="suspend.bob@evenbill.app",
        full_name="Suspend Bob",
    )

    suspend_res = await client.post(
        f"/api/v1/admin/users/{alice['id']}/suspend",
        headers={**admin["headers"], "Idempotency-Key": "suspend-alice-1"},
        json={"reason": "Suspicious automated chargebacks"},
    )
    assert suspend_res.status_code == 200, suspend_res.text
    suspended_detail = suspend_res.json()["data"]["user"]
    assert suspended_detail["is_suspended"] is True
    assert suspended_detail["is_active"] is False
    assert suspended_detail["suspension_reason"] == "Suspicious automated chargebacks"

    # Existing session AND even a fresh Supabase JWT for suspended Alice are rejected with 403 ACCOUNT_SUSPENDED
    old_tok_res = await client.get("/api/v1/auth/me", headers=alice["headers"])
    assert old_tok_res.status_code == 403
    assert old_tok_res.json()["detail"]["code"] == "ACCOUNT_SUSPENDED"

    fresh_supa_tok = _forge_supabase_hs256_token(
        sub=alice["id"],
        email="suspend.alice@evenbill.app",
        email_verified=True,
    )
    fresh_res = await client.get(
        "/api/v1/groups/",
        headers={"Authorization": f"Bearer {fresh_supa_tok}"},
    )
    assert fresh_res.status_code == 403
    assert fresh_res.json()["detail"]["code"] == "ACCOUNT_SUSPENDED"

    # Login endpoint also refuses suspended accounts
    login_blocked = await client.post(
        "/api/v1/auth/login",
        json={"email": "suspend.alice@evenbill.app", "password": "StrongPassword!234"},
    )
    assert login_blocked.status_code in (401, 403)

    # Financial write referencing suspended Alice is rejected
    expense_with_suspended = await client.post(
        "/api/v1/expenses/",
        headers=bob["headers"],
        json={
            "description": "Blocked split with suspended account",
            "total_amount": 500.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [bob["id"], alice["id"]],
        },
    )
    assert expense_with_suspended.status_code == 403

    # Filter list & audit log verify suspension visibility
    list_susp = await client.get(
        "/api/v1/admin/users?status=suspended",
        headers=admin["headers"],
    )
    assert list_susp.status_code == 200
    assert any(u["id"] == alice["id"] and u["is_suspended"] for u in list_susp.json()["data"]["items"])

    # Reactivate Alice -> login & access work cleanly again
    reactivate_res = await client.post(
        f"/api/v1/admin/users/{alice['id']}/reactivate",
        headers={**admin["headers"], "Idempotency-Key": "reactivate-alice-1"},
        json={"reason": "Customer verified identity"},
    )
    assert reactivate_res.status_code == 200, reactivate_res.text
    react_user = reactivate_res.json()["data"]["user"]
    assert react_user["is_suspended"] is False
    assert react_user["is_active"] is True
    assert react_user["suspension_reason"] is None

    relogin = await client.post(
        "/api/v1/auth/login",
        json={"email": "suspend.alice@evenbill.app", "password": "StrongPassword!234"},
    )
    assert relogin.status_code == 200, relogin.text
    new_tok = relogin.json()["data"]["access_token"]
    assert (
        await client.get("/api/v1/auth/me", headers={"Authorization": f"Bearer {new_tok}"})
    ).status_code == 200


@pytest.mark.asyncio
async def test_admin_force_remove_user_with_unsettled_balances_preserves_ledger_and_transfers_ownership(
    client: AsyncClient,
    db_session: AsyncSession,
):
    admin = await _create_verified_super_admin(client)
    owner = await _register_and_login(
        client,
        db_session,
        email="forceremove.owner@evenbill.app",
        full_name="Force Owner",
        currency="USD",
    )
    member = await _register_and_login(
        client,
        db_session,
        email="forceremove.member@evenbill.app",
        full_name="Force Member",
        currency="USD",
    )

    grp_res = await client.post(
        "/api/v1/groups/",
        headers=owner["headers"],
        json={"name": "Force Transfer Group", "base_currency": "USD"},
    )
    assert grp_res.status_code == 201
    grp_data = grp_res.json()["data"]
    gid = grp_data["id"]

    assert (
        await client.post(
            f"/api/v1/groups/join/{grp_data['invite_code']}",
            headers=member["headers"],
        )
    ).status_code == 200

    # Owner pays $10 split equally -> Member owes Owner $5 (within Free daily INR cap)
    exp_res = await client.post(
        "/api/v1/expenses/",
        headers=owner["headers"],
        json={
            "group_id": gid,
            "description": "Shared Hotel",
            "total_amount": 10.0,
            "currency": "USD",
            "split_type": "EQUAL",
            "payers": [{"user_id": owner["id"], "amount_paid": 10.0}],
            "participant_ids": [owner["id"], member["id"]],
        },
    )
    assert exp_res.status_code == 201, exp_res.text

    # Self-deletion is blocked due to unsettled balance & sole group ownership
    assert (
        await client.post(
            "/api/v1/users/me/delete",
            headers=owner["headers"],
            json={"confirmation_text": "DELETE", "password": "StrongPassword!234"},
        )
    ).status_code == 409

    # Removal preview reports unresolved balance, owned group successor, and membership detail
    preview_res = await client.get(
        f"/api/v1/admin/users/{owner['id']}/removal-preview",
        headers=admin["headers"],
    )
    assert preview_res.status_code == 200, preview_res.text
    preview = preview_res.json()["data"]
    assert preview["can_force_remove"] is True
    assert preview["group_memberships_count"] >= 1
    assert any(b["group_id"] == gid for b in preview["unresolved_balances"])
    assert any(
        g["group_id"] == gid
        and g["resolution_action"] == "TRANSFER_OWNERSHIP"
        and g["successor_email"] == "forceremove.member@evenbill.app"
        for g in preview["owned_groups"]
    )

    # Wrong confirmation string fails validation (422)
    bad_confirm = await client.post(
        f"/api/v1/admin/users/{owner['id']}/force-remove",
        headers=admin["headers"],
        json={"confirmation_text": "DELETE", "reason": "Confirmed removal"},
    )
    assert bad_confirm.status_code == 422

    # Valid forced removal succeeds, anonymizes Owner, transfers group to Member, preserves -$5 ledger
    remove_res = await client.post(
        f"/api/v1/admin/users/{owner['id']}/force-remove",
        headers={**admin["headers"], "Idempotency-Key": "force-rem-1"},
        json={"confirmation_text": "REMOVE", "reason": "Confirmed fraud enforcement"},
    )
    assert remove_res.status_code == 200, remove_res.text
    remove_data = remove_res.json()["data"]
    assert remove_data["status"] == "anonymized_and_deleted"

    grp_after = await db_session.get(Group, gid)
    assert grp_after is not None
    assert grp_after.created_by == member["id"]

    member_detail = await client.get(f"/api/v1/groups/{gid}", headers=member["headers"])
    assert member_detail.status_code == 200
    net_balances = member_detail.json()["data"]["net_balances"]
    member_net = next(item for item in net_balances if item["user_id"] == member["id"])
    assert float(member_net["net_balance"]) == -5.0
    former_owner = next(item for item in net_balances if item["user_id"] == owner["id"])
    assert float(former_owner["net_balance"]) == 5.0

    # Former owner's PII is scrubbed and audit log persisted
    scrubbed = await db_session.get(User, owner["id"])
    assert scrubbed is not None
    assert scrubbed.full_name == "Former Member"
    assert scrubbed.is_active is False

    audits = (
        await db_session.execute(
            select(AdminAuditLog).where(
                AdminAuditLog.target_user_id == owner["id"],
                AdminAuditLog.action_type == "ADMIN_FORCED_USER_REMOVAL",
            )
        )
    ).scalars().all()
    assert len(audits) == 1
