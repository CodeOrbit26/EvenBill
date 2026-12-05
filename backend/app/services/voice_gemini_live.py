"""
Server-side Gemini Live (BidiGenerateContent) WebSocket Protocol Adapter & Relay.
Keeps GEMINI_API_KEY and all direct Gemini connections 100% server-side.
"""

from __future__ import annotations

import asyncio
from contextlib import AbstractAsyncContextManager
from datetime import datetime, timezone
import json
import socket
from typing import Any, Callable, Dict, Optional
from urllib.parse import parse_qsl, urlencode, urlparse, urlunparse

from fastapi import WebSocket, WebSocketDisconnect, status
import websockets

from app.core.config import settings
from app.core.logging import logger
from app.services.voice_provider import sanitize_voice_error

MAX_CLIENT_AUDIO_CHUNK_B64_CHARS = 350_000  # ~256 KB binary PCM per frame
MAX_SPEAK_TEXT_CHARS = 1200


WsConnectFactory = Callable[..., AbstractAsyncContextManager[Any]]


def normalize_gemini_model_resource(model_name: str) -> str:
    cleaned = (model_name or "").strip()
    if cleaned.startswith("models/"):
        return cleaned
    return f"models/{cleaned}"


def build_gemini_live_upstream_url(base_ws_url: str, api_key: str) -> str:
    """Attaches Gemini API key strictly on server-side upstream URL without altering caller query params."""
    parsed = urlparse(base_ws_url.strip())
    query_pairs = [(k, v) for k, v in parse_qsl(parsed.query, keep_blank_values=True) if k != "key"]
    query_pairs.append(("key", api_key))
    return urlunparse(parsed._replace(query=urlencode(query_pairs)))


def build_gemini_setup_payload(
    *,
    preferred_language: str,
    instructions: str,
) -> Dict[str, Any]:
    voice_name = (settings.GEMINI_VOICE_NAME or "Aoede").strip() or "Aoede"
    return {
        "setup": {
            "model": normalize_gemini_model_resource(settings.GEMINI_LIVE_MODEL),
            "generationConfig": {
                "responseModalities": ["AUDIO"],
                "speechConfig": {
                    "voiceConfig": {
                        "prebuiltVoiceConfig": {
                            "voiceName": voice_name,
                        }
                    }
                },
            },
            "systemInstruction": {
                "parts": [
                    {
                        "text": (
                            f"{instructions} "
                            "AUDIO INTERACTION RULE: Listen cleanly while the user dictates expense details; "
                            "only speak aloud when responding to a direct greeting/question or when asked to read an exact EvenBill clarification prompt."
                        )
                    }
                ]
            },
            "inputAudioTranscription": {},
            "outputAudioTranscription": {},
        }
    }


def _merge_transcript_chunk(current: str, chunk: str) -> str:
    """Appends incremental delta text without duplicating cumulative prefixes if emitted repeatedly."""
    if not chunk:
        return current
    if not current:
        return chunk
    if chunk.startswith(current):
        return chunk
    return f"{current}{chunk}"


class _GeminiLiveBridgeState:
    """Tracks incremental transcription buffers, speaking state, and duplicate-suppression flags."""

    def __init__(self, session_id: str) -> None:
        self.session_id = session_id
        self.setup_announced = False
        self.user_turn_seq = 1
        self.asst_turn_seq = 1
        self.pending_user_text = ""
        self.pending_asst_text = ""
        self.assistant_speaking = False
        self.suppress_next_output_transcript = False

    def current_user_item_id(self) -> str:
        return f"user_gem_{self.user_turn_seq}"

    def current_asst_item_id(self) -> str:
        return f"asst_gem_{self.asst_turn_seq}"

    def flush_user_transcript(self) -> Optional[Dict[str, Any]]:
        text = self.pending_user_text.strip()
        if not text:
            self.pending_user_text = ""
            return None
        item_id = self.current_user_item_id()
        self.pending_user_text = ""
        self.user_turn_seq += 1
        return {
            "type": "input_transcript",
            "item_id": item_id,
            "text": text,
            "is_delta": False,
            "is_final": True,
        }

    def flush_assistant_transcript(self) -> Optional[Dict[str, Any]]:
        text = self.pending_asst_text.strip()
        self.pending_asst_text = ""
        if self.suppress_next_output_transcript or not text:
            return None
        item_id = self.current_asst_item_id()
        self.asst_turn_seq += 1
        return {
            "type": "output_transcript",
            "item_id": item_id,
            "text": text,
            "is_delta": False,
            "is_final": True,
        }


def translate_gemini_server_message(
    raw_message: Any,
    state: _GeminiLiveBridgeState,
    secret_key: str,
) -> list[Dict[str, Any]]:
    """Translates one raw Gemini BidiGenerateContent JSON payload into normalized EvenBill client events."""
    events: list[Dict[str, Any]] = []
    if isinstance(raw_message, bytes):
        raw_message = raw_message.decode("utf-8", errors="replace")
    if not isinstance(raw_message, str):
        return events

    try:
        payload = json.loads(raw_message)
    except ValueError:
        return events

    if not isinstance(payload, dict):
        return events

    if "error" in payload and isinstance(payload["error"], dict):
        raw_err = str(payload["error"].get("message") or "Gemini Live upstream error.")
        events.append(
            {
                "type": "error",
                "code": "GEMINI_LIVE_ERROR",
                "message": sanitize_voice_error(raw_err, secret_key),
            }
        )
        return events

    if "setupComplete" in payload and not state.setup_announced:
        state.setup_announced = True
        events.append(
            {
                "type": "session_ready",
                "session_id": state.session_id,
                "provider": "gemini_live",
                "model": settings.GEMINI_LIVE_MODEL,
                "input_sample_rate": 16000,
                "output_sample_rate": 24000,
            }
        )

    sc = payload.get("serverContent")
    if not isinstance(sc, dict):
        return events

    interim = sc.get("interimInputTranscription")
    if isinstance(interim, dict):
        text_chunk = str(interim.get("text") or "")
        if text_chunk:
            state.pending_user_text = _merge_transcript_chunk(state.pending_user_text, text_chunk)
            events.append(
                {
                    "type": "input_transcript",
                    "item_id": state.current_user_item_id(),
                    "text": state.pending_user_text,
                    "is_delta": False,
                    "is_final": False,
                }
            )

    inp = sc.get("inputTranscription")
    if isinstance(inp, dict):
        text_chunk = str(inp.get("text") or "")
        finished = bool(inp.get("finished"))
        if text_chunk:
            state.pending_user_text = _merge_transcript_chunk(state.pending_user_text, text_chunk)
        if finished:
            finalized = state.flush_user_transcript()
            if finalized is not None:
                events.append(finalized)
        elif state.pending_user_text:
            events.append(
                {
                    "type": "input_transcript",
                    "item_id": state.current_user_item_id(),
                    "text": state.pending_user_text,
                    "is_delta": False,
                    "is_final": False,
                }
            )

    model_turn = sc.get("modelTurn")
    if isinstance(model_turn, dict):
        # Once the model starts generating a turn, any buffered user speech has finished.
        flushed_user = state.flush_user_transcript()
        if flushed_user is not None:
            events.append(flushed_user)
        parts = model_turn.get("parts") or []
        if isinstance(parts, list):
            for part in parts:
                if not isinstance(part, dict):
                    continue
                inline_data = part.get("inlineData")
                if isinstance(inline_data, dict):
                    mime = str(inline_data.get("mimeType") or "")
                    data = inline_data.get("data")
                    if mime.startswith("audio/") and isinstance(data, str) and data:
                        if not state.assistant_speaking:
                            state.assistant_speaking = True
                            events.append({"type": "assistant_speech_started"})
                        events.append(
                            {
                                "type": "audio_delta",
                                "mime_type": mime,
                                "data": data,
                            }
                        )

    out = sc.get("outputTranscription")
    if isinstance(out, dict) and not state.suppress_next_output_transcript:
        out_chunk = str(out.get("text") or "")
        finished = bool(out.get("finished"))
        if out_chunk:
            state.pending_asst_text = _merge_transcript_chunk(state.pending_asst_text, out_chunk)
        if finished:
            finalized_out = state.flush_assistant_transcript()
            if finalized_out is not None:
                events.append(finalized_out)
        elif state.pending_asst_text:
            events.append(
                {
                    "type": "output_transcript",
                    "item_id": state.current_asst_item_id(),
                    "text": state.pending_asst_text,
                    "is_delta": False,
                    "is_final": False,
                }
            )

    if sc.get("interrupted") is True:
        state.suppress_next_output_transcript = False
        state.pending_asst_text = ""
        events.append({"type": "response_interrupted"})
        if state.assistant_speaking:
            state.assistant_speaking = False
            events.append({"type": "assistant_speech_stopped"})

    if sc.get("turnComplete") is True or sc.get("generationComplete") is True:
        flushed_user = state.flush_user_transcript()
        if flushed_user is not None:
            events.append(flushed_user)
        flushed_out = state.flush_assistant_transcript()
        if flushed_out is not None:
            events.append(flushed_out)
        state.suppress_next_output_transcript = False
        if state.assistant_speaking:
            state.assistant_speaking = False
            events.append({"type": "assistant_speech_stopped"})

    return events


def default_gemini_ws_connect_factory(upstream_url: str) -> AbstractAsyncContextManager[Any]:
    return websockets.connect(
        upstream_url,
        open_timeout=10,
        close_timeout=4,
        max_size=2 * 1024 * 1024,
        compression=None,
        family=socket.AF_INET,
    )


async def _await_gemini_setup_complete(
    *,
    client_ws: WebSocket,
    gemini_ws: Any,
    state: _GeminiLiveBridgeState,
    api_key: str,
    timeout_seconds: float = 10.0,
) -> bool:
    """Waits for Gemini setupComplete (forwarding any immediate upstream error) before streaming audio."""
    async with asyncio.timeout(timeout_seconds):
        async for upstream_raw in gemini_ws:
            events = translate_gemini_server_message(upstream_raw, state, api_key)
            for event in events:
                await client_ws.send_json(event)
                if event.get("type") == "error":
                    return False
            if state.setup_announced:
                return True
    raise TimeoutError("Gemini Live upstream closed before setupComplete.")


async def run_gemini_live_relay(
    *,
    client_ws: WebSocket,
    session_meta: Dict[str, Any],
    api_key: str,
    instructions: str,
    is_session_still_active: Any,
    ws_connect_factory: Optional[WsConnectFactory] = None,
) -> None:
    """
    Runs bidirectional server-side audio/transcript relay between authenticated EvenBill
    mobile client and Gemini Live BidiGenerateContent API.
    """
    session_id = str(session_meta["session_id"])
    preferred_language = str(session_meta.get("preferred_language") or "auto")
    expires_at_dt = datetime.fromisoformat(session_meta["expires_at"])
    upstream_url = build_gemini_live_upstream_url(settings.GEMINI_LIVE_WS_URL, api_key)
    factory = ws_connect_factory or default_gemini_ws_connect_factory
    state = _GeminiLiveBridgeState(session_id)

    await client_ws.accept()

    try:
        async with factory(upstream_url) as gemini_ws:
            setup_payload = build_gemini_setup_payload(
                preferred_language=preferred_language,
                instructions=instructions,
            )
            await gemini_ws.send(json.dumps(setup_payload))

            ready_ok = await _await_gemini_setup_complete(
                client_ws=client_ws,
                gemini_ws=gemini_ws,
                state=state,
                api_key=api_key,
            )
            if not ready_ok:
                return

            commit_flush_task: Optional[asyncio.Task[None]] = None

            def _cancel_commit_flush() -> None:
                nonlocal commit_flush_task
                if commit_flush_task is not None and not commit_flush_task.done():
                    commit_flush_task.cancel()
                commit_flush_task = None

            async def _delayed_commit_flush() -> None:
                try:
                    await asyncio.sleep(0.65)
                    flushed = state.flush_user_transcript()
                    if flushed is not None:
                        await client_ws.send_json(flushed)
                except asyncio.CancelledError:
                    pass

            async def _pump_client_to_gemini() -> None:
                nonlocal commit_flush_task
                while True:
                    if datetime.now(timezone.utc) >= expires_at_dt:
                        await client_ws.send_json({"type": "session_ended", "reason": "expired"})
                        break
                    raw = await client_ws.receive_text()
                    try:
                        msg = json.loads(raw)
                    except ValueError:
                        await client_ws.send_json(
                            {
                                "type": "error",
                                "code": "INVALID_JSON",
                                "message": "Malformed WebSocket message payload.",
                            }
                        )
                        continue
                    if not isinstance(msg, dict):
                        continue

                    msg_type = str(msg.get("type") or "").strip().lower()
                    if msg_type == "audio_chunk":
                        _cancel_commit_flush()
                        b64_data = msg.get("data")
                        mime_type = str(msg.get("mime_type") or "audio/pcm;rate=16000").strip()
                        if (
                            not isinstance(b64_data, str)
                            or not b64_data
                            or len(b64_data) > MAX_CLIENT_AUDIO_CHUNK_B64_CHARS
                            or not mime_type.startswith("audio/pcm")
                        ):
                            continue
                        await gemini_ws.send(
                            json.dumps(
                                {
                                    "realtimeInput": {
                                        "mediaChunks": [
                                            {"mimeType": mime_type, "data": b64_data}
                                        ]
                                    }
                                }
                            )
                        )
                    elif msg_type == "commit_audio":
                        await gemini_ws.send(json.dumps({"realtimeInput": {"audioStreamEnd": True}}))
                        _cancel_commit_flush()
                        if state.pending_user_text.strip():
                            commit_flush_task = asyncio.create_task(_delayed_commit_flush())
                    elif msg_type == "speak_text":
                        text = str(msg.get("text") or "").strip()
                        if not text:
                            continue
                        safe_text = text[:MAX_SPEAK_TEXT_CHARS]
                        # Suppress duplicate output transcript because controller already renders assistantSpeech.
                        state.suppress_next_output_transcript = True
                        state.pending_asst_text = ""
                        await gemini_ws.send(
                            json.dumps(
                                {
                                    "clientContent": {
                                        "turns": [
                                            {
                                                "role": "user",
                                                "parts": [
                                                    {
                                                        "text": (
                                                            "Read this exact EvenBill message clearly and concisely aloud in the user's language, "
                                                            f"without adding anything extra: {safe_text}"
                                                        )
                                                    }
                                                ],
                                            }
                                        ],
                                        "turnComplete": True,
                                    }
                                }
                            )
                        )
                    elif msg_type == "interrupt":
                        state.suppress_next_output_transcript = False
                        state.pending_asst_text = ""
                        if state.assistant_speaking:
                            state.assistant_speaking = False
                            await client_ws.send_json({"type": "response_interrupted"})
                            await client_ws.send_json({"type": "assistant_speech_stopped"})
                    elif msg_type == "end":
                        _cancel_commit_flush()
                        break

            async def _pump_gemini_to_client() -> None:
                async for upstream_raw in gemini_ws:
                    events = translate_gemini_server_message(upstream_raw, state, api_key)
                    for event in events:
                        if event.get("type") == "input_transcript" and event.get("is_final") is True:
                            _cancel_commit_flush()
                        await client_ws.send_json(event)

            async def _watch_session_expiry() -> None:
                while True:
                    remaining = (expires_at_dt - datetime.now(timezone.utc)).total_seconds()
                    if remaining <= 0 or not await is_session_still_active(session_id):
                        try:
                            await client_ws.send_json(
                                {
                                    "type": "session_ended",
                                    "reason": "expired" if remaining <= 0 else "terminated",
                                }
                            )
                        except Exception:
                            pass
                        break
                    await asyncio.sleep(min(2.0, max(0.25, remaining)))

            client_task = asyncio.create_task(_pump_client_to_gemini())
            gemini_task = asyncio.create_task(_pump_gemini_to_client())
            expiry_task = asyncio.create_task(_watch_session_expiry())
            try:
                done, pending = await asyncio.wait(
                    {client_task, gemini_task, expiry_task},
                    return_when=asyncio.FIRST_COMPLETED,
                )
                for task in pending:
                    task.cancel()
                await asyncio.gather(*pending, return_exceptions=True)
                for finished in done:
                    exc = finished.exception()
                    if exc is not None and not isinstance(exc, (asyncio.CancelledError, WebSocketDisconnect)):
                        raise exc
            finally:
                _cancel_commit_flush()
                for task in (client_task, gemini_task, expiry_task):
                    if not task.done():
                        task.cancel()
    except WebSocketDisconnect:
        pass
    except websockets.exceptions.ConnectionClosed as close_exc:
        rcvd = getattr(close_exc, "rcvd", None)
        close_code = getattr(rcvd, "code", None) or getattr(close_exc, "code", None) or "unknown"
        close_reason = sanitize_voice_error(
            getattr(rcvd, "reason", None) or getattr(close_exc, "reason", None) or str(close_exc),
            api_key,
        )
        logger.warning(
            f"Gemini Live upstream closed session={session_id} code={close_code} reason={close_reason}"
        )
        diag_suffix = ""
        if str(close_code) == "1007" and "location" in close_reason.lower():
            try:
                from app.services.voice_diagnostics import (
                    format_compact_diagnostics,
                    run_gemini_network_diagnostics,
                )

                diag_report = await run_gemini_network_diagnostics()
                logger.warning(
                    "Gemini regional diagnostic: "
                    + sanitize_voice_error(json.dumps(diag_report), api_key)
                )
                diag_suffix = " [" + format_compact_diagnostics(diag_report) + "]"
            except Exception:
                pass
        try:
            err_msg = (
                f"Gemini Live upstream closed (code {close_code}): {close_reason}"
                if close_reason
                else f"Gemini Live upstream closed (code {close_code})."
            )
            if diag_suffix:
                err_msg = diag_suffix.strip()
            await client_ws.send_json(
                {
                    "type": "error",
                    "code": f"GEMINI_UPSTREAM_CLOSED_{close_code}",
                    "message": err_msg,
                }
            )
        except Exception:
            pass
    except TimeoutError as timeout_exc:
        safe_err = sanitize_voice_error(str(timeout_exc), api_key)
        logger.warning(f"Gemini Live upstream timed out for session={session_id}: {safe_err}")
        try:
            await client_ws.send_json(
                {
                    "type": "error",
                    "code": "GEMINI_UPSTREAM_TIMEOUT",
                    "message": "Timed out connecting to Gemini Live service. Please retry.",
                }
            )
        except Exception:
            pass
    except Exception as exc:
        safe_err = sanitize_voice_error(f"{type(exc).__name__}: {exc}", api_key)
        logger.warning(f"Gemini Live relay terminated for session={session_id}: {safe_err}")
        try:
            await client_ws.send_json(
                {
                    "type": "error",
                    "code": "GEMINI_RELAY_UNAVAILABLE",
                    "message": f"Live Gemini audio relay error ({safe_err[:140]}). Please retry or use text/hold-to-talk.",
                }
            )
        except Exception:
            pass
    finally:
        try:
            await client_ws.close(code=status.WS_1000_NORMAL_CLOSURE)
        except Exception:
            pass
