"""
Unit tests for Firebase Admin SDK credential loading and safe diagnostics in PushService.
All tests use ephemeral in-test RSA fixtures and contain zero production secrets.
"""

import base64
import json
import logging
import time
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import pytest

from app.core.config import Settings
from app.services.push_service import PushService


def _ephemeral_sa(project_id: str = "evenbill-5728f") -> dict:
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode("ascii")
    return {
        "type": "service_account",
        "project_id": project_id,
        "private_key_id": "test-key-id-001",
        "private_key": pem,
        "client_email": f"firebase-adminsdk-test@{project_id}.iam.gserviceaccount.com",
        "client_id": "123456789012345678901",
        "auth_uri": "https://accounts.google.com/o/oauth2/auth",
        "token_uri": "https://oauth2.googleapis.com/token",
    }


def _assert_no_secrets_leaked(text: str, sa: dict) -> None:
    assert "BEGIN PRIVATE KEY" not in text
    assert "END PRIVATE KEY" not in text
    assert sa["client_email"] not in text
    key_body = sa["private_key"].splitlines()[1]
    assert key_body not in text


@pytest.mark.asyncio
async def test_push_service_loads_valid_secret_file_and_exchanges_token(tmp_path, caplog):
    sa = _ephemeral_sa("evenbill-5728f")
    secret_file = tmp_path / "firebase-service-account.json"
    secret_file.write_text(json.dumps(sa), encoding="utf-8")

    PushService.reset_for_testing()
    with (
        caplog.at_level(logging.INFO),
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(secret_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        # File existence & syntax validation alone MUST NOT report push active before OAuth check.
        pre_diag = PushService.diagnose_configuration()
        assert pre_diag["active"] is False
        assert pre_diag["path_exists"] is True
        assert pre_diag["credential_file_readable"] is True
        assert pre_diag["loaded_source"] == "FIREBASE_SERVICE_ACCOUNT_PATH"
        assert pre_diag["resolved_project_id"] == "evenbill-5728f"
        assert pre_diag["project_id_match"] is True
        assert pre_diag["fcm_auth_initialized"] is False
        assert PushService.is_push_configured() is False

        creds = PushService._load_credentials()
        assert creds is not None
        assert creds["project_id"] == "evenbill-5728f"

        captured_grant = {}

        def _handler(request: httpx.Request) -> httpx.Response:
            captured_grant["body"] = request.content.decode("utf-8")
            return httpx.Response(
                200,
                json={"access_token": "mock_fcm_oauth_access_token", "expires_in": 3600},
            )

        async with httpx.AsyncClient(transport=httpx.MockTransport(_handler)) as client:
            diag = await PushService.initialize_on_startup(client=client)
        assert diag["active"] is True
        assert diag["push_enabled"] is True
        assert diag["credential_source"] == "FIREBASE_SERVICE_ACCOUNT_PATH"
        assert diag["credential_file_readable"] is True
        assert diag["project_id_match"] is True
        assert diag["fcm_auth_initialized"] is True
        assert diag["initialization_error"] is None
        assert diag["issue"] is None
        assert PushService.is_push_configured() is True
        assert "urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer" in captured_grant["body"]

    _assert_no_secrets_leaked(caplog.text + json.dumps(diag), sa)


@pytest.mark.asyncio
async def test_push_service_does_not_report_active_when_oauth_fails_or_project_mismatches(tmp_path, caplog):
    sa_match = _ephemeral_sa("evenbill-5728f")
    secret_file = tmp_path / "valid_file_bad_oauth.json"
    secret_file.write_text(json.dumps(sa_match), encoding="utf-8")

    # 1. File exists and parses cleanly, but Google OAuth2 rejects the assertion -> MUST remain inactive
    PushService.reset_for_testing()
    with (
        caplog.at_level(logging.WARNING),
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(secret_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        def _reject_oauth(request: httpx.Request) -> httpx.Response:
            return httpx.Response(400, json={"error": "invalid_grant"})

        async with httpx.AsyncClient(transport=httpx.MockTransport(_reject_oauth)) as client:
            diag = await PushService.initialize_on_startup(client=client)

        assert diag["credential_file_readable"] is True
        assert diag["project_id_match"] is True
        assert diag["fcm_auth_initialized"] is False
        assert diag["active"] is False
        assert PushService.is_push_configured() is False
        assert "OAuth2" in (diag["initialization_error"] or "")

    # 2. Project ID mismatch between secret JSON and FCM_PROJECT_ID -> MUST remain inactive
    sa_other = _ephemeral_sa("wrong-firebase-project")
    mismatch_file = tmp_path / "mismatch.json"
    mismatch_file.write_text(json.dumps(sa_other), encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(mismatch_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag_mismatch = await PushService.initialize_on_startup()
        assert diag_mismatch["project_id_match"] is False
        assert diag_mismatch["fcm_auth_initialized"] is False
        assert diag_mismatch["active"] is False
        assert PushService.is_push_configured() is False

    _assert_no_secrets_leaked(caplog.text + json.dumps(diag), sa_match)


@pytest.mark.asyncio
async def test_push_service_handles_bom_quoted_path_indented_pem_and_nested_wrappers(tmp_path):
    sa = _ephemeral_sa("evenbill-5728f")

    # 1. Quoted FIREBASE_SERVICE_ACCOUNT_PATH in Settings strips matching quotes cleanly
    parsed = Settings(
        _env_file=None,
        FIREBASE_SERVICE_ACCOUNT_PATH='"/etc/secrets/firebase-service-account.json"',
    )
    assert parsed.FIREBASE_SERVICE_ACCOUNT_PATH == "/etc/secrets/firebase-service-account.json"

    # 2. Indented multi-line PEM with \r\n and UTF-8 BOM inside Secret File
    indented_pem = "\r\n  ".join(sa["private_key"].splitlines())
    sa_crlf = {**sa, "private_key": f"  {indented_pem}  "}
    wrapped_file = tmp_path / "wrapped_secret.json"
    wrapped_file.write_text(
        "\ufeff" + json.dumps({"service_account": sa_crlf}),
        encoding="utf-8",
    )

    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", f'"{wrapped_file}"'),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        creds = PushService._load_credentials()
        assert creds is not None
        assert creds["project_id"] == "evenbill-5728f"

    # 3. Quoted / base64-encoded Secret File also parses cleanly without failing on type(str)
    b64_file = tmp_path / "b64_secret.json"
    b64_file.write_text(
        base64.b64encode(json.dumps(sa).encode("utf-8")).decode("ascii"),
        encoding="utf-8",
    )
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(b64_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        assert PushService._load_credentials() is not None
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(
                lambda _: httpx.Response(200, json={"access_token": "ok_b64", "expires_in": 3600})
            )
        ) as client:
            assert await PushService.verify_fcm_auth(client=client, force=True) is True
        assert PushService.is_push_configured() is True


def test_push_service_rejects_missing_malformed_missing_fields_and_bad_pem_safely(tmp_path, caplog):
    sa = _ephemeral_sa("evenbill-5728f")

    # 1. Missing file
    missing_path = tmp_path / "does_not_exist.json"
    PushService.reset_for_testing()
    with (
        caplog.at_level(logging.WARNING),
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(missing_path)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag = PushService.diagnose_configuration()
        assert diag["active"] is False
        assert diag["path_exists"] is False
        assert "file was not found" in (diag["issue"] or "")

    # 2. Malformed JSON
    malformed_file = tmp_path / "malformed.json"
    malformed_file.write_text("{broken-json", encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(malformed_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag = PushService.diagnose_configuration()
        assert diag["active"] is False
        assert "parsed_type=invalid_json" in (diag["issue"] or "")

    # 3. Missing required fields (specific missing key reported without secrets)
    missing_key_file = tmp_path / "missing_key.json"
    partial_sa = {k: v for k, v in sa.items() if k != "private_key"}
    missing_key_file.write_text(json.dumps(partial_sa), encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(missing_key_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag = PushService.diagnose_configuration()
        assert diag["active"] is False
        assert "missing required service-account field(s): private_key" in (diag["issue"] or "")
        assert "has_private_key=False" in (diag["issue"] or "")

    # 4. Android google-services.json uploaded by mistake is clearly identified
    android_cfg_file = tmp_path / "google_services_android.json"
    android_cfg_file.write_text(
        json.dumps(
            {
                "project_info": {"project_number": "12345", "project_id": "evenbill-5728f"},
                "client": [{"client_info": {"mobilesdk_app_id": "1:12345:android:abc"}}],
                "configuration_version": "1",
            }
        ),
        encoding="utf-8",
    )
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(android_cfg_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag = PushService.diagnose_configuration()
        assert diag["active"] is False
        assert "google-services.json" in (diag["issue"] or "")

    # 5. Invalid PEM private key formatting
    bad_pem_file = tmp_path / "bad_pem.json"
    bad_pem_file.write_text(
        json.dumps({**sa, "private_key": "-----BEGIN PRIVATE KEY-----\nnot-valid-base64!!!\n-----END PRIVATE KEY-----"}),
        encoding="utf-8",
    )
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(bad_pem_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag = PushService.diagnose_configuration()
        assert diag["active"] is False
        assert "private_key is not a valid PEM key" in (diag["issue"] or "")

    _assert_no_secrets_leaked(caplog.text, sa)


@pytest.mark.asyncio
async def test_push_service_deduplicates_secret_file_aliases_and_reloads_on_replace(tmp_path, caplog):
    sa = _ephemeral_sa("evenbill-5728f")
    etc_dir = tmp_path / "etc_secrets"
    app_dir = tmp_path / "app"
    etc_dir.mkdir()
    app_dir.mkdir()

    real_secret = etc_dir / "firebase-service-account.json"
    real_secret.write_text('{"project_info": {"project_id": "evenbill-5728f"}, "client": []}', encoding="utf-8")

    # Simulate Render mounting/symlinking the exact same Secret File at multiple paths
    app_symlink = app_dir / "firebase-service-account.json"
    app_symlink.symlink_to(real_secret)

    PushService.reset_for_testing()
    with (
        caplog.at_level(logging.WARNING),
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(real_secret)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", (str(app_symlink), str(real_secret))),
    ):
        assert PushService.is_push_configured() is False
        secret_file_warnings = [
            rec.message for rec in caplog.records if "SECRET_FILE(" in rec.message
        ]
        # Duplicate resolved symlinks to the already-checked explicit path are skipped
        assert len(secret_file_warnings) == 0

        # Replace Secret File in place cleanly -> stat fingerprint updates and loads immediately
        time.sleep(0.01)
        real_secret.write_text(json.dumps(sa), encoding="utf-8")
        assert PushService._load_credentials() is not None
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(
                lambda _: httpx.Response(200, json={"access_token": "ok_reload", "expires_in": 3600})
            )
        ) as client:
            assert await PushService.verify_fcm_auth(client=client, force=True) is True
        assert PushService.is_push_configured() is True
        diag = PushService.diagnose_configuration()
        assert diag["loaded_source"] == "FIREBASE_SERVICE_ACCOUNT_PATH"
        assert diag["resolved_project_id"] == "evenbill-5728f"
        assert diag["fcm_auth_initialized"] is True


@pytest.mark.asyncio
async def test_push_service_prevents_repeated_startup_initialization_and_rejects_bad_email(tmp_path):
    sa = _ephemeral_sa("evenbill-5728f")
    valid_file = tmp_path / "sa_once.json"
    valid_file.write_text(json.dumps(sa), encoding="utf-8")

    token_calls = 0

    def _count_oauth(request: httpx.Request) -> httpx.Response:
        nonlocal token_calls
        token_calls += 1
        return httpx.Response(200, json={"access_token": "tok_single_init", "expires_in": 3600})

    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(valid_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        async with httpx.AsyncClient(transport=httpx.MockTransport(_count_oauth)) as client:
            d1 = await PushService.initialize_on_startup(client=client)
            d2 = await PushService.initialize_on_startup(client=client)
            assert d1["active"] is True
            assert d2["active"] is True
            assert token_calls == 1

    # Invalid client_email format rejected
    bad_email_file = tmp_path / "bad_email.json"
    bad_email_file.write_text(json.dumps({**sa, "client_email": "not-an-email"}), encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(bad_email_file)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", ""),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        diag_bad = PushService.diagnose_configuration()
        assert diag_bad["active"] is False
        assert "client_email" in (diag_bad["initialization_error"] or "")
    PushService.reset_for_testing()
