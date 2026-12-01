"""
Unit Tests for asyncpg/PostgreSQL URL & Pooler Normalization + Async JWKS Verification
"""

import ssl
from types import SimpleNamespace
from unittest.mock import patch

import pytest

from app.core.config import Settings
from app.core.supabase_jwt import SupabaseJWTVerifier
from app.db.url_utils import normalize_async_database_url, prepare_async_database_config
from app.services.push_service import PushService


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
