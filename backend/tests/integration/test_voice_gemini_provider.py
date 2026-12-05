"""
Automated Tests for Gemini API Voice Integration (Server-Side Only):
1. Provider selection (`auto`, `gemini`, `openai`) and strict fail-closed missing-key handling.
2. Zero key exposure: GEMINI_API_KEY never leaked to Flutter responses, Redis metadata, WS events, or logs.
3. Gemini Phase 2 structured extraction (`generateContent` with `x-goog-api-key` + valid OpenAPI responseSchema).
4. Authenticated backend WebSocket relay (`/api/v1/voice/sessions/{id}/stream`) -> Gemini Live BidiGenerateContent:
   - Handshake auth & IDOR enforcement
   - Bidirectional 16kHz PCM audio chunking + 24kHz PCM audio output
   - Streaming/finalized input transcription, commit_audio, speak_text duplicate suppression, and termination.
"""

import asyncio
import base64
from contextlib import asynccontextmanager
import json
import uuid
from typing import Any, Dict, List, Optional

import httpx
import pytest
import websockets.exceptions
from websockets.frames import Close
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.logging import redact_sensitive_data
from app.core.rate_limit import limiter
from app.core.secrets_manager import SecretManager
from app.main import app
from app.models.group import Group, GroupMember
from app.services.voice_intelligence import voice_expense_intelligence_service
from app.services.voice_intelligence.intent_extractor import _GEMINI_RESPONSE_SCHEMA
from app.services.voice_service import voice_session_service


class _FakeUpstreamGeminiWs:
    """In-memory mock mimicking `websockets` protocol for Gemini BidiGenerateContent."""

    def __init__(self, upstream_url: str, script_on_message: Any = None) -> None:
        self.upstream_url = upstream_url
        self.sent_frames: List[Dict[str, Any]] = []
        self._incoming: asyncio.Queue[Optional[str]] = asyncio.Queue()
        self._script_on_message = script_on_message
        self.closed = False

    def push_server_json(self, payload: Dict[str, Any]) -> None:
        self._incoming.put_nowait(json.dumps(payload))

    def close_from_upstream(self) -> None:
        self._incoming.put_nowait(None)

    async def send(self, data: str) -> None:
        decoded = json.loads(data)
        self.sent_frames.append(decoded)
        if "setup" in decoded:
            self.push_server_json({"setupComplete": {}})
        if self._script_on_message is not None:
            await self._script_on_message(decoded, self)

    def __aiter__(self):
        return self

    async def __anext__(self) -> str:
        item = await self._incoming.get()
        if item is None:
            raise StopAsyncIteration
        return item

    async def close(self) -> None:
        self.closed = True
        self._incoming.put_nowait(None)


class _AsgiWebSocketClient:
    """Direct ASGI WebSocket driver bound to the active pytest event loop."""

    def __init__(self, path: str, headers: Dict[str, str]) -> None:
        self.path = path
        self.raw_headers = [
            (k.lower().encode("latin-1"), v.encode("latin-1")) for k, v in headers.items()
        ]
        self._in_queue: asyncio.Queue[Dict[str, Any]] = asyncio.Queue()
        self._out_queue: asyncio.Queue[Dict[str, Any]] = asyncio.Queue()
        self._task: Optional[asyncio.Task[None]] = None
        self.accepted = False
        self.close_code: Optional[int] = None

    async def connect(self) -> bool:
        scope = {
            "type": "websocket",
            "asgi": {"version": "3.0"},
            "scheme": "ws",
            "path": self.path.split("?", 1)[0],
            "raw_path": self.path.split("?", 1)[0].encode("latin-1"),
            "query_string": (
                self.path.split("?", 1)[1].encode("latin-1") if "?" in self.path else b""
            ),
            "headers": self.raw_headers,
            "client": ("127.0.0.1", 55555),
            "server": ("test", 80),
        }

        async def receive() -> Dict[str, Any]:
            return await self._in_queue.get()

        async def send(message: Dict[str, Any]) -> None:
            await self._out_queue.put(message)

        await self._in_queue.put({"type": "websocket.connect"})
        self._task = asyncio.create_task(app(scope, receive, send))

        first = await asyncio.wait_for(self._out_queue.get(), timeout=3.0)
        if first["type"] == "websocket.accept":
            self.accepted = True
            return True
        if first["type"] == "websocket.close":
            self.close_code = first.get("code")
            return False
        raise AssertionError(f"Unexpected initial ASGI WS event: {first}")

    async def send_json(self, payload: Dict[str, Any]) -> None:
        await self._in_queue.put(
            {"type": "websocket.receive", "text": json.dumps(payload)}
        )

    async def receive_json(self, timeout: float = 3.0) -> Dict[str, Any]:
        msg = await asyncio.wait_for(self._out_queue.get(), timeout=timeout)
        if msg["type"] == "websocket.close":
            self.close_code = msg.get("code")
            raise EOFError(f"WebSocket closed with code={self.close_code}")
        assert msg["type"] == "websocket.send"
        return json.loads(msg["text"])

    async def close(self) -> None:
        await self._in_queue.put({"type": "websocket.disconnect", "code": 1000})
        if self._task is not None:
            try:
                await asyncio.wait_for(self._task, timeout=2.0)
            except asyncio.TimeoutError:
                self._task.cancel()


@pytest.fixture(autouse=True)
def reset_voice_factories_and_state():
    orig_session_http = voice_session_service._http_client_factory
    orig_session_ws = voice_session_service._ws_connect_factory
    orig_intel_http = voice_expense_intelligence_service._extractor._http_client_factory
    voice_session_service.reset()
    limiter.reset()
    SecretManager.clear_cache()
    yield
    voice_session_service._http_client_factory = orig_session_http
    voice_session_service._ws_connect_factory = orig_session_ws
    voice_expense_intelligence_service.set_http_client_factory(orig_intel_http)
    voice_session_service.reset()
    limiter.reset()
    SecretManager.clear_cache()


async def _register_user(
    client: AsyncClient,
    *,
    email: str,
    full_name: str,
    pro: bool = True,
) -> Dict[str, Any]:
    limiter.reset()
    reg = await client.post(
        "/api/v1/auth/register",
        json={
            "email": email,
            "password": "GeminiVoicePassword123!",
            "full_name": full_name,
            "default_currency": "INR",
        },
    )
    assert reg.status_code == 201
    user_id = reg.json()["data"]["id"]
    login = await client.post(
        "/api/v1/auth/login",
        json={"email": email, "password": "GeminiVoicePassword123!"},
    )
    assert login.status_code == 200
    token = login.json()["data"]["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    if pro:
        up = await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            headers=headers,
            json={"tier": "PRO_MONTHLY"},
        )
        assert up.status_code == 200
    return {"id": user_id, "token": token, "headers": headers}


def _assert_gemini_schema_valid(node: Any) -> None:
    if isinstance(node, dict):
        assert "additionalProperties" not in node
        if "type" in node:
            assert isinstance(node["type"], str)
            assert node["type"] in {"OBJECT", "ARRAY", "STRING", "BOOLEAN", "NUMBER", "INTEGER"}
        if "enum" in node:
            assert None not in node["enum"]
        for val in node.values():
            _assert_gemini_schema_valid(val)
    elif isinstance(node, list):
        for item in node:
            _assert_gemini_schema_valid(item)


@pytest.mark.asyncio
async def test_gemini_schema_and_log_redaction_rules():
    """Gemini OpenAPI responseSchema converts strictly and logs redact AIza/eb_ws secrets."""
    _assert_gemini_schema_valid(_GEMINI_RESPONSE_SCHEMA)
    assert _GEMINI_RESPONSE_SCHEMA["type"] == "OBJECT"
    assert _GEMINI_RESPONSE_SCHEMA["properties"]["amount"] == {"type": "STRING", "nullable": True}

    fake_key = "AIzaSyTestFakeGeminiKey1234567890ABCDEFG"
    fake_ws = "eb_ws_fake_ticket_token_1234567890"
    raw = (
        f"wss://generativelanguage.googleapis.com/ws/model?key={fake_key} "
        f"x-goog-api-key: {fake_key} ticket={fake_ws}"
    )
    redacted = redact_sensitive_data(raw)
    assert fake_key not in redacted
    assert fake_ws not in redacted


@pytest.mark.asyncio
async def test_gemini_provider_selection_and_secret_isolation(
    client: AsyncClient,
    monkeypatch,
):
    """Gemini activates in auto or explicit mode without ever exposing GEMINI_API_KEY."""
    user = await _register_user(client, email="gem_select@evenbill.app", full_name="Gemini Select")
    gemini_secret = "AIzaSyMockGeminiSecretKey9876543210XYZ"

    # 1. Auto mode with only GEMINI_API_KEY configured
    monkeypatch.setattr(settings, "VOICE_PROVIDER", "auto")
    monkeypatch.setattr(settings, "OPENAI_API_KEY", None)
    monkeypatch.setattr(settings, "GEMINI_API_KEY", gemini_secret)

    resp = await client.post(
        "/api/v1/voice/sessions",
        headers=user["headers"],
        json={"preferred_language": "hinglish", "client_platform": "android"},
    )
    assert resp.status_code == 201
    assert gemini_secret not in resp.text

    payload = resp.json()["data"]
    assert payload["provider"] == "gemini_live"
    assert payload["transport"] == "backend_ws"
    assert payload["webrtc_url"] is None
    assert payload["stream_url"] == f"/api/v1/voice/sessions/{payload['session_id']}/stream"
    assert payload["client_secret"].startswith("eb_ws_")
    assert payload["model"] == settings.GEMINI_LIVE_MODEL
    assert payload["audio_input_format"] == "pcm16_16khz_mono"
    assert payload["audio_output_format"] == "pcm16_24khz_mono"

    # Redis metadata must store only hashed ticket and zero raw secrets
    stored_meta = await voice_session_service._store.get_voice_session(payload["session_id"])
    assert stored_meta is not None
    stored_blob = json.dumps(stored_meta)
    assert gemini_secret not in stored_blob
    assert payload["client_secret"] not in stored_blob
    assert len(stored_meta["ws_token_hash"]) == 64

    # 2. Explicit VOICE_PROVIDER="gemini" overrides OPENAI_API_KEY when both exist
    monkeypatch.setattr(settings, "VOICE_PROVIDER", "gemini")
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-openai-present-but-not-selected-123456")
    limiter.reset()
    explicit_resp = await client.post(
        "/api/v1/voice/sessions",
        headers=user["headers"],
        json={"preferred_language": "en"},
    )
    assert explicit_resp.status_code == 201
    assert explicit_resp.json()["data"]["provider"] == "gemini_live"

    # 3. Explicit VOICE_PROVIDER="gemini" without GEMINI_API_KEY fails closed with 503
    monkeypatch.setattr(settings, "GEMINI_API_KEY", None)
    limiter.reset()
    missing_resp = await client.post("/api/v1/voice/sessions", headers=user["headers"], json={})
    assert missing_resp.status_code == 503


@pytest.mark.asyncio
async def test_gemini_phase2_structured_extraction_and_errors(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """Phase 2 turn interpretation uses server-side Gemini REST API cleanly and isolates errors."""
    user = await _register_user(client, email="gem_phase2@evenbill.app", full_name="Abhay Gupta")
    rahul = await _register_user(client, email="rahul_gem@evenbill.app", full_name="Rahul Sharma")

    group = Group(
        id=str(uuid.uuid4()),
        name="Goa Trip",
        group_type="TRIP",
        base_currency="INR",
        invite_code=uuid.uuid4().hex[:8].upper(),
        created_by=user["id"],
    )
    db_session.add(group)
    db_session.add(GroupMember(group_id=group.id, user_id=user["id"], role="OWNER", is_active=True))
    db_session.add(GroupMember(group_id=group.id, user_id=rahul["id"], role="MEMBER", is_active=True))
    await db_session.commit()

    gemini_secret = "AIzaSyPhase2MockGeminiKey111222333444"
    monkeypatch.setattr(settings, "VOICE_PROVIDER", "gemini")
    monkeypatch.setattr(settings, "OPENAI_API_KEY", None)
    monkeypatch.setattr(settings, "GEMINI_API_KEY", gemini_secret)

    sess_resp = await client.post("/api/v1/voice/sessions", headers=user["headers"], json={})
    assert sess_resp.status_code == 201
    session_id = sess_resp.json()["data"]["session_id"]

    captured_requests: List[httpx.Request] = []

    def mock_gemini_handler(request: httpx.Request) -> httpx.Response:
        captured_requests.append(request)
        body = json.loads(request.content.decode("utf-8"))
        user_ctx = json.loads(body["contents"][0]["parts"][0]["text"])
        assert request.url.path == f"/v1beta/models/{settings.GEMINI_VOICE_INTELLIGENCE_MODEL}:generateContent"
        assert "key=" not in str(request.url)
        assert request.headers.get("x-goog-api-key") == gemini_secret
        assert body["generationConfig"]["responseMimeType"] == "application/json"
        _assert_gemini_schema_valid(body["generationConfig"]["responseSchema"])

        structured = {
            "intent": "CREATE_OR_UPDATE_EXPENSE",
            "amount": "1500",
            "currency": "INR",
            "description": "Dinner",
            "category": "FOOD",
            "notes": None,
            "expense_date_iso": None,
            "relative_date_hint": "YESTERDAY",
            "group_mention": "Goa Trip",
            "payer_mentions": [{"mention": "me", "amount": None}],
            "participant_mentions": ["me", "Rahul"],
            "participants_mode": "EXPLICIT",
            "split_method": "EQUAL",
            "split_allocations": [],
            "replace_payers": False,
            "replace_participants": False,
            "replace_split_allocations": False,
            "clear_fields": [],
            "direct_reply": None,
            "recipient_mention": None,
            "query_topic": None,
        }
        assert "1500" in user_ctx["latest_utterance"]
        return httpx.Response(
            200,
            json={
                "candidates": [
                    {
                        "content": {
                            "parts": [{"text": json.dumps(structured)}],
                        }
                    }
                ]
            },
        )

    voice_expense_intelligence_service.set_http_client_factory(
        lambda: httpx.AsyncClient(transport=httpx.MockTransport(mock_gemini_handler))
    )

    turn_resp = await client.post(
        f"/api/v1/voice/sessions/{session_id}/turns",
        headers=user["headers"],
        json={"utterance": "Maine kal Goa Trip mein dinner pe 1500 rupees Rahul ke saath spend kiye"},
    )
    assert turn_resp.status_code == 200
    assert gemini_secret not in turn_resp.text
    assert len(captured_requests) == 1
    assert f"/v1beta/models/{settings.GEMINI_VOICE_INTELLIGENCE_MODEL}:generateContent" in str(
        captured_requests[0].url
    )

    data = turn_resp.json()["data"]
    draft = data["draft"]
    assert draft["status"] == "READY_FOR_REVIEW"
    assert draft["amount"] == "1500.00"
    assert draft["currency"] == "INR"
    assert draft["description"] == "Dinner"
    assert draft["group"]["name"] == "Goa Trip"
    assert len(draft["splits"]) == 2
    assert {s["owed_amount"] for s in draft["splits"]} == {"750.00"}

    # Upstream 429 rate-limit -> clean 429 without secret leakage
    voice_expense_intelligence_service.set_http_client_factory(
        lambda: httpx.AsyncClient(
            transport=httpx.MockTransport(
                lambda _r: httpx.Response(429, json={"error": {"message": f"Quota {gemini_secret}"}})
            )
        )
    )
    rate_resp = await client.post(
        f"/api/v1/voice/sessions/{session_id}/turns",
        headers=user["headers"],
        json={"utterance": "Actually make it 1600"},
    )
    assert rate_resp.status_code == 429
    assert gemini_secret not in rate_resp.text


@pytest.mark.asyncio
async def test_gemini_live_websocket_auth_security_and_relay(
    client: AsyncClient,
    monkeypatch,
):
    """Validates WS handshake auth/IDOR checks, bidirectional audio+transcript relay, and session end."""
    pro_user = await _register_user(client, email="gem_ws_owner@evenbill.app", full_name="WS Owner", pro=True)
    other_pro = await _register_user(client, email="gem_ws_other@evenbill.app", full_name="WS Intruder", pro=True)
    free_user = await _register_user(client, email="gem_ws_free@evenbill.app", full_name="WS Free", pro=False)

    gemini_secret = "AIzaSyLiveWsServerOnlySecret000111222"
    monkeypatch.setattr(settings, "VOICE_PROVIDER", "gemini")
    monkeypatch.setattr(settings, "OPENAI_API_KEY", None)
    monkeypatch.setattr(settings, "GEMINI_API_KEY", gemini_secret)

    sess_resp = await client.post(
        "/api/v1/voice/sessions",
        headers=pro_user["headers"],
        json={"preferred_language": "auto"},
    )
    assert sess_resp.status_code == 201
    sess_data = sess_resp.json()["data"]
    session_id = sess_data["session_id"]
    ws_ticket = sess_data["client_secret"]
    stream_path = sess_data["stream_url"]

    # 1. Security gate checks before WS upgrade
    unauth_ws = _AsgiWebSocketClient(stream_path, headers={"X-Voice-Session-Token": ws_ticket})
    assert await unauth_ws.connect() is False
    assert unauth_ws.close_code == 1008

    query_leak_ws = _AsgiWebSocketClient(
        f"{stream_path}?token={pro_user['token']}",
        headers={"Authorization": f"Bearer {pro_user['token']}", "X-Voice-Session-Token": ws_ticket},
    )
    assert await query_leak_ws.connect() is False
    assert query_leak_ws.close_code == 1008

    idor_ws = _AsgiWebSocketClient(
        stream_path,
        headers={"Authorization": f"Bearer {other_pro['token']}", "X-Voice-Session-Token": ws_ticket},
    )
    assert await idor_ws.connect() is False
    assert idor_ws.close_code == 1008

    free_ws = _AsgiWebSocketClient(
        stream_path,
        headers={"Authorization": f"Bearer {free_user['token']}", "X-Voice-Session-Token": ws_ticket},
    )
    assert await free_ws.connect() is False
    assert free_ws.close_code == 1008

    bad_ticket_ws = _AsgiWebSocketClient(
        stream_path,
        headers={"Authorization": f"Bearer {pro_user['token']}", "X-Voice-Session-Token": "eb_ws_wrong"},
    )
    assert await bad_ticket_ws.connect() is False
    assert bad_ticket_ws.close_code == 1008

    # 2. Full authenticated relay with mocked Gemini Live upstream WS
    fake_upstream_holder: List[_FakeUpstreamGeminiWs] = []
    pcm_out_bytes = b"\x01\x02\x03\x04" * 20
    pcm_out_b64 = base64.b64encode(pcm_out_bytes).decode("ascii")

    async def script_upstream(frame: Dict[str, Any], ws: _FakeUpstreamGeminiWs) -> None:
        if "realtimeInput" in frame:
            ri = frame["realtimeInput"]
            if "mediaChunks" in ri:
                ws.push_server_json(
                    {"serverContent": {"inputTranscription": {"text": "Dinner 900 "}}}
                )
            elif ri.get("audioStreamEnd") is True:
                ws.push_server_json(
                    {
                        "serverContent": {
                            "inputTranscription": {"text": "with Rahul", "finished": True},
                            "generationComplete": True,
                        }
                    }
                )
        elif "clientContent" in frame:
            ws.push_server_json(
                {
                    "serverContent": {
                        "outputTranscription": {"text": "Who paid for Dinner?", "finished": True},
                        "modelTurn": {
                            "parts": [
                                {
                                    "inlineData": {
                                        "mimeType": "audio/pcm;rate=24000",
                                        "data": pcm_out_b64,
                                    }
                                }
                            ]
                        },
                        "turnComplete": True,
                    }
                }
            )

    @asynccontextmanager
    async def mock_ws_connect(upstream_url: str):
        ws = _FakeUpstreamGeminiWs(upstream_url, script_on_message=script_upstream)
        fake_upstream_holder.append(ws)
        try:
            yield ws
        finally:
            await ws.close()

    voice_session_service._ws_connect_factory = mock_ws_connect

    live_ws = _AsgiWebSocketClient(
        stream_path,
        headers={"Authorization": f"Bearer {pro_user['token']}", "X-Voice-Session-Token": ws_ticket},
    )
    assert await live_ws.connect() is True

    ready_evt = await live_ws.receive_json()
    assert ready_evt["type"] == "session_ready"
    assert ready_evt["provider"] == "gemini_live"
    assert ready_evt["output_sample_rate"] == 24000
    assert gemini_secret not in json.dumps(ready_evt)

    assert len(fake_upstream_holder) == 1
    upstream = fake_upstream_holder[0]
    assert f"key={gemini_secret}" in upstream.upstream_url
    setup_frame = upstream.sent_frames[0]["setup"]
    assert setup_frame["model"].startswith("models/")
    assert setup_frame["generationConfig"]["responseModalities"] == ["AUDIO"]

    # Send 16kHz PCM audio chunk -> receive incremental transcript -> commit -> finalized transcript
    mic_b64 = base64.b64encode(b"\x10\x00" * 160).decode("ascii")
    await live_ws.send_json(
        {"type": "audio_chunk", "mime_type": "audio/pcm;rate=16000", "data": mic_b64}
    )
    partial = await live_ws.receive_json()
    assert partial["type"] == "input_transcript"
    assert partial["is_final"] is False
    assert "Dinner 900" in partial["text"]

    await live_ws.send_json({"type": "commit_audio"})
    finalized = await live_ws.receive_json()
    assert finalized["type"] == "input_transcript"
    assert finalized["is_final"] is True
    assert finalized["text"] == "Dinner 900 with Rahul"

    # Send speak_text -> receives assistant audio without duplicate output_transcript bubble
    await live_ws.send_json({"type": "speak_text", "text": "Who paid for Dinner?"})
    ev_started = await live_ws.receive_json()
    ev_audio = await live_ws.receive_json()
    ev_stopped = await live_ws.receive_json()
    assert ev_started["type"] == "assistant_speech_started"
    assert ev_audio["type"] == "audio_delta"
    assert ev_audio["data"] == pcm_out_b64
    assert ev_stopped["type"] == "assistant_speech_stopped"

    # Terminating session via REST terminates upstream WS relay cleanly
    end_resp = await client.post(
        f"/api/v1/voice/sessions/{session_id}/end",
        headers=pro_user["headers"],
        json={},
    )
    assert end_resp.status_code == 200
    assert end_resp.json()["data"]["provider_hangup_attempted"] is False

    await live_ws.send_json({"type": "end"})
    await live_ws.close()
    assert upstream.closed is True


@pytest.mark.asyncio
async def test_gemini_live_upstream_close_surfaces_sanitized_error(
    client: AsyncClient,
    monkeypatch,
):
    """If Gemini closes during setup, relay sends a sanitized error event instead of timing out."""
    user = await _register_user(client, email="gem_close@evenbill.app", full_name="Close User", pro=True)
    gemini_secret = "AIzaSyCloseTestSecret987654321000"
    monkeypatch.setattr(settings, "VOICE_PROVIDER", "gemini")
    monkeypatch.setattr(settings, "OPENAI_API_KEY", None)
    monkeypatch.setattr(settings, "GEMINI_API_KEY", gemini_secret)

    sess_resp = await client.post("/api/v1/voice/sessions", headers=user["headers"], json={})
    assert sess_resp.status_code == 201
    sess_data = sess_resp.json()["data"]

    class _ClosingGeminiWs:
        async def send(self, _data: str) -> None:
            pass

        def __aiter__(self):
            return self

        async def __anext__(self) -> str:
            raise websockets.exceptions.ConnectionClosedError(
                Close(1007, f"Invalid setup for key {gemini_secret}"),
                None,
            )

        async def close(self) -> None:
            pass

    @asynccontextmanager
    async def closing_ws_factory(_url: str):
        yield _ClosingGeminiWs()

    voice_session_service._ws_connect_factory = closing_ws_factory

    ws_client = _AsgiWebSocketClient(
        sess_data["stream_url"],
        headers={
            "Authorization": f"Bearer {user['token']}",
            "X-Voice-Session-Token": sess_data["client_secret"],
        },
    )
    assert await ws_client.connect() is True
    err_evt = await ws_client.receive_json()
    assert err_evt["type"] == "error"
    assert err_evt["code"] == "GEMINI_UPSTREAM_CLOSED_1007"
    assert err_evt["message"].startswith("Gemini Live upstream closed (code 1007):")
    assert gemini_secret not in err_evt["message"]
    await ws_client.close()


@pytest.mark.asyncio
async def test_voice_diagnostics_access_control_redaction_and_compact_formatting(
    client: AsyncClient,
    monkeypatch,
):
    """Super-admin voice diagnostics endpoint enforces auth, isolates secrets, and formats <=235 chars."""
    from app.services import voice_diagnostics

    secret_key = "AIzaSyDiagSecretKey1234567890ABCD"
    monkeypatch.setattr(settings, "GEMINI_API_KEY", secret_key)

    # 1. Unauthenticated -> 401
    unauth = await client.get("/api/v1/admin/voice/diagnostics")
    assert unauth.status_code == 401

    # 2. Standard non-admin user -> 403
    regular = await _register_user(client, email="diag_regular@evenbill.app", full_name="Regular User")
    forbidden = await client.get("/api/v1/admin/voice/diagnostics", headers=regular["headers"])
    assert forbidden.status_code == 403

    # 3. Super admin receives full sanitized probe JSON using mocked HTTP/WS
    admin = await _register_user(
        client,
        email="abhaygupta26nov11@gmail.com",
        full_name="Super Admin Diag",
    )

    monkeypatch.setattr(
        voice_diagnostics,
        "inspect_gemini_dns",
        lambda: {
            "host": "generativelanguage.googleapis.com",
            "resolution_order_head": ["AF_INET6", "AF_INET"],
            "ipv4": ["142.250.189.170"],
            "ipv6": ["2607:f8b0:4005:80b::200a"],
        },
    )

    async def fake_fetch_public_ip(urls, *, local_address=None, timeout=4.5):
        if any("api6" in u or "ipv6" in u for u in urls):
            return {"ok": True, "ip": "2600:1f14:1234:5678:90ab:cdef:1111:2222", "source": urls[0]}
        if local_address == "0.0.0.0":
            return {"ok": True, "ip": "44.229.227.142", "source": urls[0]}
        return {"ok": True, "ip": "44.229.227.142", "source": urls[0]}

    async def fake_lookup_geo(ip):
        if not ip:
            return {"ok": False, "error": "no_ip"}
        return {
            "ok": True,
            "ip": ip,
            "country": "United States",
            "country_code": "US",
            "region": "Oregon",
            "city": "Boardman",
            "asn": 16509,
            "org": "Amazon.com, Inc.",
            "source": "mock",
        }

    async def fake_models_api(api_key):
        return {
            "ok": True,
            "status": 200,
            "total_models": 2,
            "rest_model": f"models/{settings.GEMINI_VOICE_INTELLIGENCE_MODEL}",
            "rest_model_present": True,
            "rest_model_methods": ["generateContent"],
            "live_model": f"models/{settings.GEMINI_LIVE_MODEL}",
            "live_model_present": True,
            "live_model_methods": ["bidiGenerateContent"],
            "bidi_models": [
                f"models/{settings.GEMINI_LIVE_MODEL}",
                "models/gemini-2.0-flash-live-001",
            ],
        }

    async def fake_rest_gen(api_key, *, local_address=None, model_override=None, api_version="v1beta"):
        if local_address == "::":
            return {"ok": False, "status": None, "error": f"OSError unreachable key={api_key}"}
        return {"ok": True, "status": 200, "reply": "OK"}

    async def fake_single_model_get(api_key, model_name):
        return {"ok": True, "status": 200, "name": f"models/{model_name}", "supported_methods": []}

    async def fake_ws_probe(api_key, *, model, family, minimal):
        return {
            "ok": False,
            "close_code": 1007,
            "remote_ip": "142.250.189.170",
            "reason": f"User location is not supported for the API use. key={api_key}",
            "model": model,
        }

    monkeypatch.setattr(voice_diagnostics, "_fetch_public_ip", fake_fetch_public_ip)
    monkeypatch.setattr(voice_diagnostics, "_lookup_ip_geo", fake_lookup_geo)
    monkeypatch.setattr(voice_diagnostics, "_probe_models_api", fake_models_api)
    monkeypatch.setattr(voice_diagnostics, "_probe_single_model_get", fake_single_model_get)
    monkeypatch.setattr(voice_diagnostics, "_probe_generate_content", fake_rest_gen)
    monkeypatch.setattr(voice_diagnostics, "_probe_live_ws_once", fake_ws_probe)

    ok_resp = await client.get("/api/v1/admin/voice/diagnostics", headers=admin["headers"])
    assert ok_resp.status_code == 200
    assert secret_key not in ok_resp.text
    payload = ok_resp.json()["data"]
    assert payload["outbound_ip"]["ipv4"]["ip"] == "44.229.227.142"
    assert payload["gemini"]["rest_generate_content"]["ipv4"]["ok"] is True
    assert payload["gemini"]["live_ws"]["ipv4_configured"]["close_code"] == 1007

    # Also test compact formatter with sanitized raw dict
    compact = voice_diagnostics.format_compact_diagnostics(payload)
    assert len(compact) <= 235
    assert secret_key not in compact
    for required_token in ("reg=", "4=44.229.227.142(US/Oregon)", "6=", "m=200", "r4=200/", "w=1007"):
        assert required_token in compact


@pytest.mark.asyncio
async def test_voice_diagnostics_direct_probes_and_compact_format(monkeypatch):
    """Direct REST/models probe helpers sanitize API keys and surface FAILED_PRECONDITION location codes."""
    from app.services import voice_diagnostics

    secret_key = "AIzaSyDirectProbeKey9876543210XYZ"

    def _mock_handler(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/v1beta/models"):
            return httpx.Response(
                200,
                json={
                    "models": [
                        {
                            "name": f"models/{settings.GEMINI_VOICE_INTELLIGENCE_MODEL}",
                            "supportedGenerationMethods": ["generateContent"],
                        },
                        {
                            "name": f"models/{settings.GEMINI_LIVE_MODEL}",
                            "supportedGenerationMethods": ["bidiGenerateContent"],
                        },
                    ]
                },
            )
        return httpx.Response(
            400,
            json={
                "error": {
                    "code": 400,
                    "message": f"User location is not supported for the API use. key={secret_key}",
                    "status": "FAILED_PRECONDITION",
                }
            },
        )

    real_async_client = httpx.AsyncClient
    monkeypatch.setattr(
        voice_diagnostics.httpx,
        "AsyncClient",
        lambda **kw: real_async_client(transport=httpx.MockTransport(_mock_handler)),
    )
    direct_models = await voice_diagnostics._probe_models_api(secret_key)
    assert direct_models["ok"] is True
    assert direct_models["live_model_present"] is True
    direct_rest = await voice_diagnostics._probe_generate_content(secret_key, local_address="0.0.0.0")
    assert direct_rest["ok"] is False
    assert direct_rest["status"] == 400
    assert direct_rest["upstream_status"] == "FAILED_PRECONDITION"
    assert secret_key not in direct_rest["error"]

    sample_diag = {
        "runtime": {"render_env": {"RENDER_REGION": "singapore"}},
        "outbound_ip": {"ipv4": {"ip": "74.220.52.132"}, "ipv6": {"ip": None}},
        "geolocation": {"ipv4": {"country_code": "SG", "region": "Singapore"}},
        "gemini": {
            "models_list": {"status": 400},
            "rest_generate_content": {"ipv4": direct_rest, "flash_35_lite": direct_rest},
            "live_ws": {
                "ipv4_configured": {"ok": False, "close_code": 1007},
            },
        },
    }
    compact_loc = voice_diagnostics.format_compact_diagnostics(sample_diag)
    assert len(compact_loc) <= 235
    assert "reg=singapore|4=74.220.52.132(SG/Singapore)|6=no|m=400|r4=400/400|w=1007" == compact_loc


@pytest.mark.asyncio
async def test_gemini_voice_preserves_pro_entitlement_and_active_model_default(
    client: AsyncClient,
    monkeypatch,
):
    """Default Phase 2 REST model uses active Gemini model and Pro entitlement stays strictly enforced."""
    assert settings.GEMINI_VOICE_INTELLIGENCE_MODEL == "gemini-3.5-flash-lite"

    monkeypatch.setattr(settings, "VOICE_PROVIDER", "gemini")
    monkeypatch.setattr(settings, "OPENAI_API_KEY", None)
    monkeypatch.setattr(settings, "GEMINI_API_KEY", "AIzaSyEntitlementCheckKey1234567890")

    free_user = await _register_user(
        client,
        email="gem_free_locked@evenbill.app",
        full_name="Free User",
        pro=False,
    )
    pro_user = await _register_user(
        client,
        email="gem_pro_allowed@evenbill.app",
        full_name="Pro User",
        pro=True,
    )

    # Free user cannot initialize a Gemini voice session
    free_resp = await client.post("/api/v1/voice/sessions", headers=free_user["headers"], json={})
    assert free_resp.status_code == 403

    # Pro user initializes a Gemini Live session cleanly
    pro_resp = await client.post("/api/v1/voice/sessions", headers=pro_user["headers"], json={})
    assert pro_resp.status_code == 201
    sess_data = pro_resp.json()["data"]

    # Free user cannot connect to even another user's or any stream WebSocket (entitlement + ownership gate)
    free_ws = _AsgiWebSocketClient(
        sess_data["stream_url"],
        headers={
            "Authorization": f"Bearer {free_user['token']}",
            "X-Voice-Session-Token": sess_data["client_secret"],
        },
    )
    assert await free_ws.connect() is False
    await free_ws.close()

    # Unauthenticated Phase 2 turns endpoint remains fail-closed
    unauth_turn = await client.post(
        f"/api/v1/voice/sessions/{sess_data['session_id']}/turns",
        json={"utterance": "Dinner 500 with Rahul"},
    )
    assert unauth_turn.status_code == 401
