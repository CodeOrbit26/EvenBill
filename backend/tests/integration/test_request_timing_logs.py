"""
Integration tests for structured request lifecycle timing logs and redaction.
Verifies request_received, auth_completed, db_connection_acquired,
sql_query_execution, response_serialization, and response_completed events.
"""

from datetime import datetime, timedelta, timezone
import json
import logging
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.logging import StructuredJsonFormatter, logger as evenbill_logger, record_timing_db_acquire
from app.db.session import get_db, install_engine_timing
from app.main import app


def _mint_jwt(user_id: str, email: str, full_name: str) -> str:
    now = datetime.now(timezone.utc)
    secret = settings.SUPABASE_JWT_SECRET or settings.SECRET_KEY
    payload = {
        "sub": user_id,
        "aud": settings.SUPABASE_AUDIENCE,
        "iss": settings.supabase_issuer,
        "email": email,
        "email_verified": True,
        "user_metadata": {"full_name": full_name},
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(hours=1)).timestamp()),
    }
    return jwt.encode(payload, secret, algorithm="HS256")


class _CaptureHandler(logging.Handler):
    def __init__(self) -> None:
        super().__init__(level=logging.INFO)
        self.formatter_json = StructuredJsonFormatter()
        self.records: list[dict] = []
        self.raw_lines: list[str] = []

    def emit(self, record: logging.LogRecord) -> None:
        line = self.formatter_json.format(record)
        self.raw_lines.append(line)
        self.records.append(json.loads(line))


@pytest.mark.asyncio
async def test_request_lifecycle_timing_logs_and_redaction(
    client: AsyncClient,
    db_session: AsyncSession,
):
    bind = db_session.bind
    if hasattr(bind, "sync_engine"):
        install_engine_timing(bind)

    orig_override = app.dependency_overrides.get(get_db)

    async def _timed_test_db():
        record_timing_db_acquire(0.42)
        yield db_session

    app.dependency_overrides[get_db] = _timed_test_db

    capture = _CaptureHandler()
    prev_disabled = evenbill_logger.disabled
    prev_level = evenbill_logger.level
    evenbill_logger.disabled = False
    evenbill_logger.setLevel(logging.INFO)
    evenbill_logger.addHandler(capture)
    try:
        user_id = str(uuid.uuid4())
        tok = _mint_jwt(user_id, "timing.probe@evenbill.test", "Timing Probe")
        custom_cid = f"cid-timing-{uuid.uuid4().hex[:8]}"

        resp = await client.get(
            "/api/v1/activity/overview?currency=INR",
            headers={
                "Authorization": f"Bearer {tok}",
                "X-Correlation-ID": custom_cid,
            },
        )
        assert resp.status_code == 200, resp.text
        assert resp.headers.get("X-Correlation-ID") == custom_cid
    finally:
        evenbill_logger.removeHandler(capture)
        evenbill_logger.disabled = prev_disabled
        evenbill_logger.setLevel(prev_level)
        if orig_override is not None:
            app.dependency_overrides[get_db] = orig_override
        else:
            app.dependency_overrides.pop(get_db, None)

    events_by_name = {
        rec.get("event"): rec
        for rec in capture.records
        if rec.get("correlation_id") == custom_cid and rec.get("event")
    }

    expected_events = {
        "request_received",
        "auth_completed",
        "db_connection_acquired",
        "sql_query_execution",
        "response_serialization",
        "response_completed",
    }
    assert expected_events.issubset(events_by_name.keys()), f"Missing events: {expected_events - set(events_by_name.keys())}"

    completed = events_by_name["response_completed"]
    assert completed["endpoint"] == "/api/v1/activity/overview"
    assert completed["http_status"] == 200
    assert completed["correlation_id"] == custom_cid
    assert isinstance(completed["total_ms"], (int, float)) and completed["total_ms"] >= 0
    assert isinstance(completed["db_duration_ms"], (int, float)) and completed["db_duration_ms"] >= 0
    assert isinstance(completed["sql_count"], int) and completed["sql_count"] > 0
    assert isinstance(completed["auth_ms"], (int, float)) and completed["auth_ms"] >= 0
    assert isinstance(completed["serialize_ms"], (int, float)) and completed["serialize_ms"] >= 0

    sql_exec = events_by_name["sql_query_execution"]
    assert sql_exec["sql_count"] == completed["sql_count"]
    assert isinstance(sql_exec["slowest_sql_op"], str) and len(sql_exec["slowest_sql_op"]) > 0

    combined_output = "\n".join(capture.raw_lines)
    assert tok not in combined_output
    assert "eyJ" not in combined_output
    assert "Bearer " not in combined_output
    assert "timing.probe@evenbill.test" not in combined_output
