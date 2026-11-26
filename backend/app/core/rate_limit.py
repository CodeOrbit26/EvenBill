"""
EvenBill Rate Limiting Infrastructure
Implements Redis-backed atomic sliding-window rate limiting shared across workers,
with explicit dev-only non-production fallback handled inside SharedStore.
Returns HTTP 429 Too Many Requests with Retry-After header upon violation,
or HTTP 503 when shared Redis store is required (production/staging/strict) and unavailable.
"""

import hashlib
from typing import Optional
from fastapi import Request, HTTPException, status
from app.core.config import settings
from app.core.redis_store import RedisSharedStore, SharedStoreUnavailableError, shared_store


class SlidingWindowRateLimiter:
    def __init__(self, store: Optional[RedisSharedStore] = None):
        self._store = store or shared_store

    async def is_allowed_async(
        self,
        key: str,
        max_requests: int,
        window_seconds: int,
        scope: str = "global",
        strict: bool = False,
        strict_in_production: bool = False,
    ) -> tuple[bool, int]:
        """Evaluates shared sliding-window rate limit atomically."""
        effective_strict = (
            strict
            or bool(getattr(settings, "RATE_LIMIT_FAIL_CLOSED", False))
            or (strict_in_production and self._store.is_production_like())
        )
        try:
            return await self._store.check_rate_limit(
                scope=scope,
                identifier=key,
                max_requests=max_requests,
                window_seconds=window_seconds,
                strict=effective_strict,
            )
        except SharedStoreUnavailableError:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Rate limiting service temporarily unavailable. Please retry shortly.",
            )

    def reset(self):
        """Resets development/test-only rate-limit windows cleanly without wiping session/quota state."""
        self._store.reset_rate_limits_dev_state()


# Global shared limiter instance
limiter = SlidingWindowRateLimiter()


def rate_limit(
    max_requests: int,
    window_seconds: int,
    scope: str = "global",
    key_by: str = "auto",
    strict: bool = False,
    strict_in_production: bool = False,
):
    """
    FastAPI dependency for shared cross-worker rate limiting.
    Uses verified IP or SHA-256 hashed Bearer credential.
    """
    async def dependency(request: Request):
        if not getattr(settings, "RATE_LIMIT_ENABLED", True):
            return

        auth_header = request.headers.get("authorization", "")
        client_ip = request.client.host if request.client else "unknown"

        identifier = client_ip
        if key_by != "ip" and auth_header.startswith("Bearer "):
            identifier = hashlib.sha256(auth_header.encode("utf-8")).hexdigest()[:16]

        allowed, retry_after = await limiter.is_allowed_async(
            key=identifier,
            max_requests=max_requests,
            window_seconds=window_seconds,
            scope=scope,
            strict=strict,
            strict_in_production=strict_in_production,
        )
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Rate limit exceeded. Maximum {max_requests} requests per {window_seconds} seconds permitted for {scope}.",
                headers={"Retry-After": str(retry_after)},
            )

    return dependency
