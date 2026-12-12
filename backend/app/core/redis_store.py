"""
EvenBill Shared Redis State Infrastructure (Multi-Worker Safe)

Provides worker-safe, atomic Redis storage for:
1. Sliding-window rate limiting
2. Ephemeral Phase 1 voice session metadata (zero secrets, zero audio, zero transcripts)
3. Atomic rolling 24-hour voice quota reservations & failure rollbacks

Fail-safe guarantees:
- In production/staging (or when explicitly required), Redis unavailability or
  localhost-only configuration raises SharedStoreUnavailableError (HTTP 503) and
  NEVER silently falls back to process-local memory.
- In local development / CI test environments without a local Redis server, an
  explicit dev-only in-memory store may be used when REDIS_REQUIRED is false.
"""

from collections import defaultdict
from datetime import datetime, timezone
import json
import math
import os
import time
from typing import Any, Dict, Iterable, List, Optional, Tuple
from urllib.parse import urlparse
import uuid

import redis.asyncio as aioredis
from redis.exceptions import RedisError

from app.core.config import settings
from app.core.logging import logger


class SharedStoreUnavailableError(RuntimeError):
    """Raised when required shared Redis coordination store is unreachable or misconfigured."""


_RATE_LIMIT_LUA = """
local key = KEYS[1]
local now_ms = tonumber(ARGV[1])
local window_ms = tonumber(ARGV[2])
local max_req = tonumber(ARGV[3])
local member = ARGV[4]

local cutoff = now_ms - window_ms
redis.call('ZREMRANGEBYSCORE', key, '-inf', cutoff)
local count = redis.call('ZCARD', key)

if count >= max_req then
    local oldest = redis.call('ZRANGE', key, 0, 0, 'WITHSCORES')
    local retry_after = 1
    if oldest[2] then
        local rem_ms = window_ms - (now_ms - tonumber(oldest[2]))
        retry_after = math.max(1, math.ceil(rem_ms / 1000))
    end
    return {0, retry_after}
end

redis.call('ZADD', key, now_ms, member)
redis.call('PEXPIRE', key, window_ms)
return {1, 0}
"""

_QUOTA_RESERVE_LUA = """
local key = KEYS[1]
local now_ms = tonumber(ARGV[1])
local window_ms = tonumber(ARGV[2])
local limit = tonumber(ARGV[3])
local member = ARGV[4]

local cutoff = now_ms - window_ms
redis.call('ZREMRANGEBYSCORE', key, '-inf', cutoff)
local used = redis.call('ZCARD', key)
local oldest = redis.call('ZRANGE', key, 0, 0, 'WITHSCORES')
local oldest_ms = oldest[2] and tonumber(oldest[2]) or 0

if limit >= 0 and used >= limit then
    return {0, used, oldest_ms}
end

redis.call('ZADD', key, now_ms, member)
redis.call('PEXPIRE', key, window_ms)
if oldest_ms == 0 then
    oldest_ms = now_ms
end
return {1, used + 1, oldest_ms}
"""

_TERMINATE_SESSION_LUA = """
local key = KEYS[1]
local expected_user_id = ARGV[1]
local now_iso = ARGV[2]
local now_epoch = tonumber(ARGV[3])
local keep_seconds = tonumber(ARGV[4])

local raw = redis.call('GET', key)
if not raw then
    return {'NOT_FOUND', ''}
end

local sess = cjson.decode(raw)
if sess['user_id'] ~= expected_user_id then
    return {'NOT_FOUND', ''}
end

local exp_epoch = tonumber(sess['expires_at_epoch'] or 0)
if sess['status'] == 'EXPIRED' or now_epoch >= exp_epoch then
    sess['status'] = 'EXPIRED'
    if not sess['ended_at'] or sess['ended_at'] == cjson.null then
        sess['ended_at'] = sess['expires_at']
    end
else
    sess['status'] = 'ENDED'
    sess['ended_at'] = now_iso
end

local updated = cjson.encode(sess)
local ttl = redis.call('TTL', key)
local next_ttl = math.max(keep_seconds, ttl)
redis.call('SET', key, updated, 'EX', next_ttl)
return {'OK', updated}
"""


def normalize_redis_url(raw_url: Optional[str]) -> str:
    """Strips quotes/whitespace and maps Valkey schemes to Redis-compatible schemes."""
    cleaned = (raw_url or "").strip().strip("'\"")
    if cleaned.startswith("valkeys://"):
        return "rediss://" + cleaned[len("valkeys://"):]
    if cleaned.startswith("valkey://"):
        return "redis://" + cleaned[len("valkey://"):]
    return cleaned


def is_local_or_empty_redis_url(raw_url: Optional[str]) -> bool:
    """Returns True if URL is absent or targets loopback (unsafe across Render instances/workers)."""
    cleaned = normalize_redis_url(raw_url)
    if not cleaned:
        return True
    parsed = urlparse(cleaned)
    host = (parsed.hostname or "").lower()
    return host in {"", "localhost", "127.0.0.1", "::1"}


class DevInMemorySharedBackend:
    """
    Explicit development/test-only fallback when Redis is absent on localhost.
    Never permitted in production or staging environments.
    """

    def __init__(self) -> None:
        self._rate_windows: Dict[str, List[Tuple[str, int]]] = defaultdict(list)
        self._quotas: Dict[str, List[Tuple[str, int]]] = defaultdict(list)
        self._sessions: Dict[str, Tuple[str, float]] = {}
        self._drafts: Dict[str, Tuple[str, float]] = {}
        self._cache_versions: Dict[str, int] = defaultdict(int)
        self._cache_entries: Dict[str, Tuple[str, float]] = {}

    def reset(self) -> None:
        self._rate_windows.clear()
        self._quotas.clear()
        self._sessions.clear()
        self._drafts.clear()
        self._cache_versions.clear()
        self._cache_entries.clear()

    def reset_rate_limits(self) -> None:
        self._rate_windows.clear()

    def check_rate_limit(
        self,
        key: str,
        max_requests: int,
        window_seconds: int,
        now_ms: Optional[int] = None,
    ) -> Tuple[bool, int]:
        ts_ms = now_ms if now_ms is not None else int(time.time() * 1000)
        window_ms = max(1, int(window_seconds)) * 1000
        cutoff = ts_ms - window_ms

        entries = [(m, s) for m, s in self._rate_windows[key] if s > cutoff]
        self._rate_windows[key] = entries

        if len(entries) >= max_requests:
            oldest_ms = entries[0][1]
            rem_ms = window_ms - (ts_ms - oldest_ms)
            return False, max(1, math.ceil(rem_ms / 1000))

        entries.append((f"{ts_ms}:{uuid.uuid4().hex[:8]}", ts_ms))
        return True, 0

    def reserve_daily_quota(
        self,
        key: str,
        limit: int,
        window_seconds: int,
        now_ms: Optional[int] = None,
    ) -> Tuple[bool, int, int, str]:
        ts_ms = now_ms if now_ms is not None else int(time.time() * 1000)
        window_ms = max(1, int(window_seconds)) * 1000
        cutoff = ts_ms - window_ms

        entries = [(m, s) for m, s in self._quotas[key] if s > cutoff]
        self._quotas[key] = entries
        used = len(entries)
        oldest_ms = entries[0][1] if entries else 0

        if limit >= 0 and used >= limit:
            return False, used, oldest_ms, ""

        member = f"{ts_ms}:{uuid.uuid4().hex}"
        entries.append((member, ts_ms))
        return True, used + 1, (oldest_ms or ts_ms), member

    def release_daily_quota(self, key: str, member: str) -> None:
        if not member:
            return
        self._quotas[key] = [(m, s) for m, s in self._quotas[key] if m != member]

    def save_session(self, key: str, payload_json: str, ttl_seconds: int) -> None:
        self._sessions[key] = (payload_json, time.time() + max(1, ttl_seconds))

    def get_session(self, key: str) -> Optional[str]:
        item = self._sessions.get(key)
        if not item:
            return None
        payload_json, expires_at = item
        if time.time() >= expires_at:
            self._sessions.pop(key, None)
            return None
        return payload_json

    def terminate_session(
        self,
        key: str,
        user_id: str,
        now_iso: str,
        now_epoch: float,
        keep_seconds: int = 300,
    ) -> Optional[Dict[str, Any]]:
        raw = self.get_session(key)
        if not raw:
            return None
        sess = json.loads(raw)
        if sess.get("user_id") != user_id:
            return None

        exp_epoch = float(sess.get("expires_at_epoch") or 0)
        if sess.get("status") == "EXPIRED" or now_epoch >= exp_epoch:
            sess["status"] = "EXPIRED"
            if not sess.get("ended_at"):
                sess["ended_at"] = sess.get("expires_at")
        else:
            sess["status"] = "ENDED"
            sess["ended_at"] = now_iso

        updated = json.dumps(sess)
        existing_exp = self._sessions[key][1] if key in self._sessions else time.time()
        next_exp = max(existing_exp, time.time() + keep_seconds)
        self._sessions[key] = (updated, next_exp)
        return sess

    def save_draft(self, key: str, payload_json: str, ttl_seconds: int) -> None:
        self._drafts[key] = (payload_json, time.time() + max(1, ttl_seconds))

    def get_draft(self, key: str) -> Optional[str]:
        item = self._drafts.get(key)
        if not item:
            return None
        payload_json, expires_at = item
        if time.time() >= expires_at:
            self._drafts.pop(key, None)
            return None
        return payload_json

    def delete_draft(self, key: str) -> None:
        self._drafts.pop(key, None)


class RedisSharedStore:
    """
    Production multi-worker shared store backed by Redis atomic scripts and TTL keys.
    Zero raw audio, zero transcripts, and zero provider secrets are ever persisted.
    """

    def __init__(
        self,
        redis_client: Optional[Any] = None,
        redis_url: Optional[str] = None,
        key_prefix: Optional[str] = None,
        require_shared_store: Optional[bool] = None,
    ) -> None:
        self._injected_client = redis_client
        self._redis_url_override = redis_url
        self._key_prefix_override = key_prefix
        self._require_shared_override = require_shared_store
        self._pool_client: Optional[Any] = None
        self._pool_url: Optional[str] = None
        self._dev_fallback = DevInMemorySharedBackend()
        self._warned_dev_fallback = False

    def _prefix(self) -> str:
        raw = self._key_prefix_override or getattr(settings, "REDIS_KEY_PREFIX", "evenbill")
        return (raw or "evenbill").strip(":")

    def _key(self, *parts: str) -> str:
        return ":".join([self._prefix(), *parts])

    def is_production_like(self) -> bool:
        if self._require_shared_override is not None:
            return self._require_shared_override
        env = getattr(settings, "ENVIRONMENT", "development").lower()
        return env in ("production", "staging") or bool(
            getattr(settings, "REDIS_REQUIRED", False)
        )

    def _should_use_dev_store_by_default(self) -> bool:
        """
        During pytest runs without an explicit Redis client/URL override, keep isolated
        in-process dev state so parallel/sequential unit tests remain fast and independent
        of local developer daemons. Multi-worker & live-Redis tests inject explicit clients.
        """
        if self._injected_client is not None:
            return False
        if self.is_production_like():
            return False
        if self._redis_url_override is not None:
            return False
        return "PYTEST_CURRENT_TEST" in os.environ

    def _effective_redis_url(self) -> str:
        raw = self._redis_url_override if self._redis_url_override is not None else settings.REDIS_URL
        return normalize_redis_url(raw)

    def _get_redis_client(self) -> Any:
        if self._injected_client is not None:
            return self._injected_client

        url = self._effective_redis_url()
        if self.is_production_like() and is_local_or_empty_redis_url(url):
            raise SharedStoreUnavailableError(
                "Shared Redis store URL is missing or points to localhost in production/staging."
            )
        if not url:
            raise SharedStoreUnavailableError("Shared Redis store URL is empty.")

        if self._pool_client is not None and self._pool_url == url:
            return self._pool_client

        per_worker_conns = max(2, int(getattr(settings, "REDIS_MAX_CONNECTIONS", 8)))
        connect_timeout = float(getattr(settings, "REDIS_CONNECT_TIMEOUT_SECONDS", 2.0))
        socket_timeout = float(getattr(settings, "REDIS_SOCKET_TIMEOUT_SECONDS", 2.0))

        self._pool_url = url
        self._pool_client = aioredis.from_url(
            url,
            decode_responses=True,
            max_connections=per_worker_conns,
            socket_connect_timeout=connect_timeout,
            socket_timeout=socket_timeout,
            health_check_interval=30,
        )
        return self._pool_client

    def _handle_redis_failure(self, exc: Exception, strict: bool, operation: str) -> None:
        if strict or self.is_production_like():
            logger.error(
                f"Shared Redis store unavailable during {operation}: {type(exc).__name__}"
            )
            raise SharedStoreUnavailableError(
                "Shared coordination store temporarily unavailable."
            ) from exc

        if not self._warned_dev_fallback:
            self._warned_dev_fallback = True
            logger.warning(
                f"Redis unavailable in non-production environment ({type(exc).__name__}); "
                "using development in-memory store."
            )

    def reset_dev_state(self) -> None:
        """Resets development/test-only state synchronously for unit test isolation."""
        self._dev_fallback.reset()

    def reset_rate_limits_dev_state(self) -> None:
        """Resets only development/test-only rate-limit windows without clearing quotas or sessions."""
        self._dev_fallback.reset_rate_limits()

    def set_test_client(self, client: Optional[Any], require_shared: Optional[bool] = None) -> None:
        """Overrides backend client cleanly for testing without touching production state."""
        self._injected_client = client
        self._require_shared_override = require_shared
        self._dev_fallback.reset()

    async def close(self) -> None:
        if self._pool_client is not None:
            try:
                await self._pool_client.aclose()
            except Exception:
                pass
            self._pool_client = None
            self._pool_url = None

    async def ping_status(self) -> str:
        """
        Safely probes shared Redis connectivity without exposing connection strings or credentials.
        Returns one of: 'connected', 'dev_in_memory', 'unconfigured', 'unavailable'.
        """
        if self._should_use_dev_store_by_default():
            return "dev_in_memory"
        if self._injected_client is None and self.is_production_like():
            url = self._effective_redis_url()
            if is_local_or_empty_redis_url(url):
                return "unconfigured"
        try:
            client = self._get_redis_client()
            pong = await client.ping()
            return "connected" if pong else "unavailable"
        except SharedStoreUnavailableError:
            return "unconfigured" if self.is_production_like() else "dev_in_memory"
        except (RedisError, OSError, TimeoutError, Exception):
            return "unavailable" if self.is_production_like() else "dev_in_memory"

    async def check_rate_limit(
        self,
        scope: str,
        identifier: str,
        max_requests: int,
        window_seconds: int,
        strict: bool = False,
    ) -> Tuple[bool, int]:
        full_key = self._key("ratelimit", scope, identifier)
        if self._should_use_dev_store_by_default():
            return self._dev_fallback.check_rate_limit(full_key, max_requests, window_seconds)

        now_ms = int(time.time() * 1000)
        window_ms = max(1, int(window_seconds)) * 1000
        member = f"{now_ms}:{uuid.uuid4().hex[:8]}"

        try:
            client = self._get_redis_client()
            res = await client.eval(
                _RATE_LIMIT_LUA,
                1,
                full_key,
                str(now_ms),
                str(window_ms),
                str(int(max_requests)),
                member,
            )
            allowed = int(res[0]) == 1
            retry_after = int(res[1]) if not allowed else 0
            return allowed, retry_after
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            self._handle_redis_failure(exc, strict=strict, operation="rate_limit")
            return self._dev_fallback.check_rate_limit(
                full_key, max_requests, window_seconds, now_ms=now_ms
            )

    async def reserve_daily_quota(
        self,
        user_id: str,
        limit: int,
        window_seconds: int = 86400,
    ) -> Tuple[bool, int, Optional[datetime], int, str]:
        full_key = self._key("voice", "quota", str(user_id))
        now_ms = int(time.time() * 1000)
        window_ms = max(1, int(window_seconds)) * 1000

        if self._should_use_dev_store_by_default():
            ok, used, oldest_ms, member = self._dev_fallback.reserve_daily_quota(
                full_key, limit, window_seconds, now_ms=now_ms
            )
        else:
            member_candidate = f"{now_ms}:{uuid.uuid4().hex}"
            try:
                client = self._get_redis_client()
                res = await client.eval(
                    _QUOTA_RESERVE_LUA,
                    1,
                    full_key,
                    str(now_ms),
                    str(window_ms),
                    str(int(limit)),
                    member_candidate,
                )
                ok = int(res[0]) == 1
                used = int(res[1])
                oldest_ms = int(res[2])
                member = member_candidate if ok else ""
            except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
                self._handle_redis_failure(
                    exc, strict=self.is_production_like(), operation="quota_reserve"
                )
                ok, used, oldest_ms, member = self._dev_fallback.reserve_daily_quota(
                    full_key, limit, window_seconds, now_ms=now_ms
                )

        if oldest_ms <= 0:
            return ok, used, None, 0, member

        resets_at_sec = (oldest_ms + window_ms) / 1000.0
        resets_at = datetime.fromtimestamp(resets_at_sec, tz=timezone.utc)
        resets_in = max(0, int(resets_at_sec - (now_ms / 1000.0)))
        return ok, used, resets_at, resets_in, member

    async def release_daily_quota(self, user_id: str, member: str) -> None:
        if not member:
            return
        full_key = self._key("voice", "quota", str(user_id))
        if self._should_use_dev_store_by_default():
            self._dev_fallback.release_daily_quota(full_key, member)
            return
        try:
            client = self._get_redis_client()
            await client.zrem(full_key, member)
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            # Rollback runs only after an upstream failure; log safely and avoid masking upstream HTTP status.
            if self.is_production_like():
                logger.warning(f"Failed releasing voice quota reservation cleanly: {type(exc).__name__}")
            else:
                self._dev_fallback.release_daily_quota(full_key, member)

    async def save_voice_session(
        self,
        session_payload: Dict[str, Any],
        ttl_seconds: int,
    ) -> None:
        session_id = str(session_payload["session_id"])
        full_key = self._key("voice", "session", session_id)
        keep_seconds = max(60, int(ttl_seconds) + 300)
        encoded = json.dumps(session_payload, separators=(",", ":"))

        if self._should_use_dev_store_by_default():
            self._dev_fallback.save_session(full_key, encoded, keep_seconds)
            return

        try:
            client = self._get_redis_client()
            await client.set(full_key, encoded, ex=keep_seconds)
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            self._handle_redis_failure(
                exc, strict=self.is_production_like(), operation="save_voice_session"
            )
            self._dev_fallback.save_session(full_key, encoded, keep_seconds)

    async def get_voice_session(self, session_id: str) -> Optional[Dict[str, Any]]:
        full_key = self._key("voice", "session", str(session_id))
        if self._should_use_dev_store_by_default():
            raw = self._dev_fallback.get_session(full_key)
        else:
            try:
                client = self._get_redis_client()
                raw = await client.get(full_key)
            except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
                self._handle_redis_failure(
                    exc, strict=self.is_production_like(), operation="get_voice_session"
                )
                raw = self._dev_fallback.get_session(full_key)

        if not raw:
            return None
        return json.loads(raw)

    async def terminate_voice_session(
        self,
        session_id: str,
        user_id: str,
        now_iso: str,
        now_epoch: float,
        keep_seconds: int = 300,
    ) -> Optional[Dict[str, Any]]:
        full_key = self._key("voice", "session", str(session_id))
        if self._should_use_dev_store_by_default():
            return self._dev_fallback.terminate_session(
                full_key, str(user_id), now_iso, now_epoch, keep_seconds=keep_seconds
            )

        try:
            client = self._get_redis_client()
            res = await client.eval(
                _TERMINATE_SESSION_LUA,
                1,
                full_key,
                str(user_id),
                now_iso,
                str(now_epoch),
                str(int(keep_seconds)),
            )
            status_tag = res[0] if res else "NOT_FOUND"
            if status_tag != "OK" or not res[1]:
                return None
            return json.loads(res[1])
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            self._handle_redis_failure(
                exc, strict=self.is_production_like(), operation="terminate_voice_session"
            )
            return self._dev_fallback.terminate_session(
                full_key, str(user_id), now_iso, now_epoch, keep_seconds=keep_seconds
            )

    async def save_voice_draft(
        self,
        session_id: str,
        draft_json: str,
        ttl_seconds: int,
    ) -> None:
        full_key = self._key("voice", "draft", str(session_id))
        keep_seconds = max(60, int(ttl_seconds))
        if self._should_use_dev_store_by_default():
            self._dev_fallback.save_draft(full_key, draft_json, keep_seconds)
            return

        try:
            client = self._get_redis_client()
            await client.set(full_key, draft_json, ex=keep_seconds)
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            self._handle_redis_failure(
                exc, strict=self.is_production_like(), operation="save_voice_draft"
            )
            self._dev_fallback.save_draft(full_key, draft_json, keep_seconds)

    async def get_voice_draft(self, session_id: str) -> Optional[str]:
        full_key = self._key("voice", "draft", str(session_id))
        if self._should_use_dev_store_by_default():
            return self._dev_fallback.get_draft(full_key)

        try:
            client = self._get_redis_client()
            return await client.get(full_key)
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            self._handle_redis_failure(
                exc, strict=self.is_production_like(), operation="get_voice_draft"
            )
            return self._dev_fallback.get_draft(full_key)

    async def delete_voice_draft(self, session_id: str) -> None:
        full_key = self._key("voice", "draft", str(session_id))
        if self._should_use_dev_store_by_default():
            self._dev_fallback.delete_draft(full_key)
            return

        try:
            client = self._get_redis_client()
            await client.delete(full_key)
        except (RedisError, OSError, TimeoutError, SharedStoreUnavailableError) as exc:
            self._handle_redis_failure(
                exc, strict=self.is_production_like(), operation="delete_voice_draft"
            )
            self._dev_fallback.delete_draft(full_key)

    async def get_cache_version(self, namespace: str, user_id: str) -> str:
        """Reads a user-scoped monotonic cache version without failing API reads on cache errors."""
        ver_key = self._key("cv", namespace, str(user_id))
        if self._should_use_dev_store_by_default():
            return str(self._dev_fallback._cache_versions.get(ver_key, 0))
        try:
            client = self._get_redis_client()
            raw = await client.get(ver_key)
            return str(int(raw)) if raw is not None else "0"
        except Exception as exc:
            logger.warning("cache_version_read_fallback op=%s error=%s", namespace, exc)
            return "0"

    async def get_versioned_json(
        self,
        namespace: str,
        user_id: str,
        subkey: str,
    ) -> Tuple[str, Optional[str]]:
        """
        Returns `(current_version, cached_json_or_none)` strictly isolated to `[user_id]`.
        Fails open to `(ver, None)` so transient Redis errors never break endpoints.
        """
        ver_key = self._key("cv", namespace, str(user_id))
        if self._should_use_dev_store_by_default():
            ver = str(self._dev_fallback._cache_versions.get(ver_key, 0))
            entry_key = self._key("c", namespace, str(user_id), f"v{ver}", subkey)
            item = self._dev_fallback._cache_entries.get(entry_key)
            if not item:
                return ver, None
            payload_json, exp = item
            if time.time() >= exp:
                self._dev_fallback._cache_entries.pop(entry_key, None)
                return ver, None
            return ver, payload_json
        try:
            client = self._get_redis_client()
            raw_ver = await client.get(ver_key)
            ver = str(int(raw_ver)) if raw_ver is not None else "0"
            entry_key = self._key("c", namespace, str(user_id), f"v{ver}", subkey)
            raw_payload = await client.get(entry_key)
            return ver, raw_payload
        except Exception as exc:
            logger.warning("cache_read_fallback op=%s error=%s", namespace, exc)
            return "0", None

    async def set_versioned_json(
        self,
        namespace: str,
        user_id: str,
        version: str,
        subkey: str,
        payload_json: str,
        ttl_seconds: int = 30,
    ) -> None:
        """Stores a cached payload under exact `[version]` captured before the DB read."""
        entry_key = self._key("c", namespace, str(user_id), f"v{version}", subkey)
        ttl = max(5, int(ttl_seconds))
        if self._should_use_dev_store_by_default():
            self._dev_fallback._cache_entries[entry_key] = (payload_json, time.time() + ttl)
            return
        try:
            client = self._get_redis_client()
            await client.set(entry_key, payload_json, ex=ttl)
        except Exception as exc:
            logger.warning("cache_write_fallback op=%s error=%s", namespace, exc)

    async def bump_cache_version(
        self,
        namespace: str,
        user_ids: Iterable[Optional[str]],
    ) -> None:
        """Atomically invalidates cached views for affected users after DB writes."""
        clean_ids = sorted({str(uid).strip() for uid in user_ids if uid and str(uid).strip()})
        if not clean_ids:
            return
        if self._should_use_dev_store_by_default():
            for uid in clean_ids:
                ver_key = self._key("cv", namespace, uid)
                self._dev_fallback._cache_versions[ver_key] += 1
            return
        try:
            client = self._get_redis_client()
            async with client.pipeline(transaction=False) as pipe:
                for uid in clean_ids:
                    ver_key = self._key("cv", namespace, uid)
                    pipe.incr(ver_key)
                    pipe.expire(ver_key, 86400)
                await pipe.execute()
        except Exception as exc:
            logger.warning("cache_invalidate_fallback op=%s error=%s", namespace, exc)


shared_store = RedisSharedStore()
