"""
Safe, idempotent Alembic migration runner for EvenBill.

Intended to run from CI/CD (`.github/workflows/migrate.yml`) or explicitly via
`RUN_MIGRATIONS_ON_STARTUP=true` rather than blocking every Render Free wake-up.
Never logs database URLs, credentials, or secrets.
"""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
import sys
import time
from pathlib import Path
from typing import Tuple
from urllib.parse import parse_qsl, urlsplit

from alembic.config import Config
from alembic.runtime.migration import MigrationContext
from alembic.script import ScriptDirectory
from sqlalchemy import pool, text
from sqlalchemy.ext.asyncio import create_async_engine

BACKEND_ROOT = Path(__file__).resolve().parent.parent
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))

from app.core.config import settings
from app.db.url_utils import prepare_async_database_config

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [migrations] %(levelname)s %(message)s",
)
logger = logging.getLogger("evenbill.migrations")

# Fixed 32-bit-safe advisory lock key dedicated to EvenBill Alembic migrations.
_MIGRATION_ADVISORY_LOCK_KEY = 74829103


def get_alembic_config() -> Config:
    ini_path = BACKEND_ROOT / "alembic.ini"
    cfg = Config(str(ini_path))
    cfg.set_main_option("script_location", str(BACKEND_ROOT / "alembic"))
    return cfg


def _is_direct_postgres_for_advisory_lock(database_url: str) -> bool:
    lower = (database_url or "").lower()
    if "sqlite" in lower or not lower.startswith("postgres"):
        return False
    parts = urlsplit(database_url)
    params = {k.lower(): v.strip().lower() for k, v in parse_qsl(parts.query, keep_blank_values=True)}
    if parts.port == 6543 or params.get("pgbouncer") in ("true", "1", "yes"):
        return False
    return True


def validate_direct_ssl_migration_url(database_url: str) -> None:
    """
    Validates without logging secrets that [database_url] targets a direct/session
    PostgreSQL connection on port 5432 with SSL enforced.
    """
    raw = (database_url or "").strip().strip("'\"")
    lower = raw.lower()
    if not raw or not lower.startswith("postgres") or "sqlite" in lower:
        raise ValueError("Production migration requires a PostgreSQL connection URL.")

    parts = urlsplit(raw)
    if not parts.hostname:
        raise ValueError("Migration PostgreSQL URL is missing a hostname.")

    port = parts.port or 5432
    params = {k.lower(): v.strip().lower() for k, v in parse_qsl(parts.query, keep_blank_values=True)}
    if port != 5432 or params.get("pgbouncer") in ("true", "1", "yes"):
        raise ValueError(
            "Migration requires a direct/session PostgreSQL connection on port 5432 "
            "(port 6543 / pgbouncer transaction poolers do not support migration advisory locks)."
        )

    sslmode = params.get("sslmode", "")
    ssl_flag = params.get("ssl", "")
    ssl_required = sslmode in ("require", "verify-ca", "verify-full") or ssl_flag in (
        "true",
        "1",
        "require",
        "yes",
    )
    ssl_disabled = sslmode in ("disable", "allow", "prefer") or ssl_flag in ("false", "0", "disable", "no")
    if ssl_disabled or not ssl_required:
        raise ValueError(
            "Migration requires TLS/SSL (?sslmode=require, verify-ca, or verify-full)."
        )


async def inspect_migration_state(
    database_url: str | None = None,
) -> Tuple[str | None, Tuple[str, ...]]:
    """Return `(current_revision, alembic_heads)` for the target database."""
    target_url = database_url or settings.DATABASE_URL
    cfg = get_alembic_config()
    heads = tuple(ScriptDirectory.from_config(cfg).get_heads())

    sanitized_url, connect_args, _ = prepare_async_database_config(
        target_url,
        is_alembic=True,
    )
    engine = create_async_engine(
        sanitized_url,
        poolclass=pool.NullPool,
        connect_args=connect_args,
    )
    try:
        async with engine.connect() as conn:
            current_rev = await conn.run_sync(
                lambda sync_conn: MigrationContext.configure(sync_conn).get_current_revision()
            )
    finally:
        await engine.dispose()

    return current_rev, heads


async def _run_alembic_upgrade_subprocess(env: dict[str, str] | None = None) -> int:
    proc = await asyncio.create_subprocess_exec(
        sys.executable,
        "-m",
        "alembic",
        "upgrade",
        "head",
        cwd=str(BACKEND_ROOT),
        env=env,
    )
    return await proc.wait()


async def run_migrations(
    *,
    verify_only: bool = False,
    require_direct_ssl: bool = False,
    database_url: str | None = None,
) -> int:
    started = time.perf_counter()
    target_url = database_url or settings.DATABASE_URL
    if require_direct_ssl:
        try:
            validate_direct_ssl_migration_url(target_url)
        except ValueError as exc:
            logger.error("Migration connection validation failed: %s", exc)
            return 3
    current_rev, heads = await inspect_migration_state(target_url)
    logger.info("Schema state: current=%s heads=%s", current_rev, ",".join(heads) or "none")

    if current_rev and current_rev in heads:
        elapsed_ms = (time.perf_counter() - started) * 1000.0
        logger.info("Database schema is already up to date (elapsed=%.1fms)", elapsed_ms)
        return 0

    if verify_only:
        logger.warning(
            "Pending migrations detected (current=%s, target_heads=%s)",
            current_rev,
            ",".join(heads),
        )
        return 2

    env_override = dict(os.environ)
    if database_url:
        env_override["DATABASE_URL"] = database_url

    use_advisory_lock = _is_direct_postgres_for_advisory_lock(target_url)
    if use_advisory_lock:
        sanitized_url, connect_args, _ = prepare_async_database_config(
            target_url,
            is_alembic=True,
        )
        lock_engine = create_async_engine(
            sanitized_url,
            poolclass=pool.NullPool,
            connect_args=connect_args,
        )
        try:
            async with lock_engine.connect() as lock_conn:
                logger.info("Acquiring PostgreSQL migration advisory lock...")
                await lock_conn.execute(
                    text("SELECT pg_advisory_lock(:key)"),
                    {"key": _MIGRATION_ADVISORY_LOCK_KEY},
                )
                try:
                    # Re-check after lock in case another worker/deploy upgraded while waiting.
                    current_rev, heads = await inspect_migration_state(target_url)
                    if current_rev and current_rev in heads:
                        logger.info("Schema was already upgraded while waiting for lock.")
                        return 0
                    rc = await _run_alembic_upgrade_subprocess(env_override)
                    if rc != 0:
                        logger.error("alembic upgrade head failed with exit code %s", rc)
                        return rc
                finally:
                    await lock_conn.execute(
                        text("SELECT pg_advisory_unlock(:key)"),
                        {"key": _MIGRATION_ADVISORY_LOCK_KEY},
                    )
        finally:
            await lock_engine.dispose()
    else:
        if "postgres" in (target_url or "").lower():
            logger.info("Pooled PostgreSQL connection detected; running alembic upgrade head directly.")
        rc = await _run_alembic_upgrade_subprocess(env_override)
        if rc != 0:
            logger.error("alembic upgrade head failed with exit code %s", rc)
            return rc

    new_rev, new_heads = await inspect_migration_state(target_url)
    elapsed_ms = (time.perf_counter() - started) * 1000.0
    logger.info(
        "Migrations verified: current=%s heads=%s elapsed=%.1fms",
        new_rev,
        ",".join(new_heads),
        elapsed_ms,
    )
    return 0 if new_rev and new_rev in new_heads else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Run or verify EvenBill Alembic migrations.")
    parser.add_argument(
        "--verify-only",
        action="store_true",
        help="Exit 0 if schema matches Alembic head, 2 if migrations are pending.",
    )
    parser.add_argument(
        "--require-direct-ssl",
        action="store_true",
        help="Fail unless DATABASE_URL uses PostgreSQL port 5432 with SSL required.",
    )
    args = parser.parse_args()
    return asyncio.run(
        run_migrations(
            verify_only=args.verify_only,
            require_direct_ssl=args.require_direct_ssl,
        )
    )


if __name__ == "__main__":
    raise SystemExit(main())
