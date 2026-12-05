"""
EvenBill Voice Endpoints (Phase 1)
Handles short-lived Realtime session initialization, temporary session status inspection,
and explicit session termination. Zero financial mutations or audio storage.
"""

from typing import Any, Dict, Optional
from fastapi import APIRouter, Depends, HTTPException, WebSocket, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import authenticate_user_from_token, get_current_user
from app.core.config import settings
from app.core.rate_limit import rate_limit
from app.db.session import get_db
from app.models.user import User
from app.schemas.common import APIResponse, validate_uuid_str
from app.schemas.voice_draft import VoiceExpenseDraft, VoiceTurnRequest, VoiceTurnResponse
from app.services.entitlement_service import EntitlementService
from app.services.voice_intelligence import voice_expense_intelligence_service
from app.services.voice_service import VoiceLanguage, voice_session_service

router = APIRouter(prefix="/voice", tags=["EvenBill Voice (Phase 1)"])


async def require_voice_pro_access(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> User:
    await EntitlementService.ensure_voice_entitlement(db, current_user)
    return current_user


class VoiceSessionCreateRequest(BaseModel):
    """Strict allowlist payload: rejects untrusted model, prompt instructions, or tool overrides."""

    model_config = ConfigDict(extra="forbid")

    preferred_language: VoiceLanguage = Field(
        default="auto",
        description="Preferred conversation language: auto, en, hi, or hinglish",
    )
    client_platform: Optional[str] = Field(
        default=None,
        max_length=24,
        description="Optional client OS label (android, ios)",
    )


class VoiceSessionEndRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    call_id: Optional[str] = Field(
        default=None,
        max_length=128,
        description="Optional WebRTC call ID returned by OpenAI Location header for server-side hangup",
    )


@router.post(
    "/sessions",
    response_model=APIResponse[Dict[str, Any]],
    status_code=status.HTTP_201_CREATED,
    dependencies=[
        Depends(
            rate_limit(
                max_requests=max(1, settings.VOICE_RATE_LIMIT_MAX_REQUESTS),
                window_seconds=max(1, settings.VOICE_RATE_LIMIT_WINDOW_SECONDS),
                scope="voice_sessions_ip",
                key_by="ip",
                strict_in_production=True,
            )
        )
    ],
)
async def create_voice_session(
    payload: VoiceSessionCreateRequest = VoiceSessionCreateRequest(),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Create a short-lived WebRTC voice session credential using server-controlled
    Hindi, English, and Hinglish instructions. Does not accept arbitrary models,
    prompts, or tools from callers.
    """
    session_data = await voice_session_service.create_realtime_session(
        db=db,
        user=current_user,
        preferred_language=payload.preferred_language,
    )
    return APIResponse(data=session_data)


@router.get(
    "/sessions/{session_id}",
    response_model=APIResponse[Dict[str, Any]],
)
async def get_voice_session_status(
    session_id: str,
    current_user: User = Depends(require_voice_pro_access),
):
    """Inspect temporary voice session status and expiration without re-issuing credentials."""
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )
    status_data = await voice_session_service.get_session_status(normalized_id, str(current_user.id))
    return APIResponse(data=status_data)


@router.post(
    "/sessions/{session_id}/end",
    response_model=APIResponse[Dict[str, Any]],
)
async def end_voice_session(
    session_id: str,
    payload: VoiceSessionEndRequest = VoiceSessionEndRequest(),
    current_user: User = Depends(require_voice_pro_access),
):
    """Terminate an active voice session and expire temporary session metadata immediately."""
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )
    result = await voice_session_service.terminate_session(
        session_id=normalized_id,
        user_id=str(current_user.id),
        call_id=payload.call_id,
    )
    return APIResponse(data=result)


@router.delete(
    "/sessions/{session_id}",
    response_model=APIResponse[Dict[str, Any]],
)
async def delete_voice_session(
    session_id: str,
    call_id: Optional[str] = None,
    current_user: User = Depends(require_voice_pro_access),
):
    """Terminate and purge temporary voice session metadata via DELETE semantics."""
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )
    result = await voice_session_service.terminate_session(
        session_id=normalized_id,
        user_id=str(current_user.id),
        call_id=call_id,
    )
    return APIResponse(data=result)


@router.post(
    "/sessions/{session_id}/turns",
    response_model=APIResponse[VoiceTurnResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=max(10, settings.VOICE_RATE_LIMIT_MAX_REQUESTS * 4),
                window_seconds=max(1, settings.VOICE_RATE_LIMIT_WINDOW_SECONDS),
                scope="voice_turns_ip",
                key_by="ip",
                strict_in_production=True,
            )
        )
    ],
)
async def interpret_voice_expense_turn(
    session_id: str,
    payload: VoiceTurnRequest,
    current_user: User = Depends(require_voice_pro_access),
    db: AsyncSession = Depends(get_db),
):
    """
    Phase 2: Extracts structured expense draft fields, resolves participants/groups
    from authenticated user data, computes splits via MoneyEngine, and returns a
    spoken clarification or reviewable draft without modifying financial tables.
    """
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )

    turn_response = await voice_expense_intelligence_service.interpret_turn(
        db=db,
        user=current_user,
        session_id=normalized_id,
        request=payload,
    )
    return APIResponse(data=turn_response)


@router.get(
    "/sessions/{session_id}/draft",
    response_model=APIResponse[Optional[VoiceExpenseDraft]],
)
async def get_voice_expense_draft(
    session_id: str,
    current_user: User = Depends(require_voice_pro_access),
    db: AsyncSession = Depends(get_db),
):
    """Inspect current temporary Phase 2 expense draft for an active owned session."""
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )
    draft = await voice_expense_intelligence_service.get_draft(
        db=db,
        user=current_user,
        session_id=normalized_id,
    )
    return APIResponse(data=draft)


@router.post(
    "/sessions/{session_id}/draft/cancel",
    response_model=APIResponse[VoiceExpenseDraft],
)
async def cancel_voice_expense_draft(
    session_id: str,
    current_user: User = Depends(require_voice_pro_access),
):
    """Explicitly discard the current Phase 2 draft without saving anything."""
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )
    canceled = await voice_expense_intelligence_service.cancel_draft(
        user=current_user,
        session_id=normalized_id,
    )
    return APIResponse(data=canceled)


@router.delete(
    "/sessions/{session_id}/draft",
    response_model=APIResponse[VoiceExpenseDraft],
)
async def delete_voice_expense_draft(
    session_id: str,
    current_user: User = Depends(require_voice_pro_access),
):
    """Discard temporary Phase 2 expense draft via DELETE semantics."""
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid voice session identifier.",
        )
    canceled = await voice_expense_intelligence_service.cancel_draft(
        user=current_user,
        session_id=normalized_id,
    )
    return APIResponse(data=canceled)


@router.websocket("/sessions/{session_id}/stream")
async def stream_voice_session(
    websocket: WebSocket,
    session_id: str,
):
    """
    Authenticated server-side audio relay WebSocket for Gemini Live sessions.
    Verifies JWT Bearer token, Pro voice entitlement, session ownership, and
    single-session opaque WebSocket ticket before accepting traffic. Never exposes GEMINI_API_KEY.
    """
    try:
        normalized_id = validate_uuid_str(session_id)
    except ValueError:
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return

    # Reject query-string credentials so tokens never appear in server/proxy URL logs.
    if websocket.query_params.get("token") or websocket.query_params.get("api_key") or websocket.query_params.get("key"):
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return

    auth_header = (websocket.headers.get("authorization") or "").strip()
    if not auth_header.lower().startswith("bearer "):
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return
    bearer_token = auth_header[7:].strip()
    if not bearer_token:
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return

    ws_ticket = (websocket.headers.get("x-voice-session-token") or "").strip() or None

    db_factory = websocket.app.dependency_overrides.get(get_db, get_db)
    db_gen = db_factory()
    db: AsyncSession = await anext(db_gen)
    try:
        current_user = await authenticate_user_from_token(bearer_token, db)
        await EntitlementService.ensure_voice_entitlement(db, current_user)
    except HTTPException:
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return
    except Exception:
        await websocket.close(code=status.WS_1011_INTERNAL_ERROR)
        return
    finally:
        await db_gen.aclose()

    try:
        session_meta, gemini_key, instructions = await voice_session_service.authorize_gemini_stream(
            session_id=normalized_id,
            user=current_user,
            ws_token=ws_ticket,
        )
    except HTTPException:
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return

    await voice_session_service.stream_gemini_live_session(
        websocket=websocket,
        session_meta=session_meta,
        gemini_api_key=gemini_key,
        instructions=instructions,
    )
