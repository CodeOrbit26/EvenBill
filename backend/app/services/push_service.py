"""
EvenBill Push Delivery Service (Firebase Cloud Messaging HTTP v1)
Handles server credential validation, device token registration/logout cleanup,
OAuth2 RS256 access-token exchange, and fail-safe post-commit push dispatch.
"""

from __future__ import annotations

import asyncio
import base64
from dataclasses import dataclass
from datetime import datetime, timezone
import json
import logging
from pathlib import Path
import time
from typing import Any, Awaitable, Callable, Dict, List, Optional, Tuple
import uuid

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding
import httpx
from sqlalchemy import func, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.db.session import AsyncSessionLocal
from app.models.notification_preference import NotificationPreference
from app.models.push_device_token import PushDeviceToken

logger = logging.getLogger(__name__)

_FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
_GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
_PERMANENT_FCM_ERROR_CODES = {
    "UNREGISTERED",
    "SENDER_ID_MISMATCH",
    "THIRD_PARTY_AUTH_ERROR",
}

TestPushSender = Callable[[str, str, Dict[str, Any]], Awaitable[Tuple[bool, Optional[str]]]]


@dataclass(frozen=True)
class PendingPushDispatch:
    notification_id: str
    recipient_user_id: str
    notification_type: str
    title: str
    body: str
    deep_link: Optional[str]
    group_id: Optional[str]
    invitation_id: Optional[str]
    tokens: Tuple[Tuple[str, str], ...]  # ((token, platform), ...)


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _mask_token(token: str) -> str:
    clean = token.strip()
    if len(clean) <= 10:
        return "***"
    return f"...{clean[-8:]}"


class PushService:
    _cached_creds_fingerprint: Optional[str] = None
    _cached_creds: Optional[Dict[str, str]] = None
    _cached_oauth_token: Optional[str] = None
    _cached_oauth_expiry: float = 0.0
    _oauth_lock: Optional[asyncio.Lock] = None
    _last_load_source: Optional[str] = None
    _last_load_issue: Optional[str] = None
    _last_project_id: Optional[str] = None

    _active_tasks: set[asyncio.Task[Any]] = set()
    _test_configured_override: Optional[bool] = None
    _test_sender: Optional[TestPushSender] = None
    _session_factory: Optional[Any] = None

    _WELL_KNOWN_SECRET_FILES: Tuple[str, ...] = (
        "/etc/secrets/firebase-service-account.json",
        "/app/firebase-service-account.json",
        "firebase-service-account.json",
    )

    @classmethod
    def _get_lock(cls) -> asyncio.Lock:
        if cls._oauth_lock is None:
            cls._oauth_lock = asyncio.Lock()
        return cls._oauth_lock

    @classmethod
    def reset_for_testing(cls) -> None:
        cls._cached_creds_fingerprint = None
        cls._cached_creds = None
        cls._cached_oauth_token = None
        cls._cached_oauth_expiry = 0.0
        cls._oauth_lock = None
        cls._last_load_source = None
        cls._last_load_issue = None
        cls._last_project_id = None
        cls._test_configured_override = None
        cls._test_sender = None
        cls._session_factory = None
        cls._active_tasks.clear()

    @classmethod
    def set_test_hooks(
        cls,
        *,
        configured: Optional[bool] = None,
        sender: Optional[TestPushSender] = None,
        session_factory: Optional[Any] = None,
    ) -> None:
        cls._test_configured_override = configured
        cls._test_sender = sender
        cls._session_factory = session_factory

    @staticmethod
    def _normalize_private_key(raw_key: str) -> str:
        pem = (
            raw_key.replace("\\r\\n", "\n")
            .replace("\\n", "\n")
            .replace("\r\n", "\n")
            .replace("\r", "\n")
            .replace("\\\n", "\n")
            .strip()
        )
        # Re-wrap single-line, space-separated, or indented PKCS#8/RSA PEM keys cleanly.
        for label in ("PRIVATE KEY", "RSA PRIVATE KEY"):
            begin_marker = f"-----BEGIN {label}-----"
            end_marker = f"-----END {label}-----"
            if begin_marker in pem and end_marker in pem:
                inner = pem.split(begin_marker, 1)[1].split(end_marker, 1)[0]
                compact = "".join(inner.split())
                if compact:
                    wrapped = "\n".join(
                        compact[i : i + 64] for i in range(0, len(compact), 64)
                    )
                    return f"{begin_marker}\n{wrapped}\n{end_marker}"
        return pem

    @staticmethod
    def _unwrap_service_account_payload(payload: Dict[str, Any]) -> Dict[str, Any]:
        """Unwraps one nesting level when Secret Files wrap service-account fields under a container key."""
        if any(k in payload for k in ("client_email", "private_key")) or (
            str(payload.get("type") or "").strip() == "service_account"
        ):
            return payload

        for key in (
            "service_account",
            "firebase_service_account",
            "credentials",
            "credential",
            "firebase",
            "secret",
            "data",
        ):
            nested = payload.get(key)
            if isinstance(nested, dict):
                return nested

        if len(payload) == 1:
            only_val = next(iter(payload.values()))
            if isinstance(only_val, dict) and (
                str(only_val.get("type") or "").strip() == "service_account"
                or "client_email" in only_val
                or "private_key" in only_val
            ):
                return only_val

        return payload

    @staticmethod
    def _safe_resolve_path(path_str: str) -> str:
        try:
            return str(Path(path_str).expanduser().resolve())
        except Exception:
            return path_str

    @staticmethod
    def _file_stat_token(path_str: str) -> str:
        try:
            file_obj = Path(path_str).expanduser()
            if not file_obj.is_file():
                return f"{path_str}:missing"
            st = file_obj.stat()
            return f"{path_str}:{st.st_mtime_ns}:{st.st_size}"
        except Exception:
            return f"{path_str}:err"

    @staticmethod
    def _parse_service_account_json(raw_json: str) -> Optional[Dict[str, Any]]:
        """Parses raw, BOM-prefixed, quoted, escaped, multiline, base64, or file-path JSON cleanly."""
        cleaned = raw_json.lstrip("\ufeff").strip()
        if (cleaned.startswith("'") and cleaned.endswith("'")) or (
            cleaned.startswith('"') and cleaned.endswith('"')
        ):
            unwrapped = cleaned[1:-1].strip()
            if (
                unwrapped.startswith("{")
                or unwrapped.startswith('{\\"')
                or unwrapped.startswith("eyJ")
            ):
                cleaned = unwrapped

        def _try_loads(candidate: str) -> Optional[Dict[str, Any]]:
            try:
                parsed = json.loads(candidate, strict=False)
                if isinstance(parsed, str):
                    inner = parsed.lstrip("\ufeff").strip()
                    if inner.startswith("{"):
                        parsed = json.loads(inner, strict=False)
                if isinstance(parsed, dict):
                    return parsed
            except Exception:
                return None
            return None

        parsed_dict = _try_loads(cleaned)
        if parsed_dict is not None:
            return parsed_dict

        # Handle backslash-escaped JSON pasted without surrounding quotes.
        if '\\"' in cleaned:
            unescaped = cleaned.replace('\\"', '"')
            parsed_dict = _try_loads(unescaped)
            if parsed_dict is not None:
                return parsed_dict

        # Handle operator accidentally entering a Secret File path inside FIREBASE_SERVICE_ACCOUNT_JSON.
        if cleaned.endswith(".json") and ("/" in cleaned or "\\" in cleaned):
            try:
                file_obj = Path(cleaned)
                if file_obj.is_file():
                    return _try_loads(
                        file_obj.read_text(encoding="utf-8-sig").strip()
                    )
            except Exception:
                return None

        if not cleaned.startswith("{"):
            try:
                padded = cleaned + ("=" * ((4 - len(cleaned) % 4) % 4))
                decoded = base64.b64decode(padded.encode("ascii"), validate=False).decode(
                    "utf-8", errors="strict"
                )
                return _try_loads(decoded.lstrip("\ufeff").strip())
            except Exception:
                return None
        return None

    @classmethod
    def _validate_candidate_payload(
        cls,
        payload: Dict[str, Any],
        *,
        source_label: str,
        project_override: str,
    ) -> Tuple[Optional[Dict[str, str]], Optional[str], bool]:
        payload = cls._unwrap_service_account_payload(payload)
        cred_type = str(payload.get("type") or "").strip()
        has_client_email = bool(str(payload.get("client_email") or "").strip())
        has_private_key = bool(str(payload.get("private_key") or "").strip())
        has_cred_project_id = bool(str(payload.get("project_id") or "").strip())

        if (
            isinstance(payload.get("project_info"), dict)
            and isinstance(payload.get("client"), list)
            and not has_client_email
            and not has_private_key
        ):
            return (
                None,
                (
                    f"{source_label}: parsed JSON appears to be an Android google-services.json "
                    "client config (project_info/client) rather than a Firebase Admin SDK "
                    "service-account key; missing type='service_account', client_email, private_key."
                ),
                False,
            )

        if cred_type and cred_type != "service_account":
            return (
                None,
                f"{source_label}: credential type '{cred_type}' is not 'service_account'.",
                False,
            )

        client_email = str(payload.get("client_email") or "").strip()
        private_key = cls._normalize_private_key(str(payload.get("private_key") or ""))
        cred_project_id = str(payload.get("project_id") or "").strip()
        project_mismatch = bool(
            project_override and cred_project_id and project_override != cred_project_id
        )
        project_id = project_override or cred_project_id
        token_uri = str(payload.get("token_uri") or _GOOGLE_TOKEN_URL).strip()

        missing_fields: List[str] = []
        if not cred_type:
            missing_fields.append("type")
        if not client_email:
            missing_fields.append("client_email")
        if not private_key:
            missing_fields.append("private_key")
        if not project_id:
            missing_fields.append("project_id")

        if missing_fields or not client_email or not private_key or not project_id:
            return (
                None,
                (
                    f"{source_label}: missing required service-account field(s): "
                    f"{', '.join(missing_fields)} "
                    f"(has_type={bool(cred_type)}, has_client_email={has_client_email}, "
                    f"has_private_key={has_private_key}, has_project_id={has_cred_project_id})."
                ),
                False,
            )

        try:
            serialization.load_pem_private_key(
                private_key.encode("utf-8"), password=None
            )
        except Exception:
            return (
                None,
                f"{source_label}: private_key is not a valid PEM key.",
                False,
            )

        return (
            {
                "client_email": client_email,
                "private_key": private_key,
                "project_id": project_id,
                "cred_project_id": cred_project_id,
                "token_uri": token_uri or _GOOGLE_TOKEN_URL,
            },
            None,
            project_mismatch,
        )

    @classmethod
    def _load_credentials(cls) -> Optional[Dict[str, str]]:
        if settings.PUSH_NOTIFICATIONS_ENABLED is False:
            cls._last_load_source = None
            cls._last_project_id = None
            cls._last_load_issue = "PUSH_NOTIFICATIONS_ENABLED is false."
            return None

        raw_json = (settings.FIREBASE_SERVICE_ACCOUNT_JSON or "").strip()
        raw_path = (settings.FIREBASE_SERVICE_ACCOUNT_PATH or "").strip().strip('"').strip("'")
        project_override = (settings.FCM_PROJECT_ID or "").strip()

        seen_resolved_paths: set[str] = set()
        if raw_path:
            seen_resolved_paths.add(cls._safe_resolve_path(raw_path))

        discovered_files: List[str] = []
        for path_str in cls._WELL_KNOWN_SECRET_FILES:
            file_candidate = Path(path_str).expanduser()
            if not file_candidate.is_file():
                continue
            resolved = cls._safe_resolve_path(path_str)
            if resolved in seen_resolved_paths:
                continue
            seen_resolved_paths.add(resolved)
            discovered_files.append(path_str)

        stat_parts = [cls._file_stat_token(raw_path)] if raw_path else []
        stat_parts.extend(cls._file_stat_token(p) for p in discovered_files)

        fingerprint = "|".join(
            [
                raw_json,
                raw_path,
                project_override,
                ",".join(discovered_files),
                ",".join(stat_parts),
            ]
        )
        if cls._cached_creds_fingerprint != fingerprint:
            cls._cached_creds_fingerprint = fingerprint
            cls._cached_creds = None
            cls._cached_oauth_token = None
            cls._cached_oauth_expiry = 0.0
        elif cls._cached_creds is not None:
            return cls._cached_creds

        candidates: List[Tuple[str, str, str]] = []
        # Explicit Secret File path takes precedence over inline JSON to avoid env-var escaping issues,
        # while invalid/unreadable sources cleanly fall through to remaining candidates.
        if raw_path:
            candidates.append(("FIREBASE_SERVICE_ACCOUNT_PATH", "path", raw_path))
        if raw_json:
            candidates.append(("FIREBASE_SERVICE_ACCOUNT_JSON", "json", raw_json))
        for secret_path in discovered_files:
            candidates.append((f"SECRET_FILE({secret_path})", "path", secret_path))

        if not candidates:
            cls._last_load_source = None
            cls._last_project_id = project_override or None
            cls._last_load_issue = "No Firebase service-account path, JSON env var, or Secret File found."
            return None

        failure_reasons: List[str] = []
        mismatched_fallback: Optional[Tuple[Dict[str, str], str]] = None

        for source_label, kind, value in candidates:
            payload: Optional[Dict[str, Any]] = None
            if kind == "path":
                file_obj = Path(value).expanduser()
                if not file_obj.exists():
                    msg = f"{source_label}: file was not found."
                    failure_reasons.append(msg)
                    logger.warning("[PushService] %s", msg)
                    continue
                if not file_obj.is_file():
                    msg = f"{source_label}: configured path is not a readable regular file."
                    failure_reasons.append(msg)
                    logger.warning("[PushService] %s", msg)
                    continue
                try:
                    raw_file_text = file_obj.read_text(encoding="utf-8-sig")
                except (OSError, UnicodeDecodeError) as exc:
                    msg = f"{source_label}: file could not be read cleanly ({type(exc).__name__})."
                    failure_reasons.append(msg)
                    logger.warning("[PushService] %s", msg)
                    continue

                payload = cls._parse_service_account_json(raw_file_text)
                if payload is None:
                    try:
                        parsed_type = type(
                            json.loads(raw_file_text.lstrip("\ufeff").strip(), strict=False)
                        ).__name__
                    except Exception:
                        parsed_type = "invalid_json"
                    msg = (
                        f"{source_label}: file does not contain a valid service-account JSON object "
                        f"(parsed_type={parsed_type})."
                    )
                    failure_reasons.append(msg)
                    logger.warning("[PushService] %s", msg)
                    continue
            else:
                payload = cls._parse_service_account_json(value)
                if payload is None:
                    msg = f"{source_label}: could not be parsed as a JSON object."
                    failure_reasons.append(msg)
                    logger.warning("[PushService] %s", msg)
                    continue

            creds, validation_error, project_mismatch = cls._validate_candidate_payload(
                payload,
                source_label=source_label,
                project_override=project_override,
            )
            if validation_error or creds is None:
                if validation_error:
                    failure_reasons.append(validation_error)
                    logger.warning("[PushService] %s", validation_error)
                continue

            if project_mismatch:
                mismatch_msg = (
                    f"{source_label}: project_id '{creds['cred_project_id']}' differs from FCM_PROJECT_ID '{project_override}'."
                )
                logger.warning("[PushService] %s", mismatch_msg)
                failure_reasons.append(mismatch_msg)
                if mismatched_fallback is None:
                    mismatched_fallback = (creds, source_label)
                continue

            selected = {
                "client_email": creds["client_email"],
                "private_key": creds["private_key"],
                "project_id": creds["project_id"],
                "token_uri": creds["token_uri"],
            }
            cls._cached_creds = selected
            cls._last_load_source = source_label
            cls._last_project_id = selected["project_id"]
            cls._last_load_issue = None
            return selected

        if mismatched_fallback is not None:
            creds, source_label = mismatched_fallback
            selected = {
                "client_email": creds["client_email"],
                "private_key": creds["private_key"],
                "project_id": creds["project_id"],
                "token_uri": creds["token_uri"],
            }
            cls._cached_creds = selected
            cls._last_load_source = source_label
            cls._last_project_id = selected["project_id"]
            cls._last_load_issue = None
            return selected

        cls._last_load_source = None
        cls._last_project_id = project_override or None
        cls._last_load_issue = "; ".join(failure_reasons) if failure_reasons else "Invalid push credentials."
        return None

    @classmethod
    def diagnose_configuration(cls) -> Dict[str, Any]:
        """Logs safe, zero-secret Firebase FCM configuration diagnostics at startup."""
        active = cls.is_push_configured()
        raw_path = (settings.FIREBASE_SERVICE_ACCOUNT_PATH or "").strip().strip('"').strip("'")
        path_obj = Path(raw_path).expanduser() if raw_path else None
        path_exists = bool(path_obj and path_obj.is_file())
        info = {
            "active": active,
            "push_notifications_enabled": settings.PUSH_NOTIFICATIONS_ENABLED,
            "fcm_project_id": (settings.FCM_PROJECT_ID or "").strip() or None,
            "has_service_account_json_env": bool(
                (settings.FIREBASE_SERVICE_ACCOUNT_JSON or "").strip()
            ),
            "has_service_account_path_env": bool(raw_path),
            "path_exists": path_exists,
            "render_secret_file_present": Path(
                "/etc/secrets/firebase-service-account.json"
            ).is_file(),
            "loaded_source": cls._last_load_source,
            "resolved_project_id": cls._last_project_id,
            "issue": cls._last_load_issue,
        }
        logger.info(
            "[PushService] Config diagnostic: active=%s enabled=%s source=%s project_id=%s json_env=%s path_env=%s path_exists=%s render_secret=%s issue=%s",
            info["active"],
            info["push_notifications_enabled"],
            info["loaded_source"] or "none",
            info["resolved_project_id"] or "unset",
            info["has_service_account_json_env"],
            info["has_service_account_path_env"],
            info["path_exists"],
            info["render_secret_file_present"],
            info["issue"] or "none",
        )
        return info

    @classmethod
    def is_push_configured(cls) -> bool:
        if settings.PUSH_NOTIFICATIONS_ENABLED is False:
            return False
        if cls._test_configured_override is not None:
            return cls._test_configured_override
        return cls._load_credentials() is not None

    @classmethod
    async def register_device_token(
        cls,
        db: AsyncSession,
        *,
        user_id: str,
        token: str,
        platform: str,
        device_id: Optional[str] = None,
        app_version: Optional[str] = None,
    ) -> PushDeviceToken:
        clean_token = token.strip()
        clean_platform = platform.lower().strip()
        clean_device_id = device_id.strip() if device_id and device_id.strip() else None
        clean_version = app_version.strip() if app_version and app_version.strip() else None
        now = datetime.now(timezone.utc)

        existing = (
            await db.execute(
                select(PushDeviceToken).where(PushDeviceToken.token == clean_token)
            )
        ).scalar_one_or_none()

        if existing:
            existing.user_id = user_id
            existing.platform = clean_platform
            existing.device_id = clean_device_id or existing.device_id
            existing.app_version = clean_version or existing.app_version
            existing.is_active = True
            existing.last_seen_at = now
            existing.last_failure_reason = None
            await db.commit()
            await db.refresh(existing)
            return existing

        row = PushDeviceToken(
            id=str(uuid.uuid4()),
            user_id=user_id,
            token=clean_token,
            platform=clean_platform,
            device_id=clean_device_id,
            app_version=clean_version,
            is_active=True,
            last_seen_at=now,
        )
        db.add(row)
        await db.commit()
        await db.refresh(row)
        return row

    @classmethod
    async def unregister_device_token(
        cls,
        db: AsyncSession,
        *,
        user_id: str,
        token: Optional[str] = None,
        device_id: Optional[str] = None,
    ) -> int:
        filters = [
            PushDeviceToken.user_id == user_id,
            PushDeviceToken.is_active == True,
        ]
        if token and token.strip():
            filters.append(PushDeviceToken.token == token.strip())
        elif device_id and device_id.strip():
            filters.append(PushDeviceToken.device_id == device_id.strip())

        now = datetime.now(timezone.utc)
        res = await db.execute(
            update(PushDeviceToken)
            .where(*filters)
            .values(is_active=False, updated_at=now)
        )
        await db.commit()
        return int(res.rowcount or 0)

    @classmethod
    async def get_user_push_status(
        cls,
        db: AsyncSession,
        *,
        user_id: str,
    ) -> Dict[str, Any]:
        total_q = select(func.count()).select_from(PushDeviceToken).where(
            PushDeviceToken.user_id == user_id
        )
        active_q = select(func.count()).select_from(PushDeviceToken).where(
            PushDeviceToken.user_id == user_id,
            PushDeviceToken.is_active == True,
        )
        pref_q = select(NotificationPreference.push_enabled).where(
            NotificationPreference.user_id == user_id
        )
        registered_count = int((await db.execute(total_q)).scalar() or 0)
        active_count = int((await db.execute(active_q)).scalar() or 0)
        pref_val = (await db.execute(pref_q)).scalar_one_or_none()
        configured = cls.is_push_configured()
        return {
            "push_configured": configured,
            "registered_devices_count": registered_count,
            "active_devices_count": active_count,
            "push_enabled": bool(True if pref_val is None else pref_val),
            "provider": "fcm_http_v1" if configured else None,
        }

    @classmethod
    async def _get_access_token(cls, client: httpx.AsyncClient, creds: Dict[str, str]) -> Optional[str]:
        now = time.time()
        if cls._cached_oauth_token and now < (cls._cached_oauth_expiry - 120):
            return cls._cached_oauth_token

        async with cls._get_lock():
            now = time.time()
            if cls._cached_oauth_token and now < (cls._cached_oauth_expiry - 120):
                return cls._cached_oauth_token

            header = {"alg": "RS256", "typ": "JWT"}
            claims = {
                "iss": creds["client_email"],
                "scope": _FCM_SCOPE,
                "aud": creds["token_uri"],
                "iat": int(now),
                "exp": int(now) + 3600,
            }
            signing_input = f"{_b64url(json.dumps(header, separators=(',', ':')).encode())}.{_b64url(json.dumps(claims, separators=(',', ':')).encode())}"
            private_key = serialization.load_pem_private_key(
                creds["private_key"].encode("utf-8"), password=None
            )
            signature = private_key.sign(
                signing_input.encode("ascii"),
                padding.PKCS1v15(),
                hashes.SHA256(),
            )
            jwt_assertion = f"{signing_input}.{_b64url(signature)}"

            res = await client.post(
                creds["token_uri"],
                data={
                    "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
                    "assertion": jwt_assertion,
                },
            )
            if res.status_code != 200:
                logger.warning("[PushService] OAuth token exchange failed (%s)", res.status_code)
                return None

            token_json = res.json()
            access_token = token_json.get("access_token")
            expires_in = int(token_json.get("expires_in") or 3600)
            if not access_token:
                return None

            cls._cached_oauth_token = access_token
            cls._cached_oauth_expiry = now + expires_in
            return access_token

    @classmethod
    def _build_fcm_message(
        cls,
        *,
        token: str,
        platform: str,
        dispatch: PendingPushDispatch,
    ) -> Dict[str, Any]:
        data_payload: Dict[str, str] = {
            "notification_id": dispatch.notification_id,
            "notification_type": dispatch.notification_type,
            "deep_link": dispatch.deep_link or "/notifications",
        }
        if dispatch.group_id:
            data_payload["group_id"] = dispatch.group_id
        if dispatch.invitation_id:
            data_payload["invitation_id"] = dispatch.invitation_id

        message: Dict[str, Any] = {
            "token": token,
            "notification": {
                "title": dispatch.title,
                "body": dispatch.body,
            },
            "data": data_payload,
            "android": {
                "priority": "HIGH",
                "ttl": "86400s",
                "notification": {
                    "channel_id": "evenbill_alerts",
                    "click_action": "FLUTTER_NOTIFICATION_CLICK",
                    "sound": "default",
                },
            },
            "apns": {
                "headers": {
                    "apns-priority": "10",
                    "apns-push-type": "alert",
                },
                "payload": {
                    "aps": {
                        "sound": "default",
                    }
                },
            },
        }
        return {"message": message}

    @classmethod
    def _extract_fcm_error_summary(
        cls, status_code: int, body_text: str
    ) -> Tuple[Optional[str], Optional[str], Optional[str]]:
        if status_code == 404:
            return "UNREGISTERED", "NOT_FOUND", "UNREGISTERED"
        err_status: Optional[str] = None
        err_code: Optional[str] = None
        try:
            parsed = json.loads(body_text or "{}")
            err_obj = parsed.get("error", {}) if isinstance(parsed, dict) else {}
            raw_status = str(err_obj.get("status") or "").strip().upper()
            err_status = raw_status or None
            details = err_obj.get("details", [])
            if isinstance(details, list):
                for item in details:
                    if not isinstance(item, dict):
                        continue
                    code = str(item.get("errorCode") or "").strip().upper()
                    if code:
                        err_code = code
                    if code in _PERMANENT_FCM_ERROR_CODES or (
                        code == "INVALID_ARGUMENT"
                        and "registration token" in str(parsed).lower()
                    ):
                        return code, err_status, code
            if err_status == "NOT_FOUND":
                return "UNREGISTERED", err_status, err_code or "UNREGISTERED"
        except Exception:
            pass
        return None, err_status, err_code

    @classmethod
    def _extract_permanent_failure(cls, status_code: int, body_text: str) -> Optional[str]:
        reason, _, _ = cls._extract_fcm_error_summary(status_code, body_text)
        return reason

    @classmethod
    async def deliver_batch(cls, dispatches: List[PendingPushDispatch]) -> None:
        if not dispatches or not cls.is_push_configured():
            return

        invalidated_tokens: List[Tuple[str, str]] = []
        sender = cls._test_sender

        if sender is not None:
            for item in dispatches:
                for tok, plat in item.tokens:
                    payload = cls._build_fcm_message(token=tok, platform=plat, dispatch=item)
                    try:
                        ok, err_code = await sender(tok, plat, payload)
                        if not ok and err_code:
                            invalidated_tokens.append((tok, err_code))
                    except Exception as exc:
                        logger.warning("[PushService] Test push delivery failed cleanly: %s", exc)
        else:
            creds = cls._load_credentials()
            if not creds:
                return
            url = f"https://fcm.googleapis.com/v1/projects/{creds['project_id']}/messages:send"
            timeout = float(settings.FCM_REQUEST_TIMEOUT_SECONDS or 5.0)
            try:
                async with httpx.AsyncClient(timeout=timeout) as client:
                    access_token = await cls._get_access_token(client, creds)
                    if not access_token:
                        return
                    headers = {
                        "Authorization": f"Bearer {access_token}",
                        "Content-Type": "application/json",
                    }
                    for item in dispatches:
                        for tok, plat in item.tokens:
                            payload = cls._build_fcm_message(
                                token=tok, platform=plat, dispatch=item
                            )
                            try:
                                resp = await client.post(url, headers=headers, json=payload)
                                if resp.status_code == 401:
                                    cls._cached_oauth_token = None
                                    cls._cached_oauth_expiry = 0.0
                                    fresh_token = await cls._get_access_token(client, creds)
                                    if fresh_token:
                                        headers["Authorization"] = f"Bearer {fresh_token}"
                                        resp = await client.post(
                                            url, headers=headers, json=payload
                                        )
                                if resp.status_code >= 400:
                                    reason, err_status, err_code = (
                                        cls._extract_fcm_error_summary(
                                            resp.status_code, resp.text
                                        )
                                    )
                                    logger.warning(
                                        "[PushService] FCM delivery failed (http=%s status=%s code=%s token=%s)",
                                        resp.status_code,
                                        err_status or "UNKNOWN",
                                        err_code or "NONE",
                                        _mask_token(tok),
                                    )
                                    if reason:
                                        invalidated_tokens.append((tok, reason))
                            except Exception as exc:
                                logger.warning(
                                    "[PushService] FCM request failed for token %s: %s",
                                    _mask_token(tok),
                                    exc,
                                )
            except Exception as exc:
                logger.warning("[PushService] Push dispatch skipped cleanly: %s", exc)

        if invalidated_tokens:
            session_maker = cls._session_factory or AsyncSessionLocal
            try:
                async with session_maker() as db:
                    now = datetime.now(timezone.utc)
                    for bad_token, reason in invalidated_tokens:
                        await db.execute(
                            update(PushDeviceToken)
                            .where(PushDeviceToken.token == bad_token)
                            .values(
                                is_active=False,
                                last_failure_reason=reason[:255],
                                updated_at=now,
                            )
                        )
                    await db.commit()
            except Exception as exc:
                logger.warning("[PushService] Failed deactivating stale tokens: %s", exc)

    @classmethod
    def schedule_delivery(cls, dispatches: List[PendingPushDispatch]) -> None:
        if not dispatches:
            return
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            return
        task = loop.create_task(cls.deliver_batch(dispatches))
        cls._active_tasks.add(task)
        task.add_done_callback(cls._active_tasks.discard)

    @classmethod
    async def wait_for_pending_tasks(cls) -> None:
        while cls._active_tasks:
            pending = list(cls._active_tasks)
            await asyncio.gather(*pending, return_exceptions=True)


def serialize_device_token(row: PushDeviceToken) -> Dict[str, Any]:
    return {
        "id": row.id,
        "platform": row.platform,
        "device_id": row.device_id,
        "is_active": bool(row.is_active),
        "token_preview": _mask_token(row.token),
        "last_seen_at": row.last_seen_at,
        "push_configured": PushService.is_push_configured(),
    }
