"""
EvenBill Database Engine and Session Management
Configured for asynchronous SQLAlchemy 2.0 with connection pooling.
"""

from typing import AsyncGenerator
from sqlalchemy.ext.asyncio import create_async_engine, async_sessionmaker, AsyncSession
from sqlalchemy.orm import DeclarativeBase
from app.core.config import settings
from app.db.types import UID_TYPE
from app.db.url_utils import prepare_async_database_config

# Engine setup (sanitizes libpq/Supabase query parameters for asyncpg compatibility)
_db_url, _db_connect_args, _db_engine_kwargs = prepare_async_database_config(
    settings.DATABASE_URL,
    is_alembic=False,
    pool_size=settings.DB_POOL_SIZE,
    max_overflow=settings.DB_MAX_OVERFLOW,
)
engine = create_async_engine(
    _db_url,
    echo=False,
    future=True,
    connect_args=_db_connect_args,
    **_db_engine_kwargs,
)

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
        try:
            yield session
        except Exception:
            await session.rollback()
            raise
        finally:
            await session.close()
