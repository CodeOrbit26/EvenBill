"""
Integration tests for:
- Secure 2-step email-only member lookup (POST /groups/{id}/members/resolve)
- Real account profile name enforcement for invites and adds
- Group customization (icon_key, accent_color) create/update/validation/clear
- Expense, settlement, and group-update notification workflows + preference gating
- Profile update field validation (phone_number, https avatar_url, privilege protection)
"""

from datetime import datetime, timedelta, timezone
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.notification import Notification


def _mint_jwt(*, user_id: str, email: str, full_name: str, verified: bool = True) -> str:
    now = datetime.now(timezone.utc)
    secret = settings.SUPABASE_JWT_SECRET or settings.SECRET_KEY
    payload = {
        "sub": user_id,
        "aud": settings.SUPABASE_AUDIENCE,
        "iss": settings.supabase_issuer,
        "email": email,
        "user_metadata": {
            "full_name": full_name,
            **({"email_verified": True} if verified else {}),
        },
        **({"email_confirmed_at": now.isoformat()} if verified else {}),
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(hours=1)).timestamp()),
    }
    return jwt.encode(payload, secret, algorithm="HS256")


def _headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@pytest.mark.asyncio
async def test_member_resolve_requires_admin_and_returns_real_profile_name(
    client: AsyncClient,
):
    uid_owner = str(uuid.uuid4())
    uid_member = str(uuid.uuid4())
    uid_target = str(uuid.uuid4())
    uid_unver = str(uuid.uuid4())
    uid_outsider = str(uuid.uuid4())

    tok_owner = _mint_jwt(user_id=uid_owner, email="owner.res@example.com", full_name="Olivia Owner")
    tok_member = _mint_jwt(user_id=uid_member, email="member.res@example.com", full_name="Max Member")
    tok_target = _mint_jwt(user_id=uid_target, email="target.res@example.com", full_name="Tara Target")
    tok_unver = _mint_jwt(user_id=uid_unver, email="unver.res@example.com", full_name="Hidden Unverified", verified=False)
    tok_outsider = _mint_jwt(user_id=uid_outsider, email="outsider.res@example.com", full_name="Otto Outsider")

    for tok in (tok_owner, tok_member, tok_target, tok_unver, tok_outsider):
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200

    grp_res = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_owner),
        json={
            "name": "Kyoto Autumn",
            "group_type": "TRIP",
            "base_currency": "JPY",
            "icon_key": "flight",
            "accent_color": "#0f766e",
        },
    )
    assert grp_res.status_code == 201, grp_res.text
    grp = grp_res.json()["data"]
    group_id = grp["id"]
    assert grp["icon_key"] == "flight"
    assert grp["accent_color"] == "#0F766E"

    # Add Max Member so we can verify standard MEMBER cannot resolve other accounts
    add_m = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_owner),
        json={"email": "member.res@example.com"},
    )
    assert add_m.status_code == 201

    # Non-admin & outsider blocked
    assert (
        await client.post(
            f"/api/v1/groups/{group_id}/members/resolve",
            headers=_headers(tok_member),
            json={"email": "target.res@example.com"},
        )
    ).status_code == 403
    assert (
        await client.post(
            f"/api/v1/groups/{group_id}/members/resolve",
            headers=_headers(tok_outsider),
            json={"email": "target.res@example.com"},
        )
    ).status_code == 403

    # Registered non-member resolves real profile full_name
    r_reg = await client.post(
        f"/api/v1/groups/{group_id}/members/resolve",
        headers=_headers(tok_owner),
        json={"email": "  TARGET.RES@EXAMPLE.COM "},
    )
    assert r_reg.status_code == 200, r_reg.text
    assert r_reg.json()["data"]["status"] == "REGISTERED"
    assert r_reg.json()["data"]["full_name"] == "Tara Target"
    assert r_reg.json()["data"]["email"] == "target.res@example.com"

    # Active member returns ALREADY_MEMBER
    r_mem = await client.post(
        f"/api/v1/groups/{group_id}/members/resolve",
        headers=_headers(tok_owner),
        json={"email": "member.res@example.com"},
    )
    assert r_mem.status_code == 200
    assert r_mem.json()["data"]["status"] == "ALREADY_MEMBER"

    # Unverified account or brand-new email returns UNREGISTERED without exposing full_name
    r_unver = await client.post(
        f"/api/v1/groups/{group_id}/members/resolve",
        headers=_headers(tok_owner),
        json={"email": "unver.res@example.com"},
    )
    assert r_unver.status_code == 200
    assert r_unver.json()["data"]["status"] == "UNREGISTERED"
    assert r_unver.json()["data"]["full_name"] is None

    # Synthetic domains rejected (422 by EmailStr TLD validator or 400 domain guard)
    assert (
        await client.post(
            f"/api/v1/groups/{group_id}/members/resolve",
            headers=_headers(tok_owner),
            json={"email": "ghost@member.evenbill.local"},
        )
    ).status_code in (400, 422)

    # Inviting unregistered email stores and returns exact normalized email as display_name (no nickname override)
    inv_res = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_owner),
        json={"email": "fresh.friend@example.com", "full_name": "Ignored Manual Name"},
    )
    assert inv_res.status_code == 201
    inv_data = inv_res.json()["data"]
    assert inv_data["membership_status"] == "INVITATION_PENDING"
    assert inv_data["full_name"] == "fresh.friend@example.com"


@pytest.mark.asyncio
async def test_group_customization_validation_update_clear_and_notification(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    tok_a = _mint_jwt(user_id=uid_a, email="cust.a@example.com", full_name="Cust Alpha")
    tok_b = _mint_jwt(user_id=uid_b, email="cust.b@example.com", full_name="Cust Beta")

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_a))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_b))).status_code == 200
    assert (
        await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            json={"tier": "PRO_ANNUAL"},
            headers=_headers(tok_a),
        )
    ).status_code == 200

    # Invalid icon_key / malformed accent_color rejected cleanly
    assert (
        await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_a),
            json={"name": "Bad Icon", "icon_key": "not_in_allowlist"},
        )
    ).status_code == 422
    assert (
        await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_a),
            json={"name": "Bad Color", "accent_color": "red"},
        )
    ).status_code == 422

    grp_id = (
        await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_a),
            json={"name": "Flat 9", "group_type": "HOME"},
        )
    ).json()["data"]["id"]

    await client.post(
        f"/api/v1/groups/{grp_id}/members",
        headers=_headers(tok_a),
        json={"email": "cust.b@example.com"},
    )

    # Update customization + name -> notifies co-member and persists
    upd = await client.put(
        f"/api/v1/groups/{grp_id}",
        headers=_headers(tok_a),
        json={"name": "Flat 9 Deluxe", "icon_key": "home", "accent_color": "#153c32"},
    )
    assert upd.status_code == 200
    assert upd.json()["data"]["icon_key"] == "home"
    assert upd.json()["data"]["accent_color"] == "#153C32"

    # Both members read identical customization
    b_detail = (await client.get(f"/api/v1/groups/{grp_id}", headers=_headers(tok_b))).json()["data"]
    assert b_detail["group"]["icon_key"] == "home"
    assert b_detail["group"]["accent_color"] == "#153C32"

    # Co-member received GROUP_UPDATED notification
    b_notifs = (await client.get("/api/v1/notifications/", headers=_headers(tok_b))).json()["data"]["items"]
    assert any(n["notification_type"] == "GROUP_UPDATED" for n in b_notifs)

    # Clear customization returns null icon_key & accent_color
    clr = await client.put(
        f"/api/v1/groups/{grp_id}",
        headers=_headers(tok_a),
        json={"clear_customization": True},
    )
    assert clr.status_code == 200
    assert clr.json()["data"]["icon_key"] is None
    assert clr.json()["data"]["accent_color"] is None


@pytest.mark.asyncio
async def test_expense_lifecycle_and_settlement_notifications_respect_preferences(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    tok_a = _mint_jwt(user_id=uid_a, email="exp.a@example.com", full_name="Erin Payer")
    tok_b = _mint_jwt(user_id=uid_b, email="exp.b@example.com", full_name="Sam Splitter")

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_a))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_b))).status_code == 200
    assert (
        await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            json={"tier": "PRO_ANNUAL"},
            headers=_headers(tok_a),
        )
    ).status_code == 200

    grp_id = (
        await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_a),
            json={"name": "Cafe Crew", "group_type": "FOOD", "base_currency": "USD"},
        )
    ).json()["data"]["id"]

    await client.post(
        f"/api/v1/groups/{grp_id}/members",
        headers=_headers(tok_a),
        json={"email": "exp.b@example.com"},
    )

    # 1. Create expense -> Sam gets EXPENSE_ADDED, Erin does not get self-notification
    exp = await client.post(
        "/api/v1/expenses/",
        headers=_headers(tok_a),
        json={
            "group_id": grp_id,
            "description": "Morning Espresso",
            "total_amount": "20.00",
            "currency": "USD",
            "split_type": "EQUAL",
            "payers": [{"user_id": uid_a, "amount_paid": "20.00"}],
            "participant_ids": [uid_a, uid_b],
        },
    )
    assert exp.status_code == 201
    expense_id = exp.json()["data"]["id"]

    # 2. Update expense -> Sam gets EXPENSE_UPDATED
    upd = await client.put(
        f"/api/v1/expenses/{expense_id}",
        headers=_headers(tok_a),
        json={"description": "Espresso & Croissants", "total_amount": "24.00"},
    )
    assert upd.status_code == 200

    # 3. Settlement -> Sam gets SETTLEMENT_RECORDED
    settle = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_b),
        json={
            "group_id": grp_id,
            "payer_id": uid_b,
            "recipient_id": uid_a,
            "amount": "12.00",
            "currency": "USD",
            "notes": "Paid via bank",
        },
    )
    assert settle.status_code == 201

    # 4. Delete expense -> Sam gets EXPENSE_DELETED
    dele = await client.delete(f"/api/v1/expenses/{expense_id}", headers=_headers(tok_a))
    assert dele.status_code == 200

    sam_notifs = (await client.get("/api/v1/notifications/", headers=_headers(tok_b))).json()["data"]["items"]
    sam_types = {n["notification_type"] for n in sam_notifs}
    assert {"EXPENSE_ADDED", "EXPENSE_UPDATED", "EXPENSE_DELETED"}.issubset(sam_types)

    erin_notifs = (await client.get("/api/v1/notifications/", headers=_headers(tok_a))).json()["data"]["items"]
    assert any(n["notification_type"] == "SETTLEMENT_RECORDED" for n in erin_notifs)
    assert all(n["notification_type"] not in {"EXPENSE_ADDED", "EXPENSE_UPDATED", "EXPENSE_DELETED"} for n in erin_notifs)

    # Disable settlement alerts for Erin -> new settlement produces 0 extra notifications for Erin
    pref = await client.put(
        "/api/v1/notifications/preferences",
        headers=_headers(tok_a),
        json={"settlement_recorded": False},
    )
    assert pref.status_code == 200
    assert pref.json()["data"]["settlement_recorded"] is False

    before_count = len(erin_notifs)
    await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_b),
        json={
            "group_id": grp_id,
            "payer_id": uid_b,
            "recipient_id": uid_a,
            "amount": "1.00",
            "currency": "USD",
        },
    )
    after_notifs = (await client.get("/api/v1/notifications/", headers=_headers(tok_a))).json()["data"]["items"]
    assert len(after_notifs) == before_count


@pytest.mark.asyncio
async def test_profile_update_validation_and_privilege_protection(client: AsyncClient):
    uid = str(uuid.uuid4())
    tok = _mint_jwt(user_id=uid, email="prof.user@example.com", full_name="Original Name")
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200

    # Reject non-https avatar_url
    bad_avatar = await client.put(
        "/api/v1/auth/me",
        headers=_headers(tok),
        json={"avatar_url": "javascript:alert(1)"},
    )
    assert bad_avatar.status_code == 422

    # Update editable profile fields via /auth/me; verify privilege fields ignore tampering
    ok = await client.put(
        "/api/v1/auth/me",
        headers=_headers(tok),
        json={
            "full_name": "Updated Holder",
            "phone_number": " +14155550100 ",
            "default_currency": "EUR",
            "avatar_url": "https://cdn.example.com/u1.png",
            "is_pro": True,
            "email": "hijack@example.com",
        },
    )
    assert ok.status_code == 200
    body = ok.json()["data"]
    assert body["full_name"] == "Updated Holder"
    assert body["phone_number"] == "+14155550100"
    assert body["default_currency"] == "EUR"
    assert body["avatar_url"] == "https://cdn.example.com/u1.png"
    assert body["is_pro"] is False
    assert body["email"] == "prof.user@example.com"

    # Empty strings clear optional phone_number / avatar_url via /users/me cleanly
    clr = await client.put(
        "/api/v1/users/me",
        headers=_headers(tok),
        json={"phone_number": "", "avatar_url": ""},
    )
    assert clr.status_code == 200
    assert clr.json()["data"]["phone_number"] is None
    assert clr.json()["data"]["avatar_url"] is None
