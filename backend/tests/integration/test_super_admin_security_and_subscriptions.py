"""
Integration Security & Functional Tests for EvenBill Super Admin Panel & Subscription Grants.
"""

from datetime import datetime, timedelta, timezone
import asyncio
import time
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.admin import AdminAuditLog, AdminSubscriptionGrant
from app.models.expense import Expense
from app.models.user import Subscription, User


SUPER_ADMIN_EMAIL = "abhaygupta26nov11@gmail.com"


async def _register_and_login(
    client: AsyncClient,
    db_session: AsyncSession,
    *,
    email: str,
    full_name: str,
    currency: str = "INR",
    verified: bool = True,
    active: bool = True,
) -> dict:
    reg = await client.post(
        "/api/v1/auth/register",
        json={
            "email": email,
            "password": "StrongPassword!234",
            "full_name": full_name,
            "default_currency": currency,
            "timezone": "Asia/Kolkata",
        },
    )
    assert reg.status_code == 201, reg.text
    user_id = reg.json()["data"]["id"]

    db_user = await db_session.get(User, user_id)
    assert db_user is not None
    db_user.is_verified = verified
    db_user.is_active = active
    await db_session.commit()

    if not active:
        return {"id": user_id, "email": email, "name": full_name, "token": None, "headers": {}}

    login = await client.post(
        "/api/v1/auth/login",
        json={"email": email, "password": "StrongPassword!234"},
    )
    assert login.status_code == 200, login.text
    token = login.json()["data"]["access_token"]
    return {
        "id": user_id,
        "email": email,
        "name": full_name,
        "token": token,
        "headers": {"Authorization": f"Bearer {token}"},
    }


def _forge_supabase_hs256_token(
    *,
    sub: str,
    email: str,
    email_verified: bool | None = True,
    user_metadata: dict | None = None,
    app_metadata: dict | None = None,
) -> str:
    payload: dict = {
        "sub": sub,
        "email": email,
        "aud": settings.SUPABASE_AUDIENCE,
        "iss": settings.supabase_issuer,
        "exp": int(time.time()) + 3600,
    }
    if email_verified is not None:
        payload["email_verified"] = email_verified
    if user_metadata is not None:
        payload["user_metadata"] = user_metadata
    if app_metadata is not None:
        payload["app_metadata"] = app_metadata
    return jwt.encode(payload, settings.SECRET_KEY, algorithm="HS256")


@pytest.mark.asyncio
async def test_unauthenticated_and_non_admin_rbac_enforced(
    client: AsyncClient, db_session: AsyncSession
):
    ordinary = await _register_and_login(
        client,
        db_session,
        email="ordinary.user@evenbill.app",
        full_name="Ordinary User",
    )

    admin_gets = [
        "/api/v1/admin/overview",
        "/api/v1/admin/users",
        f"/api/v1/admin/users/{ordinary['id']}",
        f"/api/v1/admin/users/{ordinary['id']}/subscription",
        "/api/v1/admin/audit-logs",
    ]
    admin_posts = [
        (
            f"/api/v1/admin/users/{ordinary['id']}/subscription/grant",
            {"duration_preset": "30d", "reason": "Unauthorized escalation attempt"},
        ),
        (
            f"/api/v1/admin/users/{ordinary['id']}/subscription/extend",
            {"extend_days": 30, "reason": "Unauthorized extension attempt"},
        ),
        (
            f"/api/v1/admin/users/{ordinary['id']}/subscription/revoke",
            {"reason": "Unauthorized revoke attempt"},
        ),
        (
            "/api/v1/subscriptions/override",
            {"user_id": ordinary["id"], "tier": "PRO_ANNUAL", "status": "ACTIVE"},
        ),
    ]

    # 1. Unauthenticated requests -> 401/403 HTTPBearer rejection
    for path in admin_gets:
        resp = await client.get(path)
        assert resp.status_code in (401, 403), f"Expected 401/403 for unauth GET {path}, got {resp.status_code}"
    for path, body in admin_posts:
        resp = await client.post(path, json=body)
        assert resp.status_code in (401, 403), f"Expected 401/403 for unauth POST {path}, got {resp.status_code}"

    # 2. Authenticated ordinary user -> 403 Forbidden across every admin route & /subscriptions/override
    for path in admin_gets:
        resp = await client.get(path, headers=ordinary["headers"])
        assert resp.status_code == 403, f"Expected 403 for user GET {path}, got {resp.status_code}"
    for path, body in admin_posts:
        resp = await client.post(path, json=body, headers=ordinary["headers"])
        assert resp.status_code == 403, f"Expected 403 for user POST {path}, got {resp.status_code}"

    # 3. /auth/me reports is_super_admin=False and self-promotion payloads are ignored
    me = await client.get("/api/v1/auth/me", headers=ordinary["headers"])
    assert me.status_code == 200
    assert me.json()["data"]["is_super_admin"] is False

    tamper_put = await client.put(
        "/api/v1/users/me",
        headers=ordinary["headers"],
        json={
            "full_name": "Ordinary Renamed",
            "is_super_admin": True,
            "is_pro": True,
            "is_verified": True,
            "email": SUPER_ADMIN_EMAIL,
        },
    )
    assert tamper_put.status_code == 200
    updated_data = tamper_put.json()["data"]
    assert updated_data["email"] == "ordinary.user@evenbill.app"
    assert updated_data["is_super_admin"] is False
    assert updated_data["is_pro"] is False


@pytest.mark.asyncio
async def test_super_admin_fail_closed_identity_checks_and_production_blocks(
    client: AsyncClient, db_session: AsyncSession, monkeypatch
):
    # 1. Account with super admin email but unverified DB/JWT fails closed
    unverified_admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Unverified",
        verified=False,
    )
    me_unv = await client.get("/api/v1/auth/me", headers=unverified_admin["headers"])
    assert me_unv.status_code == 200
    assert me_unv.json()["data"]["is_super_admin"] is False
    assert (
        await client.get("/api/v1/admin/overview", headers=unverified_admin["headers"])
    ).status_code == 403

    # Mark DB user verified now
    db_admin = await db_session.get(User, unverified_admin["id"])
    assert db_admin is not None
    db_admin.is_verified = True
    await db_session.commit()

    # 2. User-editable user_metadata={"email_verified": True} without top-level email_verified fails closed
    spoofed_meta_tok = _forge_supabase_hs256_token(
        sub=unverified_admin["id"],
        email=SUPER_ADMIN_EMAIL,
        email_verified=False,
        user_metadata={"email_verified": True},
    )
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {spoofed_meta_tok}"},
        )
    ).status_code == 403

    # 3. JWT carrying a mismatched non-admin email despite admin UUID fails closed
    mismatched_tok = _forge_supabase_hs256_token(
        sub=unverified_admin["id"],
        email="other@evenbill.app",
        email_verified=True,
    )
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {mismatched_tok}"},
        )
    ).status_code == 403

    # 4. Deactivated Super Admin fails closed
    db_admin.is_active = False
    await db_session.commit()
    valid_supa_tok = _forge_supabase_hs256_token(
        sub=unverified_admin["id"],
        email=SUPER_ADMIN_EMAIL,
        email_verified=True,
    )
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {valid_supa_tok}"},
        )
    ).status_code == 403

    # Restore active verified admin
    db_admin.is_active = True
    await db_session.commit()

    # 5. Verified active Super Admin via uppercase/mixed-case JWT email works cleanly
    mixed_case_tok = _forge_supabase_hs256_token(
        sub=unverified_admin["id"],
        email="AbhayGupta26Nov11@Gmail.com",
        email_verified=True,
    )
    ok_me = await client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {mixed_case_tok}"},
    )
    assert ok_me.status_code == 200
    assert ok_me.json()["data"]["is_super_admin"] is True
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {mixed_case_tok}"},
        )
    ).status_code == 200

    # 6. Production environment blocks ordinary user mock-upgrade & legacy /auth/oauth fallback
    ordinary = await _register_and_login(
        client,
        db_session,
        email="prod.guard@evenbill.app",
        full_name="Prod Guard",
    )
    from app.core.rate_limit import limiter

    async def _allow_rate_limit(*args, **kwargs):
        return True, 0

    monkeypatch.setattr(settings, "ENVIRONMENT", "production")
    monkeypatch.setattr(limiter, "is_allowed_async", _allow_rate_limit)
    assert (
        await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            json={"tier": "PRO_MONTHLY"},
            headers=ordinary["headers"],
        )
    ).status_code == 403
    assert (
        await client.post(
            "/api/v1/auth/oauth",
            json={"provider": "apple", "email": SUPER_ADMIN_EMAIL},
        )
    ).status_code == 403


@pytest.mark.asyncio
async def test_grant_extend_revoke_pro_and_daily_1500_limit_lifecycle(
    client: AsyncClient, db_session: AsyncSession
):
    admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Super Admin",
        verified=True,
    )
    user = await _register_and_login(
        client,
        db_session,
        email="target.free@evenbill.app",
        full_name="Target Free User",
        currency="INR",
        verified=True,
    )

    # Confirm initial Free daily limit blocks 1600 INR after 1500 INR spent
    r_1500 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Free Cap Test",
            "total_amount": 1500.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r_1500.status_code == 201, r_1500.text

    r_blocked = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Blocked Over Cap",
            "total_amount": 100.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r_blocked.status_code == 403

    # Grant rejects missing/short reason and past dates
    bad_reason = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/grant",
        headers=admin["headers"],
        json={"duration_preset": "30d", "reason": "  "},
    )
    assert bad_reason.status_code == 422

    past_dt = (datetime.now(timezone.utc) - timedelta(days=2)).isoformat()
    bad_date = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/grant",
        headers=admin["headers"],
        json={
            "duration_preset": "custom",
            "expires_at": past_dt,
            "reason": "Testing past expiry validation",
        },
    )
    assert bad_date.status_code == 422

    # Grant 30 days manual Pro with idempotency key
    idem_grant = "grant-key-001"
    grant_resp = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/grant",
        headers={**admin["headers"], "Idempotency-Key": idem_grant},
        json={
            "duration_preset": "30d",
            "reason": "Early supporter beta grant",
        },
    )
    assert grant_resp.status_code == 200, grant_resp.text
    g_data = grant_resp.json()["data"]
    assert g_data["idempotent_replay"] is False
    assert g_data["subscription"]["is_pro"] is True
    assert g_data["subscription"]["plan"] == "PRO"
    assert g_data["subscription"]["entitlement_source"] == "ADMIN_MANUAL"
    assert g_data["audit_log"]["action_type"] == "PRO_GRANTED"

    # Replaying identical Idempotency-Key returns idempotent_replay=True without duplicate rows
    replay_resp = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/grant",
        headers={**admin["headers"], "Idempotency-Key": idem_grant},
        json={
            "duration_preset": "30d",
            "reason": "Early supporter beta grant",
        },
    )
    assert replay_resp.status_code == 200
    assert replay_resp.json()["data"]["idempotent_replay"] is True

    # Reusing same Idempotency-Key on a different user returns 409 Conflict
    second_user = await _register_and_login(
        client,
        db_session,
        email="second.target@evenbill.app",
        full_name="Second Target",
        currency="INR",
        verified=True,
    )
    conflict_resp = await client.post(
        f"/api/v1/admin/users/{second_user['id']}/subscription/grant",
        headers={**admin["headers"], "Idempotency-Key": idem_grant},
        json={"duration_preset": "30d", "reason": "Mismatched target replay"},
    )
    assert conflict_resp.status_code == 409

    # Target user immediately sees Pro entitlement and can exceed ₹1,500 daily cap
    sub_me = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert sub_me.status_code == 200
    assert sub_me.json()["data"]["is_pro"] is True
    assert sub_me.json()["data"]["entitlement_source"] == "ADMIN_MANUAL"
    assert sub_me.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["limit"] is None

    r_pro_expense = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Pro Unlimited Expense",
            "total_amount": 5000.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r_pro_expense.status_code == 201, r_pro_expense.text

    # Extend by 90 days -> preserves remaining ~30d (total ~120d)
    first_exp = datetime.fromisoformat(g_data["subscription"]["effective_expires_at"])
    ext_resp = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/extend",
        headers=admin["headers"],
        json={"duration_preset": "90d", "reason": "Extended ambassador reward"},
    )
    assert ext_resp.status_code == 200, ext_resp.text
    new_exp = datetime.fromisoformat(
        ext_resp.json()["data"]["subscription"]["effective_expires_at"]
    )
    diff_days = (new_exp - first_exp).total_seconds() / 86400.0
    assert 89.9 <= diff_days <= 90.1

    # Explicit custom expiration update writes SUBSCRIPTION_EXPIRATION_CHANGED
    custom_exp = datetime.now(timezone.utc) + timedelta(days=45)
    exp_change_resp = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/extend",
        headers=admin["headers"],
        json={
            "duration_preset": "custom",
            "expires_at": custom_exp.isoformat(),
            "reason": "Adjusted manual expiration window",
        },
    )
    assert exp_change_resp.status_code == 200
    assert (
        exp_change_resp.json()["data"]["audit_log"]["action_type"]
        == "SUBSCRIPTION_EXPIRATION_CHANGED"
    )

    # Revoke manual grant -> immediately re-applies Free ₹1,500 daily cap without deleting historical expenses
    revoke_resp = await client.post(
        f"/api/v1/admin/users/{user['id']}/subscription/revoke",
        headers=admin["headers"],
        json={"reason": "Promotional grant concluded"},
    )
    assert revoke_resp.status_code == 200, revoke_resp.text
    rev_data = revoke_resp.json()["data"]
    assert rev_data["subscription"]["is_pro"] is False
    assert rev_data["subscription"]["plan"] == "FREE"
    assert rev_data["subscription"]["status"] == "REVOKED"
    assert rev_data["audit_log"]["action_type"] == "PRO_REVOKED"

    # Prior Pro expenses STILL exist in the database and user is now blocked over ₹1,500 today
    exp_res = await db_session.execute(
        select(Expense).where(
            Expense.created_by == user["id"], Expense.is_deleted == False
        )
    )
    assert len(exp_res.scalars().all()) >= 2

    blocked_again = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Post-Revoke Blocked Expense",
            "total_amount": 50.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert blocked_again.status_code == 403

    # Verify Audit Logs endpoint captures full ledger accurately
    logs_resp = await client.get(
        f"/api/v1/admin/audit-logs?target_user_id={user['id']}",
        headers=admin["headers"],
    )
    assert logs_resp.status_code == 200
    logs_data = logs_resp.json()["data"]
    action_types = [item["action_type"] for item in logs_data["items"]]
    assert action_types == [
        "PRO_REVOKED",
        "SUBSCRIPTION_EXPIRATION_CHANGED",
        "PRO_EXTENDED",
        "PRO_GRANTED",
    ]


@pytest.mark.asyncio
async def test_paid_subscription_preserved_when_manual_grant_revoked_and_expired_grants_revert(
    client: AsyncClient, db_session: AsyncSession
):
    admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Super Admin",
        verified=True,
    )
    paid_user = await _register_and_login(
        client,
        db_session,
        email="paid.customer@evenbill.app",
        full_name="Paid Customer",
        verified=True,
    )
    expired_user = await _register_and_login(
        client,
        db_session,
        email="expired.grant@evenbill.app",
        full_name="Expired Grant User",
        verified=True,
    )

    # 1. Seed legitimate App Store paid subscription for paid_user
    future_billing = datetime.now(timezone.utc) + timedelta(days=60)
    paid_sub = Subscription(
        user_id=paid_user["id"],
        tier="PRO_ANNUAL",
        status="ACTIVE",
        store="APPLE_APP_STORE",
        original_transaction_id=f"apple_tx_{uuid.uuid4().hex[:10]}",
        expires_at=future_billing,
    )
    db_session.add(paid_sub)
    await db_session.commit()

    # Revoking when user has NO manual grant fails cleanly with 400 and leaves paid subscription untouched
    no_grant_rev = await client.post(
        f"/api/v1/admin/users/{paid_user['id']}/subscription/revoke",
        headers=admin["headers"],
        json={"reason": "Should fail because only paid billing exists"},
    )
    assert no_grant_rev.status_code == 400

    # Grant additive Lifetime manual Pro alongside active paid subscription
    lifetime_grant = await client.post(
        f"/api/v1/admin/users/{paid_user['id']}/subscription/grant",
        headers=admin["headers"],
        json={"duration_preset": "lifetime", "reason": "VIP manual bonus"},
    )
    assert lifetime_grant.status_code == 200
    lt_sub = lifetime_grant.json()["data"]["subscription"]
    assert lt_sub["entitlement_source"] == "PAID_AND_ADMIN"
    assert lt_sub["is_lifetime"] is True

    # Revoke the manual grant ONLY -> paid APPLE_APP_STORE subscription stays ACTIVE!
    rev_manual = await client.post(
        f"/api/v1/admin/users/{paid_user['id']}/subscription/revoke",
        headers=admin["headers"],
        json={"reason": "Remove extra manual VIP grant"},
    )
    assert rev_manual.status_code == 200
    after_rev = rev_manual.json()["data"]["subscription"]
    assert after_rev["is_pro"] is True
    assert after_rev["entitlement_source"] == "APPLE_APP_STORE"
    assert after_rev["active_paid_subscription"]["status"] == "ACTIVE"

    # 2. Seed naturally expired manual grant on expired_user -> reverts to FREE
    past_start = datetime.now(timezone.utc) - timedelta(days=10)
    past_exp = datetime.now(timezone.utc) - timedelta(minutes=5)
    db_session.add(
        AdminSubscriptionGrant(
            user_id=expired_user["id"],
            granted_by=admin["id"],
            granted_by_email=admin["email"],
            grant_reason="Old expired campaign",
            is_lifetime=False,
            starts_at=past_start,
            expires_at=past_exp,
            created_at=past_start,
            updated_at=past_start,
        )
    )
    await db_session.commit()

    ent_exp = await client.get(
        "/api/v1/subscriptions/me",
        headers=expired_user["headers"],
    )
    assert ent_exp.status_code == 200
    assert ent_exp.json()["data"]["is_pro"] is False
    assert ent_exp.json()["data"]["plan"] == "FREE"
    assert ent_exp.json()["data"]["status"] == "EXPIRED"

    # 3. Verify Overview & Paginated Search / Filters
    ov = await client.get("/api/v1/admin/overview", headers=admin["headers"])
    assert ov.status_code == 200
    ov_data = ov.json()["data"]
    assert ov_data["total_users"] >= 3
    assert ov_data["paid_pro_users"] >= 1
    assert ov_data["active_pro_users"] >= 1
    assert ov_data["revoked_or_expired_manual_grants"] >= 2

    search_paid = await client.get(
        "/api/v1/admin/users?search=paid.customer&limit=10&offset=0",
        headers=admin["headers"],
    )
    assert search_paid.status_code == 200
    s_data = search_paid.json()["data"]
    assert s_data["total"] == 1
    assert s_data["items"][0]["email"] == "paid.customer@evenbill.app"

    filter_expired = await client.get(
        "/api/v1/admin/users?plan=EXPIRED",
        headers=admin["headers"],
    )
    assert filter_expired.status_code == 200
    expired_emails = [u["email"] for u in filter_expired.json()["data"]["items"]]
    assert "expired.grant@evenbill.app" in expired_emails
    assert ov_data["expired_subscriptions"] >= 1
    assert len(ov_data["recent_created_users"]) >= 1


@pytest.mark.asyncio
async def test_admin_self_modification_blocked_invalid_jwt_and_cross_account_isolation(
    client: AsyncClient, db_session: AsyncSession
):
    admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Super Admin",
        verified=True,
    )
    user_a = await _register_and_login(
        client,
        db_session,
        email="isolated.a@evenbill.app",
        full_name="Isolated User A",
        verified=True,
    )
    user_b = await _register_and_login(
        client,
        db_session,
        email="isolated.b@evenbill.app",
        full_name="Isolated User B",
        verified=True,
    )

    # 1. Invalid / wrong-signature / expired JWTs -> 401 across admin endpoints
    bad_sig_tok = jwt.encode(
        {
            "sub": admin["id"],
            "email": SUPER_ADMIN_EMAIL,
            "email_verified": True,
            "aud": settings.SUPABASE_AUDIENCE,
            "iss": settings.supabase_issuer,
            "exp": int(time.time()) + 3600,
        },
        "completely-wrong-signing-secret-123456",
        algorithm="HS256",
    )
    expired_tok = jwt.encode(
        {
            "sub": admin["id"],
            "email": SUPER_ADMIN_EMAIL,
            "email_verified": True,
            "aud": settings.SUPABASE_AUDIENCE,
            "iss": settings.supabase_issuer,
            "exp": int(time.time()) - 120,
        },
        settings.SECRET_KEY,
        algorithm="HS256",
    )
    for bad_tok in (bad_sig_tok, expired_tok, "malformed.jwt.value"):
        assert (
            await client.get(
                "/api/v1/admin/overview",
                headers={"Authorization": f"Bearer {bad_tok}"},
            )
        ).status_code == 401
        assert (
            await client.get(
                "/api/v1/admin/config",
                headers={"Authorization": f"Bearer {bad_tok}"},
            )
        ).status_code == 401

    # 2. Prevent administrator from granting/extending/revoking their own privileges via User Management
    assert (
        await client.post(
            f"/api/v1/admin/users/{admin['id']}/subscription/grant",
            headers=admin["headers"],
            json={"duration_preset": "lifetime", "reason": "Self grant test"},
        )
    ).status_code == 403
    assert (
        await client.post(
            f"/api/v1/admin/users/{admin['id']}/subscription/extend",
            headers=admin["headers"],
            json={"extend_days": 30, "reason": "Self extend test"},
        )
    ).status_code == 403
    assert (
        await client.post(
            f"/api/v1/admin/users/{admin['id']}/subscription/revoke",
            headers=admin["headers"],
            json={"reason": "Self revoke test"},
        )
    ).status_code == 403

    # 3. Cross-account isolation: granting Pro to User A does NOT unlock User B or leak audit logs
    grant_a = await client.post(
        f"/api/v1/admin/users/{user_a['id']}/subscription/grant",
        headers=admin["headers"],
        json={"duration_preset": "30d", "reason": "Unlock A only"},
    )
    assert grant_a.status_code == 200

    ent_a = await client.get("/api/v1/subscriptions/me", headers=user_a["headers"])
    ent_b = await client.get("/api/v1/subscriptions/me", headers=user_b["headers"])
    assert ent_a.json()["data"]["is_pro"] is True
    assert ent_b.json()["data"]["is_pro"] is False

    # User B cannot access User A detail or audit logs
    assert (
        await client.get(
            f"/api/v1/admin/users/{user_a['id']}", headers=user_b["headers"]
        )
    ).status_code == 403
    assert (
        await client.get(
            f"/api/v1/admin/audit-logs?target_user_id={user_a['id']}",
            headers=user_b["headers"],
        )
    ).status_code == 403


@pytest.mark.asyncio
async def test_plan_configuration_enforcement_validation_and_concurrent_grants(
    client: AsyncClient, db_session: AsyncSession, tmp_path
):
    admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Super Admin",
        verified=True,
    )
    free_user = await _register_and_login(
        client,
        db_session,
        email="cfg.free@evenbill.app",
        full_name="Config Free User",
        currency="INR",
        verified=True,
    )
    pro_user = await _register_and_login(
        client,
        db_session,
        email="cfg.pro@evenbill.app",
        full_name="Config Pro User",
        currency="INR",
        verified=True,
    )

    # 1. Non-admin cannot read or update config; extra allowlist fields rejected (422)
    assert (
        await client.get("/api/v1/admin/config", headers=free_user["headers"])
    ).status_code == 403

    cfg_resp = await client.get("/api/v1/admin/config", headers=admin["headers"])
    assert cfg_resp.status_code == 200
    base_cfg = cfg_resp.json()["data"]
    assert base_cfg["free_daily_expense_limit_inr"] == 1500.0
    assert base_cfg["pro_daily_expense_limit_inr"] is None

    forbid_extra = await client.put(
        "/api/v1/admin/config",
        headers=admin["headers"],
        json={
            "free_daily_expense_limit_inr": 1500.0,
            "pro_daily_expense_limit_inr": None,
            "free_ocr_limit_monthly": 3,
            "free_features": base_cfg["free_features"],
            "pro_features": base_cfg["pro_features"],
            "default_grant_duration_preset": "30d",
            "duration_presets": ["30d", "90d", "1y", "lifetime"],
            "pro_price_monthly_usd": 4.99,
            "pro_price_annual_usd": 39.99,
            "reason": "Attempt allowlist injection",
            "super_admin_emails": ["attacker@evil.app"],
        },
    )
    assert forbid_extra.status_code == 422

    # 2. Grant Pro to pro_user & create a group for feature check
    assert (
        await client.post(
            f"/api/v1/admin/users/{pro_user['id']}/subscription/grant",
            headers=admin["headers"],
            json={"duration_preset": "90d", "reason": "Pro config test grant"},
        )
    ).status_code == 200

    # 3. Update server config: Free cap=2000, Pro cap=5000, Saved Split Templates unlocked for Free
    updated_free_features = dict(base_cfg["free_features"])
    updated_free_features["SAVED_SPLIT_TEMPLATES"] = True
    put_cfg = await client.put(
        "/api/v1/admin/config",
        headers=admin["headers"],
        json={
            "free_daily_expense_limit_inr": 2000.0,
            "pro_daily_expense_limit_inr": 5000.0,
            "free_ocr_limit_monthly": 5,
            "free_features": updated_free_features,
            "pro_features": base_cfg["pro_features"],
            "default_grant_duration_preset": "90d",
            "duration_presets": ["30d", "90d", "1y", "lifetime"],
            "pro_price_monthly_usd": 5.99,
            "pro_price_annual_usd": 49.99,
            "reason": "Adjusted Free 2000 and Pro 5000 caps",
        },
    )
    assert put_cfg.status_code == 200, put_cfg.text
    cfg_after = put_cfg.json()["data"]
    assert cfg_after["configuration"]["free_daily_expense_limit_inr"] == 2000.0
    assert cfg_after["configuration"]["pro_daily_expense_limit_inr"] == 5000.0
    assert cfg_after["audit_log"]["action_type"] == "PLAN_CONFIG_UPDATED"

    # Free user can spend ₹1,800 now, and is blocked at ₹1,800 + ₹300 > ₹2,000
    assert (
        await client.post(
            "/api/v1/expenses/",
            headers=free_user["headers"],
            json={
                "description": "Updated Free Limit Allowed",
                "total_amount": 1800.0,
                "currency": "INR",
                "split_type": "EQUAL",
                "participant_ids": [free_user["id"]],
            },
        )
    ).status_code == 201
    assert (
        await client.post(
            "/api/v1/expenses/",
            headers=free_user["headers"],
            json={
                "description": "Updated Free Limit Blocked",
                "total_amount": 300.0,
                "currency": "INR",
                "split_type": "EQUAL",
                "participant_ids": [free_user["id"]],
            },
        )
    ).status_code == 403

    # Pro user now respects configurable ₹5,000 daily cap (4500 allowed, +600 rejected with 403)
    assert (
        await client.post(
            "/api/v1/expenses/",
            headers=pro_user["headers"],
            json={
                "description": "Pro Configurable Limit Allowed",
                "total_amount": 4500.0,
                "currency": "INR",
                "split_type": "EQUAL",
                "participant_ids": [pro_user["id"]],
            },
        )
    ).status_code == 201
    assert (
        await client.post(
            "/api/v1/expenses/",
            headers=pro_user["headers"],
            json={
                "description": "Pro Configurable Limit Blocked",
                "total_amount": 600.0,
                "currency": "INR",
                "split_type": "EQUAL",
                "participant_ids": [pro_user["id"]],
            },
        )
    ).status_code == 403

    # 4. Concurrent subscription grant calls on free_user stay serialized & leave exactly 1 active grant
    from sqlalchemy.ext.asyncio import (
        AsyncSession as _AsyncSession,
        async_sessionmaker,
        create_async_engine,
    )
    from app.db.session import Base as _Base, get_db
    from app.main import app

    is_pg = db_session.bind is not None and db_session.bind.dialect.name == "postgresql"
    prev_override = app.dependency_overrides.get(get_db)

    if is_pg:
        from tests.conftest import TestSessionLocal

        await db_session.commit()

        async def pg_get_db():
            async with TestSessionLocal() as session:
                yield session

        app.dependency_overrides[get_db] = pg_get_db
        try:
            async def _concurrent_grant_pg(idx: int):
                return await client.post(
                    f"/api/v1/admin/users/{free_user['id']}/subscription/grant",
                    headers=admin["headers"],
                    json={
                        "duration_preset": "1y",
                        "reason": f"Concurrent grant attempt {idx}",
                    },
                )

            responses = await asyncio.gather(
                _concurrent_grant_pg(1), _concurrent_grant_pg(2)
            )
            assert all(r.status_code == 200 for r in responses)
        finally:
            if prev_override is not None:
                app.dependency_overrides[get_db] = prev_override
            else:
                app.dependency_overrides.pop(get_db, None)

        db_session.expire_all()
        active_grants = (
            await db_session.execute(
                select(AdminSubscriptionGrant).where(
                    AdminSubscriptionGrant.user_id == free_user["id"],
                    AdminSubscriptionGrant.revoked_at.is_(None),
                )
            )
        ).scalars().all()
        assert len(active_grants) == 1
    else:
        db_file = tmp_path / "concurrent_admin.db"
        sqlite_engine = create_async_engine(
            f"sqlite+aiosqlite:///{db_file}",
            connect_args={"check_same_thread": False, "timeout": 15.0},
        )
        async with sqlite_engine.begin() as conn:
            await conn.run_sync(_Base.metadata.create_all)
        sqlite_maker = async_sessionmaker(
            bind=sqlite_engine,
            autocommit=False,
            autoflush=False,
            expire_on_commit=False,
            class_=_AsyncSession,
        )
        sqlite_write_lock = asyncio.Lock()

        async def sqlite_get_db():
            async with sqlite_write_lock:
                async with sqlite_maker() as session:
                    yield session

        app.dependency_overrides[get_db] = sqlite_get_db
        try:
            async with sqlite_maker() as seed_s:
                conc_admin = await _register_and_login(
                    client,
                    seed_s,
                    email=SUPER_ADMIN_EMAIL,
                    full_name="Conc Admin",
                    verified=True,
                )
                conc_user = await _register_and_login(
                    client,
                    seed_s,
                    email="conc.user@evenbill.app",
                    full_name="Conc Target",
                    verified=True,
                )

            async def _concurrent_grant_sqlite(idx: int):
                return await client.post(
                    f"/api/v1/admin/users/{conc_user['id']}/subscription/grant",
                    headers=conc_admin["headers"],
                    json={
                        "duration_preset": "1y",
                        "reason": f"Concurrent grant attempt {idx}",
                    },
                )

            responses = await asyncio.gather(
                _concurrent_grant_sqlite(1), _concurrent_grant_sqlite(2)
            )
            assert all(r.status_code == 200 for r in responses)

            async with sqlite_maker() as check_s:
                active_grants = (
                    await check_s.execute(
                        select(AdminSubscriptionGrant).where(
                            AdminSubscriptionGrant.user_id == conc_user["id"],
                            AdminSubscriptionGrant.revoked_at.is_(None),
                        )
                    )
                ).scalars().all()
                assert len(active_grants) == 1
        finally:
            if prev_override is not None:
                app.dependency_overrides[get_db] = prev_override
            else:
                app.dependency_overrides.pop(get_db, None)
            await sqlite_engine.dispose()


@pytest.mark.asyncio
async def test_supabase_email_password_jwt_verifies_via_auth_users_and_never_trusts_metadata(
    client: AsyncClient, db_session: AsyncSession, monkeypatch
):
    from app.api import deps as api_deps

    admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Email Password",
        verified=False,
    )

    # Standard Supabase GoTrue Email+Password JWT omits top-level `email_confirmed_at`
    # and `email_verified`, while carrying `email` and `app_metadata.provider="email"`.
    supa_email_pw_tok = _forge_supabase_hs256_token(
        sub=admin["id"],
        email=SUPER_ADMIN_EMAIL,
        email_verified=None,
        app_metadata={"provider": "email", "providers": ["email"]},
        user_metadata={"email_verified": True},
    )

    # 1. When auth.users reports unconfirmed (False), user_metadata MUST NOT elevate admin
    async def _auth_unconfirmed(*args, **kwargs):
        return False

    monkeypatch.setattr(api_deps, "_lookup_supabase_auth_user_verified", _auth_unconfirmed)
    me_unconf = await client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {supa_email_pw_tok}"},
    )
    assert me_unconf.status_code == 200
    assert me_unconf.json()["data"]["is_verified"] is False
    assert me_unconf.json()["data"]["is_super_admin"] is False
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {supa_email_pw_tok}"},
        )
    ).status_code == 403

    # 2. When auth.users reports confirmed (True), standard Email+Password JWT succeeds cleanly
    async def _auth_confirmed(*args, **kwargs):
        return True

    monkeypatch.setattr(api_deps, "_lookup_supabase_auth_user_verified", _auth_confirmed)
    me_conf = await client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {supa_email_pw_tok}"},
    )
    assert me_conf.status_code == 200
    assert me_conf.json()["data"]["is_verified"] is True
    assert me_conf.json()["data"]["is_super_admin"] is True
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {supa_email_pw_tok}"},
        )
    ).status_code == 200

    # 3. Even if auth.users is confirmed, explicit email_verified=False or mismatched JWT email fails closed
    explicit_false_tok = _forge_supabase_hs256_token(
        sub=admin["id"],
        email=SUPER_ADMIN_EMAIL,
        email_verified=False,
        app_metadata={"provider": "email", "providers": ["email"]},
        user_metadata={"email_verified": True},
    )
    assert (
        await client.get(
            "/api/v1/admin/overview",
            headers={"Authorization": f"Bearer {explicit_false_tok}"},
        )
    ).status_code == 403


@pytest.mark.asyncio
async def test_monthly_ocr_limit_server_side_enforcement_and_dynamic_config(
    client: AsyncClient, db_session: AsyncSession
):
    admin = await _register_and_login(
        client,
        db_session,
        email=SUPER_ADMIN_EMAIL,
        full_name="Abhay Super Admin",
        verified=True,
    )
    free_user = await _register_and_login(
        client,
        db_session,
        email="ocr.free@evenbill.app",
        full_name="OCR Free User",
        verified=True,
    )

    def _jpeg(tag: bytes) -> tuple[str, bytes, str]:
        return ("receipt.jpg", b"\xff\xd8\xff\xe0\x00\x10JFIF" + tag + b"X" * 64, "image/jpeg")

    # 1. Default Free monthly OCR limit is 3: upload 3 distinct receipts -> all succeed (201)
    for i in range(1, 4):
        resp = await client.post(
            "/api/v1/receipts/upload",
            files={"file": _jpeg(f"scan-{i}".encode())},
            headers=free_user["headers"],
        )
        assert resp.status_code == 201, resp.text

    # Re-uploading an already-processed receipt hash stays idempotent (is_duplicate=True, 201)
    dup_resp = await client.post(
        "/api/v1/receipts/upload",
        files={"file": _jpeg(b"scan-1")},
        headers=free_user["headers"],
    )
    assert dup_resp.status_code == 201
    assert dup_resp.json()["data"]["is_duplicate"] is True

    # 4th unique receipt is blocked server-side with 403 FEATURE_LOCKED
    blocked = await client.post(
        "/api/v1/receipts/upload",
        files={"file": _jpeg(b"scan-4")},
        headers=free_user["headers"],
    )
    assert blocked.status_code == 403
    detail = blocked.json()["detail"]
    assert detail["feature_key"] == "RECEIPT_OCR"
    assert detail["limit"] == 3
    assert detail["used"] == 3
    assert detail["remaining"] == 0

    ent_before = await client.get("/api/v1/subscriptions/me", headers=free_user["headers"])
    ocr_summary = ent_before.json()["data"]["features"]["RECEIPT_OCR"]
    assert ocr_summary["limit"] == 3
    assert ocr_summary["used"] == 3
    assert ocr_summary["remaining"] == 0

    # 2. Super Admin raises Free monthly OCR limit to 4 -> 4th upload immediately allowed, 5th blocked
    cfg_resp = await client.get("/api/v1/admin/config", headers=admin["headers"])
    base_cfg = cfg_resp.json()["data"]
    upd_cfg = await client.put(
        "/api/v1/admin/config",
        headers=admin["headers"],
        json={
            "free_daily_expense_limit_inr": base_cfg["free_daily_expense_limit_inr"],
            "pro_daily_expense_limit_inr": base_cfg["pro_daily_expense_limit_inr"],
            "free_ocr_limit_monthly": 4,
            "pro_ocr_limit_monthly": None,
            "free_features": base_cfg["free_features"],
            "pro_features": base_cfg["pro_features"],
            "default_grant_duration_preset": base_cfg["default_grant_duration_preset"],
            "duration_presets": base_cfg["duration_presets"],
            "pro_price_monthly_usd": base_cfg["pro_price_monthly_usd"],
            "pro_price_annual_usd": base_cfg["pro_price_annual_usd"],
            "reason": "Raise free OCR allowance to 4",
        },
    )
    assert upd_cfg.status_code == 200

    fourth_ok = await client.post(
        "/api/v1/receipts/upload",
        files={"file": _jpeg(b"scan-4")},
        headers=free_user["headers"],
    )
    assert fourth_ok.status_code == 201

    fifth_blocked = await client.post(
        "/api/v1/receipts/upload",
        files={"file": _jpeg(b"scan-5")},
        headers=free_user["headers"],
    )
    assert fifth_blocked.status_code == 403

    # 3. Granting Pro unlocks unlimited OCR scans immediately
    assert (
        await client.post(
            f"/api/v1/admin/users/{free_user['id']}/subscription/grant",
            headers=admin["headers"],
            json={"duration_preset": "30d", "reason": "Unlock unlimited OCR"},
        )
    ).status_code == 200
    assert (
        await client.post(
            "/api/v1/receipts/upload",
            files={"file": _jpeg(b"scan-5")},
            headers=free_user["headers"],
        )
    ).status_code == 201

    # 4. Super Admin configuring free_ocr_limit_monthly=0 blocks unprivileged Free users even on 1st upload
    zero_user = await _register_and_login(
        client,
        db_session,
        email="ocr.zero@evenbill.app",
        full_name="OCR Zero User",
        verified=True,
    )
    upd_zero = await client.put(
        "/api/v1/admin/config",
        headers=admin["headers"],
        json={
            "free_daily_expense_limit_inr": base_cfg["free_daily_expense_limit_inr"],
            "pro_daily_expense_limit_inr": base_cfg["pro_daily_expense_limit_inr"],
            "free_ocr_limit_monthly": 0,
            "pro_ocr_limit_monthly": 6,
            "free_features": base_cfg["free_features"],
            "pro_features": base_cfg["pro_features"],
            "default_grant_duration_preset": base_cfg["default_grant_duration_preset"],
            "duration_presets": base_cfg["duration_presets"],
            "pro_price_monthly_usd": base_cfg["pro_price_monthly_usd"],
            "pro_price_annual_usd": base_cfg["pro_price_annual_usd"],
            "reason": "Disable free OCR uploads",
        },
    )
    assert upd_zero.status_code == 200
    assert (
        await client.post(
            "/api/v1/receipts/upload",
            files={"file": _jpeg(b"zero-scan")},
            headers=zero_user["headers"],
        )
    ).status_code == 403

    # 5. Pro user with pro_ocr_limit_monthly=6: 6th upload allowed, 7th blocked
    assert (
        await client.post(
            "/api/v1/receipts/upload",
            files={"file": _jpeg(b"scan-6")},
            headers=free_user["headers"],
        )
    ).status_code == 201
    assert (
        await client.post(
            "/api/v1/receipts/upload",
            files={"file": _jpeg(b"scan-7")},
            headers=free_user["headers"],
        )
    ).status_code == 403
