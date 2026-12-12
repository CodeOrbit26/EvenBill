"""
Integration & Security Regression Tests for:
- Android Digital Asset Links & iOS AASA hosted association manifests
- Public web /join/{invite_code} fallback HTML page (privacy-safe, status-aware)
- Authenticated invitation link preview & idempotent/authorized join acceptance
- Email invitation dispatch & honest status reporting
- Sanitized user push-status & Super Admin-only push diagnostics
"""

from datetime import datetime, timedelta, timezone
from unittest.mock import patch
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.group import Group, GroupInvitation, GroupMember
from app.services.email_service import EmailDeliveryResult, EmailService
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
async def test_well_known_association_files_and_web_join_fallback_page(
    client: AsyncClient,
    db_session: AsyncSession,
):
    asset_res = await client.get("/.well-known/assetlinks.json")
    assert asset_res.status_code == 200
    assert "application/json" in asset_res.headers.get("content-type", "")
    asset_body = asset_res.json()
    assert asset_body[0]["relation"] == ["delegate_permission/common.handle_all_urls"]
    assert asset_body[0]["target"]["namespace"] == "android_app"
    assert asset_body[0]["target"]["package_name"] == "com.evenbill.evenbill"
    assert (
        "04:02:C0:C6:54:FD:EA:1B:E3:03:73:7A:5B:74:02:D5:57:77:12:3B:D8:C9:4C:C2:5B:8A:58:84:1A:77:6D:1C"
        in asset_body[0]["target"]["sha256_cert_fingerprints"]
    )
    assert settings.APP_PUBLIC_BASE_URL == "https://evenbill-api.onrender.com"

    with patch.object(settings, "APPLE_TEAM_ID", "ABCDE12345"):
        aasa_res = await client.get("/.well-known/apple-app-site-association")
        assert aasa_res.status_code == 200
        aasa_body = aasa_res.json()
        details = aasa_body["applinks"]["details"]
        assert details[0]["appID"] == "ABCDE12345.com.evenbill.evenbill"
        assert "/join/*" in details[0]["paths"]

    uid_owner = str(uuid.uuid4())
    tok_owner = _mint_jwt(user_id=uid_owner, email="link_owner@example.com", full_name="Link Owner")
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_owner))).status_code == 200
    grp = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_owner),
        json={"name": "Goa Villa Split", "group_type": "TRIP", "base_currency": "INR"},
    )
    assert grp.status_code == 201
    gid = grp.json()["data"]["id"]
    invite_code = grp.json()["data"]["invite_code"]

    # Public fallback HTML renders safe preview & manual code without member emails/balances
    fallback_res = await client.get(f"/join/{invite_code}")
    assert fallback_res.status_code == 200
    assert "Goa Villa Split" in fallback_res.text
    assert invite_code in fallback_res.text
    assert f"com.evenbill.evenbill://join/{invite_code}" in fallback_res.text
    assert "link_owner@example.com" not in fallback_res.text

    # Android Chrome User-Agent receives Chrome Intent URI with Play Store fallback
    android_fallback_res = await client.get(
        f"/join/{invite_code}",
        headers={
            "User-Agent": "Mozilla/5.0 (Linux; Android 16; Pixel 8) AppleWebKit/537.36 Chrome/134.0.0.0 Mobile Safari/537.36"
        },
    )
    assert android_fallback_res.status_code == 200
    assert f"intent://join/{invite_code}#Intent;scheme=com.evenbill.evenbill;package=com.evenbill.evenbill;" in android_fallback_res.text

    # Invalid code returns 404 HTML page cleanly while preserving code & Open EvenBill fallback
    missing_res = await client.get("/join/NOTACODE1")
    assert missing_res.status_code == 404
    assert "Unavailable" in missing_res.text
    assert "NOTACODE1" in missing_res.text
    assert "Open EvenBill" in missing_res.text

    # Invalid, revoked, expired, and accepted invitation token states reflected clearly in HTML
    bad_tok_html = await client.get(f"/join/{invite_code}?invite=tok_does_not_exist")
    assert bad_tok_html.status_code == 200
    assert "Invalid Invitation" in bad_tok_html.text

    inv_revoked = GroupInvitation(
        group_id=gid,
        email="invited_web@example.com",
        invited_by=uid_owner,
        status="REVOKED",
    )
    inv_expired = GroupInvitation(
        group_id=gid,
        email="expired_web@example.com",
        invited_by=uid_owner,
        status="PENDING",
        expires_at=datetime.now(timezone.utc) - timedelta(hours=1),
    )
    inv_accepted = GroupInvitation(
        group_id=gid,
        email="accepted_web@example.com",
        invited_by=uid_owner,
        status="ACCEPTED",
    )
    db_session.add_all([inv_revoked, inv_expired, inv_accepted])
    await db_session.commit()
    await db_session.refresh(inv_revoked)
    await db_session.refresh(inv_expired)
    await db_session.refresh(inv_accepted)

    revoked_html = await client.get(f"/join/{invite_code}?invite={inv_revoked.token}")
    assert revoked_html.status_code == 200
    assert "Invitation Revoked" in revoked_html.text

    expired_html = await client.get(f"/join/{invite_code}?invite={inv_expired.token}")
    assert expired_html.status_code == 200
    assert "Invitation Expired" in expired_html.text

    accepted_html = await client.get(f"/join/{invite_code}?invite={inv_accepted.token}")
    assert accepted_html.status_code == 200
    assert "Already Accepted" in accepted_html.text
    assert "Open EvenBill" in accepted_html.text


@pytest.mark.asyncio
async def test_join_preview_authorization_expiry_revocation_and_idempotency(
    client: AsyncClient,
    db_session: AsyncSession,
):
    uid_owner = str(uuid.uuid4())
    uid_friend = str(uuid.uuid4())
    uid_intruder = str(uuid.uuid4())
    tok_owner = _mint_jwt(user_id=uid_owner, email="grp_owner@example.com", full_name="Group Owner")
    tok_friend = _mint_jwt(user_id=uid_friend, email="invited_friend@example.com", full_name="Invited Friend")
    tok_intruder = _mint_jwt(user_id=uid_intruder, email="other_person@example.com", full_name="Other Person")

    for tok in (tok_owner, tok_friend, tok_intruder):
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200

    grp_res = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_owner),
        json={"name": "Tokyo Spring", "group_type": "TRIP", "base_currency": "JPY"},
    )
    assert grp_res.status_code == 201
    gid = grp_res.json()["data"]["id"]
    invite_code = grp_res.json()["data"]["invite_code"]

    # Unauthenticated preview fails closed
    assert (await client.get(f"/api/v1/groups/join/{invite_code}/preview")).status_code == 401

    # Valid code preview for authenticated friend
    prev = await client.get(f"/api/v1/groups/join/{invite_code}/preview", headers=_headers(tok_friend))
    assert prev.status_code == 200
    prev_data = prev.json()["data"]
    assert prev_data["group_name"] == "Tokyo Spring"
    assert prev_data["can_join"] is True
    assert prev_data["already_member"] is False
    assert prev_data["invitation_status"] == "VALID"

    # Send personal invitation email and validate token security
    sent_payloads: list[dict] = []

    async def _spy_email(
        recipient: str,
        inviter_name: str,
        group_name: str,
        code: str,
        invite_url: str,
        expires_at,
    ) -> EmailDeliveryResult:
        sent_payloads.append(
            {
                "recipient": recipient,
                "inviter_name": inviter_name,
                "group_name": group_name,
                "code": code,
                "invite_url": invite_url,
            }
        )
        return EmailDeliveryResult(delivered=True, status="SENT", message="Sent cleanly")

    EmailService.set_test_sender(_spy_email)
    try:
        inv_res = await client.post(
            f"/api/v1/groups/{gid}/invitations",
            headers=_headers(tok_owner),
            json={"email": "invited_friend@example.com"},
        )
        assert inv_res.status_code == 201
        inv_data = inv_res.json()["data"]
        assert inv_data["invite_code"] == invite_code
        assert (
            inv_data["invite_link"]
            == f"https://evenbill-api.onrender.com/join/{invite_code}"
        )
        assert "evenbill.app" not in inv_data["invite_link"]
        assert "token=" not in inv_data["invite_link"]
        assert "invite=" not in inv_data["invite_link"]
        assert inv_data["email_delivered"] is True
        assert inv_data["email_delivery_status"] == "SENT"
        assert len(sent_payloads) == 1
        assert sent_payloads[0]["invite_url"].startswith(
            f"https://evenbill-api.onrender.com/join/{invite_code}?invite="
        )
        assert "?invite=" in sent_payloads[0]["invite_url"]
        token_val = sent_payloads[0]["invite_url"].split("?invite=", 1)[1]

        # Intruder cannot preview/claim another person's personal invite token
        bad_prev = await client.get(
            f"/api/v1/groups/join/{invite_code}/preview?invite_token={token_val}",
            headers=_headers(tok_intruder),
        )
        assert bad_prev.status_code == 200
        assert bad_prev.json()["data"]["can_join"] is False
        assert bad_prev.json()["data"]["invitation_status"] == "EMAIL_MISMATCH"

        bad_join = await client.post(
            f"/api/v1/groups/join/{invite_code}?invite_token={token_val}",
            headers=_headers(tok_intruder),
        )
        assert bad_join.status_code == 403

        # Friend joins cleanly via invite code + token, then idempotent retry returns 200 with 1 row
        good_join = await client.post(
            f"/api/v1/groups/join/{invite_code}?invite_token={token_val}&idempotent=true",
            headers=_headers(tok_friend),
        )
        assert good_join.status_code == 200
        second_join = await client.post(
            f"/api/v1/groups/join/{invite_code}?invite_token={token_val}&idempotent=true",
            headers=_headers(tok_friend),
        )
        assert second_join.status_code == 200
        mem_count = (
            await db_session.execute(
                select(func.count())
                .select_from(GroupMember)
                .where(
                    GroupMember.group_id == gid,
                    GroupMember.user_id == uid_friend,
                )
            )
        ).scalar()
        assert mem_count == 1

        # Preview now shows ALREADY_MEMBER
        post_prev = await client.get(
            f"/api/v1/groups/join/{invite_code}/preview",
            headers=_headers(tok_friend),
        )
        assert post_prev.json()["data"]["already_member"] is True
        assert post_prev.json()["data"]["invitation_status"] == "ALREADY_MEMBER"

        # Expired invitation token is rejected cleanly
        exp_inv = GroupInvitation(
            group_id=gid,
            email="expired_user@example.com",
            invited_by=uid_owner,
            status="PENDING",
            expires_at=datetime.now(timezone.utc) - timedelta(hours=2),
        )
        db_session.add(exp_inv)
        await db_session.commit()
        await db_session.refresh(exp_inv)

        uid_exp = str(uuid.uuid4())
        tok_exp = _mint_jwt(user_id=uid_exp, email="expired_user@example.com", full_name="Expired User")
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok_exp))).status_code == 200
        exp_join = await client.post(
            f"/api/v1/groups/join/{invite_code}?invite_token={exp_inv.token}",
            headers=_headers(tok_exp),
        )
        assert exp_join.status_code == 400
        assert "expired" in exp_join.json()["detail"].lower()

        # EmailService NOT_CONFIGURED reporting never lies about delivery
        EmailService.set_test_sender(None)
        with patch.object(settings, "EMAIL_PROVIDER", "NONE"):
            res_unconf = await client.post(
                f"/api/v1/groups/{gid}/invitations",
                headers=_headers(tok_owner),
                json={"email": "new_person@example.com"},
            )
            assert res_unconf.status_code == 201
            assert res_unconf.json()["data"]["email_delivered"] is False
            assert res_unconf.json()["data"]["email_delivery_status"] == "NOT_CONFIGURED"
    finally:
        EmailService.set_test_sender(None)


@pytest.mark.asyncio
async def test_push_status_sanitized_for_users_and_detailed_for_super_admin(
    client: AsyncClient,
    tmp_path,
):
    bad_file = tmp_path / "google-services.json"
    bad_file.write_text(
        '{"project_info": {"project_id": "evenbill-5728f"}, "client": []}',
        encoding="utf-8",
    )

    uid_user = str(uuid.uuid4())
    uid_admin = str(uuid.uuid4())
    tok_user = _mint_jwt(user_id=uid_user, email="regular.user@example.com", full_name="Regular User")
    tok_admin = _mint_jwt(user_id=uid_admin, email="abhaygupta26nov11@gmail.com", full_name="Abhay Admin")

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_user))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_admin))).status_code == 200

    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(bad_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        user_status_res = await client.get("/api/v1/notifications/push-status", headers=_headers(tok_user))
        assert user_status_res.status_code == 200
        user_status = user_status_res.json()["data"]
        assert user_status["push_configured"] is False
        assert user_status["credential_source"] is None
        assert "FIREBASE_SERVICE_ACCOUNT_PATH" not in (user_status["initialization_error"] or "")
        assert "google-services.json" not in (user_status["initialization_error"] or "")
        assert str(bad_file) not in (user_status["initialization_error"] or "")

        # Regular user forbidden from admin push diagnostics
        assert (
            await client.get("/api/v1/admin/notifications/push-diagnostics", headers=_headers(tok_user))
        ).status_code == 403

        # Super Admin gets detailed server diagnostics cleanly without secrets
        admin_diag_res = await client.get(
            "/api/v1/admin/notifications/push-diagnostics",
            headers=_headers(tok_admin),
        )
        assert admin_diag_res.status_code == 200
        admin_diag = admin_diag_res.json()["data"]
        assert admin_diag["active"] is False
        assert admin_diag["expected_project_id"] == "evenbill-5728f"
        assert "google-services.json" in (admin_diag["initialization_error"] or "")
    PushService.reset_for_testing()
