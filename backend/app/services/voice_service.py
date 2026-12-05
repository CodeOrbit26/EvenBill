"""
EvenBill Voice Service (Phase 1)
Issues short-lived ephemeral Realtime session credentials using server-side secrets,
enforces shared multi-worker rate limits & daily usage quotas via Redis,
and coordinates ephemeral session metadata expiration and provider hangup across workers.
"""

from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import re
import secrets
from typing import Any, Callable, Dict, Literal, Optional, Tuple
import uuid

from fastapi import HTTPException, WebSocket, status
import httpx
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.logging import logger
from app.core.rate_limit import SlidingWindowRateLimiter, limiter as default_limiter
from app.core.redis_store import RedisSharedStore, SharedStoreUnavailableError, shared_store
from app.models.user import User
from app.services.entitlement_service import EntitlementService, FeatureLockedException, PlanTier
from app.services.voice_gemini_live import WsConnectFactory, run_gemini_live_relay
from app.services.voice_provider import (
    resolve_active_voice_provider,
    resolve_gemini_api_key,
    resolve_openai_api_key,
)

VoiceLanguage = Literal["auto", "en", "hi", "hinglish"]
_CALL_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{4,128}$")


def build_phase1_voice_instructions(preferred_language: VoiceLanguage) -> str:
    """
    Returns fixed server-controlled Phase 1 assistant instructions supporting
    English, Hindi, and Hinglish without exposing any financial tools or actions.
    """
    language_guidance = {
        "auto": (
            "Respond naturally in the user's language (English, Hindi, or Hinglish), "
            "seamlessly matching code-switching between Hindi and English when spoken."
        ),
        "en": "Respond in clear, natural conversational English, while still understanding Hindi or Hinglish phrases.",
        "hi": "Respond primarily in natural conversational Hindi (Devanagari in text transcripts), while understanding English financial terms clearly.",
        "hinglish": (
            "Respond in friendly, natural conversational Hinglish (easy everyday Hindi mixed with English expense terms), "
            "clearly understood by Indian English and Hindi speakers."
        ),
    }.get(preferred_language, "Support English, Hindi, and Hinglish seamlessly.")

    return (
        "You are EvenBill Voice, the conversational audio companion for EvenBill. "
        f"{language_guidance} "
        "Keep responses warm, concise, and easy to follow over voice. "
        "STRICT SAFETY POLICY: You prepare expense drafts only for user review on screen. "
        "You do not have access to the user's groups, expenses, balances, settlements, or subscription records, "
        "and you cannot create expenses directly in the ledger, record settlements, modify groups, or perform financial actions yet. "
        "Wait for verified draft clarification prompts from the application before confirming amounts, participants, or split calculations."
    )


class VoiceSessionService:
    """
    Multi-worker safe ephemeral voice session manager backed by shared Redis store.
    Stores zero raw audio, zero transcripts, and zero ephemeral provider secrets.
    """

    def __init__(
        self,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
        store: Optional[RedisSharedStore] = None,
        rate_limiter: Optional[SlidingWindowRateLimiter] = None,
        ws_connect_factory: Optional[WsConnectFactory] = None,
    ) -> None:
        self._http_client_factory = http_client_factory
        self._store = store or shared_store
        self._rate_limiter = rate_limiter or (
            SlidingWindowRateLimiter(store=self._store) if store is not None else default_limiter
        )
        self._ws_connect_factory = ws_connect_factory

    def reset(self) -> None:
        """Clears development/test state for unit test isolation."""
        self._store.reset_dev_state()
        self._rate_limiter.reset()

    def _create_http_client(self) -> httpx.AsyncClient:
        if self._http_client_factory is not None:
            return self._http_client_factory()
        return httpx.AsyncClient(timeout=httpx.Timeout(12.0, connect=5.0))

    @staticmethod
    def _resolve_openai_api_key() -> Optional[str]:
        return resolve_openai_api_key(settings)

    @staticmethod
    def _unavailable_exc() -> HTTPException:
        return HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Voice session coordination service is temporarily unavailable. Please retry shortly.",
        )

    async def enforce_user_rate_limit(self, user_id: str) -> None:
        if not getattr(settings, "RATE_LIMIT_ENABLED", True):
            return
        max_req = max(1, settings.VOICE_RATE_LIMIT_MAX_REQUESTS)
        window = max(1, settings.VOICE_RATE_LIMIT_WINDOW_SECONDS)
        strict_shared = self._store.is_production_like() and bool(
            getattr(settings, "VOICE_REQUIRE_SHARED_REDIS", True)
        )
        allowed, retry_after = await self._rate_limiter.is_allowed_async(
            key=str(user_id),
            max_requests=max_req,
            window_seconds=window,
            scope="voice_session_user",
            strict=strict_shared,
        )
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Too many voice session requests. Please retry after {retry_after} seconds.",
                headers={"Retry-After": str(retry_after)},
            )

    async def create_realtime_session(
        self,
        db: AsyncSession,
        user: User,
        preferred_language: VoiceLanguage = "auto",
    ) -> Dict[str, Any]:
        now = datetime.now(timezone.utc)

        if not settings.VOICE_ASSISTANT_ENABLED:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Voice assistant is temporarily disabled.",
            )

        if not user.is_active:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Account is not eligible for EvenBill Voice.",
            )

        user_key = str(user.id)
        plan = await EntitlementService.ensure_voice_entitlement(db, user)
        await self.enforce_user_rate_limit(user_key)

        provider, api_key = resolve_active_voice_provider(settings)

        daily_limit = (
            settings.VOICE_PRO_DAILY_SESSION_LIMIT
            if plan == PlanTier.PRO
            else settings.VOICE_FREE_DAILY_SESSION_LIMIT
        )

        # Atomically reserve daily quota slot in shared Redis BEFORE upstream provider setup
        # to eliminate multi-worker TOCTOU race conditions.
        reserved_member = ""
        try:
            allowed, used_after, resets_at, resets_in, reserved_member = (
                await self._store.reserve_daily_quota(
                    user_id=user_key,
                    limit=daily_limit,
                    window_seconds=86400,
                )
            )
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        if not allowed:
            raise FeatureLockedException(
                feature_key="VOICE_ASSISTANT",
                detail=f"You have reached your daily limit of {daily_limit} voice sessions on the {plan} plan.",
                plan=plan,
                limit=daily_limit,
                used=used_after,
                resets_at=resets_at,
                resets_in_seconds=resets_in,
                permitted_next_action="Upgrade to EvenBill Pro for higher daily voice session limits or retry later.",
            )

        ttl_seconds = max(30, min(600, int(settings.VOICE_SESSION_TTL_SECONDS)))
        instructions = build_phase1_voice_instructions(preferred_language)
        quota_payload = {
            "plan": plan,
            "daily_limit": daily_limit if daily_limit >= 0 else None,
            "used_today": used_after,
            "remaining_today": max(0, daily_limit - used_after) if daily_limit >= 0 else None,
        }

        if provider == "gemini":
            return await self._create_gemini_session(
                now=now,
                user_key=user_key,
                preferred_language=preferred_language,
                ttl_seconds=ttl_seconds,
                quota_payload=quota_payload,
                reserved_member=reserved_member,
            )

        upstream_payload = {
            "expires_after": {
                "anchor": "created_at",
                "seconds": ttl_seconds,
            },
            "session": {
                "type": "realtime",
                "model": settings.OPENAI_REALTIME_MODEL,
                "instructions": instructions,
                "audio": {
                    "input": {
                        "noise_reduction": {"type": "near_field"},
                        "transcription": {"model": settings.OPENAI_REALTIME_TRANSCRIPTION_MODEL},
                        "turn_detection": {
                            "type": "server_vad",
                            "threshold": 0.5,
                            "prefix_padding_ms": 300,
                            "silence_duration_ms": 500,
                            "create_response": False,
                        },
                    },
                    "output": {
                        "voice": settings.OPENAI_REALTIME_VOICE,
                    },
                },
            },
        }

        try:
            try:
                async with self._create_http_client() as client:
                    upstream_resp = await client.post(
                        settings.OPENAI_REALTIME_CLIENT_SECRETS_URL,
                        headers={
                            "Authorization": f"Bearer {api_key}",
                            "Content-Type": "application/json",
                        },
                        json=upstream_payload,
                    )
            except httpx.TimeoutException:
                logger.warning("OpenAI Realtime client secret request timed out")
                raise HTTPException(
                    status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                    detail="Voice provider timed out while initializing session. Please try again.",
                )
            except httpx.RequestError as exc:
                logger.warning(f"OpenAI Realtime network error: {type(exc).__name__}")
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Unable to reach voice provider right now. Please try again shortly.",
                )

            if upstream_resp.status_code >= 400:
                logger.warning(
                    f"OpenAI Realtime client secret creation rejected with status={upstream_resp.status_code}"
                )
                if upstream_resp.status_code == 429:
                    raise HTTPException(
                        status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                        detail="Voice provider capacity limit reached. Please wait a moment and retry.",
                    )
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Voice session initialization failed with upstream provider.",
                )

            try:
                data = upstream_resp.json()
            except ValueError:
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Received malformed response from voice provider.",
                )

            client_secret = (data.get("value") or "").strip() if isinstance(data, dict) else ""
            if not client_secret:
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Voice provider did not return an ephemeral session credential.",
                )

            provider_session = data.get("session") if isinstance(data.get("session"), dict) else {}
            provider_session_id = provider_session.get("id")
            provider_expires_at_raw = data.get("expires_at")
            max_expires_at = now + timedelta(seconds=ttl_seconds)
            if isinstance(provider_expires_at_raw, (int, float)) and provider_expires_at_raw > 0:
                provider_expires_at = datetime.fromtimestamp(provider_expires_at_raw, tz=timezone.utc)
                expires_at = min(provider_expires_at, max_expires_at)
            else:
                expires_at = max_expires_at

            if expires_at <= now:
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Voice provider returned an already-expired credential.",
                )

            session_id = str(uuid.uuid4())
            expires_in_seconds = max(1, int((expires_at - now).total_seconds()))
            session_metadata = {
                "session_id": session_id,
                "user_id": user_key,
                "provider": "openai_realtime",
                "created_at": now.isoformat(),
                "expires_at": expires_at.isoformat(),
                "expires_at_epoch": expires_at.timestamp(),
                "preferred_language": preferred_language,
                "provider_session_id": str(provider_session_id) if provider_session_id else None,
                "status": "ACTIVE",
                "ended_at": None,
            }
            try:
                await self._store.save_voice_session(session_metadata, ttl_seconds=expires_in_seconds)
            except SharedStoreUnavailableError:
                raise self._unavailable_exc()
        except Exception:
            await self._store.release_daily_quota(user_key, reserved_member)
            raise

        return {
            "session_id": session_id,
            "provider": "openai_realtime",
            "transport": "webrtc",
            "client_secret": client_secret,
            "expires_at": expires_at.isoformat(),
            "expires_in_seconds": expires_in_seconds,
            "webrtc_url": settings.OPENAI_REALTIME_CALLS_URL,
            "model": settings.OPENAI_REALTIME_MODEL,
            "data_channel_name": "oai-events",
            "supported_languages": ["en", "hi", "hinglish"],
            "preferred_language": preferred_language,
            "phase1_read_only": True,
            "privacy_notice": (
                "Audio streams directly over encrypted WebRTC for temporary real-time processing. "
                "EvenBill does not store audio files or transcripts."
            ),
            "quota": quota_payload,
        }

    async def _create_gemini_session(
        self,
        *,
        now: datetime,
        user_key: str,
        preferred_language: VoiceLanguage,
        ttl_seconds: int,
        quota_payload: Dict[str, Any],
        reserved_member: str,
    ) -> Dict[str, Any]:
        session_id = str(uuid.uuid4())
        expires_at = now + timedelta(seconds=ttl_seconds)
        expires_in_seconds = max(1, int((expires_at - now).total_seconds()))
        # Opaque EvenBill session ticket for backend WebSocket relay (never exposes GEMINI_API_KEY).
        ws_ticket = f"eb_ws_{secrets.token_urlsafe(24)}"
        ws_ticket_hash = hashlib.sha256(ws_ticket.encode("utf-8")).hexdigest()
        session_metadata = {
            "session_id": session_id,
            "user_id": user_key,
            "provider": "gemini_live",
            "ws_token_hash": ws_ticket_hash,
            "created_at": now.isoformat(),
            "expires_at": expires_at.isoformat(),
            "expires_at_epoch": expires_at.timestamp(),
            "preferred_language": preferred_language,
            "provider_session_id": None,
            "status": "ACTIVE",
            "ended_at": None,
        }
        try:
            try:
                await self._store.save_voice_session(session_metadata, ttl_seconds=expires_in_seconds)
            except SharedStoreUnavailableError:
                raise self._unavailable_exc()
        except Exception:
            await self._store.release_daily_quota(user_key, reserved_member)
            raise

        return {
            "session_id": session_id,
            "provider": "gemini_live",
            "transport": "backend_ws",
            "client_secret": ws_ticket,
            "stream_url": f"/api/v1/voice/sessions/{session_id}/stream",
            "expires_at": expires_at.isoformat(),
            "expires_in_seconds": expires_in_seconds,
            "webrtc_url": None,
            "model": settings.GEMINI_LIVE_MODEL,
            "voice": settings.GEMINI_VOICE_NAME,
            "audio_input_format": "pcm16_16khz_mono",
            "audio_output_format": "pcm16_24khz_mono",
            "data_channel_name": "gemini_live_ws",
            "supported_languages": ["en", "hi", "hinglish"],
            "preferred_language": preferred_language,
            "phase1_read_only": True,
            "privacy_notice": (
                "Audio streams through EvenBill's encrypted backend relay to Google Gemini Live "
                "for temporary real-time processing. EvenBill does not store audio files or transcripts."
            ),
            "quota": quota_payload,
        }

    async def authorize_gemini_stream(
        self,
        *,
        session_id: str,
        user: User,
        ws_token: Optional[str],
    ) -> Tuple[Dict[str, Any], str, str]:
        """Verifies session ownership, active status, opaque WS ticket, and server Gemini key."""
        if not settings.VOICE_ASSISTANT_ENABLED:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Voice assistant is temporarily disabled.",
            )
        try:
            sess = await self._store.get_voice_session(session_id)
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        if not sess or sess.get("user_id") != str(user.id):
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Voice session not found or already purged.",
            )

        now = datetime.now(timezone.utc)
        expires_at = datetime.fromisoformat(sess["expires_at"])
        if sess.get("status") != "ACTIVE" or now >= expires_at:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Voice session has already ended or expired.",
            )

        if sess.get("provider") != "gemini_live":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="This voice session does not use backend WebSocket relay.",
            )

        expected_hash = str(sess.get("ws_token_hash") or "")
        presented_hash = hashlib.sha256((ws_token or "").encode("utf-8")).hexdigest() if ws_token else ""
        if not expected_hash or not presented_hash or not hmac.compare_digest(presented_hash, expected_hash):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid or missing voice stream token.",
            )

        gemini_key = resolve_gemini_api_key(settings)
        if not gemini_key:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Voice assistant provider (Gemini) is not configured on the server.",
            )

        instructions = build_phase1_voice_instructions(
            sess.get("preferred_language", "auto")  # type: ignore[arg-type]
        )
        return (sess, gemini_key, instructions)

    async def _is_session_active(self, session_id: str) -> bool:
        try:
            sess = await self._store.get_voice_session(session_id)
        except SharedStoreUnavailableError:
            return False
        if not sess or sess.get("status") != "ACTIVE":
            return False
        return datetime.now(timezone.utc) < datetime.fromisoformat(sess["expires_at"])

    async def stream_gemini_live_session(
        self,
        *,
        websocket: WebSocket,
        session_meta: Dict[str, Any],
        gemini_api_key: str,
        instructions: str,
    ) -> None:
        await run_gemini_live_relay(
            client_ws=websocket,
            session_meta=session_meta,
            api_key=gemini_api_key,
            instructions=instructions,
            is_session_still_active=self._is_session_active,
            ws_connect_factory=self._ws_connect_factory,
        )

    async def get_session_status(self, session_id: str, user_id: str) -> Dict[str, Any]:
        now = datetime.now(timezone.utc)
        try:
            sess = await self._store.get_voice_session(session_id)
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        if not sess or sess.get("user_id") != str(user_id):
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Voice session not found or already purged.",
            )

        expires_at = datetime.fromisoformat(sess["expires_at"])
        is_expired = sess.get("status") == "EXPIRED" or now >= expires_at
        effective_status = "EXPIRED" if (sess.get("status") == "ACTIVE" and is_expired) else sess.get("status")
        ended_at = sess.get("ended_at") or (sess["expires_at"] if effective_status == "EXPIRED" else None)

        return {
            "session_id": sess["session_id"],
            "status": effective_status,
            "preferred_language": sess["preferred_language"],
            "created_at": sess["created_at"],
            "expires_at": sess["expires_at"],
            "ended_at": ended_at,
            "is_expired": is_expired,
        }

    async def terminate_session(
        self,
        session_id: str,
        user_id: str,
        call_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        cleaned_call_id = (call_id or "").strip()
        if cleaned_call_id and not _CALL_ID_PATTERN.match(cleaned_call_id):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Invalid provider call identifier.",
            )

        now = datetime.now(timezone.utc)
        try:
            sess = await self._store.terminate_voice_session(
                session_id=session_id,
                user_id=str(user_id),
                now_iso=now.isoformat(),
                now_epoch=now.timestamp(),
            )
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        if not sess:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Voice session not found or already purged.",
            )

        # Clean up ephemeral Phase 2 draft & turn context whenever the session closes
        try:
            await self._store.delete_voice_draft(session_id)
        except SharedStoreUnavailableError:
            pass

        provider_hangup_attempted = False
        provider_hangup_succeeded = False
        if cleaned_call_id and sess.get("provider", "openai_realtime") == "openai_realtime":
            api_key = self._resolve_openai_api_key()
            if api_key:
                provider_hangup_attempted = True
                hangup_url = f"{settings.OPENAI_REALTIME_CALLS_URL.rstrip('/')}/{cleaned_call_id}/hangup"
                try:
                    async with self._create_http_client() as client:
                        resp = await client.post(
                            hangup_url,
                            headers={"Authorization": f"Bearer {api_key}"},
                        )
                    provider_hangup_succeeded = resp.status_code < 400 or resp.status_code == 404
                except httpx.HTTPError as exc:
                    logger.warning(f"Provider call hangup skipped after error: {type(exc).__name__}")

        return {
            "session_id": sess["session_id"],
            "status": sess["status"],
            "ended_at": sess.get("ended_at") or now.isoformat(),
            "provider_hangup_attempted": provider_hangup_attempted,
            "provider_hangup_succeeded": provider_hangup_succeeded,
        }


voice_session_service = VoiceSessionService()
