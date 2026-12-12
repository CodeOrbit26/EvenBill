"""
EvenBill Database Engine and Session Management
Configured for asynchronous SQLAlchemy 2.0 with connection pooling.
"""

import time
from typing import AsyncGenerator
from sqlalchemy import event
from sqlalchemy.ext.asyncio import AsyncEngine, create_async_engine, async_sessionmaker, AsyncSession
from sqlalchemy.orm import DeclarativeBase
from app.core.config import settings
from app.core.logging import logger, record_timing_db_acquire, record_timing_sql
from app.db.types import UID_TYPE
from app.db.url_utils import calculate_worker_pool_budget, prepare_async_database_config

# Engine setup (sanitizes libpq/Supabase query parameters for asyncpg compatibility)
_db_url, _db_connect_args, _db_engine_kwargs = prepare_async_database_config(
    settings.DATABASE_URL,
    is_alembic=False,
    pool_size=settings.DB_POOL_SIZE,
    max_overflow=settings.DB_MAX_OVERFLOW,
    pool_pre_ping=settings.DB_POOL_PRE_PING,
    pool_recycle=settings.DB_POOL_RECYCLE_SECONDS,
    pool_timeout=settings.DB_POOL_TIMEOUT_SECONDS,
)
_total_pool_budget, _is_txn_pooler = calculate_worker_pool_budget(
    raw_url=settings.DATABASE_URL,
    pool_size=settings.DB_POOL_SIZE,
    max_overflow=settings.DB_MAX_OVERFLOW,
)
if not _is_txn_pooler and _total_pool_budget > 15:
    logger.warning(
        "db_pool_budget_high total_max=%s is_txn_pooler=%s (consider lower UVICORN_WORKERS or port 6543 pooler)",
        _total_pool_budget,
        _is_txn_pooler,
    )
engine = create_async_engine(
    _db_url,
    echo=False,
    future=True,
    connect_args=_db_connect_args,
    **_db_engine_kwargs,
)


def install_engine_timing(target_engine: AsyncEngine) -> None:
    """Attaches lightweight SQL execution timing hooks without logging bind parameters."""
    sync_eng = target_engine.sync_engine
    if getattr(sync_eng, "_evenbill_timing_installed", False):
        return
    setattr(sync_eng, "_evenbill_timing_installed", True)

    @event.listens_for(sync_eng, "before_cursor_execute")
    def _before_cursor_execute(conn, cursor, statement, parameters, context, executemany):
        stack = conn.info.setdefault("_evenbill_sql_ns", [])
        stack.append(time.perf_counter_ns())

    @event.listens_for(sync_eng, "after_cursor_execute")
    def _after_cursor_execute(conn, cursor, statement, parameters, context, executemany):
        stack = conn.info.get("_evenbill_sql_ns")
        if stack:
            start_ns = stack.pop()
            sql_ms = (time.perf_counter_ns() - start_ns) / 1_000_000
            record_timing_sql(sql_ms, statement)


install_engine_timing(engine)

# Async session factory
AsyncSessionLocal = async_sessionmaker(
    bind=engine,
    autocommit=False,
    autoflush=False,
    expire_on_commit=False,
    class_=AsyncSession
)

class Base(DeclarativeBase):
    pass

async def get_db() -> AsyncGenerator[AsyncSession, None]:
    """Dependency that yields an async database session per request."""
    async with AsyncSessionLocal() as session:
        acq_start = time.perf_counter_ns()
        await session.connection()
        record_timing_db_acquire((time.perf_counter_ns() - acq_start) / 1_000_000)
        try:
            yield session
        except Exception:
            await session.rollback()
            raise
        finally:
            await session.close()
