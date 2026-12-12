"""Unit tests for Priority 2 Render/Docker startup and safe migration tooling."""

from __future__ import annotations

from pathlib import Path
from unittest.mock import AsyncMock, patch

import pytest

from scripts import run_migrations as rm

BACKEND_ROOT = Path(__file__).resolve().parents[2]
REPO_ROOT = BACKEND_ROOT.parent


def test_advisory_lock_eligibility():
    assert rm._is_direct_postgres_for_advisory_lock(
        "postgresql://user:pass@db.example.com:5432/postgres?sslmode=require"
    )
    assert not rm._is_direct_postgres_for_advisory_lock(
        "postgresql://user:pass@pooler.example.com:6543/postgres?sslmode=require"
    )
    assert not rm._is_direct_postgres_for_advisory_lock(
        "postgresql://user:pass@pooler.example.com:5432/postgres?pgbouncer=true"
    )
    assert not rm._is_direct_postgres_for_advisory_lock("sqlite+aiosqlite:///:memory:")


@pytest.mark.asyncio
async def test_run_migrations_verify_and_idempotency():
    with (
        patch.object(rm, "inspect_migration_state", new=AsyncMock(return_value=("0010", ("0010",)))),
        patch.object(rm, "_run_alembic_upgrade_subprocess", new=AsyncMock()) as run_proc,
    ):
        rc = await rm.run_migrations(verify_only=False, database_url="postgresql://u:p@host:5432/db")
        assert rc == 0
        run_proc.assert_not_awaited()

    with (
        patch.object(rm, "inspect_migration_state", new=AsyncMock(return_value=("0009", ("0010",)))),
        patch.object(rm, "_run_alembic_upgrade_subprocess", new=AsyncMock()) as run_proc,
    ):
        rc = await rm.run_migrations(verify_only=True, database_url="postgresql://u:p@host:5432/db")
        assert rc == 2
        run_proc.assert_not_awaited()


@pytest.mark.asyncio
async def test_run_migrations_acquires_advisory_lock_on_direct_postgres():
    executed_sql: list[str] = []

    class FakeLockConn:
        async def execute(self, stmt, params=None):
            executed_sql.append(str(stmt))

    class FakeConnCtx:
        async def __aenter__(self):
            return FakeLockConn()

        async def __aexit__(self, exc_type, exc, tb):
            return False

    class FakeLockEngine:
        def connect(self):
            return FakeConnCtx()

        async def dispose(self):
            return None

    inspect_calls = AsyncMock(
        side_effect=[
            ("0009", ("0010",)),
            ("0009", ("0010",)),
            ("0010", ("0010",)),
        ]
    )

    with (
        patch.object(rm, "inspect_migration_state", new=inspect_calls),
        patch.object(rm, "create_async_engine", return_value=FakeLockEngine()),
        patch.object(rm, "_run_alembic_upgrade_subprocess", new=AsyncMock(return_value=0)) as run_proc,
    ):
        rc = await rm.run_migrations(verify_only=False, database_url="postgresql://u:p@host:5432/db")

    assert rc == 0
    run_proc.assert_awaited_once()
    assert any("pg_advisory_lock" in sql for sql in executed_sql)
    assert any("pg_advisory_unlock" in sql for sql in executed_sql)


def test_docker_and_render_startup_configuration():
    dockerfile = (BACKEND_ROOT / "Dockerfile").read_text()
    start_sh = (BACKEND_ROOT / "scripts" / "start.sh").read_text()
    compose = (BACKEND_ROOT / "docker-compose.prod.yml").read_text()
    render_yaml = (REPO_ROOT / "infrastructure" / "render" / "render.staging.yaml").read_text()
    migrate_workflow = (REPO_ROOT / ".github" / "workflows" / "migrate.yml").read_text()

    assert 'CMD ["sh", "/app/scripts/start.sh"]' in dockerfile
    assert "/api/v1/health/live" in dockerfile
    assert "alembic upgrade head &&" not in dockerfile

    assert 'RUN_MIGRATIONS="${RUN_MIGRATIONS_ON_STARTUP:-false}"' in start_sh
    assert 'WORKERS="${UVICORN_WORKERS:-1}"' in start_sh
    assert "python -m scripts.run_migrations" in start_sh
    assert "--workers \"$WORKERS\"" in start_sh

    assert "RUN_MIGRATIONS_ON_STARTUP=${RUN_MIGRATIONS_ON_STARTUP:-true}" in compose

    assert "healthCheckPath: /api/v1/health/live" in render_yaml
    assert 'key: UVICORN_WORKERS\n        value: "1"' in render_yaml
    assert 'key: RUN_MIGRATIONS_ON_STARTUP\n        value: "false"' in render_yaml

    assert "python -m scripts.run_migrations" in migrate_workflow
    assert "--require-direct-ssl" in migrate_workflow
    assert "--verify-only" in migrate_workflow
    assert "SUPABASE_MIGRATION_DB_URL" in migrate_workflow


@pytest.mark.asyncio
async def test_require_direct_ssl_rejects_pooler_and_non_ssl_without_leaking_secrets(caplog):
    secret_pw = "SuperSecretMigrationPass987!"
    # Reject port 6543 transaction pooler
    assert (
        await rm.run_migrations(
            verify_only=True,
            require_direct_ssl=True,
            database_url=f"postgresql://postgres:{secret_pw}@pooler.example.com:6543/postgres?sslmode=require",
        )
        == 3
    )
    # Reject pgbouncer=true even on port 5432
    assert (
        await rm.run_migrations(
            verify_only=True,
            require_direct_ssl=True,
            database_url=f"postgresql://postgres:{secret_pw}@pooler.example.com:5432/postgres?pgbouncer=true&sslmode=require",
        )
        == 3
    )
    # Reject missing or disabled SSL
    assert (
        await rm.run_migrations(
            verify_only=True,
            require_direct_ssl=True,
            database_url=f"postgresql://postgres:{secret_pw}@db.example.com:5432/postgres",
        )
        == 3
    )
    assert (
        await rm.run_migrations(
            verify_only=True,
            require_direct_ssl=True,
            database_url=f"postgresql://postgres:{secret_pw}@db.example.com:5432/postgres?sslmode=disable",
        )
        == 3
    )
    # Accept port 5432 + sslmode=require cleanly
    rm.validate_direct_ssl_migration_url(
        f"postgresql://postgres:{secret_pw}@aws-0-ap-south-1.pooler.supabase.com:5432/postgres?sslmode=require"
    )
    assert secret_pw not in caplog.text
    # Assert ci.yml enforces non-fatal-infos (still fails on warnings and errors)
    ci_workflow = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text()
    assert "flutter analyze --no-fatal-infos" in ci_workflow
