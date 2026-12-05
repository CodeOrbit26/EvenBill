"""
Integration Tests for:
- Support Problem Reporting & Private Screenshot Attachments (validation, signed download, IDOR)
- Profile Avatar Upload, Priority Fields & Signed Retrieval
- Global Session Revocation (/users/me/sessions/revoke-all & session_valid_after)
- Complete Account Deletion (re-auth, 'DELETE' confirmation, group ownership transfer,
  storage/auth cleanup + AccountDeletionJob retry, and 'Former Member' shared ledger preservation)
- Free vs Pro Feature Visibility & Backend Voice Pro Enforcement
- Alembic Migration 0009 clean upgrade & downgrade
"""

from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import struct
import time
import uuid

import httpx
import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.expense import Expense
from app.models.friendship import Friendship
from app.models.group import Group, GroupMember
from app.models.notification import Notification
from app.models.notification_preference import NotificationPreference
from app.models.push_device_token import PushDeviceToken
from app.models.support import AccountDeletionJob, SupportReport, SupportReportAttachment
from app.models.user import User
from app.services.privacy_service import PrivacyService
from app.services.storage_service import PrivateObjectStorageService


def _tiny_png_bytes() -> bytes:
    """Builds a minimal valid 1x1 PNG binary passing IHDR signature/dimension inspection."""
    return (
        b"\x89PNG\r\n\x1a\n"
        + b"\x00\x00\x00\rIHDR"
        + struct.pack(">II", 1, 1)
        + b"\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
        + b"\x00\x00\x00\nIDATx\x9cc\x00\x01\x00\x00\x05\x00\x01\r\n-\xb4"
        + b"\x00\x00\x00\x00IEND\xaeB`\x82"
    )


def _tiny_jpeg_bytes() -> bytes:
    """Minimal JPEG SOI + APP0 header for upload validation."""
    return b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"


def _mint_jwt(
    *,
    user_id: str,
    email: str,
    iat: int | None = None,
    provider: str = "google",
    picture: str | None = None,
) -> str:
    now = int(time.time())
    payload = {
        "sub": user_id,
        "email": email,
        "email_verified": True,
        "aud": settings.SUPABASE_AUDIENCE,
        "iss": settings.supabase_issuer,
        "iat": iat if iat is not None else now,
        "exp": now + 3600,
        "jti": str(uuid.uuid4()),
        "app_metadata": {"provider": provider, "providers": [provider]},
        "user_metadata": {
            "full_name": email.split("@")[0].title(),
            **({"picture": picture, "avatar_url": picture} if picture else {}),
        },
    }
    return jwt.encode(payload, settings.SECRET_KEY, algorithm="HS256")


@pytest.mark.asyncio
async def test_support_reports_validation_signed_attachments_and_idor(
    client: AsyncClient,
    db_session: AsyncSession,
    tmp_path: Path,
    monkeypatch,
):
    monkeypatch.setattr(settings, "STORAGE_LOCAL_DIR", str(tmp_path))

    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    tok_a = _mint_jwt(user_id=uid_a, email="support.a@evenbill.app")
    tok_b = _mint_jwt(user_id=uid_b, email="support.b@evenbill.app")
    headers_a = {"Authorization": f"Bearer {tok_a}"}
    headers_b = {"Authorization": f"Bearer {tok_b}"}

    # 1. Invalid image content / SVG markup rejected (422)
    bad_svg = await client.post(
        "/api/v1/support/reports",
        headers=headers_a,
        data={
            "category": "ui_display",
            "title": "Broken chart rendering",
            "description": "The chart fails to render on Android devices cleanly.",
        },
        files=[("screenshots", ("xss.png", b"<svg onload=alert(1)>", "image/png"))],
    )
    assert bad_svg.status_code == 422

    # 2. Unsupported MIME type rejected (415)
    bad_mime = await client.post(
        "/api/v1/support/reports",
        headers=headers_a,
        data={
            "category": "ui_display",
            "title": "PDF attempt",
            "description": "Attempting to upload non-image document attachment.",
        },
        files=[("screenshots", ("doc.pdf", b"%PDF-1.4\n...", "application/pdf"))],
    )
    assert bad_mime.status_code == 415

    # 3. Valid multi-image report creation strips sensitive tokens from diagnostics
    diag_payload = json.dumps(
        {
            "app_build": "1.2.3+45",
            "access_token": "eyJhbGciOiJIUzI1NiJ9.SECRET_DO_NOT_STORE",
            "authorization": "Bearer sk-secret-token-1234",
            "locale": "en_IN",
        }
    )
    ok_resp = await client.post(
        "/api/v1/support/reports",
        headers=headers_a,
        data={
            "category": "expenses_settlements",
            "title": "Settlement rounding display mismatch",
            "description": "When settling multi-currency balance in INR, banner needs refresh.",
            "reproduction_steps": "1. Open group\n2. Record settlement",
            "expected_behavior": "Instant zero balance",
            "actual_behavior": "Needs pull-to-refresh",
            "app_version": "1.2.3+45",
            "platform": "android",
            "device_os_version": "Android 15",
            "diagnostics_json": diag_payload,
        },
        files=[
            ("screenshots", ("screen1.png", _tiny_png_bytes(), "image/png")),
            ("screenshots", ("screen2.jpg", _tiny_jpeg_bytes(), "image/jpeg")),
        ],
    )
    assert ok_resp.status_code == 201, ok_resp.text
    report_data = ok_resp.json()["data"]
    report_id = report_data["id"]
    assert report_data["reference_code"].startswith("EB-")
    assert len(report_data["attachments"]) == 2
    assert "SECRET_DO_NOT_STORE" not in json.dumps(ok_resp.json())
    assert "sk-secret-token" not in json.dumps(ok_resp.json())

    att = report_data["attachments"][0]
    download_url = att["signed_url"]
    assert download_url is not None

    # 4. Signed URL download succeeds with owner auth + valid signature, fails if tampered or cross-user
    dl_ok = await client.get(download_url, headers=headers_a)
    assert dl_ok.status_code == 200
    assert dl_ok.content == _tiny_png_bytes()

    tampered = await client.get(download_url + "tamper", headers=headers_a)
    assert tampered.status_code == 403

    cross_dl = await client.get(download_url, headers=headers_b)
    assert cross_dl.status_code == 404

    # 5. Cross-user IDOR isolation on GET /support/reports & /attachments
    list_b = await client.get("/api/v1/support/reports", headers=headers_b)
    assert list_b.status_code == 200
    assert list_b.json()["data"]["total_count"] == 0

    detail_b = await client.get(f"/api/v1/support/reports/{report_id}", headers=headers_b)
    assert detail_b.status_code == 404


@pytest.mark.asyncio
async def test_avatar_upload_google_priority_and_global_session_revocation(
    client: AsyncClient,
    db_session: AsyncSession,
    tmp_path: Path,
    monkeypatch,
):
    monkeypatch.setattr(settings, "STORAGE_LOCAL_DIR", str(tmp_path))

    google_photo = "https://lh3.googleusercontent.com/a/test-google-photo-123"
    uid = str(uuid.uuid4())
    tok_1 = _mint_jwt(
        user_id=uid,
        email="avatar.user@evenbill.app",
        provider="google",
        picture=google_photo,
    )
    headers_1 = {"Authorization": f"Bearer {tok_1}"}

    me_initial = await client.get("/api/v1/users/me", headers=headers_1)
    assert me_initial.status_code == 200
    assert me_initial.json()["data"]["google_avatar_url"] == google_photo
    assert "google" in me_initial.json()["data"]["auth_providers"]

    # Upload custom EvenBill avatar -> preserves google_avatar_url while populating uploaded_avatar_url
    up_res = await client.post(
        "/api/v1/users/me/avatar",
        headers=headers_1,
        files={"file": ("profile.png", _tiny_png_bytes(), "image/png")},
    )
    assert up_res.status_code == 200, up_res.text
    up_data = up_res.json()["data"]
    assert up_data["google_avatar_url"] == google_photo
    assert up_data["uploaded_avatar_url"] is not None
    assert up_data["uploaded_avatar_url"].startswith("/api/v1/users/avatar/")

    # Signed avatar download works
    av_dl = await client.get(up_data["uploaded_avatar_url"])
    assert av_dl.status_code == 200
    assert av_dl.content == _tiny_png_bytes()

    # Global session revoke invalidates current token immediately (even within same second) & older tokens
    rev_res = await client.post("/api/v1/users/me/sessions/revoke-all", headers=headers_1)
    assert rev_res.status_code == 200
    assert rev_res.json()["data"]["revoked"] is True

    stale_me = await client.get("/api/v1/users/me", headers=headers_1)
    assert stale_me.status_code == 401

    old_tok = _mint_jwt(
        user_id=uid,
        email="avatar.user@evenbill.app",
        iat=int(time.time()) - 120,
    )
    older_me = await client.get(
        "/api/v1/users/me", headers={"Authorization": f"Bearer {old_tok}"}
    )
    assert older_me.status_code == 401

    # Freshly minted token at >= session_valid_after with new jti works
    fresh_tok = _mint_jwt(
        user_id=uid,
        email="avatar.user@evenbill.app",
        iat=int(time.time()),
    )
    fresh_me = await client.get(
        "/api/v1/users/me", headers={"Authorization": f"Bearer {fresh_tok}"}
    )
    assert fresh_me.status_code == 200


@pytest.mark.asyncio
async def test_complete_account_deletion_reauth_storage_group_transfer_and_ledger_integrity(
    client: AsyncClient,
    db_session: AsyncSession,
    tmp_path: Path,
    monkeypatch,
):
    monkeypatch.setattr(settings, "STORAGE_LOCAL_DIR", str(tmp_path))

    # Register Owner A and Co-member B
    reg_a = await client.post(
        "/api/v1/auth/register",
        json={
            "email": "delete.owner@evenbill.app",
            "password": "DeletePass123!",
            "full_name": "Alice Delete",
            "default_currency": "USD",
        },
    )
    assert reg_a.status_code == 201
    uid_a = reg_a.json()["data"]["id"]

    reg_b = await client.post(
        "/api/v1/auth/register",
        json={
            "email": "delete.member@evenbill.app",
            "password": "MemberPass123!",
            "full_name": "Bob Member",
            "default_currency": "USD",
        },
    )
    assert reg_b.status_code == 201
    uid_b = reg_b.json()["data"]["id"]

    tok_a = (
        await client.post(
            "/api/v1/auth/login",
            json={"email": "delete.owner@evenbill.app", "password": "DeletePass123!"},
        )
    ).json()["data"]["access_token"]
    tok_b = (
        await client.post(
            "/api/v1/auth/login",
            json={"email": "delete.member@evenbill.app", "password": "MemberPass123!"},
        )
    ).json()["data"]["access_token"]
    headers_a = {"Authorization": f"Bearer {tok_a}"}
    headers_b = {"Authorization": f"Bearer {tok_b}"}

    # Upload avatar, push device token, support report + screenshot, friend request, shared & solo groups
    assert (
        await client.post(
            "/api/v1/users/me/avatar",
            headers=headers_a,
            files={"file": ("av.png", _tiny_png_bytes(), "image/png")},
        )
    ).status_code == 200

    assert (
        await client.post(
            "/api/v1/notifications/devices",
            headers=headers_a,
            json={"token": "fcm_del_test_token_1234567890", "platform": "android"},
        )
    ).status_code in (200, 201)

    rep_res = await client.post(
        "/api/v1/support/reports",
        headers=headers_a,
        data={
            "category": "other",
            "title": "Pre-delete report",
            "description": "Report screenshot must be purged upon account deletion.",
        },
        files=[("screenshots", ("bug.png", _tiny_png_bytes(), "image/png"))],
    )
    assert rep_res.status_code == 201

    assert (
        await client.post(
            "/api/v1/friends/",
            headers=headers_a,
            json={"email": "delete.member@evenbill.app"},
        )
    ).status_code == 201

    # Solo empty group owned by A -> should be deleted completely
    solo_grp_res = await client.post(
        "/api/v1/groups/",
        headers=headers_a,
        json={"name": "Solo Empty Group", "base_currency": "USD"},
    )
    solo_gid = solo_grp_res.json()["data"]["id"]

    # Shared group with B + shared $10 expense paid by A split equally
    shared_grp_res = await client.post(
        "/api/v1/groups/",
        headers=headers_a,
        json={"name": "Shared Roommates", "base_currency": "USD"},
    )
    shared_gid = shared_grp_res.json()["data"]["id"]
    assert (
        await client.post(
            f"/api/v1/groups/{shared_gid}/members",
            headers=headers_a,
            json={"email": "delete.member@evenbill.app"},
        )
    ).status_code == 201
    assert (
        await client.post(
            "/api/v1/expenses/",
            headers=headers_a,
            json={
                "group_id": shared_gid,
                "description": "Electricity Bill",
                "total_amount": 10.0,
                "currency": "USD",
                "split_type": "EQUAL",
                "participant_ids": [uid_a, uid_b],
            },
        )
    ).status_code == 201

    # 1. Invalid confirmation text fails (422)
    bad_confirm = await client.post(
        "/api/v1/users/me/delete",
        headers=headers_a,
        json={"confirmation_text": "delete", "password": "DeletePass123!"},
    )
    assert bad_confirm.status_code == 422

    # 2. Wrong password rejected (403 INVALID_PASSWORD)
    bad_pw = await client.post(
        "/api/v1/users/me/delete",
        headers=headers_a,
        json={"confirmation_text": "DELETE", "password": "WrongPassword!"},
    )
    assert bad_pw.status_code == 403
    assert bad_pw.json()["detail"]["code"] == "INVALID_PASSWORD"

    # 3. Stale token (>10m ago) without password rejected (403 REAUTHENTICATION_REQUIRED)
    stale_tok = _mint_jwt(
        user_id=uid_a,
        email="delete.owner@evenbill.app",
        iat=int(time.time()) - 900,
    )
    stale_del = await client.post(
        "/api/v1/users/me/delete",
        headers={"Authorization": f"Bearer {stale_tok}"},
        json={"confirmation_text": "DELETE"},
    )
    assert stale_del.status_code == 403
    assert stale_del.json()["detail"]["code"] == "REAUTHENTICATION_REQUIRED"

    # Collect private files written on disk prior to deletion
    files_before = list(tmp_path.rglob("*"))
    stored_files_before = [p for p in files_before if p.is_file()]
    assert len(stored_files_before) == 2

    # 3b. Phase 5.2 Financial Safety: Pre-deletion check and /me/delete block while
    # Alice is unsettled ($5 owed in Shared Roommates) and sole OWNER of Shared Roommates.
    elig_blocked = await client.get("/api/v1/users/me/deletion-eligibility", headers=headers_a)
    assert elig_blocked.status_code == 200
    elig_data = elig_blocked.json()["data"]
    assert elig_data["eligible"] is False
    blocker_codes = {b["code"] for b in elig_data["blockers"]}
    assert "UNSETTLED_GROUP_BALANCE" in blocker_codes
    assert "SOLE_GROUP_OWNER" in blocker_codes

    blocked_del = await client.post(
        "/api/v1/users/me/delete",
        headers=headers_a,
        json={"confirmation_text": "DELETE", "password": "DeletePass123!"},
    )
    assert blocked_del.status_code == 409
    assert blocked_del.json()["detail"]["code"] in ("UNSETTLED_GROUP_BALANCE", "SOLE_GROUP_OWNER")

    # Bob also cannot leave Shared Roommates while his -$5 group balance is unsettled
    bob_leave_blocked = await client.delete(
        f"/api/v1/groups/{shared_gid}/members/{uid_b}",
        headers=headers_b,
    )
    assert bob_leave_blocked.status_code == 409
    assert bob_leave_blocked.json()["detail"]["code"] == "UNSETTLED_GROUP_BALANCE"

    # Settle Bob's $5 debt to Alice and transfer Shared Roommates ownership cleanly to Bob
    assert (
        await client.post(
            "/api/v1/settlements/",
            headers=headers_b,
            json={
                "group_id": shared_gid,
                "payer_id": uid_b,
                "recipient_id": uid_a,
                "amount": 5.0,
                "currency": "USD",
            },
        )
    ).status_code == 201
    assert (
        await client.post(
            f"/api/v1/groups/{shared_gid}/transfer-ownership",
            headers=headers_a,
            json={"new_owner_user_id": uid_b, "demote_current_owner_to": "ADMIN"},
        )
    ).status_code == 200

    elig_ok = await client.get("/api/v1/users/me/deletion-eligibility", headers=headers_a)
    assert elig_ok.status_code == 200
    assert elig_ok.json()["data"]["eligible"] is True

    # 4. Execute confirmed deletion with valid password once settled and transferred
    ok_del = await client.post(
        "/api/v1/users/me/delete",
        headers=headers_a,
        json={"confirmation_text": "DELETE", "password": "DeletePass123!"},
    )
    assert ok_del.status_code == 200, ok_del.text
    del_payload = ok_del.json()["data"]
    assert del_payload["status"] == "anonymized_and_deleted"
    assert del_payload["storage_deleted_count"] == 2

    # Verify private storage files deleted
    remaining_files = [p for p in tmp_path.rglob("*") if p.is_file()]
    assert remaining_files == []

    # Verify solo empty group deleted, while shared group transferred ownership to Bob
    assert await db_session.get(Group, solo_gid) is None
    shared_grp = await db_session.get(Group, shared_gid)
    assert shared_grp is not None
    assert shared_grp.created_by == uid_b

    # Verify personal tables purged & profile scrubbed
    assert (
        await db_session.execute(select(PushDeviceToken).where(PushDeviceToken.user_id == uid_a))
    ).scalars().all() == []
    assert (
        await db_session.execute(
            select(NotificationPreference).where(NotificationPreference.user_id == uid_a)
        )
    ).scalars().all() == []
    assert (
        await db_session.execute(select(SupportReport).where(SupportReport.user_id == uid_a))
    ).scalars().all() == []
    assert (
        await db_session.execute(select(Friendship).where(Friendship.user_id == uid_a))
    ).scalars().all() == []

    user_a_db = await db_session.get(User, uid_a)
    assert user_a_db is not None
    assert user_a_db.is_active is False
    assert user_a_db.full_name == "Former Member"
    assert user_a_db.hashed_password is None
    assert user_a_db.avatar_storage_key is None

    del_job = (
        await db_session.execute(
            select(AccountDeletionJob).where(AccountDeletionJob.target_user_id == uid_a)
        )
    ).scalar_one()
    assert del_job.status == "COMPLETED"

    # Old token rejected immediately
    assert (await client.get("/api/v1/users/me", headers=headers_a)).status_code in (401, 403)

    # Bob's shared ledger history & net 0 settled balance remain exact under "Former Member"
    bob_group = await client.get(f"/api/v1/groups/{shared_gid}", headers=headers_b)
    assert bob_group.status_code == 200
    balances = bob_group.json()["data"]["net_balances"]
    bob_bal = next(b for b in balances if b["user_id"] == uid_b)
    assert float(bob_bal["net_balance"]) == 0.0
    assert abs(sum(float(b["net_balance"]) for b in balances)) < 0.001


@pytest.mark.asyncio
async def test_entitlements_summary_exposes_free_vs_pro_voice_and_scan_flags(
    client: AsyncClient,
):
    reg = await client.post(
        "/api/v1/auth/register",
        json={
            "email": "gate.flags@evenbill.app",
            "password": "GateFlags123!",
            "full_name": "Gate User",
            "default_currency": "INR",
        },
    )
    assert reg.status_code == 201
    tok = (
        await client.post(
            "/api/v1/auth/login",
            json={"email": "gate.flags@evenbill.app", "password": "GateFlags123!"},
        )
    ).json()["data"]["access_token"]
    headers = {"Authorization": f"Bearer {tok}"}

    free_ent = (await client.get("/api/v1/subscriptions/me", headers=headers)).json()["data"]
    assert free_ent["is_pro"] is False
    assert free_ent["voice_enabled"] is False
    assert free_ent["scan_and_pay_enabled"] is False
    assert free_ent["features"]["VOICE_ASSISTANT"]["enabled"] is False
    assert free_ent["features"]["SCAN_AND_PAY"]["enabled"] is False

    # Upgrade -> both flags become True
    up = await client.post(
        "/api/v1/subscriptions/mock-upgrade",
        headers=headers,
        json={"tier": "PRO_MONTHLY"},
    )
    assert up.status_code == 200
    pro_ent = (await client.get("/api/v1/subscriptions/me", headers=headers)).json()["data"]
    assert pro_ent["is_pro"] is True
    assert pro_ent["voice_enabled"] is True
    assert pro_ent["scan_and_pay_enabled"] is True
    assert pro_ent["features"]["VOICE_ASSISTANT"]["enabled"] is True
    assert pro_ent["features"]["SCAN_AND_PAY"]["enabled"] is True


def test_alembic_0009_upgrade_and_downgrade_sqlite(tmp_path: Path, monkeypatch):
    from alembic import command
    from alembic.config import Config
    import sqlalchemy as sa

    db_file = tmp_path / "alembic_0009.db"
    monkeypatch.setattr(settings, "DATABASE_URL", f"sqlite+aiosqlite:///{db_file}")
    backend_dir = Path(__file__).resolve().parents[2]
    cfg = Config(str(backend_dir / "alembic.ini"))
    cfg.set_main_option("script_location", str(backend_dir / "alembic"))
    cfg.set_main_option("sqlalchemy.url", f"sqlite+pysqlite:///{db_file}")

    command.upgrade(cfg, "head")
    eng = sa.create_engine(f"sqlite+pysqlite:///{db_file}")
    insp = sa.inspect(eng)
    assert insp.has_table("support_reports")
    assert insp.has_table("support_report_attachments")
    assert insp.has_table("account_deletion_jobs")
    profile_cols = {c["name"] for c in insp.get_columns("profiles")}
    assert {"google_avatar_url", "avatar_storage_key", "session_valid_after"}.issubset(
        profile_cols
    )

    command.downgrade(cfg, "0008_friend_requests_notif")
    insp_after = sa.inspect(eng)
    assert not insp_after.has_table("support_reports")
    assert not insp_after.has_table("support_report_attachments")
    assert not insp_after.has_table("account_deletion_jobs")
    command.upgrade(cfg, "head")
    eng.dispose()


@pytest.mark.asyncio
async def test_account_deletion_job_retries_partial_supabase_auth_failure(
    db_session: AsyncSession,
    tmp_path: Path,
    monkeypatch,
):
    monkeypatch.setattr(settings, "STORAGE_LOCAL_DIR", str(tmp_path))
    monkeypatch.setattr(settings, "SUPABASE_SERVICE_ROLE_KEY", "sb-service-role-test-key")
    monkeypatch.setattr(settings, "SUPABASE_URL", "https://example.supabase.co")

    uid = str(uuid.uuid4())
    user = User(
        id=uid,
        email="retry.del@evenbill.app",
        full_name="Retry Tester",
        is_active=True,
        is_verified=True,
    )
    db_session.add(user)
    await db_session.commit()

    def _failing_supabase(_req: httpx.Request) -> httpx.Response:
        return httpx.Response(503, json={"error": "temporary auth outage"})

    res = await PrivacyService.delete_and_anonymize_user(
        db_session,
        user,
        http_client_factory=lambda: httpx.AsyncClient(
            transport=httpx.MockTransport(_failing_supabase)
        ),
    )
    assert res["auth_user_deleted"] is False
    job = await db_session.get(AccountDeletionJob, res["deletion_job_id"])
    assert job is not None
    assert job.status == "PARTIAL_RETRY_NEEDED"
    assert job.retry_count == 1

    def _ok_supabase(_req: httpx.Request) -> httpx.Response:
        return httpx.Response(200, json={"deleted": True})

    completed = await PrivacyService.retry_pending_deletion_jobs(
        db_session,
        http_client_factory=lambda: httpx.AsyncClient(
            transport=httpx.MockTransport(_ok_supabase)
        ),
    )
    assert completed == 1
    await db_session.refresh(job)
    assert job.status == "COMPLETED"
    assert job.auth_deleted is True
