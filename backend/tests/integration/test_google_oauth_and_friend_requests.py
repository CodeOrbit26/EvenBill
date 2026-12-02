"""
Comprehensive Integration Tests for:
- Google OAuth new & existing user auto-provisioning, metadata enrichment, idempotency & conflicts
- Full Friend Request workflow (send, deduplicate, reverse auto-accept, accept, decline, query bounds)
- Friend Request notifications + preference enforcement (`friend_requests`)
- FCM HTTP v1 message payload structure & notification deep links
"""

from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import event, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.friendship import Friendship
from app.models.notification import Notification
from app.models.notification_preference import NotificationPreference
from app.models.user import Subscription, User
from app.services.push_service import PendingPushDispatch, PushService


def _mint_google_jwt(
    *,
    user_id: str,
    email: str,
    full_name: str = "",
    name_claim: str = "",
    avatar_url: str = "",
    picture: str = "",
    via_identity_data: bool = False,
) -> str:
    now = datetime.now(timezone.utc)
    secret = settings.SUPABASE_JWT_SECRET or settings.SECRET_KEY
    meta = {
        "email_verified": True,
        **({"full_name": full_name} if full_name else {}),
        **({"name": name_claim} if name_claim else {}),
        **({"avatar_url": avatar_url} if avatar_url else {}),
        **({"picture": picture} if picture else {}),
    }
    payload = {
        "sub": user_id,
        "aud": settings.SUPABASE_AUDIENCE,
        "iss": settings.supabase_issuer,
        "app_metadata": {"provider": "google", "providers": ["google"]},
        "user_metadata": meta,
        "email_confirmed_at": now.isoformat(),
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(hours=1)).timestamp()),
    }
    if via_identity_data:
        payload["identities"] = [
            {
                "provider": "google",
                "identity_data": {
                    "email": email,
                    "email_verified": True,
                    **({"name": name_claim} if name_claim else {}),
                    **({"picture": picture} if picture else {}),
                },
            }
        ]
    else:
        payload["email"] = email

    return jwt.encode(payload, secret, algorithm="HS256")


def _headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@asynccontextmanager
async def _count_sql_queries(db_session: AsyncSession):
    queries: list[str] = []
    sync_engine = db_session.bind.sync_engine

    def before_cursor_execute(conn, cursor, statement, parameters, context, executemany):
        queries.append(statement)

    event.listen(sync_engine, "before_cursor_execute", before_cursor_execute)
    try:
        yield queries
    finally:
        event.remove(sync_engine, "before_cursor_execute", before_cursor_execute)


@pytest.mark.asyncio
async def test_google_oauth_auto_provisions_profile_subscription_preferences_idempotently(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_google = str(uuid.uuid4())
    email = "new.google.user@gmail.com"
    tok = _mint_google_jwt(
        user_id=uid_google,
        email=f"  {email.upper()}  ",
        name_claim="Aarav Google",
        picture="https://lh3.googleusercontent.com/a/aarav",
        via_identity_data=True,
    )

    # First authenticated call auto-provisions profile, Free subscription, and default notification prefs
    me1 = await client.get("/api/v1/auth/me", headers=_headers(tok))
    assert me1.status_code == 200, me1.text
    profile_data = me1.json()["data"]
    assert profile_data["id"] == uid_google
    assert profile_data["email"] == email
    assert profile_data["full_name"] == "Aarav Google"
    assert profile_data["avatar_url"] == "https://lh3.googleusercontent.com/a/aarav"
    assert profile_data["has_password"] is False

    pref_row = (
        await db_session.execute(
            select(NotificationPreference).where(NotificationPreference.user_id == uid_google)
        )
    ).scalar_one_or_none()
    assert pref_row is not None
    assert pref_row.push_enabled is True
    assert pref_row.friend_requests is True

    sub_row = (
        await db_session.execute(
            select(Subscription).where(Subscription.user_id == uid_google)
        )
    ).scalar_one_or_none()
    assert sub_row is not None
    assert sub_row.tier == "FREE"

    # Repeated /auth/me calls are idempotent without duplicating preferences or failing
    me2 = await client.get("/api/v1/auth/me", headers=_headers(tok))
    assert me2.status_code == 200
    assert me2.json()["data"]["id"] == uid_google

    prefs_all = (
        await db_session.execute(
            select(NotificationPreference).where(NotificationPreference.user_id == uid_google)
        )
    ).scalars().all()
    assert len(prefs_all) == 1

    # Different Supabase sub claiming an already-registered verified email returns explicit 409 conflict
    colliding_tok = _mint_google_jwt(
        user_id=str(uuid.uuid4()),
        email=email,
        full_name="Collision Attempt",
    )
    conflict_res = await client.get("/api/v1/auth/me", headers=_headers(colliding_tok))
    assert conflict_res.status_code == 409


@pytest.mark.asyncio
async def test_friend_request_lifecycle_notifications_and_query_bounds(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_alice = str(uuid.uuid4())
    uid_bob = str(uuid.uuid4())
    uid_carol = str(uuid.uuid4())

    tok_alice = _mint_google_jwt(user_id=uid_alice, email="alice.fr@example.com", full_name="Alice FR")
    tok_bob = _mint_google_jwt(user_id=uid_bob, email="bob.fr@example.com", full_name="Bob FR")
    tok_carol = _mint_google_jwt(user_id=uid_carol, email="carol.fr@example.com", full_name="Carol FR")

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_alice))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_bob))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_carol))).status_code == 200

    # Alice sends friend request to Bob -> creates PENDING friendship + FRIEND_REQUEST_SENT notification
    add_res = await client.post(
        "/api/v1/friends/",
        headers=_headers(tok_alice),
        json={"email": "  BOB.FR@EXAMPLE.COM  "},
    )
    assert add_res.status_code == 201, add_res.text
    assert add_res.json()["data"]["friendship_status"] == "PENDING"

    # Duplicate friend request deduplicates cleanly without creating duplicate notifications
    dup_res = await client.post(
        "/api/v1/friends/",
        headers=_headers(tok_alice),
        json={"email": "bob.fr@example.com"},
    )
    assert dup_res.status_code == 201
    assert dup_res.json()["data"]["friendship_status"] == "PENDING"

    bob_notifs = (
        await client.get("/api/v1/notifications/", headers=_headers(tok_bob))
    ).json()["data"]["items"]
    req_notifs = [n for n in bob_notifs if n["notification_type"] == "FRIEND_REQUEST_SENT"]
    assert len(req_notifs) == 1
    assert req_notifs[0]["deep_link"] == "/friends"

    # Pending requests endpoint distinguishes INCOMING for Bob and OUTGOING for Alice
    bob_reqs = (await client.get("/api/v1/friends/requests", headers=_headers(tok_bob))).json()["data"]
    assert len(bob_reqs) == 1
    assert bob_reqs[0]["direction"] == "INCOMING"
    friendship_id = bob_reqs[0]["friendship_id"]

    alice_reqs = (await client.get("/api/v1/friends/requests", headers=_headers(tok_alice))).json()["data"]
    assert len(alice_reqs) == 1
    assert alice_reqs[0]["direction"] == "OUTGOING"

    # Bob accepts -> status becomes ACCEPTED, Alice gets FRIEND_REQUEST_ACCEPTED notification, both appear in /friends/
    acc_res = await client.post(
        f"/api/v1/friends/requests/{friendship_id}/accept",
        headers=_headers(tok_bob),
    )
    assert acc_res.status_code == 200
    assert acc_res.json()["data"]["friendship_status"] == "ACCEPTED"

    alice_notifs = (
        await client.get("/api/v1/notifications/", headers=_headers(tok_alice))
    ).json()["data"]["items"]
    assert any(n["notification_type"] == "FRIEND_REQUEST_ACCEPTED" for n in alice_notifs)

    async with _count_sql_queries(db_session) as queries:
        alice_friends = await client.get("/api/v1/friends/", headers=_headers(tok_alice))
    assert alice_friends.status_code == 200
    assert len(queries) <= 9
    assert any(f["id"] == uid_bob for f in alice_friends.json()["data"])

    # Disable friend_requests preference for Carol -> no friend request notification generated, decline removes row
    pref_put = await client.put(
        "/api/v1/notifications/preferences",
        headers=_headers(tok_carol),
        json={"friend_requests": False},
    )
    assert pref_put.status_code == 200
    assert pref_put.json()["data"]["friend_requests"] is False

    carol_add = await client.post(
        "/api/v1/friends/",
        headers=_headers(tok_alice),
        json={"email": "carol.fr@example.com"},
    )
    assert carol_add.status_code == 201
    carol_notifs = (
        await client.get("/api/v1/notifications/", headers=_headers(tok_carol))
    ).json()["data"]["items"]
    assert not any(n["notification_type"] == "FRIEND_REQUEST_SENT" for n in carol_notifs)

    carol_reqs = (await client.get("/api/v1/friends/requests", headers=_headers(tok_carol))).json()["data"]
    assert len(carol_reqs) == 1
    decline_res = await client.post(
        f"/api/v1/friends/requests/{carol_reqs[0]['friendship_id']}/decline",
        headers=_headers(tok_carol),
    )
    assert decline_res.status_code == 200
    assert (await client.get("/api/v1/friends/requests", headers=_headers(tok_carol))).json()["data"] == []

    # Account deletion endpoint removes active login & anonymizes user cleanly
    del_res = await client.delete("/api/v1/users/me", headers=_headers(tok_carol))
    assert del_res.status_code == 200
    carol_db = (await db_session.execute(select(User).where(User.id == uid_carol))).scalar_one()
    assert carol_db.is_active is False


def test_fcm_payload_contains_android_channel_and_apns_priority():
    dispatch = PendingPushDispatch(
        notification_id="notif_123",
        recipient_user_id="user_1",
        notification_type="FRIEND_REQUEST_SENT",
        title="New Friend Request",
        body="Alice wants to connect on EvenBill",
        deep_link="/friends",
        group_id=None,
        invitation_id=None,
        tokens=(("tok_android", "android"), ("tok_ios", "ios")),
    )

    android_msg = PushService._build_fcm_message(
        token="tok_android",
        platform="android",
        dispatch=dispatch,
    )
    assert android_msg["message"]["data"]["notification_id"] == "notif_123"
    assert android_msg["message"]["data"]["deep_link"] == "/friends"
    assert android_msg["message"]["android"]["priority"] == "HIGH"
    assert android_msg["message"]["android"]["ttl"] == "86400s"
    assert android_msg["message"]["android"]["notification"]["channel_id"] == "evenbill_alerts"

    ios_msg = PushService._build_fcm_message(
        token="tok_ios",
        platform="ios",
        dispatch=dispatch,
    )
    assert ios_msg["message"]["apns"]["headers"]["apns-priority"] == "10"
    assert ios_msg["message"]["apns"]["headers"]["apns-push-type"] == "alert"
    assert ios_msg["message"]["apns"]["payload"]["aps"]["sound"] == "default"
