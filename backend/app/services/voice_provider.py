"""Shared voice provider configuration, secret resolution, and safe error sanitization."""

from __future__ import annotations

from typing import Any, Literal, Optional, Tuple

from fastapi import HTTPException, status

from app.core.config import settings
from app.core.logging import redact_sensitive_data
from app.core.secrets_manager import SecretManager

VoiceProviderChoice = Literal["openai", "gemini"]

SUPPORTED_VOICE_PROVIDER_MODES = frozenset({"auto", "openai", "gemini"})


def resolve_secret_value(setting_value: Optional[str], env_name: str) -> Optional[str]:
    """Resolves a provider API key from runtime settings or SecretManager/env without caching stale empty values."""
    if setting_value and setting_value.strip():
        return setting_value.strip()
    try:
        key = SecretManager.get_secret(env_name)
        return key.strip() if key and key.strip() else None
    except KeyError:
        return None


def resolve_openai_api_key(settings_obj: Any = settings) -> Optional[str]:
    return resolve_secret_value(getattr(settings_obj, "OPENAI_API_KEY", None), "OPENAI_API_KEY")


def resolve_gemini_api_key(settings_obj: Any = settings) -> Optional[str]:
    return resolve_secret_value(getattr(settings_obj, "GEMINI_API_KEY", None), "GEMINI_API_KEY")


def normalize_voice_provider_mode(raw_mode: Optional[str]) -> str:
    cleaned = (raw_mode or "auto").strip().lower()
    if not cleaned:
        return "auto"
    if cleaned not in SUPPORTED_VOICE_PROVIDER_MODES:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Configured voice provider mode is invalid on this server.",
        )
    return cleaned


def resolve_active_voice_provider(
    settings_obj: Any = settings,
    *,
    openai_key_override: Optional[str] = None,
    gemini_key_override: Optional[str] = None,
) -> Tuple[VoiceProviderChoice, str]:
    """
    Selects the active backend voice provider strictly server-side:
      - VOICE_PROVIDER="gemini": requires GEMINI_API_KEY
      - VOICE_PROVIDER="openai": requires OPENAI_API_KEY
      - VOICE_PROVIDER="auto": uses OPENAI_API_KEY when present, otherwise GEMINI_API_KEY
    """
    mode = normalize_voice_provider_mode(getattr(settings_obj, "VOICE_PROVIDER", "auto"))
    openai_key = openai_key_override if openai_key_override is not None else resolve_openai_api_key(settings_obj)
    gemini_key = gemini_key_override if gemini_key_override is not None else resolve_gemini_api_key(settings_obj)

    if mode == "gemini":
        if not gemini_key:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Voice assistant provider (Gemini) is not configured on the server.",
            )
        return ("gemini", gemini_key)

    if mode == "openai":
        if not openai_key:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Voice assistant provider is not configured on the server.",
            )
        return ("openai", openai_key)

    # Auto mode preserves OpenAI when configured and seamlessly enables Gemini when GEMINI_API_KEY is configured.
    if openai_key:
        return ("openai", openai_key)
    if gemini_key:
        return ("gemini", gemini_key)

    raise HTTPException(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        detail="Voice assistant provider is not configured on the server.",
    )


def sanitize_voice_error(exc_or_msg: Any, *secrets_to_strip: Optional[str]) -> str:
    """Redacts provider secrets and internal keys from error strings before logging or returning HTTP/WS errors."""
    text = str(exc_or_msg or "").strip()
    for secret in secrets_to_strip:
        if secret and secret.strip():
            text = text.replace(secret.strip(), "[REDACTED]")
    return redact_sensitive_data(text)
