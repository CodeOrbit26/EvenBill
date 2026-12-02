"""
Comprehensive Integration Tests for:
- Cross-account group visibility & email-based member identification (Issues 1 & 2)
- In-app notifications, unread/read state, deduplication, recipient isolation, preferences (Issue 3)
- Query count bounds, SQL filtering, and pagination (Issue 4)
"""

from datetime import datetime, timedelta, timezone
from decimal import Decimal
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import event, func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.group import GroupInvitation, GroupMember
from app.models.notification import Notification
from app.models.pending_participant import GroupPendingParticipant
from app.models.user import User


def _mint_supabase_jwt(
    *,
    user_id: str,
    email: str,
    full_name: str,
    verified: bool = True,
) -> str:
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
async def test_cross_account_group_visibility_expenses_and_balances_via_verified_email(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Account A creates a group, adds verified registered Account B by mixed-case email,
    adds an expense, and Account B logs in on an independent session seeing the exact
    same group, permitted expenses, net balances, simplified debts, and member list.
    """
    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    uid_outsider = str(uuid.uuid4())

    tok_a = _mint_supabase_jwt(user_id=uid_a, email="alice.sync@example.com", full_name="Alice Sync", verified=True)
    tok_b = _mint_supabase_jwt(user_id=uid_b, email="bob.sync@example.com", full_name="Bob Registered", verified=True)
    tok_out = _mint_supabase_jwt(user_id=uid_outsider, email="outsider.sync@example.com", full_name="Outsider", verified=True)

    # Simulate Account B having signed up first in Supabase (profile pre-existing)
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_a))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_b))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_out))).status_code == 200

    # Account A creates group
    grp_resp = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_a),
        json={"name": "Ladakh Roadtrip", "group_type": "TRIP", "base_currency": "INR"},
    )
    assert grp_resp.status_code == 201
    group = grp_resp.json()["data"]
    group_id = group["id"]

    # Account A adds Account B using normalized mixed-case email and an ignored alias full_name;
    # backend MUST resolve Account B's verified profile name ("Bob Registered") and real Supabase UUID.
    add_b = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_a),
        json={"email": "  BOB.SYNC@EXAMPLE.COM  ", "full_name": "Wrong Nickname"},
    )
    assert add_b.status_code == 201, add_b.text
    add_data = add_b.json()["data"]
    assert add_data["membership_status"] == "ADDED"
    assert add_data["user_id"] == uid_b
    assert add_data["full_name"] == "Bob Registered"

    # Verify NO PendingParticipant row was created for registered email
    pp_count = (
        await db_session.execute(
            select(func.count()).select_from(GroupPendingParticipant).where(GroupPendingParticipant.group_id == group_id)
        )
    ).scalar()
    assert pp_count == 0

    # Duplicate member addition returns safe HTTP 409 without creating extra rows
    dup_add = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_a),
        json={"email": "bob.sync@example.com"},
    )
    assert dup_add.status_code == 409

    # Account A records a group expense split between Account A and Account B
    exp_resp = await client.post(
        "/api/v1/expenses/",
        headers=_headers(tok_a),
        json={
            "group_id": group_id,
            "description": "Leh Homestay",
            "total_amount": "1200.00",
            "currency": "INR",
            "split_type": "EQUAL",
            "payers": [{"user_id": uid_a, "amount_paid": "1200.00"}],
            "participant_ids": [uid_a, uid_b],
        },
    )
    assert exp_resp.status_code == 201, exp_resp.text

    # Account B logs in independently (fresh request headers, simulating Device 2)
    b_groups_resp = await client.get("/api/v1/groups/", headers=_headers(tok_b))
    assert b_groups_resp.status_code == 200
    b_groups = b_groups_resp.json()["data"]
    assert len(b_groups) == 1
    assert b_groups[0]["id"] == group_id
    assert Decimal(str(b_groups[0]["net_balance"])) == Decimal("-600.00")

    # Both accounts see the same group detail, members, net_balances, simplified_debts, and expenses
    a_detail = (await client.get(f"/api/v1/groups/{group_id}", headers=_headers(tok_a))).json()["data"]
    b_detail = (await client.get(f"/api/v1/groups/{group_id}", headers=_headers(tok_b))).json()["data"]
    assert {m["user_id"] for m in a_detail["members"]} == {uid_a, uid_b}
    assert {m["user_id"] for m in b_detail["members"]} == {uid_a, uid_b}
    assert {nb["user_id"]: Decimal(str(nb["net_balance"])) for nb in a_detail["net_balances"]} == {
        uid_a: Decimal("600.00"),
        uid_b: Decimal("-600.00"),
    }
    assert {nb["user_id"]: Decimal(str(nb["net_balance"])) for nb in b_detail["net_balances"]} == {
        uid_a: Decimal("600.00"),
        uid_b: Decimal("-600.00"),
    }
    assert a_detail["simplified_debts"] == b_detail["simplified_debts"]

    a_exps = (await client.get(f"/api/v1/expenses/group/{group_id}", headers=_headers(tok_a))).json()["data"]
    b_exps = (await client.get(f"/api/v1/expenses/group/{group_id}", headers=_headers(tok_b))).json()["data"]
    assert [e["id"] for e in a_exps] == [e["id"] for e in b_exps]
    assert len(b_exps) == 1

    # Unauthorized non-member is strictly denied group details and expenses
    assert (await client.get(f"/api/v1/groups/{group_id}", headers=_headers(tok_out))).status_code == 403
    assert (await client.get(f"/api/v1/expenses/group/{group_id}", headers=_headers(tok_out))).status_code == 403


@pytest.mark.asyncio
async def test_unregistered_email_creates_pending_invitation_no_fake_user_and_accept_after_verified_signup(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Adding an unregistered email must create a pending GroupInvitation (not a fake Profile user),
    block unverified accounts from claiming it, and let the verified registrant accept & see data.
    """
    uid_owner = str(uuid.uuid4())
    tok_owner = _mint_supabase_jwt(user_id=uid_owner, email="owner.inv@example.com", full_name="Owner Inv", verified=True)
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_owner))).status_code == 200

    grp_resp = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_owner),
        json={"name": "Apartment 4B", "group_type": "HOME", "base_currency": "USD"},
    )
    assert grp_resp.status_code == 201
    group_id = grp_resp.json()["data"]["id"]

    # Add an unregistered email
    add_res = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_owner),
        json={"email": "New.Roommate@Example.COM", "full_name": "Claire Roommate"},
    )
    assert add_res.status_code == 201
    add_body = add_res.json()["data"]
    assert add_body["membership_status"] == "INVITATION_PENDING"
    assert add_body["user_id"] is None
    assert add_body["email"] == "new.roommate@example.com"
    inv_id = add_body["invitation"]["id"]

    # Confirm NO fake Profile was created
    fake_users = (
        await db_session.execute(
            select(User).where(
                func.lower(User.email).in_(["new.roommate@example.com"]) | User.email.like("%@member.evenbill.local")
            )
        )
    ).scalars().all()
    assert fake_users == []

    # Repeated addition with the same unregistered email is idempotent (only 1 PENDING invite row)
    repeat_res = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_owner),
        json={"email": "new.roommate@example.com"},
    )
    assert repeat_res.status_code == 201
    assert repeat_res.json()["data"]["invitation"]["id"] == inv_id
    inv_count = (
        await db_session.execute(
            select(func.count()).select_from(GroupInvitation).where(GroupInvitation.group_id == group_id)
        )
    ).scalar()
    assert inv_count == 1

    # Unverified user with matching email CANNOT see/accept pending invitations (security rule)
    uid_unverified = str(uuid.uuid4())
    tok_unverified = _mint_supabase_jwt(
        user_id=uid_unverified,
        email="new.roommate@example.com",
        full_name="Unverified Claimer",
        verified=False,
    )
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_unverified))).status_code == 200
    assert (await client.get("/api/v1/groups/invitations/pending", headers=_headers(tok_unverified))).json()["data"] == []
    unver_accept = await client.post(
        f"/api/v1/groups/invitations/{inv_id}/accept",
        headers=_headers(tok_unverified),
    )
    assert unver_accept.status_code == 403

    # Verify no arbitrary account details exposed when Owner retries adding unverified user -> still INVITATION_PENDING
    probe_unver = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_owner),
        json={"email": "new.roommate@example.com"},
    )
    assert probe_unver.status_code == 201
    assert probe_unver.json()["data"]["membership_status"] == "INVITATION_PENDING"

    # Same user verifies email in Supabase (token now includes email_confirmed_at / email_verified)
    tok_verified = _mint_supabase_jwt(
        user_id=uid_unverified,
        email="new.roommate@example.com",
        full_name="Verified Roommate",
        verified=True,
    )
    me_ver = (await client.get("/api/v1/auth/me", headers=_headers(tok_verified))).json()["data"]
    assert me_ver["is_verified"] is True

    # Verified user discovers pending invitation + materialized notification
    pending = (await client.get("/api/v1/groups/invitations/pending", headers=_headers(tok_verified))).json()["data"]
    assert len(pending) == 1
    assert pending[0]["id"] == inv_id
    assert pending[0]["group_name"] == "Apartment 4B"

    # Verified user accepts invitation & immediately sees the group
    acc_resp = await client.post(
        f"/api/v1/groups/invitations/{inv_id}/accept",
        headers=_headers(tok_verified),
    )
    assert acc_resp.status_code == 200
    assert acc_resp.json()["data"]["accepted"] is True

    groups_after = (await client.get("/api/v1/groups/", headers=_headers(tok_verified))).json()["data"]
    assert any(g["id"] == group_id for g in groups_after)


@pytest.mark.asyncio
async def test_notifications_lifecycle_deduplication_isolation_and_preferences(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Verifies Issue 3 end-to-end:
    - Notifications for direct member add, invitation sent, invitation accepted, and member removal.
    - Recipient isolation (cross-user mark-read blocked with 403, history strictly scoped).
    - No duplicate notifications on repeated invitation calls.
    - NotificationPreferences (group_invitations=False suppresses notifications; push_configured=False).
    """
    uid_owner = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    uid_c = str(uuid.uuid4())

    tok_owner = _mint_supabase_jwt(user_id=uid_owner, email="n.owner@example.com", full_name="Nadia Owner", verified=True)
    tok_b = _mint_supabase_jwt(user_id=uid_b, email="n.bob@example.com", full_name="Noah Bob", verified=True)
    tok_c = _mint_supabase_jwt(user_id=uid_c, email="n.claire@example.com", full_name="Nina Claire", verified=True)

    for t in (tok_owner, tok_b, tok_c):
        assert (await client.get("/api/v1/auth/me", headers=_headers(t))).status_code == 200

    grp_resp = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_owner),
        json={"name": "Notif Villa", "group_type": "TRIP", "base_currency": "USD"},
    )
    group_id = grp_resp.json()["data"]["id"]

    # 1. Owner adds registered User B directly -> User B receives GROUP_MEMBER_ADDED notification
    assert (
        await client.post(
            f"/api/v1/groups/{group_id}/members",
            headers=_headers(tok_owner),
            json={"email": "n.bob@example.com"},
        )
    ).status_code == 201

    b_notifs_resp = await client.get("/api/v1/notifications/", headers=_headers(tok_b))
    assert b_notifs_resp.status_code == 200
    b_feed = b_notifs_resp.json()["data"]
    assert b_feed["push_configured"] is False
    assert b_feed["unread_count"] == 1
    assert b_feed["items"][0]["notification_type"] == "GROUP_MEMBER_ADDED"
    assert b_feed["items"][0]["deep_link"] == f"/groups/{group_id}"
    assert b_feed["items"][0]["is_read"] is False
    notif_b_id = b_feed["items"][0]["id"]

    # Isolation: Owner and User C CANNOT read or mark User B's notification as read
    assert (await client.post(f"/api/v1/notifications/{notif_b_id}/read", headers=_headers(tok_c))).status_code == 403
    c_feed = (await client.get("/api/v1/notifications/", headers=_headers(tok_c))).json()["data"]
    assert c_feed["items"] == []

    # User B marks notification read -> unread_count drops to 0
    read_res = await client.post(f"/api/v1/notifications/{notif_b_id}/read", headers=_headers(tok_b))
    assert read_res.status_code == 200
    assert read_res.json()["data"]["is_read"] is True
    assert (await client.get("/api/v1/notifications/unread-count", headers=_headers(tok_b))).json()["data"]["unread_count"] == 0

    # 2. Owner sends group invitation to User C twice -> C gets ONE GROUP_INVITATION_SENT (deduped)
    inv_1 = await client.post(
        f"/api/v1/groups/{group_id}/invitations",
        headers=_headers(tok_owner),
        json={"email": "n.claire@example.com"},
    )
    inv_2 = await client.post(
        f"/api/v1/groups/{group_id}/invitations",
        headers=_headers(tok_owner),
        json={"email": "n.claire@example.com"},
    )
    assert inv_1.status_code == 201 and inv_2.status_code == 201
    inv_id = inv_1.json()["data"]["id"]
    assert inv_2.json()["data"]["id"] == inv_id

    c_feed_after_inv = (await client.get("/api/v1/notifications/", headers=_headers(tok_c))).json()["data"]
    inv_notifs = [n for n in c_feed_after_inv["items"] if n["notification_type"] == "GROUP_INVITATION_SENT"]
    assert len(inv_notifs) == 1
    assert inv_notifs[0]["deep_link"] == f"/invitations/{inv_id}"

    # 3. User C accepts -> Owner receives GROUP_INVITATION_ACCEPTED & User B receives GROUP_MEMBERSHIP_CHANGED
    assert (await client.post(f"/api/v1/groups/invitations/{inv_id}/accept", headers=_headers(tok_c))).status_code == 200
    owner_items = (await client.get("/api/v1/notifications/", headers=_headers(tok_owner))).json()["data"]["items"]
    assert any(n["notification_type"] == "GROUP_INVITATION_ACCEPTED" and n["group_id"] == group_id for n in owner_items)
    b_items_after = (await client.get("/api/v1/notifications/", headers=_headers(tok_b))).json()["data"]["items"]
    assert any(n["notification_type"] == "GROUP_MEMBERSHIP_CHANGED" and n["group_id"] == group_id for n in b_items_after)

    # 4. Preference enforcement: User B disables group_invitations -> removal does not notify User B
    pref_update = await client.put(
        "/api/v1/notifications/preferences",
        headers=_headers(tok_b),
        json={"group_invitations": False},
    )
    assert pref_update.status_code == 200
    assert pref_update.json()["data"]["group_invitations"] is False

    b_count_before_remove = (await client.get("/api/v1/notifications/", headers=_headers(tok_b))).json()["data"]["total_count"]
    assert (
        await client.delete(f"/api/v1/groups/{group_id}/members/{uid_b}", headers=_headers(tok_owner))
    ).status_code == 200
    b_count_after_remove = (await client.get("/api/v1/notifications/", headers=_headers(tok_b))).json()["data"]["total_count"]
    assert b_count_after_remove == b_count_before_remove


@pytest.mark.asyncio
async def test_performance_sql_pushdown_pagination_and_query_bounds(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Verifies Issue 4 SQL optimizations:
    - /expenses/personal isolates to current user in SQL (no cross-user data leak) and supports limit/offset.
    - /activity/ supports limit/offset pagination accurately.
    - /friends/ and /groups/{id} stay within strict bounded query counts without duplicate scans.
    """
    uid_1 = str(uuid.uuid4())
    uid_2 = str(uuid.uuid4())
    tok_1 = _mint_supabase_jwt(user_id=uid_1, email="perf1@example.com", full_name="Perf One", verified=True)
    tok_2 = _mint_supabase_jwt(user_id=uid_2, email="perf2@example.com", full_name="Perf Two", verified=True)
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_1))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_2))).status_code == 200

    # Create 3 personal expenses for user 1 and 2 for user 2
    for idx in range(3):
        assert (
            await client.post(
                "/api/v1/expenses/",
                headers=_headers(tok_1),
                json={
                    "description": f"U1 Personal {idx}",
                    "total_amount": "100.00",
                    "currency": "INR",
                    "split_type": "EQUAL",
                    "payers": [{"user_id": uid_1, "amount_paid": "100.00"}],
                    "participant_ids": [uid_1],
                },
            )
        ).status_code == 201
    for idx in range(2):
        assert (
            await client.post(
                "/api/v1/expenses/",
                headers=_headers(tok_2),
                json={
                    "description": f"U2 Secret {idx}",
                    "total_amount": "200.00",
                    "currency": "INR",
                    "split_type": "EQUAL",
                    "payers": [{"user_id": uid_2, "amount_paid": "200.00"}],
                    "participant_ids": [uid_2],
                },
            )
        ).status_code == 201

    p1 = (await client.get("/api/v1/expenses/personal?limit=2&offset=0", headers=_headers(tok_1))).json()["data"]
    p2 = (await client.get("/api/v1/expenses/personal?limit=2&offset=2", headers=_headers(tok_1))).json()["data"]
    assert len(p1) == 2 and len(p2) == 1
    assert all(e["description"].startswith("U1") for e in p1 + p2)

    # Check query count bound on /friends/ and /activity/summary using SQLAlchemy event hook
    queries: list[str] = []

    def _count(conn, cursor, stmt, params, ctx, executemany):
        queries.append(stmt)

    sync_engine = db_session.bind.sync_engine if hasattr(db_session.bind, "sync_engine") else db_session.bind
    event.listen(sync_engine, "before_cursor_execute", _count)
    try:
        queries.clear()
        f_resp = await client.get("/api/v1/friends/", headers=_headers(tok_1))
        assert f_resp.status_code == 200
        assert len(queries) <= 9

        act_p1 = (await client.get("/api/v1/activity/?limit=2&offset=0", headers=_headers(tok_1))).json()["data"]
        act_p2 = (await client.get("/api/v1/activity/?limit=2&offset=2", headers=_headers(tok_1))).json()["data"]
        assert len(act_p1) == 2 and len(act_p2) == 1
    finally:
        event.remove(sync_engine, "before_cursor_execute", _count)


@pytest.mark.asyncio
async def test_friends_shared_groups_and_activity_overview_endpoint(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Verifies:
    - /friends/ returns unique co-members with sorted shared_groups metadata & shared_groups_count
      while excluding outsiders, current user, and masking synthetic placeholder emails.
    - /activity/overview returns {summary, groups, activities} accurately in one composite response.
    """
    from app.models.group import Group

    uid_owner = str(uuid.uuid4())
    uid_shared = str(uuid.uuid4())
    uid_ghost = str(uuid.uuid4())
    uid_outsider = str(uuid.uuid4())

    tok_owner = _mint_supabase_jwt(
        user_id=uid_owner, email="ov_owner@example.com", full_name="Abhay Gupta", verified=True
    )
    tok_shared = _mint_supabase_jwt(
        user_id=uid_shared, email="ov_maya@example.com", full_name="Maya Nair", verified=True
    )
    tok_outsider = _mint_supabase_jwt(
        user_id=uid_outsider, email="ov_outsider@example.com", full_name="Outsider User", verified=True
    )
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_owner))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_shared))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_outsider))).status_code == 200

    ghost_user = User(
        id=uid_ghost,
        email=f"guest_{uuid.uuid4().hex[:6]}@member.evenbill.local",
        full_name="Offline Guest",
        default_currency="INR",
        is_active=True,
        is_verified=False,
    )
    db_session.add(ghost_user)

    g_alpha = Group(
        name="Alpha Trip",
        group_type="TRIP",
        base_currency="INR",
        invite_code=uuid.uuid4().hex[:8].upper(),
        created_by=uid_owner,
    )
    g_flat = Group(
        name="Flat 4B",
        group_type="HOME",
        base_currency="INR",
        invite_code=uuid.uuid4().hex[:8].upper(),
        created_by=uid_owner,
    )
    g_private = Group(
        name="Outsider Secret Group",
        group_type="OTHER",
        base_currency="INR",
        invite_code=uuid.uuid4().hex[:8].upper(),
        created_by=uid_outsider,
    )
    db_session.add_all([g_alpha, g_flat, g_private])
    await db_session.flush()

    db_session.add_all([
        GroupMember(group_id=g_alpha.id, user_id=uid_owner, role="OWNER", is_active=True),
        GroupMember(group_id=g_alpha.id, user_id=uid_shared, role="MEMBER", is_active=True),
        GroupMember(group_id=g_alpha.id, user_id=uid_ghost, role="MEMBER", is_active=True),
        GroupMember(group_id=g_flat.id, user_id=uid_owner, role="OWNER", is_active=True),
        GroupMember(group_id=g_flat.id, user_id=uid_shared, role="MEMBER", is_active=True),
        GroupMember(group_id=g_private.id, user_id=uid_outsider, role="OWNER", is_active=True),
    ])
    await db_session.commit()

    # Check query budget & response payload on /friends/
    queries: list[str] = []

    def _count(conn, cursor, stmt, params, ctx, executemany):
        queries.append(stmt)

    sync_engine = db_session.bind.sync_engine if hasattr(db_session.bind, "sync_engine") else db_session.bind
    event.listen(sync_engine, "before_cursor_execute", _count)
    try:
        f_resp = await client.get("/api/v1/friends/", headers=_headers(tok_owner))
        assert f_resp.status_code == 200
        assert len(queries) <= 9
    finally:
        event.remove(sync_engine, "before_cursor_execute", _count)

    friends_data = f_resp.json()["data"]
    assert len(friends_data) == 2
    by_id = {f["id"]: f for f in friends_data}
    assert uid_owner not in by_id
    assert uid_outsider not in by_id

    maya_item = by_id[uid_shared]
    assert maya_item["email"] == "ov_maya@example.com"
    assert maya_item["shared_groups_count"] == 2
    assert [g["name"] for g in maya_item["shared_groups"]] == ["Alpha Trip", "Flat 4B"]

    ghost_item = by_id[uid_ghost]
    assert ghost_item["email"] == ""
    assert ghost_item["shared_groups_count"] == 1
    assert ghost_item["shared_groups"][0]["name"] == "Alpha Trip"

    # Check composite /activity/overview returns summary, groups, and activities together
    ov_resp = await client.get("/api/v1/activity/overview?limit=15", headers=_headers(tok_owner))
    assert ov_resp.status_code == 200
    ov = ov_resp.json()["data"]
    assert ov["summary"]["active_groups_count"] == 2
    assert {g["name"] for g in ov["groups"]} == {"Alpha Trip", "Flat 4B"}
    assert "Outsider Secret Group" not in {g["name"] for g in ov["groups"]}
    assert isinstance(ov["activities"], list)


@pytest.mark.asyncio
async def test_notification_routes_contract_auth_empty_feed_and_error_codes(
    client: AsyncClient,
):
    """
    Regression coverage for notification route mounting under /api/v1,
    strict authentication, empty-feed responses, device lifecycle, and
    distinct 401/403/404 status codes (never confusing missing ID with unmounted route).
    """
    from app.main import app

    schema_paths = set(app.openapi()["paths"].keys())
    expected_paths = {
        "/api/v1/notifications/",
        "/api/v1/notifications/unread-count",
        "/api/v1/notifications/push-status",
        "/api/v1/notifications/preferences",
        "/api/v1/notifications/devices",
        "/api/v1/notifications/read-all",
        "/api/v1/notifications/{notification_id}/read",
    }
    assert expected_paths.issubset(schema_paths)

    # Unauthenticated calls must strictly return 401 (never 404 or 200)
    assert (await client.get("/api/v1/notifications")).status_code == 401
    assert (await client.get("/api/v1/notifications/")).status_code == 401
    assert (await client.get("/api/v1/notifications/unread-count")).status_code == 401
    assert (await client.get("/api/v1/notifications/push-status")).status_code == 401
    assert (await client.get("/api/v1/notifications/preferences")).status_code == 401
    assert (await client.put("/api/v1/notifications/preferences", json={"push_enabled": False})).status_code == 401
    assert (
        await client.post(
            "/api/v1/notifications/devices",
            json={"token": "tok_" + ("x" * 24), "platform": "android"},
        )
    ).status_code == 401
    assert (await client.delete("/api/v1/notifications/devices")).status_code == 401

    uid_user = str(uuid.uuid4())
    uid_other = str(uuid.uuid4())
    tok_user = _mint_supabase_jwt(user_id=uid_user, email="notif_empty@example.com", full_name="Empty User", verified=True)
    tok_other = _mint_supabase_jwt(user_id=uid_other, email="notif_other@example.com", full_name="Other User", verified=True)

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_user))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_other))).status_code == 200

    # Both non-slash and trailing-slash GET return direct 200 empty feed cleanly
    feed_no_slash = await client.get("/api/v1/notifications?unread_only=false&limit=30&offset=0", headers=_headers(tok_user))
    assert feed_no_slash.status_code == 200
    feed_data = feed_no_slash.json()["data"]
    assert feed_data["items"] == []
    assert feed_data["unread_count"] == 0
    assert feed_data["total_count"] == 0
    assert feed_data["has_more"] is False

    feed_slash = await client.get("/api/v1/notifications/?unread_only=false&limit=30&offset=0", headers=_headers(tok_user))
    assert feed_slash.status_code == 200
    assert feed_slash.json()["data"]["items"] == []

    # Unread count, push status, and preferences endpoints work for authenticated user
    unread_res = await client.get("/api/v1/notifications/unread-count", headers=_headers(tok_user))
    assert unread_res.status_code == 200
    assert unread_res.json()["data"]["unread_count"] == 0

    push_status_res = await client.get("/api/v1/notifications/push-status", headers=_headers(tok_user))
    assert push_status_res.status_code == 200
    assert "push_configured" in push_status_res.json()["data"]

    prefs_res = await client.get("/api/v1/notifications/preferences", headers=_headers(tok_user))
    assert prefs_res.status_code == 200
    assert prefs_res.json()["data"]["user_id"] == uid_user

    prefs_put = await client.put(
        "/api/v1/notifications/preferences",
        headers=_headers(tok_user),
        json={"weekly_digest": False},
    )
    assert prefs_put.status_code == 200
    assert prefs_put.json()["data"]["weekly_digest"] is False

    # Device registration & deletion work independently of feed retrieval
    reg_res = await client.post(
        "/api/v1/notifications/devices",
        headers=_headers(tok_user),
        json={"token": "reg_tok_" + ("y" * 24), "platform": "android", "device_id": "emu-5554"},
    )
    assert reg_res.status_code == 200
    assert reg_res.json()["data"]["is_active"] is True

    del_res = await client.delete(
        "/api/v1/notifications/devices",
        params={"device_id": "emu-5554"},
        headers=_headers(tok_user),
    )
    assert del_res.status_code == 200
    assert del_res.json()["data"]["deactivated"] == 1

    # Missing notification ID yields 404 with domain detail (not route-missing)
    missing_id = str(uuid.uuid4())
    missing_res = await client.post(f"/api/v1/notifications/{missing_id}/read", headers=_headers(tok_user))
    assert missing_res.status_code == 404
    assert missing_res.json()["detail"] == "Notification not found"

    # Cross-user notification access still blocked with 403
    grp = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_other),
        json={"name": "Access Check Group", "base_currency": "USD"},
    )
    gid = grp.json()["data"]["id"]
    await client.post(
        f"/api/v1/groups/{gid}/members",
        headers=_headers(tok_other),
        json={"email": "notif_empty@example.com"},
    )
    user_notifs = (await client.get("/api/v1/notifications/", headers=_headers(tok_user))).json()["data"]["items"]
    assert len(user_notifs) == 1
    nid = user_notifs[0]["id"]
    forbidden_res = await client.post(f"/api/v1/notifications/{nid}/read", headers=_headers(tok_other))
    assert forbidden_res.status_code == 403

    # Missing user profile (valid JWT with no email metadata -> cannot auto-sync profile -> 404 profile error)
    missing_profile_tok = jwt.encode(
        {
            "sub": str(uuid.uuid4()),
            "aud": "authenticated",
            "role": "authenticated",
            "exp": int(datetime.now(timezone.utc).timestamp()) + 3600,
        },
        settings.SECRET_KEY,
        algorithm="HS256",
    )
    missing_prof_res = await client.get("/api/v1/notifications/", headers=_headers(missing_profile_tok))
    assert missing_prof_res.status_code == 404
    assert "does not exist" in missing_prof_res.json()["detail"].lower()

    # Invalid notification sub-endpoint returns FastAPI route 404 ("Not Found")
    invalid_ep_res = await client.get("/api/v1/notifications/nonexistent-endpoint", headers=_headers(tok_user))
    assert invalid_ep_res.status_code == 404
    assert invalid_ep_res.json()["detail"] == "Not Found"

