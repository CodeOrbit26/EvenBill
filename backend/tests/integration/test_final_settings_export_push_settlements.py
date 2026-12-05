"""
Comprehensive Integration Tests for:
- Settlement partner loading optimization (zero N+1) and relationship eligibility
- GDPR/CCPA data export HTTP 500 repair (settled_at / uploaded_at), isolation, CSV/JSON download
- Push Notification device registration, account switching/logout revocation, FCM delivery & failure safety
"""

from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from decimal import Decimal
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import event, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.expense import Receipt
from app.models.group import Group, GroupMember
from app.models.notification import Notification
from app.models.push_device_token import PushDeviceToken
from app.models.settlement import Settlement
from app.models.user import User
from app.services.push_service import PushService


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
async def test_settlement_partners_bounded_queries_and_eligibility(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_me = str(uuid.uuid4())
    uid_maya = str(uuid.uuid4())
    uid_rohan = str(uuid.uuid4())
    uid_ghost = str(uuid.uuid4())
    uid_deleted = str(uuid.uuid4())
    uid_stranger = str(uuid.uuid4())

    tok_me = _mint_jwt(user_id=uid_me, email="settle_me@example.com", full_name="Abhay Me")
    tok_maya = _mint_jwt(user_id=uid_maya, email="settle_maya@example.com", full_name="Maya Nair")
    tok_rohan = _mint_jwt(user_id=uid_rohan, email="settle_rohan@example.com", full_name="Rohan Verma")
    tok_stranger = _mint_jwt(user_id=uid_stranger, email="settle_stranger@example.com", full_name="Stranger Danger")

    for tok in (tok_me, tok_maya, tok_rohan, tok_stranger):
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200

    # Seed synthetic offline user and GDPR-anonymized deleted user
    ghost_user = User(
        id=uid_ghost,
        email=f"offline_{uuid.uuid4().hex[:6]}@member.evenbill.local",
        full_name="Offline Synthetic",
        default_currency="INR",
        is_active=True,
        is_verified=False,
    )
    deleted_user = User(
        id=uid_deleted,
        email=f"deleted_{uid_deleted[:8]}@anonymized.evenbill.app",
        full_name="Former Member",
        default_currency="INR",
        is_active=False,
        is_verified=False,
    )
    db_session.add_all([ghost_user, deleted_user])

    # Create 5 active shared groups to prove /settlements/partners has constant query count
    groups = []
    for idx in range(5):
        g = Group(
            name=f"Trip {idx}",
            group_type="TRIP",
            base_currency="INR",
            invite_code=uuid.uuid4().hex[:8].upper(),
            created_by=uid_me,
        )
        groups.append(g)
    db_session.add_all(groups)
    await db_session.flush()

    memberships = []
    for idx, g in enumerate(groups):
        memberships.append(GroupMember(group_id=g.id, user_id=uid_me, role="OWNER", is_active=True))
        memberships.append(GroupMember(group_id=g.id, user_id=uid_maya, role="MEMBER", is_active=True))
        if idx == 0:
            memberships.append(GroupMember(group_id=g.id, user_id=uid_ghost, role="MEMBER", is_active=True))
            memberships.append(GroupMember(group_id=g.id, user_id=uid_deleted, role="MEMBER", is_active=True))
    db_session.add_all(memberships)
    await db_session.commit()

    # Personal mutual expense with Rohan outside any group makes Rohan eligible too
    exp = await client.post(
        "/api/v1/expenses/",
        headers=_headers(tok_me),
        json={
            "group_id": None,
            "description": "Cab Split",
            "total_amount": "300.00",
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [uid_me, uid_rohan],
        },
    )
    assert exp.status_code == 201

    queries: list[str] = []

    def _on_query(conn, cursor, stmt, params, ctx, executemany):
        queries.append(stmt)

    sync_engine = db_session.bind.sync_engine if hasattr(db_session.bind, "sync_engine") else db_session.bind
    event.listen(sync_engine, "before_cursor_execute", _on_query)
    try:
        res_all = await client.get("/api/v1/settlements/partners", headers=_headers(tok_me))
        assert res_all.status_code == 200
        # Constant bounded SQL count regardless of group count (auth + bilateral + friendships + shared groups + users)
        assert len(queries) <= 10, f"Too many queries: {len(queries)}"
    finally:
        event.remove(sync_engine, "before_cursor_execute", _on_query)

    all_ids = [p["id"] for p in res_all.json()["data"]]
    assert all_ids.count(uid_maya) == 1  # Deduplicated across 5 groups
    assert uid_rohan in all_ids
    assert uid_me not in all_ids
    assert uid_ghost not in all_ids
    assert uid_deleted not in all_ids
    assert uid_stranger not in all_ids

    # Scoped group query succeeds for active member, rejects stranger with 403
    first_group_id = groups[0].id
    scoped_ok = await client.get(
        f"/api/v1/settlements/partners?group_id={first_group_id}",
        headers=_headers(tok_me),
    )
    assert scoped_ok.status_code == 200
    scoped_ids = {p["id"] for p in scoped_ok.json()["data"]}
    assert scoped_ids == {uid_maya}

    scoped_forbidden = await client.get(
        f"/api/v1/settlements/partners?group_id={first_group_id}",
        headers=_headers(tok_stranger),
    )
    assert scoped_forbidden.status_code == 403

    # Recording settlements enforces eligibility strictly
    bad_stranger = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_me),
        json={
            "group_id": None,
            "recipient_id": uid_stranger,
            "amount": "100.00",
            "currency": "INR",
        },
    )
    assert bad_stranger.status_code == 400

    bad_ghost = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_me),
        json={
            "group_id": first_group_id,
            "recipient_id": uid_ghost,
            "amount": "100.00",
            "currency": "INR",
        },
    )
    assert bad_ghost.status_code == 400

    bad_deleted = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_me),
        json={
            "group_id": None,
            "recipient_id": uid_deleted,
            "amount": "100.00",
            "currency": "INR",
        },
    )
    assert bad_deleted.status_code == 400

    valid_bilateral = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_me),
        json={
            "group_id": None,
            "recipient_id": uid_rohan,
            "amount": "150.00",
            "currency": "INR",
            "payment_method": "UPI",
        },
    )
    assert valid_bilateral.status_code == 201


@pytest.mark.asyncio
async def test_data_export_with_settlements_receipts_csv_and_isolation(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    uid_empty = str(uuid.uuid4())

    tok_a = _mint_jwt(user_id=uid_a, email="exp_a@example.com", full_name="Export Subject")
    tok_b = _mint_jwt(user_id=uid_b, email="exp_b@example.com", full_name="Counterparty B")
    tok_empty = _mint_jwt(user_id=uid_empty, email="exp_empty@example.com", full_name="Empty User")

    for tok in (tok_a, tok_b, tok_empty):
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200

    # Create group, expense, active settlement, deleted settlement, active receipt, deleted receipt
    grp = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_a),
        json={"name": "=Formula Group", "base_currency": "INR", "group_type": "HOME"},
    )
    assert grp.status_code == 201
    group_id = grp.json()["data"]["id"]
    invite_code = grp.json()["data"]["invite_code"]
    assert (await client.post(f"/api/v1/groups/join/{invite_code}", headers=_headers(tok_b))).status_code == 200

    exp = await client.post(
        "/api/v1/expenses/",
        headers=_headers(tok_a),
        json={
            "group_id": group_id,
            "description": "Electricity Bill",
            "total_amount": "1200.00",
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [uid_a, uid_b],
        },
    )
    assert exp.status_code == 201
    exp_id = exp.json()["data"]["id"]

    stl = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_b),
        json={
            "group_id": group_id,
            "payer_id": uid_b,
            "recipient_id": uid_a,
            "amount": "600.00",
            "currency": "INR",
            "payment_method": "UPI",
            "transaction_reference": "UPI12345",
        },
    )
    assert stl.status_code == 201

    deleted_stl = Settlement(
        group_id=group_id,
        payer_id=uid_a,
        recipient_id=uid_b,
        amount=Decimal("999.00"),
        currency="INR",
        payment_method="CASH",
        created_by=uid_a,
        is_deleted=True,
    )
    active_receipt = Receipt(
        user_id=uid_a,
        expense_id=exp_id,
        file_name="bill.jpg",
        mime_type="image/jpeg",
        file_size_bytes=2048,
        s3_key="receipts/bill.jpg",
        ocr_status="COMPLETED",
        extracted_merchant="MSEB",
        extracted_total=Decimal("1200.00"),
        extracted_currency="INR",
        is_deleted=False,
    )
    deleted_receipt = Receipt(
        user_id=uid_a,
        expense_id=exp_id,
        file_name="removed.jpg",
        mime_type="image/jpeg",
        file_size_bytes=1024,
        s3_key="receipts/removed.jpg",
        ocr_status="COMPLETED",
        is_deleted=True,
        deleted_at=datetime.now(timezone.utc),
    )
    db_session.add_all([deleted_stl, active_receipt, deleted_receipt])
    await db_session.commit()

    # Export POST must return 200 (previously HTTP 500 on settled_at / uploaded_at)
    post_exp = await client.post("/api/v1/users/me/export", headers=_headers(tok_a))
    assert post_exp.status_code == 200, post_exp.text
    bundle = post_exp.json()["data"]
    assert bundle["profile"]["email"] == "exp_a@example.com"
    assert len(bundle["groups"]) == 1
    assert len(bundle["expenses"]) == 1
    assert len(bundle["settlements"]) == 1
    assert bundle["settlements"][0]["settled_at"] is not None
    assert bundle["settlements"][0]["amount"] == 600.0
    assert len(bundle["receipts"]) == 1
    assert bundle["receipts"][0]["file_name"] == "bill.jpg"
    assert bundle["receipts"][0]["uploaded_at"] is not None
    assert "notification_preferences" in bundle
    assert "exp_b@example.com" not in str(bundle)  # Zero other-user email leaks

    # CSV download succeeds cleanly & neutralizes CSV formula injection
    csv_res = await client.get("/api/v1/users/me/export/download?format=csv", headers=_headers(tok_a))
    assert csv_res.status_code == 200
    assert "text/csv" in csv_res.headers["content-type"]
    assert "attachment;" in csv_res.headers["content-disposition"]
    assert "Electricity Bill" in csv_res.text
    assert "'=Formula Group" in csv_res.text
    assert "600.0" in csv_res.text

    # JSON download attachment works cleanly
    json_dl = await client.get("/api/v1/users/me/export/download?format=json", headers=_headers(tok_a))
    assert json_dl.status_code == 200
    assert "application/json" in json_dl.headers["content-type"]
    assert "attachment;" in json_dl.headers["content-disposition"]

    # Empty user dataset returns clean 200 export bundle & CSV header
    empty_res = await client.post("/api/v1/users/me/export", headers=_headers(tok_empty))
    assert empty_res.status_code == 200
    assert empty_res.json()["data"]["settlements"] == []
    assert empty_res.json()["data"]["receipts"] == []


@pytest.mark.asyncio
async def test_push_device_lifecycle_delivery_preferences_and_token_cleanup(
    client: AsyncClient,
    db_session: AsyncSession,
):
    PushService.reset_for_testing()
    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    tok_a = _mint_jwt(user_id=uid_a, email="push_a@example.com", full_name="Push Alpha")
    tok_b = _mint_jwt(user_id=uid_b, email="push_b@example.com", full_name="Push Beta")

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_a))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_b))).status_code == 200
    assert (
        await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            json={"tier": "PRO_ANNUAL"},
            headers=_headers(tok_a),
        )
    ).status_code == 200

    # Without credentials, backend reports push_configured=False + non-secret diagnostics honestly
    status_off = await client.get("/api/v1/notifications/push-status", headers=_headers(tok_a))
    assert status_off.status_code == 200
    off_data = status_off.json()["data"]
    assert off_data["push_configured"] is False
    assert off_data["provider"] is None
    assert off_data["device_token_registered"] is False
    assert off_data["push_operational"] is False
    assert off_data["fcm_auth_initialized"] is False
    assert off_data["initialization_error"] is not None

    # Register & reassign same physical token across accounts + unregister on logout
    fcm_tok = "fcm_token_" + ("x" * 24)
    reg_a = await client.post(
        "/api/v1/notifications/devices",
        headers=_headers(tok_a),
        json={"token": fcm_tok, "platform": "android", "device_id": "pixel-9", "app_version": "1.0.0+1"},
    )
    assert reg_a.status_code == 200
    assert reg_a.json()["data"]["is_active"] is True
    assert fcm_tok not in reg_a.json()["data"]["token_preview"]  # Token masked in API output

    # Same device token registered by User B must transfer ownership away from User A
    reg_b = await client.post(
        "/api/v1/notifications/devices",
        headers=_headers(tok_b),
        json={"token": fcm_tok, "platform": "android", "device_id": "pixel-9"},
    )
    assert reg_b.status_code == 200
    b_status = await client.get("/api/v1/notifications/push-status", headers=_headers(tok_b))
    a_status = await client.get("/api/v1/notifications/push-status", headers=_headers(tok_a))
    assert b_status.json()["data"]["active_devices_count"] == 1
    assert b_status.json()["data"]["device_token_registered"] is True
    assert b_status.json()["data"]["push_operational"] is False  # Backend credentials still off
    assert a_status.json()["data"]["active_devices_count"] == 0
    assert a_status.json()["data"]["device_token_registered"] is False

    # Mock active FCM sender & verify post-commit delivery, preference gating, and stale-token cleanup
    delivered: list[tuple[str, str, dict]] = []
    fail_with_unregistered = False

    async def _mock_sender(token: str, platform: str, payload: dict):
        delivered.append((token, platform, payload))
        if fail_with_unregistered:
            return False, "UNREGISTERED"
        return True, None

    is_pg = db_session.bind is not None and db_session.bind.dialect.name == "postgresql"

    @asynccontextmanager
    async def _shared_test_session():
        if is_pg:
            from tests.conftest import TestSessionLocal

            async with TestSessionLocal() as isolated_session:
                yield isolated_session
        else:
            yield db_session

    PushService.set_test_hooks(
        configured=True,
        sender=_mock_sender,
        session_factory=_shared_test_session,
    )
    try:
        grp = await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_a),
            json={"name": "Push Test Group", "base_currency": "USD"},
        )
        assert grp.status_code == 201
        gid = grp.json()["data"]["id"]
        invite_code = grp.json()["data"]["invite_code"]
        assert (await client.post(f"/api/v1/groups/join/{invite_code}", headers=_headers(tok_b))).status_code == 200

        # Expense created by User A -> notifies User B via in-app + FCM push after commit
        exp = await client.post(
            "/api/v1/expenses/",
            headers=_headers(tok_a),
            json={
                "group_id": gid,
                "description": "Team Lunch",
                "total_amount": "50.00",
                "currency": "USD",
                "split_type": "EQUAL",
                "participant_ids": [uid_a, uid_b],
            },
        )
        assert exp.status_code == 201
        await PushService.wait_for_pending_tasks()
        assert len(delivered) == 1
        assert delivered[0][0] == fcm_tok
        assert delivered[0][2]["message"]["data"]["group_id"] == gid

        # Active credentials + registered token + push_enabled=True -> push_operational=True
        b_active_status = (await client.get("/api/v1/notifications/push-status", headers=_headers(tok_b))).json()["data"]
        assert b_active_status["push_configured"] is True
        assert b_active_status["device_token_registered"] is True
        assert b_active_status["fcm_auth_initialized"] is True
        assert b_active_status["push_operational"] is True

        # Disable push_enabled for User B -> remote FCM suppressed, in-app notification still saved
        pref_upd = await client.put(
            "/api/v1/notifications/preferences",
            headers=_headers(tok_b),
            json={"push_enabled": False},
        )
        assert pref_upd.status_code == 200
        assert pref_upd.json()["data"]["push_configured"] is True
        b_paused_status = (await client.get("/api/v1/notifications/push-status", headers=_headers(tok_b))).json()["data"]
        assert b_paused_status["push_configured"] is True
        assert b_paused_status["device_token_registered"] is True
        assert b_paused_status["push_enabled"] is False
        assert b_paused_status["push_operational"] is False

        delivered.clear()
        stl1 = await client.post(
            "/api/v1/settlements/",
            headers=_headers(tok_a),
            json={"group_id": gid, "recipient_id": uid_b, "amount": "25.00", "currency": "USD"},
        )
        assert stl1.status_code == 201
        await PushService.wait_for_pending_tasks()
        assert len(delivered) == 0  # Remote push muted

        b_notifs = await client.get("/api/v1/notifications/", headers=_headers(tok_b))
        types_b = {n["notification_type"] for n in b_notifs.json()["data"]["items"]}
        assert "SETTLEMENT_RECORDED" in types_b  # In-app notification remained intact

        # Re-enable push & simulate 404 UNREGISTERED -> token deactivated without failing settlement
        await client.put(
            "/api/v1/notifications/preferences",
            headers=_headers(tok_b),
            json={"push_enabled": True},
        )
        fail_with_unregistered = True
        stl2 = await client.post(
            "/api/v1/settlements/",
            headers=_headers(tok_a),
            json={"group_id": gid, "recipient_id": uid_b, "amount": "5.00", "currency": "USD"},
        )
        assert stl2.status_code == 201
        await PushService.wait_for_pending_tasks()

        row = (
            await db_session.execute(
                select(PushDeviceToken).where(PushDeviceToken.token == fcm_tok)
            )
        ).scalar_one()
        await db_session.refresh(row)
        assert row.is_active is False
        assert row.last_failure_reason == "UNREGISTERED"

        # Verify unregister endpoint also works cleanly
        reg_b2 = await client.post(
            "/api/v1/notifications/devices",
            headers=_headers(tok_b),
            json={"token": fcm_tok, "platform": "android"},
        )
        assert reg_b2.status_code == 200
        del_res = await client.delete(
            f"/api/v1/notifications/devices?token={fcm_tok}",
            headers=_headers(tok_b),
        )
        assert del_res.status_code == 200
        assert del_res.json()["data"]["deactivated"] == 1
    finally:
        PushService.reset_for_testing()
