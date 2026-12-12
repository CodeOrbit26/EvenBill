"""
EvenBill Configuration Management
Uses Pydantic v2 BaseSettings to parse environment variables with type validation and defaults.
"""

import json
from typing import Annotated, Any, List, Optional
from decimal import Decimal
from pydantic import Field, field_validator, model_validator
from pydantic_settings import BaseSettings, NoDecode, SettingsConfigDict
from app.db.url_utils import normalize_async_database_url


class Settings(BaseSettings):
    PROJECT_NAME: str = "EvenBill"
    VERSION: str = "1.0.0"
    API_V1_STR: str = "/api/v1"
    ENVIRONMENT: str = "development"

    # Security & Tokens
    SECRET_KEY: str = Field(default="insecure-dev-secret-key-change-in-production-1234567890", validation_alias="SECRET_KEY")
    ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 15
    REFRESH_TOKEN_EXPIRE_DAYS: int = 30
    DESIGNATED_SUPER_ADMIN_EMAIL: str = "abhaygupta26nov11@gmail.com"
    SUPER_ADMIN_EMAILS: Annotated[List[str], NoDecode] = Field(
        default=["abhaygupta26nov11@gmail.com"],
        validation_alias="SUPER_ADMIN_EMAILS",
    )

    @property
    def is_production(self) -> bool:
        return (self.ENVIRONMENT or "").strip().lower() in ("production", "staging")

    @property
    def super_admin_emails(self) -> set[str]:
        emails = {
            str(item).strip().lower()
            for item in (self.SUPER_ADMIN_EMAILS or [])
            if str(item).strip()
        }
        return emails or {self.DESIGNATED_SUPER_ADMIN_EMAIL.strip().lower()}

    # OAuth Credentials
    GOOGLE_CLIENT_ID: Optional[str] = Field(default="34497581041-m4kcf9orlm764lq0bh60l46rgjjamo1f.apps.googleusercontent.com", validation_alias="GOOGLE_CLIENT_ID")
    GOOGLE_CLIENT_SECRET: Optional[str] = Field(default=None, validation_alias="GOOGLE_CLIENT_SECRET")

    # Supabase Configuration
    SUPABASE_URL: str = Field(
        default="https://aniqkrmuurmhwxkiahxv.supabase.co",
        validation_alias="SUPABASE_URL"
    )
    SUPABASE_ANON_KEY: str = Field(
        default="sb_publishable_GSrWtiv5G3Egh6YjoMz28Q_PXoMt-x5",
        validation_alias="SUPABASE_ANON_KEY"
    )
    SUPABASE_SERVICE_ROLE_KEY: Optional[str] = Field(
        default=None,
        validation_alias="SUPABASE_SERVICE_ROLE_KEY"
    )
    SUPABASE_JWT_SECRET: Optional[str] = Field(
        default=None,
        validation_alias="SUPABASE_JWT_SECRET"
    )
    SUPABASE_AUDIENCE: str = Field(
        default="authenticated",
        validation_alias="SUPABASE_AUDIENCE"
    )

    @property
    def supabase_jwks_url(self) -> str:
        return f"{self.SUPABASE_URL.rstrip('/')}/auth/v1/.well-known/jwks.json"

    @property
    def supabase_issuer(self) -> str:
        return f"{self.SUPABASE_URL.rstrip('/')}/auth/v1"

    # Database
    # Defaults to async SQLite for local lightweight development and testing; easily switched to PostgreSQL
    DATABASE_URL: str = Field(
        default="sqlite+aiosqlite:///./evenbill.db",
        validation_alias="DATABASE_URL"
    )
    DB_POOL_SIZE: int = Field(default=4, validation_alias="DB_POOL_SIZE")
    DB_MAX_OVERFLOW: int = Field(default=4, validation_alias="DB_MAX_OVERFLOW")
    DB_POOL_PRE_PING: bool = Field(default=True, validation_alias="DB_POOL_PRE_PING")
    DB_POOL_RECYCLE_SECONDS: int = Field(default=300, validation_alias="DB_POOL_RECYCLE_SECONDS")
    DB_POOL_TIMEOUT_SECONDS: float = Field(default=15.0, validation_alias="DB_POOL_TIMEOUT_SECONDS")
    SYNC_CACHE_TTL_SECONDS: int = Field(default=30, validation_alias="SYNC_CACHE_TTL_SECONDS")

    # Redis Cache, Voice Session Metadata, Quotas & Rate Limiting
    REDIS_URL: str = Field(default="redis://localhost:6379/0", validation_alias="REDIS_URL")
    REDIS_REQUIRED: bool = Field(default=False, validation_alias="REDIS_REQUIRED")
    REDIS_KEY_PREFIX: str = Field(default="evenbill", validation_alias="REDIS_KEY_PREFIX")
    REDIS_MAX_CONNECTIONS: int = Field(default=8, validation_alias="REDIS_MAX_CONNECTIONS")
    REDIS_CONNECT_TIMEOUT_SECONDS: float = Field(default=2.0, validation_alias="REDIS_CONNECT_TIMEOUT_SECONDS")
    REDIS_SOCKET_TIMEOUT_SECONDS: float = Field(default=2.0, validation_alias="REDIS_SOCKET_TIMEOUT_SECONDS")
    RATE_LIMIT_FAIL_CLOSED: bool = Field(default=False, validation_alias="RATE_LIMIT_FAIL_CLOSED")

    # Private Storage (Receipts, Support Attachments & Avatars)
    STORAGE_PROVIDER: str = "MINIO"  # MINIO, S3, LOCAL
    S3_ENDPOINT: Optional[str] = "http://localhost:9000"
    S3_BUCKET: str = "evenbill-receipts"
    S3_ACCESS_KEY: Optional[str] = "minioadmin"
    S3_SECRET_KEY: Optional[str] = "minioadmin"
    S3_REGION: str = "us-east-1"
    S3_SECURE: bool = False
    STORAGE_PRIVATE_BUCKET: str = Field(
        default="evenbill-private",
        validation_alias="STORAGE_PRIVATE_BUCKET",
    )
    STORAGE_LOCAL_DIR: str = Field(
        default="./.evenbill_private_storage",
        validation_alias="STORAGE_LOCAL_DIR",
    )
    ACCOUNT_DELETION_REAUTH_MAX_AGE_SECONDS: int = Field(
        default=600,
        validation_alias="ACCOUNT_DELETION_REAUTH_MAX_AGE_SECONDS",
    )

    # Email Delivery (SMTP / RESEND / MAILPIT / SES / MOCK)
    EMAIL_PROVIDER: str = Field(default="MAILPIT", validation_alias="EMAIL_PROVIDER")
    SMTP_HOST: str = Field(default="localhost", validation_alias="SMTP_HOST")
    SMTP_PORT: int = Field(default=1025, validation_alias="SMTP_PORT")
    SMTP_USER: Optional[str] = Field(default=None, validation_alias="SMTP_USER")
    SMTP_PASSWORD: Optional[str] = Field(default=None, validation_alias="SMTP_PASSWORD")
    SMTP_USE_TLS: bool = Field(default=True, validation_alias="SMTP_USE_TLS")
    SMTP_USE_SSL: bool = Field(default=False, validation_alias="SMTP_USE_SSL")
    RESEND_API_KEY: Optional[str] = Field(default=None, validation_alias="RESEND_API_KEY")
    EMAILS_FROM_EMAIL: str = Field(default="noreply@evenbill.local", validation_alias="EMAILS_FROM_EMAIL")
    EMAILS_FROM_NAME: str = Field(default="EvenBill Team", validation_alias="EMAILS_FROM_NAME")

    # Deep Links / App Links / Universal Links (hosted on the Render backend domain)
    APP_PUBLIC_BASE_URL: str = Field(
        default="https://evenbill-api.onrender.com",
        validation_alias="APP_PUBLIC_BASE_URL",
    )
    ANDROID_PACKAGE_NAME: str = Field(
        default="com.evenbill.evenbill",
        validation_alias="ANDROID_PACKAGE_NAME",
    )
    ANDROID_APP_LINK_SHA256_FINGERPRINTS: Annotated[List[str], NoDecode] = Field(
        default=[
            "04:02:C0:C6:54:FD:EA:1B:E3:03:73:7A:5B:74:02:D5:57:77:12:3B:D8:C9:4C:C2:5B:8A:58:84:1A:77:6D:1C"
        ],
        validation_alias="ANDROID_APP_LINK_SHA256_FINGERPRINTS",
    )
    APPLE_TEAM_ID: Optional[str] = Field(default=None, validation_alias="APPLE_TEAM_ID")
    APPLE_BUNDLE_ID: str = Field(
        default="com.evenbill.evenbill",
        validation_alias="APPLE_BUNDLE_ID",
    )
    PLAY_STORE_URL: str = Field(
        default="https://play.google.com/store/apps/details?id=com.evenbill.evenbill",
        validation_alias="PLAY_STORE_URL",
    )
    APP_STORE_URL: Optional[str] = Field(default=None, validation_alias="APP_STORE_URL")

    # Foreign Exchange Rate Provider
    FX_PROVIDER: str = "ECB"  # ECB, FIXTURE
    FX_ALLOW_FIXTURE_FALLBACK: bool = True

    # CORS
    CORS_ORIGINS: Annotated[List[str], NoDecode] = ["http://localhost:3000", "http://localhost:8000", "*"]

    # Plan Limits & Monetization
    FREE_DAILY_EXPENSE_LIMIT: int = Field(default=4, validation_alias="FREE_DAILY_EXPENSE_LIMIT")
    FREE_DAILY_EXPENSE_LIMIT_INR: Decimal = Field(
        default=Decimal("1500.00"),
        validation_alias="FREE_DAILY_EXPENSE_LIMIT_INR",
    )
    DAILY_LIMIT_TIMEZONE: str = Field(
        default="Asia/Kolkata",
        validation_alias="DAILY_LIMIT_TIMEZONE",
    )
    EXPENSE_LIMIT_WINDOW_HOURS: int = Field(default=24, validation_alias="EXPENSE_LIMIT_WINDOW_HOURS")
    FREE_OCR_LIMIT_MONTHLY: int = 3
    PRO_PRICE_MONTHLY_USD: Decimal = Decimal("4.99")
    PRO_PRICE_ANNUAL_USD: Decimal = Decimal("39.99")

    # EvenBill Voice (Phase 1 — Temporary Realtime Audio, No Financial Actions)
    VOICE_PROVIDER: str = Field(default="auto", validation_alias="VOICE_PROVIDER")
    OPENAI_API_KEY: Optional[str] = Field(default=None, validation_alias="OPENAI_API_KEY")
    OPENAI_REALTIME_CLIENT_SECRETS_URL: str = Field(
        default="https://api.openai.com/v1/realtime/client_secrets",
        validation_alias="OPENAI_REALTIME_CLIENT_SECRETS_URL",
    )
    OPENAI_REALTIME_CALLS_URL: str = Field(
        default="https://api.openai.com/v1/realtime/calls",
        validation_alias="OPENAI_REALTIME_CALLS_URL",
    )
    OPENAI_REALTIME_MODEL: str = Field(
        default="gpt-realtime",
        validation_alias="OPENAI_REALTIME_MODEL",
    )
    OPENAI_REALTIME_TRANSCRIPTION_MODEL: str = Field(
        default="gpt-4o-mini-transcribe",
        validation_alias="OPENAI_REALTIME_TRANSCRIPTION_MODEL",
    )
    OPENAI_REALTIME_VOICE: str = Field(
        default="marin",
        validation_alias="OPENAI_REALTIME_VOICE",
    )
    OPENAI_VOICE_INTELLIGENCE_URL: str = Field(
        default="https://api.openai.com/v1/chat/completions",
        validation_alias="OPENAI_VOICE_INTELLIGENCE_URL",
    )
    OPENAI_VOICE_INTELLIGENCE_MODEL: str = Field(
        default="gpt-4o-mini",
        validation_alias="OPENAI_VOICE_INTELLIGENCE_MODEL",
    )
    GEMINI_API_KEY: Optional[str] = Field(default=None, validation_alias="GEMINI_API_KEY")
    GEMINI_API_BASE_URL: str = Field(
        default="https://generativelanguage.googleapis.com",
        validation_alias="GEMINI_API_BASE_URL",
    )
    GEMINI_LIVE_WS_URL: str = Field(
        default="wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent",
        validation_alias="GEMINI_LIVE_WS_URL",
    )
    GEMINI_LIVE_MODEL: str = Field(
        default="gemini-2.5-flash-native-audio-preview-12-2025",
        validation_alias="GEMINI_LIVE_MODEL",
    )
    # Use active Gemini 3.5 Flash-Lite for Phase 2 REST extraction; gemini-2.5-flash returned 404 after Dec 2026 deprecation.
    GEMINI_VOICE_INTELLIGENCE_MODEL: str = Field(
        default="gemini-3.5-flash-lite",
        validation_alias="GEMINI_VOICE_INTELLIGENCE_MODEL",
    )
    GEMINI_VOICE_NAME: str = Field(
        default="Aoede",
        validation_alias="GEMINI_VOICE_NAME",
    )
    VOICE_DRAFT_MAX_TURNS: int = Field(default=12, validation_alias="VOICE_DRAFT_MAX_TURNS")
    VOICE_ASSISTANT_ENABLED: bool = Field(default=True, validation_alias="VOICE_ASSISTANT_ENABLED")

    @field_validator("GEMINI_API_KEY", mode="before")
    @classmethod
    def _empty_gemini_key_to_none(cls, v: Any) -> Optional[str]:
        if v is None:
            return None
        if isinstance(v, str) and not v.strip():
            return None
        return v

    @field_validator("VOICE_PROVIDER", mode="before")
    @classmethod
    def _normalize_voice_provider(cls, v: Any) -> str:
        if v is None:
            return "auto"
        cleaned = str(v).strip().lower()
        return cleaned or "auto"
    VOICE_SESSION_TTL_SECONDS: int = Field(default=180, validation_alias="VOICE_SESSION_TTL_SECONDS")
    VOICE_FREE_DAILY_SESSION_LIMIT: int = Field(default=5, validation_alias="VOICE_FREE_DAILY_SESSION_LIMIT")
    VOICE_PRO_DAILY_SESSION_LIMIT: int = Field(default=50, validation_alias="VOICE_PRO_DAILY_SESSION_LIMIT")
    VOICE_RATE_LIMIT_MAX_REQUESTS: int = Field(default=10, validation_alias="VOICE_RATE_LIMIT_MAX_REQUESTS")
    VOICE_RATE_LIMIT_WINDOW_SECONDS: int = Field(default=60, validation_alias="VOICE_RATE_LIMIT_WINDOW_SECONDS")
    VOICE_REQUIRE_SHARED_REDIS: bool = Field(default=True, validation_alias="VOICE_REQUIRE_SHARED_REDIS")

    # Push Notifications (FCM HTTP v1 via Firebase Service Account credentials)
    # Disabled honestly unless valid server credentials are provisioned.
    PUSH_NOTIFICATIONS_ENABLED: Optional[bool] = Field(
        default=None,
        validation_alias="PUSH_NOTIFICATIONS_ENABLED",
    )
    FCM_PROJECT_ID: Optional[str] = Field(default=None, validation_alias="FCM_PROJECT_ID")
    FIREBASE_SERVICE_ACCOUNT_JSON: Optional[str] = Field(
        default=None,
        validation_alias="FIREBASE_SERVICE_ACCOUNT_JSON",
    )
    FIREBASE_SERVICE_ACCOUNT_PATH: Optional[str] = Field(
        default=None,
        validation_alias="FIREBASE_SERVICE_ACCOUNT_PATH",
    )
    FCM_REQUEST_TIMEOUT_SECONDS: float = Field(
        default=5.0,
        validation_alias="FCM_REQUEST_TIMEOUT_SECONDS",
    )

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=True,
        extra="ignore"
    )

    @field_validator("CORS_ORIGINS", "SUPER_ADMIN_EMAILS", "ANDROID_APP_LINK_SHA256_FINGERPRINTS", mode="before")
    @classmethod
    def _parse_cors_origins(cls, v: Any) -> Any:
        if isinstance(v, list):
            return v
        if isinstance(v, str):
            raw = v.strip()
            if not raw:
                return []
            if raw.startswith("["):
                try:
                    parsed = json.loads(raw)
                    if isinstance(parsed, list):
                        return [str(item).strip() for item in parsed if str(item).strip()]
                except Exception:
                    pass
            return [part.strip().strip('"\'') for part in raw.split(",") if part.strip()]
        return v

    @field_validator(
        "PUSH_NOTIFICATIONS_ENABLED",
        "FCM_PROJECT_ID",
        "FIREBASE_SERVICE_ACCOUNT_JSON",
        "FIREBASE_SERVICE_ACCOUNT_PATH",
        "OPENAI_API_KEY",
        "SUPABASE_SERVICE_ROLE_KEY",
        "SUPABASE_JWT_SECRET",
        "GOOGLE_CLIENT_ID",
        "GOOGLE_CLIENT_SECRET",
        "RESEND_API_KEY",
        "APPLE_TEAM_ID",
        "APP_STORE_URL",
        mode="before",
    )
    @classmethod
    def _empty_string_to_none(cls, v: Any, info: Any) -> Any:
        if isinstance(v, str):
            stripped = v.strip()
            if info.field_name == "FIREBASE_SERVICE_ACCOUNT_PATH" and len(stripped) >= 2 and (
                (stripped.startswith('"') and stripped.endswith('"'))
                or (stripped.startswith("'") and stripped.endswith("'"))
            ):
                stripped = stripped[1:-1].strip()
            if not stripped:
                return None
            if info.field_name == "PUSH_NOTIFICATIONS_ENABLED":
                return stripped
            if info.field_name == "FIREBASE_SERVICE_ACCOUNT_PATH":
                return stripped
        return v

    @field_validator(
        "REDIS_REQUIRED",
        "RATE_LIMIT_FAIL_CLOSED",
        "VOICE_ASSISTANT_ENABLED",
        "VOICE_REQUIRE_SHARED_REDIS",
        mode="before",
    )
    @classmethod
    def _blank_bool_uses_default(cls, v: Any, info: Any) -> Any:
        if isinstance(v, str) and not v.strip():
            return cls.model_fields[info.field_name].default
        return v

    @model_validator(mode="after")
    def validate_production_configuration(self) -> "Settings":
        # Normalize Valkey/Redis scheme aliases across Render / Upstash / standard Redis URLs
        if self.REDIS_URL:
            cleaned_redis = self.REDIS_URL.strip().strip('"\'')
            if cleaned_redis.startswith("valkeys://"):
                cleaned_redis = "rediss://" + cleaned_redis[len("valkeys://"):]
            elif cleaned_redis.startswith("valkey://"):
                cleaned_redis = "redis://" + cleaned_redis[len("valkey://"):]
            self.REDIS_URL = cleaned_redis

        if self.DATABASE_URL:
            self.DATABASE_URL = normalize_async_database_url(self.DATABASE_URL)

        cleaned_public_url = (self.APP_PUBLIC_BASE_URL or "").strip().rstrip("/")
        self.APP_PUBLIC_BASE_URL = cleaned_public_url or "https://evenbill-api.onrender.com"

        env = self.ENVIRONMENT.lower()
        if env in ("production", "staging"):
            # 6. Strict fail-fast when REDIS_REQUIRED is explicitly enabled without non-local REDIS_URL
            if self.REDIS_REQUIRED:
                lower_redis = (self.REDIS_URL or "").lower()
                if not lower_redis or "localhost" in lower_redis or "127.0.0.1" in lower_redis or "::1" in lower_redis:
                    raise ValueError(
                        "REDIS_REQUIRED=true in production/staging requires a non-local REDIS_URL."
                    )

            # 1. DATABASE_URL must not silently fall back to SQLite in production/staging
            if not self.DATABASE_URL or "sqlite" in self.DATABASE_URL.lower():
                raise ValueError(
                    f"Production/staging environment requires a PostgreSQL connection string. "
                    f"Silent fallback to SQLite ({self.DATABASE_URL}) is strictly forbidden."
                )

            # 2. CORS must never contain wildcard '*' in production/staging
            if "*" in self.CORS_ORIGINS:
                raise ValueError(
                    "CORS_ORIGINS cannot contain wildcard '*' in production/staging. "
                    "Explicit allowed origins must be configured to protect user session credentials."
                )

            # 3. Insecure default SECRET_KEY is forbidden in production/staging
            if "insecure-dev-secret-key" in self.SECRET_KEY:
                raise ValueError(
                    "Default insecure SECRET_KEY detected in production/staging. "
                    "A strong cryptographic secret key must be set via the SECRET_KEY environment variable."
                )

            # 4. Storage provider validation: MinIO on localhost cannot be used in production
            if self.STORAGE_PROVIDER == "MINIO" and self.S3_ENDPOINT and ("localhost" in self.S3_ENDPOINT or "127.0.0.1" in self.S3_ENDPOINT):
                raise ValueError(
                    "Development storage provider 'MINIO' on localhost cannot be used in production/staging. "
                    "Configure S3 storage (STORAGE_PROVIDER='S3' with bucket credentials) or STORAGE_PROVIDER='LOCAL'."
                )

            # 5. Email provider validation: Mailpit on localhost cannot be used in production
            if self.EMAIL_PROVIDER == "MAILPIT" and (self.SMTP_HOST in ("localhost", "127.0.0.1")):
                raise ValueError(
                    "Development email provider 'MAILPIT' on localhost cannot be used in production/staging. "
                    "Configure EMAIL_PROVIDER='SES', 'SMTP' (with external host), or 'MOCK'."
                )

        return self


settings = Settings()
