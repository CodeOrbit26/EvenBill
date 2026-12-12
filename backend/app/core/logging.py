"""
EvenBill Structured Logging & Observability Middleware
Implements correlation IDs (X-Correlation-ID), structured JSON logging,
and strict financial & PII redaction (passwords, card numbers, tokens).
"""

import sys
import re
import json
import uuid
import logging
import time
from contextvars import ContextVar
from dataclasses import dataclass, field
from typing import Any, Dict, Optional
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.requests import Request
from starlette.responses import Response

# Patterns for sensitive financial and PII redaction
REDACTION_PATTERNS = [
    # Passwords and secrets
    (re.compile(r'(["\']?(?:password|secret|token|api_key|access_token|refresh_token|client_secret|sdp)["\']?\s*[:=]\s*["\'])([^"\']+)(["\'])', re.IGNORECASE), r'\1[REDACTED]\3'),
    # OpenAI permanent and ephemeral keys
    (re.compile(r'\bsk-[A-Za-z0-9_-]{12,}\b'), '[REDACTED_OPENAI_KEY]'),
    (re.compile(r'\bek_[A-Za-z0-9_-]{12,}\b'), '[REDACTED_EPHEMERAL_KEY]'),
    # Google / Gemini API keys & EvenBill WebSocket voice tickets
    (re.compile(r'\bAIza[0-9A-Za-z_-]{20,}\b'), '[REDACTED_GEMINI_KEY]'),
    (re.compile(r'\beb_ws_[A-Za-z0-9_-]{12,}\b'), '[REDACTED_VOICE_WS_TICKET]'),
    (re.compile(r'([?&]key=)([^&\s"\']+)', re.IGNORECASE), r'\1[REDACTED_API_KEY]'),
    (re.compile(r'(x-goog-api-key["\']?\s*[:=]\s*["\']?)([^"\'\s,}]+)', re.IGNORECASE), r'\1[REDACTED_GEMINI_KEY]'),
    # Credit Card numbers (13-19 digits, possibly hyphen/space separated)
    (re.compile(r'\b(?:\d[ -]*?){13,19}\b'), '[CARD_REDACTED]'),
    # Authorization header Bearer tokens
    (re.compile(r'Bearer\s+[A-Za-z0-9\-_.~+/]+=*', re.IGNORECASE), 'Bearer [REDACTED_JWT]'),
    # Email addresses in non-user logs
    (re.compile(r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Z|a-z]{2,7}\b'), '[EMAIL_REDACTED]'),
]


def redact_sensitive_data(text: str) -> str:
    """Masks sensitive authentication credentials, card numbers, and PII."""
    for pattern, replacement in REDACTION_PATTERNS:
        text = pattern.sub(replacement, text)
    return text


@dataclass
class RequestTimingContext:
    correlation_id: str
    method: str
    endpoint: str
    start_ns: int = field(default_factory=time.perf_counter_ns)
    auth_ms: Optional[float] = None
    jwt_verify_ms: Optional[float] = None
    auth_db_ms: Optional[float] = None
    db_acquire_ms: float = 0.0
    db_acquire_count: int = 0
    db_acquire_logged: bool = False
    sql_ms: float = 0.0
    sql_count: int = 0
    slowest_sql_ms: float = 0.0
    slowest_sql_op: Optional[str] = None
    handler_done_ns: Optional[int] = None
    serialize_ms: Optional[float] = None
    payload_bytes: Optional[int] = None


_request_timing_ctx: ContextVar[Optional[RequestTimingContext]] = ContextVar(
    "evenbill_request_timing_ctx",
    default=None,
)


def get_request_timing() -> Optional[RequestTimingContext]:
    return _request_timing_ctx.get()


def _summarize_sql_op(statement: str) -> str:
    """Extracts sanitized SQL verb and primary target relation without bind values or literals."""
    cleaned = " ".join((statement or "").strip().split())
    if not cleaned:
        return "SQL"
    upper = cleaned.upper()
    verb = upper.split(" ", 1)[0]
    match = re.search(r'\b(?:FROM|INTO|UPDATE|JOIN)\s+([a-zA-Z0-9_."]+)', cleaned, re.IGNORECASE)
    target = match.group(1).strip('"') if match else ""
    return f"{verb} {target}".strip()[:64]


def emit_timing_log(event: str, message: str, **fields: Any) -> None:
    ctx = _request_timing_ctx.get()
    corr_id = fields.pop("correlation_id", None) or (ctx.correlation_id if ctx else "none")
    timing_fields: Dict[str, Any] = {"event": event}
    if ctx is not None:
        timing_fields.setdefault("endpoint", ctx.endpoint)
    for k, v in fields.items():
        if v is not None:
            timing_fields[k] = v
    logger.info(
        message,
        extra={
            "correlation_id": corr_id,
            "timing_fields": timing_fields,
        },
    )


def record_timing_auth(auth_ms: float, *, jwt_verify_ms: float, auth_db_ms: float) -> None:
    ctx = _request_timing_ctx.get()
    if ctx is None:
        return
    ctx.auth_ms = round(auth_ms, 2)
    ctx.jwt_verify_ms = round(jwt_verify_ms, 2)
    ctx.auth_db_ms = round(auth_db_ms, 2)
    emit_timing_log(
        "auth_completed",
        f"auth_completed endpoint={ctx.endpoint} auth_ms={ctx.auth_ms} jwt_ms={ctx.jwt_verify_ms} auth_db_ms={ctx.auth_db_ms}",
        auth_ms=ctx.auth_ms,
        jwt_verify_ms=ctx.jwt_verify_ms,
        auth_db_ms=ctx.auth_db_ms,
    )


def record_timing_db_acquire(acquire_ms: float) -> None:
    ctx = _request_timing_ctx.get()
    if ctx is None:
        return
    ctx.db_acquire_ms += acquire_ms
    ctx.db_acquire_count += 1
    if not ctx.db_acquire_logged:
        ctx.db_acquire_logged = True
        emit_timing_log(
            "db_connection_acquired",
            f"db_connection_acquired endpoint={ctx.endpoint} acquire_ms={round(acquire_ms, 2)}",
            db_acquire_ms=round(acquire_ms, 2),
        )


def record_timing_sql(sql_ms: float, statement: str) -> None:
    ctx = _request_timing_ctx.get()
    if ctx is None:
        return
    ctx.sql_ms += sql_ms
    ctx.sql_count += 1
    op = _summarize_sql_op(statement)
    if sql_ms >= ctx.slowest_sql_ms:
        ctx.slowest_sql_ms = sql_ms
        ctx.slowest_sql_op = op


def record_timing_serialization(serialize_ms: float, payload_bytes: Optional[int] = None) -> None:
    ctx = _request_timing_ctx.get()
    if ctx is None:
        return
    ctx.serialize_ms = round(serialize_ms, 2)
    if payload_bytes is not None:
        ctx.payload_bytes = payload_bytes


class StructuredJsonFormatter(logging.Formatter):
    """Formats log records as JSON with timestamp, level, correlation_id, and message."""
    def format(self, record: logging.LogRecord) -> str:
        log_obj: Dict[str, Any] = {
            "timestamp": self.formatTime(record, self.datefmt),
            "level": record.levelname,
            "logger": record.name,
            "correlation_id": getattr(record, "correlation_id", "none"),
            "message": redact_sensitive_data(record.getMessage())
        }
        timing_fields = getattr(record, "timing_fields", None)
        if isinstance(timing_fields, dict):
            for key, val in timing_fields.items():
                if isinstance(val, str):
                    log_obj[key] = redact_sensitive_data(val)
                else:
                    log_obj[key] = val
        if record.exc_info:
            log_obj["exception"] = redact_sensitive_data(self.formatException(record.exc_info))
        return json.dumps(log_obj)


# Initialize logger
logger = logging.getLogger("evenbill")
logger.setLevel(logging.INFO)
if not logger.handlers:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(StructuredJsonFormatter())
    logger.addHandler(handler)


class CorrelationIdMiddleware(BaseHTTPMiddleware):
    """
    Assigns or preserves X-Correlation-ID for distributed tracing across services.
    Logs request lifecycle stages with total, auth, DB, and serialization durations.
    """
    async def dispatch(self, request: Request, call_next):
        correlation_id = request.headers.get("x-correlation-id") or str(uuid.uuid4())
        request.state.correlation_id = correlation_id

        sanitized_path = redact_sensitive_data(request.url.path)
        ctx = RequestTimingContext(
            correlation_id=correlation_id,
            method=request.method,
            endpoint=sanitized_path,
        )
        token = _request_timing_ctx.set(ctx)

        emit_timing_log(
            "request_received",
            f"{request.method} {sanitized_path} received",
            method=request.method,
            endpoint=sanitized_path,
        )

        try:
            response: Response = await call_next(request)
        except Exception as exc:
            duration_ms = round((time.perf_counter_ns() - ctx.start_ns) / 1_000_000, 2)
            db_duration_ms = round(ctx.db_acquire_ms + ctx.sql_ms, 2)
            logger.error(
                f"Unhandled Exception on {request.method} {sanitized_path}: {str(exc)} "
                f"(Duration: {duration_ms}ms, db={db_duration_ms}ms)",
                extra={
                    "correlation_id": correlation_id,
                    "timing_fields": {
                        "event": "response_error",
                        "endpoint": sanitized_path,
                        "total_ms": duration_ms,
                        "db_duration_ms": db_duration_ms,
                        "sql_ms": round(ctx.sql_ms, 2),
                        "sql_count": ctx.sql_count,
                    },
                },
            )
            _request_timing_ctx.reset(token)
            raise exc

        duration_ms = round((time.perf_counter_ns() - ctx.start_ns) / 1_000_000, 2)
        db_duration_ms = round(ctx.db_acquire_ms + ctx.sql_ms, 2)
        sql_ms_rounded = round(ctx.sql_ms, 2)
        db_acq_rounded = round(ctx.db_acquire_ms, 2)
        ser_ms = ctx.serialize_ms
        if ser_ms is None and ctx.handler_done_ns is not None:
            ser_ms = round(max(0.0, (time.perf_counter_ns() - ctx.handler_done_ns) / 1_000_000), 2)
        body_bytes = ctx.payload_bytes
        if body_bytes is None:
            raw_len = response.headers.get("content-length")
            if raw_len and raw_len.isdigit():
                body_bytes = int(raw_len)
            elif hasattr(response, "body") and isinstance(getattr(response, "body", None), (bytes, bytearray)):
                body_bytes = len(response.body)

        response.headers["X-Correlation-ID"] = correlation_id

        if ctx.sql_count > 0:
            emit_timing_log(
                "sql_query_execution",
                f"sql_query_execution endpoint={sanitized_path} sql_count={ctx.sql_count} "
                f"sql_ms={sql_ms_rounded} slowest_sql_ms={round(ctx.slowest_sql_ms, 2)} "
                f"slowest_op={ctx.slowest_sql_op}",
                endpoint=sanitized_path,
                sql_count=ctx.sql_count,
                sql_ms=sql_ms_rounded,
                db_acquire_ms=db_acq_rounded,
                slowest_sql_ms=round(ctx.slowest_sql_ms, 2),
                slowest_sql_op=ctx.slowest_sql_op,
            )

        if ser_ms is not None or body_bytes is not None:
            emit_timing_log(
                "response_serialization",
                f"response_serialization endpoint={sanitized_path} serialize_ms={ser_ms} payload_bytes={body_bytes}",
                endpoint=sanitized_path,
                serialize_ms=ser_ms,
                payload_bytes=body_bytes,
            )

        emit_timing_log(
            "response_completed",
            f"{request.method} {sanitized_path} completed status={response.status_code} in {duration_ms}ms "
            f"(db={db_duration_ms}ms sql={sql_ms_rounded}ms/{ctx.sql_count}q auth={ctx.auth_ms}ms ser={ser_ms}ms)",
            method=request.method,
            endpoint=sanitized_path,
            http_status=response.status_code,
            total_ms=duration_ms,
            db_duration_ms=db_duration_ms,
            db_acquire_ms=db_acq_rounded,
            sql_ms=sql_ms_rounded,
            sql_count=ctx.sql_count,
            auth_ms=ctx.auth_ms,
            serialize_ms=ser_ms,
            payload_bytes=body_bytes,
        )
        _request_timing_ctx.reset(token)

        return response
