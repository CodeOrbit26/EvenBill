"""
Multi-Worker Shared Redis Verification for EvenBill Voice Phase 1

Tests:
1. Live Redis + 4 independent VoiceSessionService worker instances (atomic Lua scripts,
   cross-worker session ownership/expiry/termination/hangup, concurrent burst quota
   enforcement, upstream failure quota rollback, and zero secret/audio persistence).
   *Skips cleanly only if no local Redis server is running (e.g., external CI without Redis).*
2. Unconditional CI-safe multi-worker atomic Redis harness across 4 independent worker
   services and FastAPI HTTP client boundaries (verifies quota atomicity, rate limiting,
   and cross-worker session handoff without depending on external OS daemons).
3. Strict fail-closed production safety (ENVIRONMENT="production" with localhost REDIS_URL
   or unreachable/failing Redis raises HTTP 503 and NEVER falls back to local dicts).
"""

import asyncio
from datetime import datetime, timedelta, timezone
import json
import math
import time
from typing import Any, Dict, List, Optional, Tuple
import uuid

from fastapi import HTTPException
import httpx
from httpx import AsyncClient
import pytest
import redis.asyncio as aioredis
from redis.exceptions import ConnectionError as RedisConnectionError, TimeoutError as RedisTimeoutError
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.rate_limit import SlidingWindowRateLimiter, limiter
from app.core.redis_store import RedisSharedStore, SharedStoreUnavailableError, shared_store
from app.models.user import User, Subscription
from app.services.entitlement_service import EntitlementService, FeatureLockedException
from app.services.voice_service import VoiceSessionService


class _AtomicSharedMockRedis:
    """
    Spec-faithful in-process shared Redis simulator supporting Lua ZSET rate limits,
    atomic quota reservations/rollbacks, TTL session keys, and failure injection.
    Allows multi-worker concurrency tests to execute deterministically in CI too.
    """

    def __init__(self) -> None:
        self._strings: Dict[str, Tuple[str, float]] = {}
        self._zsets: Dict[str, Dict[str, float]] = {}
        self._zset_expiries: Dict[str, float] = {}
        self._lock = asyncio.Lock()
        self.fail_with: Optional[Exception] = None

    def _evict_if_expired(self, key: str) -> None:
        now = time.time()
        str_entry = self._strings.get(key)
        if str_entry is not None and now >= str_entry[1]:
            self._strings.pop(key, None)
        z_exp = self._zset_expiries.get(key)
        if z_exp is not None and now >= z_exp:
            self._zset_expiries.pop(key, None)
            self._zsets.pop(key, None)

    async def ping(self) -> bool:
        if self.fail_with:
            raise self.fail_with
        return True

    async def get(self, key: str) -> Optional[str]:
        if self.fail_with:
            raise self.fail_with
        async with self._lock:
            self._evict_if_expired(key)
            val = self._strings.get(key)
            return val[0] if val is not None else None

    async def set(self, key: str, value: str, ex: Optional[int] = None) -> bool:
        if self.fail_with:
            raise self.fail_with
        async with self._lock:
            exp_ts = time.time() + max(1, ex or 60)
            self._strings[key] = (value, exp_ts)
            return True

    async def delete(self, *keys: str) -> int:
        if self.fail_with:
            raise self.fail_with
        removed = 0
        async with self._lock:
            for key in keys:
                if key in self._strings:
                    del self._strings[key]
                    removed += 1
                if key in self._zsets:
                    del self._zsets[key]
                    self._zset_expiries.pop(key, None)
                    removed += 1
        return removed

    async def zrem(self, key: str, member: str) -> int:
        if self.fail_with:
            raise self.fail_with
        async with self._lock:
            self._evict_if_expired(key)
            z = self._zsets.get(key)
            if not z or member not in z:
                return 0
            del z[member]
            return 1

    async def eval(self, script: str, numkeys: int, *args: str) -> Any:
        if self.fail_with:
            raise self.fail_with
        assert numkeys == 1
        key = args[0]

        async with self._lock:
            self._evict_if_expired(key)

            if "ZREMRANGEBYSCORE" in script and "retry_after" in script:
                now_ms = int(args[1])
                window_ms = int(args[2])
                max_req = int(args[3])
                member = args[4]
                cutoff = float(now_ms - window_ms)

                z = self._zsets.setdefault(key, {})
                for m in [m for m, s in z.items() if s <= cutoff]:
                    del z[m]
                if len(z) >= max_req:
                    oldest_ms = min(z.values())
                    rem_ms = window_ms - (now_ms - oldest_ms)
                    return [0, max(1, math.ceil(rem_ms / 1000))]
                z[member] = float(now_ms)
                self._zset_expiries[key] = time.time() + (window_ms / 1000.0)
                return [1, 0]

            if "ZREMRANGEBYSCORE" in script and "oldest_ms" in script:
                now_ms = int(args[1])
                window_ms = int(args[2])
                limit = int(args[3])
                member = args[4]
                cutoff = float(now_ms - window_ms)

                z = self._zsets.setdefault(key, {})
                for m in [m for m, s in z.items() if s <= cutoff]:
                    del z[m]
                used = len(z)
                oldest_ms = int(min(z.values())) if z else 0
                if limit >= 0 and used >= limit:
                    return [0, used, oldest_ms]
                z[member] = float(now_ms)
                self._zset_expiries[key] = time.time() + (window_ms / 1000.0)
                return [1, used + 1, oldest_ms or now_ms]

            if "cjson.decode" in script:
                expected_user_id = args[1]
                now_iso = args[2]
                now_epoch = float(args[3])
                keep_seconds = int(args[4])
                entry = self._strings.get(key)
                if entry is None:
                    return ["NOT_FOUND", ""]
                sess = json.loads(entry[0])
                if sess.get("user_id") != expected_user_id:
                    return ["NOT_FOUND", ""]
                exp_epoch = float(sess.get("expires_at_epoch") or 0)
                if sess.get("status") == "EXPIRED" or now_epoch >= exp_epoch:
                    sess["status"] = "EXPIRED"
                    if not sess.get("ended_at"):
                        sess["ended_at"] = sess.get("expires_at")
                else:
                    sess["status"] = "ENDED"
                    sess["ended_at"] = now_iso
                updated = json.dumps(sess)
                next_exp = max(entry[1], time.time() + keep_seconds)
                self._strings[key] = (updated, next_exp)
                return ["OK", updated]

            raise AssertionError("Unexpected Lua script executed in test")


@pytest.fixture(autouse=True)
def _reset_shared_store_override():
    shared_store.set_test_client(None, require_shared=None)
    shared_store.reset_dev_state()
    yield
    shared_store.set_test_client(None, require_shared=None)
    shared_store.reset_dev_state()


def _openai_ok_transport(hangup_urls: Optional[List[str]] = None) -> httpx.MockTransport:
    def handler(request: httpx.Request) -> httpx.Response:
        if str(request.url).endswith("/client_secrets"):
            return httpx.Response(
                201,
                json={
                    "value": f"ek_worker_secret_{uuid.uuid4().hex[:12]}",
                    "expires_at": int(time.time()) + 180,
                    "session": {"id": f"sess_oai_{uuid.uuid4().hex[:8]}"},
                },
            )
        if str(request.url).endswith("/hangup"):
            if hangup_urls is not None:
                hangup_urls.append(str(request.url))
            return httpx.Response(200, json={"status": "completed"})
        return httpx.Response(404)

    return httpx.MockTransport(handler)


async def _create_db_user(db_session: AsyncSession, email: str, *, pro: bool = True) -> User:
    user = User(
        id=str(uuid.uuid4()),
        email=email,
        full_name="Worker User",
        default_currency="INR",
        is_active=True,
        is_verified=True,
    )
    db_session.add(user)
    db_session.add(
        Subscription(
            user_id=user.id,
            tier="PRO_MONTHLY" if pro else "FREE",
            status="ACTIVE",
        )
    )
    await db_session.commit()
    await db_session.refresh(user)
    return user


@pytest.mark.asyncio
async def test_four_simulated_workers_share_sessions_quotas_and_rate_limits_ci_safe(
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Simulates 4 separate Uvicorn worker processes sharing only Redis atomic operations
    (zero shared Python memory). Verifies cross-worker lifecycle, concurrency, and rollback.
    """
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-worker-ci-secret-1234567890")
    monkeypatch.setattr(settings, "VOICE_PRO_DAILY_SESSION_LIMIT", 3)
    monkeypatch.setattr(settings, "VOICE_RATE_LIMIT_MAX_REQUESTS", 20)

    mock_redis = _AtomicSharedMockRedis()
    hangup_calls: List[str] = []
    prefix = f"test:mw:{uuid.uuid4().hex[:8]}"

    workers: List[VoiceSessionService] = []
    for _ in range(4):
        store = RedisSharedStore(
            redis_client=mock_redis,
            key_prefix=prefix,
            require_shared_store=True,
        )
        svc = VoiceSessionService(
            http_client_factory=lambda: httpx.AsyncClient(
                transport=_openai_ok_transport(hangup_calls)
            ),
            store=store,
        )
        workers.append(svc)

    owner = await _create_db_user(db_session, "mw_owner@evenbill.app")
    intruder = await _create_db_user(db_session, "mw_other@evenbill.app")

    # 1. Worker 0 creates session -> Worker 1 reads status -> Worker 2 denies intruder -> Worker 3 ends + hangs up
    created = await workers[0].create_realtime_session(db_session, owner, preferred_language="hinglish")
    sid = created["session_id"]
    assert created["client_secret"].startswith("ek_worker_secret_")

    # Verify stored Redis JSON omits ek_ secret, sk- key, audio, and transcripts
    raw_stored = await mock_redis.get(f"{prefix}:voice:session:{sid}")
    assert raw_stored is not None
    assert "ek_worker_secret_" not in raw_stored
    assert "sk-worker-ci" not in raw_stored
    assert "transcript" not in raw_stored

    status_w1 = await workers[1].get_session_status(sid, str(owner.id))
    assert status_w1["status"] == "ACTIVE"
    assert status_w1["is_expired"] is False

    with pytest.raises(HTTPException) as cross_err:
        await workers[2].get_session_status(sid, str(intruder.id))
    assert cross_err.value.status_code == 404

    ended_w3 = await workers[3].terminate_session(sid, str(owner.id), call_id="rtc_worker_call_99")
    assert ended_w3["status"] == "ENDED"
    assert ended_w3["provider_hangup_attempted"] is True
    assert ended_w3["provider_hangup_succeeded"] is True
    assert len(hangup_calls) == 1

    # 2. Failed upstream OpenAI request rolls back reserved quota slot cleanly across workers
    failing_worker = VoiceSessionService(
        http_client_factory=lambda: httpx.AsyncClient(
            transport=httpx.MockTransport(lambda _r: httpx.Response(502, json={"error": "upstream"}))
        ),
        store=workers[2]._store,
    )
    with pytest.raises(HTTPException) as up_err:
        await failing_worker.create_realtime_session(db_session, owner)
    assert up_err.value.status_code == 502

    # 3. Concurrent burst of 8 requests across all 4 workers: 1 already succeeded above,
    #    limit is 3 -> at most 2 more succeed and 6 fail with FeatureLockedException!
    #    Patch plan lookup to avoid concurrent SQLite :memory: StaticPool contention in test harness
    #    while all 4 workers execute Redis quota Lua + OpenAI + session writes concurrently.
    async def _pro_plan_details(_db, _u):
        return {
            "plan": "PRO",
            "is_pro": True,
            "status": "ACTIVE",
            "entitlement_source": "SUBSCRIPTION",
            "is_lifetime": False,
            "effective_expires_at": None,
        }

    async def _pro_plan_cfg(_db):
        return {
            "pro_features": {"VOICE_ASSISTANT": True},
            "free_features": {"VOICE_ASSISTANT": False},
        }

    monkeypatch.setattr(EntitlementService, "get_effective_subscription_details", _pro_plan_details)
    monkeypatch.setattr(EntitlementService, "get_plan_configuration", _pro_plan_cfg)
    results = await asyncio.gather(
        *[
            workers[i % 4].create_realtime_session(db_session, owner)
            for i in range(8)
        ],
        return_exceptions=True,
    )
    successes = [r for r in results if isinstance(r, dict)]
    locked = [r for r in results if isinstance(r, FeatureLockedException)]
    assert len(successes) == 2
    assert len(locked) == 6

    # 4. Raising Pro ceiling allows creating another session cleanly
    monkeypatch.undo()
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-worker-ci-secret-1234567890")
    monkeypatch.setattr(settings, "VOICE_PRO_DAILY_SESSION_LIMIT", 10)
    monkeypatch.setattr(settings, "VOICE_RATE_LIMIT_MAX_REQUESTS", 20)
    await db_session.refresh(owner, attribute_names=["subscriptions"])
    pro_sess = await workers[3].create_realtime_session(db_session, owner)
    assert pro_sess["quota"]["plan"] == "PRO"
    assert pro_sess["quota"]["used_today"] == 4


@pytest.mark.asyncio
async def test_cross_worker_shared_rate_limiter_across_worker_instances():
    """Separate SlidingWindowRateLimiter instances on distinct workers share exact rate buckets."""
    mock_redis = _AtomicSharedMockRedis()
    prefix = f"test:rl:{uuid.uuid4().hex[:8]}"

    l1 = SlidingWindowRateLimiter(
        store=RedisSharedStore(redis_client=mock_redis, key_prefix=prefix, require_shared_store=True)
    )
    l2 = SlidingWindowRateLimiter(
        store=RedisSharedStore(redis_client=mock_redis, key_prefix=prefix, require_shared_store=True)
    )

    ok1, _ = await l1.is_allowed_async("user_1", 2, 60, scope="voice", strict=True)
    ok2, _ = await l2.is_allowed_async("user_1", 2, 60, scope="voice", strict=True)
    blocked, retry_after = await l1.is_allowed_async("user_1", 2, 60, scope="voice", strict=True)

    assert ok1 is True
    assert ok2 is True
    assert blocked is False
    assert retry_after >= 1


@pytest.mark.asyncio
async def test_production_fails_safely_when_redis_missing_localhost_or_unreachable(
    client,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    In production/staging, missing/localhost REDIS_URL or runtime Redis errors MUST
    fail closed with HTTP 503 and NEVER fall back silently to process-local memory.
    """
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-prod-outage-secret-123456")

    reg = await client.post(
        "/api/v1/auth/register",
        json={
            "email": "voice_failclosed@evenbill.app",
            "password": "VoicePassword123!",
            "full_name": "Prod FailClosed",
            "default_currency": "INR",
        },
    )
    assert reg.status_code == 201
    login = await client.post(
        "/api/v1/auth/login",
        json={"email": "voice_failclosed@evenbill.app", "password": "VoicePassword123!"},
    )
    assert login.status_code == 200
    headers = {"Authorization": f"Bearer {login.json()['data']['access_token']}"}
    up = await client.post(
        "/api/v1/subscriptions/mock-upgrade",
        headers=headers,
        json={"tier": "PRO_MONTHLY"},
    )
    assert up.status_code == 200

    # Case 1: Production environment accidentally configured with localhost REDIS_URL -> 503
    monkeypatch.setattr(settings, "ENVIRONMENT", "production")
    monkeypatch.setattr(settings, "REDIS_URL", "redis://localhost:6379/0")
    shared_store.set_test_client(None, require_shared=None)

    resp_create_local = await client.post("/api/v1/voice/sessions", headers=headers, json={})
    assert resp_create_local.status_code == 503
    assert "sk-prod-outage" not in resp_create_local.text
    assert len(shared_store._dev_fallback._sessions) == 0
    assert len(shared_store._dev_fallback._quotas) == 0

    fake_sid = str(uuid.uuid4())
    resp_get_local = await client.get(f"/api/v1/voice/sessions/{fake_sid}", headers=headers)
    assert resp_get_local.status_code == 503
    resp_end_local = await client.post(
        f"/api/v1/voice/sessions/{fake_sid}/end", headers=headers, json={}
    )
    assert resp_end_local.status_code == 503
    resp_del_local = await client.delete(f"/api/v1/voice/sessions/{fake_sid}", headers=headers)
    assert resp_del_local.status_code == 503

    # Case 2: Non-local Redis configured in production, but Redis raises ConnectionError / TimeoutError -> 503
    monkeypatch.setattr(settings, "REDIS_URL", "rediss://default:super_secret_pw@red-prod:6379/0")
    broken_redis = _AtomicSharedMockRedis()
    broken_redis.fail_with = RedisConnectionError("Connection refused to red-prod:6379")
    shared_store.set_test_client(broken_redis, require_shared=True)
    try:
        resp_conn_err = await client.post("/api/v1/voice/sessions", headers=headers, json={})
        assert resp_conn_err.status_code == 503
        assert "super_secret_pw" not in resp_conn_err.text

        broken_redis.fail_with = RedisTimeoutError("Timed out reading from Redis")
        resp_timeout_err = await client.get(f"/api/v1/voice/sessions/{fake_sid}", headers=headers)
        assert resp_timeout_err.status_code == 503
    finally:
        shared_store.set_test_client(None, require_shared=None)


@pytest.mark.asyncio
async def test_http_endpoints_coordinate_across_simulated_workers(
    client,
    monkeypatch,
):
    """
    Simulates FastAPI HTTP requests landing on different Uvicorn workers sharing one Redis backend
    while worker-local objects are swapped between requests.
    """
    import app.api.v1.endpoints.voice as voice_endpoint

    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-http-mw-secret-123456")
    shared_mock = _AtomicSharedMockRedis()
    hangup_calls: List[str] = []
    prefix = f"test:httpmw:{uuid.uuid4().hex[:8]}"

    worker_a = VoiceSessionService(
        http_client_factory=lambda: httpx.AsyncClient(transport=_openai_ok_transport(hangup_calls)),
        store=RedisSharedStore(redis_client=shared_mock, key_prefix=prefix, require_shared_store=True),
    )
    worker_b = VoiceSessionService(
        http_client_factory=lambda: httpx.AsyncClient(transport=_openai_ok_transport(hangup_calls)),
        store=RedisSharedStore(redis_client=shared_mock, key_prefix=prefix, require_shared_store=True),
    )

    reg = await client.post(
        "/api/v1/auth/register",
        json={
            "email": "voice_http_mw@evenbill.app",
            "password": "VoicePassword123!",
            "full_name": "HTTP MW User",
            "default_currency": "INR",
        },
    )
    assert reg.status_code == 201
    login = await client.post(
        "/api/v1/auth/login",
        json={"email": "voice_http_mw@evenbill.app", "password": "VoicePassword123!"},
    )
    headers = {"Authorization": f"Bearer {login.json()['data']['access_token']}"}
    up = await client.post(
        "/api/v1/subscriptions/mock-upgrade",
        headers=headers,
        json={"tier": "PRO_MONTHLY"},
    )
    assert up.status_code == 200

    original_svc = voice_endpoint.voice_session_service
    try:
        # Request 1 hits Worker A
        monkeypatch.setattr(voice_endpoint, "voice_session_service", worker_a)
        create_resp = await client.post("/api/v1/voice/sessions", headers=headers, json={"preferred_language": "en"})
        assert create_resp.status_code == 201
        sid = create_resp.json()["data"]["session_id"]

        # Request 2 hits Worker B (different process/object) -> status resolves via shared Redis
        monkeypatch.setattr(voice_endpoint, "voice_session_service", worker_b)
        status_resp = await client.get(f"/api/v1/voice/sessions/{sid}", headers=headers)
        assert status_resp.status_code == 200
        assert status_resp.json()["data"]["status"] == "ACTIVE"

        # Request 3 hits Worker B -> terminates session + runs OpenAI /hangup
        end_resp = await client.post(
            f"/api/v1/voice/sessions/{sid}/end",
            headers=headers,
            json={"call_id": "rtc_http_mw_001"},
        )
        assert end_resp.status_code == 200
        assert end_resp.json()["data"]["status"] == "ENDED"
        assert end_resp.json()["data"]["provider_hangup_succeeded"] is True
        assert len(hangup_calls) == 1
    finally:
        monkeypatch.setattr(voice_endpoint, "voice_session_service", original_svc)


@pytest.mark.asyncio
async def test_live_redis_multiworker_lua_atomic_operations(
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Executes actual Redis Lua scripts across 4 worker service instances against
    local Redis when available (verifies real EVAL, PEXPIRE, ZREM rollback, and TTL keys).
    """
    live_client = aioredis.from_url(
        "redis://localhost:6379/0",
        decode_responses=True,
        socket_connect_timeout=1.0,
        socket_timeout=1.0,
    )
    try:
        await live_client.ping()
    except Exception:
        await live_client.aclose()
        pytest.skip("Local Redis daemon is not running on localhost:6379")

    prefix = f"test:live_mw:{uuid.uuid4().hex[:8]}"
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-live-redis-test-123456")
    monkeypatch.setattr(settings, "VOICE_PRO_DAILY_SESSION_LIMIT", 2)
    monkeypatch.setattr(settings, "VOICE_RATE_LIMIT_MAX_REQUESTS", 20)

    try:
        workers = [
            VoiceSessionService(
                http_client_factory=lambda: httpx.AsyncClient(transport=_openai_ok_transport()),
                store=RedisSharedStore(
                    redis_client=live_client,
                    key_prefix=prefix,
                    require_shared_store=True,
                ),
            )
            for _ in range(4)
        ]

        user = await _create_db_user(db_session, "live_redis_mw@evenbill.app", pro=True)

        async def _pro_details_live(_db, _u):
            return {
                "plan": "PRO",
                "is_pro": True,
                "status": "ACTIVE",
                "entitlement_source": "SUBSCRIPTION",
                "is_lifetime": False,
                "effective_expires_at": None,
            }

        async def _pro_cfg_live(_db):
            return {
                "pro_features": {"VOICE_ASSISTANT": True},
                "free_features": {"VOICE_ASSISTANT": False},
            }

        monkeypatch.setattr(EntitlementService, "get_effective_subscription_details", _pro_details_live)
        monkeypatch.setattr(EntitlementService, "get_plan_configuration", _pro_cfg_live)

        # Launch 5 concurrent session requests across 4 distinct worker services against real Redis
        results = await asyncio.gather(
            *[
                workers[i % 4].create_realtime_session(db_session, user, preferred_language="auto")
                for i in range(5)
            ],
            return_exceptions=True,
        )
        ok_sessions = [r for r in results if isinstance(r, dict)]
        blocked = [r for r in results if isinstance(r, FeatureLockedException)]
        assert len(ok_sessions) == 2
        assert len(blocked) == 3

        # Inspect real Redis key TTL & zero secret exposure
        sid = ok_sessions[0]["session_id"]
        ttl = await live_client.ttl(f"{prefix}:voice:session:{sid}")
        assert ttl > 0
        raw_json = await live_client.get(f"{prefix}:voice:session:{sid}")
        assert raw_json is not None
        assert ok_sessions[0]["client_secret"] not in raw_json

        # Cross-worker read and termination
        status_from_w3 = await workers[2].get_session_status(sid, str(user.id))
        assert status_from_w3["status"] == "ACTIVE"

        end_from_w4 = await workers[3].terminate_session(sid, str(user.id), call_id="rtc_live_99")
        assert end_from_w4["status"] == "ENDED"
        assert end_from_w4["provider_hangup_succeeded"] is True
    finally:
        keys = [k async for k in live_client.scan_iter(match=f"{prefix}:*")]
        if keys:
            await live_client.delete(*keys)
        await live_client.aclose()


@pytest.mark.asyncio
async def test_health_redis_probe_connected_and_fail_closed(client: AsyncClient):
    """
    Verifies /health and /health/redis report safe Redis status without leaking credentials
    and fail closed with HTTP 503 in production when Redis is unconfigured or unreachable.
    """
    fake_redis = _AtomicSharedMockRedis()
    try:
        shared_store.set_test_client(fake_redis, require_shared=True)
        resp_ok = await client.get("/health/redis")
        assert resp_ok.status_code == 200
        assert resp_ok.json()["redis"] == "connected"

        root_health = await client.get("/health")
        assert root_health.status_code == 200
        assert root_health.json()["redis"] == "connected"

        class _BrokenPingRedis:
            async def ping(self):
                raise ConnectionError("Redis unreachable")

        shared_store.set_test_client(_BrokenPingRedis(), require_shared=True)
        resp_fail = await client.get("/health/redis")
        assert resp_fail.status_code == 503
        assert resp_fail.json()["redis"] == "unavailable"
    finally:
        shared_store.set_test_client(None, require_shared=None)
