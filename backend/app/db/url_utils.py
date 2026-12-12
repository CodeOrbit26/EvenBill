"""
Database URL & asyncpg Connection Normalization Utilities
Translates standard libpq/Supabase/Render PostgreSQL URLs and query parameters
into SQLAlchemy asyncpg-compatible URLs and engine connect_args.
"""

from __future__ import annotations

import os
import ssl
from typing import Any, Dict, Tuple
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

# Libpq / ORM-specific query parameters that asyncpg.connect() rejects as kwargs.
_UNSUPPORTED_ASYNCPG_QUERY_PARAMS = {
    "sslmode",
    "ssl",
    "sslrootcert",
    "sslcert",
    "sslkey",
    "sslcrl",
    "pgbouncer",
    "channel_binding",
    "target_session_attrs",
    "connect_timeout",
    "application_name",
    "options",
    "gssencmode",
    "krbsrvname",
    "supa",
    "statement_cache_size",
    "prepared_statement_cache_size",
}


def _build_ssl_context(*, verify_cert: bool, verify_hostname: bool) -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    if not verify_cert:
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
    else:
        ctx.verify_mode = ssl.CERT_REQUIRED
        ctx.check_hostname = verify_hostname
    return ctx


def normalize_async_database_url(raw_url: str) -> str:
    """Normalizes common PostgreSQL URI schemes to postgresql+asyncpg://."""
    cleaned = (raw_url or "").strip().strip('"\'')
    if not cleaned:
        return cleaned
    if cleaned.startswith("postgres://"):
        return "postgresql+asyncpg://" + cleaned[len("postgres://") :]
    if cleaned.startswith("postgresql://"):
        return "postgresql+asyncpg://" + cleaned[len("postgresql://") :]
    if cleaned.startswith("postgresql+") and not cleaned.startswith("postgresql+asyncpg://"):
        # Replace alternate sync/psycopg drivers when running under the asyncpg engine.
        _, rest = cleaned.split("://", 1)
        return f"postgresql+asyncpg://{rest}"
    return cleaned


def prepare_async_database_config(
    raw_url: str,
    *,
    is_alembic: bool = False,
    pool_size: int = 4,
    max_overflow: int = 4,
    pool_pre_ping: bool = True,
    pool_recycle: int = 300,
    pool_timeout: float = 15.0,
) -> Tuple[str, Dict[str, Any], Dict[str, Any]]:
    """
    Returns (sanitized_url, connect_args, engine_kwargs) safe for asyncpg/SQLite.

    Handles:
    - `?sslmode=require|prefer|allow|verify-ca|verify-full|disable`
    - `?ssl=require|true|false`
    - `?pgbouncer=true` and Supabase Transaction Pooler (`:6543`) statement caching
    - `?connect_timeout=...` and `?application_name=...`
    """
    url = normalize_async_database_url(raw_url)
    if not url or "sqlite" in url.lower():
        return url, ({"check_same_thread": False} if "sqlite" in url.lower() else {}), {}

    parts = urlsplit(url)
    query_pairs = parse_qsl(parts.query, keep_blank_values=True)
    params_lower = {k.lower(): v.strip() for k, v in query_pairs}

    connect_args: Dict[str, Any] = {}

    sslmode = params_lower.get("sslmode", "").lower()
    ssl_param = params_lower.get("ssl", "").lower()

    if sslmode == "disable" or ssl_param in ("false", "0", "disable", "no"):
        connect_args["ssl"] = False
    elif sslmode == "verify-full":
        connect_args["ssl"] = _build_ssl_context(verify_cert=True, verify_hostname=True)
    elif sslmode == "verify-ca":
        connect_args["ssl"] = _build_ssl_context(verify_cert=True, verify_hostname=False)
    elif sslmode in ("require", "prefer", "allow") or ssl_param in (
        "true",
        "1",
        "require",
        "yes",
        "prefer",
        "allow",
    ):
        connect_args["ssl"] = _build_ssl_context(verify_cert=False, verify_hostname=False)

    if "connect_timeout" in params_lower:
        try:
            connect_args["timeout"] = float(params_lower["connect_timeout"])
        except ValueError:
            pass

    if "application_name" in params_lower and params_lower["application_name"]:
        connect_args["server_settings"] = {
            "application_name": params_lower["application_name"],
        }

    is_pgbouncer_param = params_lower.get("pgbouncer", "").lower() in ("true", "1", "yes")
    is_supabase_txn_pooler = parts.port == 6543
    if "statement_cache_size" in params_lower:
        try:
            connect_args["statement_cache_size"] = int(params_lower["statement_cache_size"])
        except ValueError:
            pass
    elif "prepared_statement_cache_size" in params_lower:
        try:
            connect_args["statement_cache_size"] = int(
                params_lower["prepared_statement_cache_size"]
            )
        except ValueError:
            pass
    elif is_pgbouncer_param or is_supabase_txn_pooler:
        connect_args["statement_cache_size"] = 0

    filtered_query = [
        (k, v)
        for k, v in query_pairs
        if k.lower() not in _UNSUPPORTED_ASYNCPG_QUERY_PARAMS
    ]
    sanitized_url = urlunsplit(
        (
            parts.scheme,
            parts.netloc,
            parts.path,
            urlencode(filtered_query, doseq=True),
            parts.fragment,
        )
    )

    engine_kwargs: Dict[str, Any] = {}
    if not is_alembic:
        engine_kwargs["pool_pre_ping"] = bool(pool_pre_ping)
        engine_kwargs["pool_recycle"] = max(30, int(pool_recycle))
        engine_kwargs["pool_timeout"] = max(1.0, float(pool_timeout))
        engine_kwargs["pool_size"] = max(1, int(pool_size))
        engine_kwargs["max_overflow"] = max(0, int(max_overflow))

    return sanitized_url, connect_args, engine_kwargs


def calculate_worker_pool_budget(
    *,
    raw_url: str,
    pool_size: int,
    max_overflow: int,
    workers: int | None = None,
) -> Tuple[int, bool]:
    """
    Returns `(max_connections_across_workers, is_supabase_txn_pooler)` so operators can
    verify total PostgreSQL connections stay inside Supabase pooler limits.
    """
    worker_count = workers
    if worker_count is None:
        try:
            worker_count = max(1, int(os.getenv("UVICORN_WORKERS", "1")))
        except ValueError:
            worker_count = 1
    worker_count = max(1, int(worker_count))
    per_worker = max(1, int(pool_size)) + max(0, int(max_overflow))
    parts = urlsplit(normalize_async_database_url(raw_url))
    params_lower = {k.lower(): v.strip().lower() for k, v in parse_qsl(parts.query, keep_blank_values=True)}
    is_txn_pooler = parts.port == 6543 or params_lower.get("pgbouncer") in ("true", "1", "yes")
    return worker_count * per_worker, is_txn_pooler
