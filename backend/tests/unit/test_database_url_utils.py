"""
Unit Tests for asyncpg/PostgreSQL URL & Pooler Normalization + Async JWKS Verification
"""

import base64
import json
import ssl
from types import SimpleNamespace
from unittest.mock import patch

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
import pytest

from app.core.config import Settings
from app.core.supabase_jwt import SupabaseJWTVerifier
from app.db.url_utils import normalize_async_database_url, prepare_async_database_config
from app.services.push_service import PendingPushDispatch, PushService


def test_normalize_async_database_url_schemes_and_quotes():
    assert (
        normalize_async_database_url(' "postgres://u:p%401@db.example.com:5432/postgres" ')
        == "postgresql+asyncpg://u:p%401@db.example.com:5432/postgres"
    )
    assert (
        normalize_async_database_url("postgresql://u:p@db.example.com:5432/postgres")
        == "postgresql+asyncpg://u:p@db.example.com:5432/postgres"
    )
    assert (
        normalize_async_database_url("postgresql+psycopg2://u:p@db.example.com:5432/postgres")
        == "postgresql+asyncpg://u:p@db.example.com:5432/postgres"
    )
    assert (
        normalize_async_database_url("sqlite+aiosqlite:///./evenbill.db")
        == "sqlite+aiosqlite:///./evenbill.db"
    )


def test_prepare_async_database_config_translates_sslmode_and_pgbouncer():
    url, connect_args, engine_kwargs = prepare_async_database_config(
        "postgres://postgres:secret%401@aws-0-ap-south-1.pooler.supabase.com:6543/postgres?sslmode=require&pgbouncer=true&supa=base-pooler",
        is_alembic=False,
    )
    assert url == "postgresql+asyncpg://postgres:secret%401@aws-0-ap-south-1.pooler.supabase.com:6543/postgres"
    assert isinstance(connect_args["ssl"], ssl.SSLContext)
    assert connect_args["ssl"].verify_mode == ssl.CERT_NONE
    assert connect_args["ssl"].check_hostname is False
    assert connect_args["statement_cache_size"] == 0
    assert engine_kwargs["pool_pre_ping"] is True
    assert engine_kwargs["pool_recycle"] == 300


def test_prepare_async_database_config_verify_full_disable_and_alembic():
    url_full, args_full, kw_alembic = prepare_async_database_config(
        "postgresql://u:p@host:5432/db?sslmode=verify-full&connect_timeout=7",
        is_alembic=True,
    )
    assert url_full == "postgresql+asyncpg://u:p@host:5432/db"
    assert isinstance(args_full["ssl"], ssl.SSLContext)
    assert args_full["ssl"].verify_mode == ssl.CERT_REQUIRED
    assert args_full["ssl"].check_hostname is True
    assert args_full["timeout"] == 7.0
    assert "statement_cache_size" not in args_full
    assert kw_alembic == {}

    url_dis, args_dis, _ = prepare_async_database_config(
        "postgresql://u:p@host:5432/db?sslmode=disable",
        is_alembic=True,
    )
    assert url_dis == "postgresql+asyncpg://u:p@host:5432/db"
    assert args_dis["ssl"] is False


@pytest.mark.asyncio
async def test_supabase_jwt_verifier_async_offloads_asymmetric_key_lookup():
    with (
        patch("app.core.supabase_jwt.jwt.get_unverified_header", return_value={"alg": "RS256", "kid": "k1"}),
        patch.object(SupabaseJWTVerifier, "_resolve_asymmetric_key", return_value="pub-key") as mock_key,
        patch(
            "app.core.supabase_jwt.jwt.decode",
            return_value={"sub": "user-123", "aud": "authenticated", "iss": "issuer"},
        ) as mock_decode,
    ):
        payload = await SupabaseJWTVerifier.verify_token_async("header.payload.sig")
    assert payload["sub"] == "user-123"
    mock_key.assert_called_once_with("header.payload.sig")
    mock_decode.assert_called_once()


def test_settings_accepts_csv_cors_and_blank_optional_env_strings(monkeypatch):
    monkeypatch.setenv("ENVIRONMENT", "production")
    monkeypatch.setenv("DATABASE_URL", "postgres://u:p@host:5432/db?sslmode=require")
    monkeypatch.setenv("SECRET_KEY", "a" * 40)
    monkeypatch.setenv("CORS_ORIGINS", "https://evenbill.app, https://app.evenbill.com")
    monkeypatch.setenv("STORAGE_PROVIDER", "LOCAL")
    monkeypatch.setenv("EMAIL_PROVIDER", "MOCK")
    monkeypatch.setenv("PUSH_NOTIFICATIONS_ENABLED", "")
    monkeypatch.setenv("FIREBASE_SERVICE_ACCOUNT_JSON", "   ")
    monkeypatch.setenv("REDIS_REQUIRED", "")
    parsed = Settings(_env_file=None)
    assert parsed.CORS_ORIGINS == ["https://evenbill.app", "https://app.evenbill.com"]
    assert parsed.PUSH_NOTIFICATIONS_ENABLED is None
    assert parsed.FIREBASE_SERVICE_ACCOUNT_JSON is None
    assert parsed.REDIS_REQUIRED is False

    monkeypatch.setenv("PUSH_NOTIFICATIONS_ENABLED", " true ")
    parsed_true = Settings(_env_file=None)
    assert parsed_true.PUSH_NOTIFICATIONS_ENABLED is True

    monkeypatch.setenv("PUSH_NOTIFICATIONS_ENABLED", " false ")
    parsed_false = Settings(_env_file=None)
    assert parsed_false.PUSH_NOTIFICATIONS_ENABLED is False


def test_push_service_degrades_gracefully_when_disabled_or_malformed():
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", False),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", '{"bad": true}'),
    ):
        assert PushService.is_push_configured() is False

    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", "{not-json"),
    ):
        assert PushService.is_push_configured() is False


def _ephemeral_sa_dict(project_id: str = "evenbill-5728f") -> dict:
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode("ascii")
    return {
        "type": "service_account",
        "project_id": project_id,
        "client_email": f"firebase-adminsdk@{project_id}.iam.gserviceaccount.com",
        "private_key": pem,
        "token_uri": "https://oauth2.googleapis.com/token",
    }


def test_push_service_loads_raw_multiline_base64_and_path_credentials(tmp_path):
    sa = _ephemeral_sa_dict("evenbill-5728f")
    sa_json = json.dumps(sa)

    # 1. Base64-encoded service-account JSON
    b64_payload = base64.b64encode(sa_json.encode("utf-8")).decode("ascii")
    PushService.reset_for_testing()
    PushService._cached_oauth_token = "stale-token"
    PushService._cached_oauth_expiry = 9999999999.0
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", b64_payload),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", None),
    ):
        creds = PushService._load_credentials()
        assert creds is not None
        assert creds["project_id"] == "evenbill-5728f"
        assert PushService._cached_oauth_token is None

    # 2. Raw multiline JSON with literal newlines inside PEM private_key
    multiline_json = (
        '{\n'
        '  "type": "service_account",\n'
        '  "project_id": "evenbill-5728f",\n'
        '  "client_email": "' + sa["client_email"] + '",\n'
        '  "private_key": "' + sa["private_key"] + '"\n'
        '}'
    )
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", None),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", multiline_json),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
    ):
        # Before OAuth token exchange succeeds, file/JSON alone must NOT report active
        assert PushService._load_credentials() is not None
        assert PushService.is_push_configured() is False

    # 3. File path loading + invalid type rejection
    sa_file = tmp_path / "sa.json"
    sa_file.write_text(sa_json, encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(sa_file)),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", None),
    ):
        loaded_from_file = PushService._load_credentials()
        assert loaded_from_file is not None
        assert loaded_from_file["project_id"] == "evenbill-5728f"

    bad_file = tmp_path / "oauth_client.json"
    bad_file.write_text(json.dumps({**sa, "type": "authorized_user"}), encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", None),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(bad_file)),
    ):
        assert PushService.is_push_configured() is False


@pytest.mark.asyncio
async def test_push_service_retries_on_401_and_extracts_fcm_error_codes():
    sa = _ephemeral_sa_dict("evenbill-5728f")
    sa_json = json.dumps(sa)
    post_calls = []

    class _FakeResp:
        def __init__(self, status_code: int, body: dict):
            self.status_code = status_code
            self.text = json.dumps(body)
            self._body = body

        def json(self):
            return self._body

    class _FakeAsyncClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, **kwargs):
            post_calls.append(url)
            if "oauth2.googleapis.com" in url:
                tok = "fresh_tok_2" if any("messages:send" in u for u in post_calls) else "initial_tok_1"
                return _FakeResp(200, {"access_token": tok, "expires_in": 3600})
            if len([u for u in post_calls if "messages:send" in u]) == 1:
                return _FakeResp(401, {"error": {"status": "UNAUTHENTICATED"}})
            return _FakeResp(200, {"name": "projects/evenbill-5728f/messages/123"})

    PushService.reset_for_testing()
    dispatch = PendingPushDispatch(
        notification_id="n_1",
        recipient_user_id="u_2",
        notification_type="EXPENSE_ADDED",
        title="Test",
        body="Body",
        deep_link="/notifications",
        group_id="g_1",
        invitation_id=None,
        tokens=(("fcm_token_valid_device_123456", "android"),),
    )

    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", sa_json),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch("app.services.push_service.httpx.AsyncClient", _FakeAsyncClient),
    ):
        await PushService.deliver_batch([dispatch])

    assert len([u for u in post_calls if "oauth2.googleapis.com" in u]) == 2
    assert len([u for u in post_calls if "evenbill-5728f/messages:send" in u]) == 2


@pytest.mark.asyncio
async def test_push_service_precedence_secret_file_fallback_and_safe_diagnostics(tmp_path):
    import httpx

    sa_primary = _ephemeral_sa_dict("evenbill-5728f")
    sa_wrong = _ephemeral_sa_dict("other-project-123")

    def _ok_oauth(_: httpx.Request) -> httpx.Response:
        return httpx.Response(200, json={"access_token": "mock_prec_token", "expires_in": 3600})

    # 1. Explicit FIREBASE_SERVICE_ACCOUNT_PATH takes precedence over broken OR mismatched JSON
    secret_file = tmp_path / "firebase-service-account.json"
    secret_file.write_text(json.dumps(sa_primary), encoding="utf-8")

    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", "{corrupted-json"),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", str(secret_file)),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        async with httpx.AsyncClient(transport=httpx.MockTransport(_ok_oauth)) as client:
            diag = await PushService.initialize_on_startup(client=client)
        assert diag["active"] is True
        assert diag["fcm_auth_initialized"] is True
        assert diag["loaded_source"] == "FIREBASE_SERVICE_ACCOUNT_PATH"
        assert diag["resolved_project_id"] == "evenbill-5728f"
        assert "BEGIN" not in json.dumps(diag)
        assert "client_email" not in json.dumps(diag)

    # 2. Render Secret File fallback works even when FIREBASE_SERVICE_ACCOUNT_PATH is unset
    #    and FIREBASE_SERVICE_ACCOUNT_JSON is malformed, placeholder, or BOM/escaped.
    render_secret = tmp_path / "render-secret.json"
    render_secret.write_text("\ufeff" + json.dumps(sa_primary), encoding="utf-8")
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", '{"type":"service_account",...}'),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", (str(render_secret),)),
    ):
        async with httpx.AsyncClient(transport=httpx.MockTransport(_ok_oauth)) as client:
            diag2 = await PushService.initialize_on_startup(client=client)
        assert diag2["active"] is True
        assert diag2["loaded_source"] == f"SECRET_FILE({render_secret})"
        assert diag2["resolved_project_id"] == "evenbill-5728f"

    # 3. Single-line space-separated PEM private key + escaped JSON string parses cleanly
    sa_spaced = dict(sa_primary)
    sa_spaced["private_key"] = sa_primary["private_key"].replace("\n", " ")
    escaped_json = json.dumps(sa_spaced).replace('"', '\\"')
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", escaped_json),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", ()),
    ):
        creds = PushService._load_credentials()
        assert creds is not None
        assert creds["project_id"] == "evenbill-5728f"

    # 4. Matching project credential preferred over mismatched project credential
    PushService.reset_for_testing()
    with (
        patch("app.services.push_service.settings.PUSH_NOTIFICATIONS_ENABLED", True),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_JSON", json.dumps(sa_wrong)),
        patch("app.services.push_service.settings.FIREBASE_SERVICE_ACCOUNT_PATH", None),
        patch("app.services.push_service.settings.FCM_PROJECT_ID", "evenbill-5728f"),
        patch.object(PushService, "_WELL_KNOWN_SECRET_FILES", (str(render_secret),)),
    ):
        async with httpx.AsyncClient(transport=httpx.MockTransport(_ok_oauth)) as client:
            diag4 = await PushService.initialize_on_startup(client=client)
        assert diag4["active"] is True
        assert diag4["loaded_source"] == f"SECRET_FILE({render_secret})"
        assert diag4["resolved_project_id"] == "evenbill-5728f"
