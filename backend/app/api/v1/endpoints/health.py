"""
EvenBill Production Health, Readiness & Liveness Probes
Provides Kubernetes/Docker orchestration endpoints for high-availability deployments.
"""

from fastapi import APIRouter, Depends, status
from fastapi.responses import JSONResponse
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession
from app.db.session import get_db
from app.core.config import settings
from app.core.redis_store import shared_store

router = APIRouter(tags=["System & Reliability"])


@router.get("/health")
async def health_check(db: AsyncSession = Depends(get_db)):
    """General service health status (Database & Shared Redis)."""
    db_status = "connected"
    try:
        await db.execute(text("SELECT 1"))
    except Exception as e:
        db_status = f"unhealthy: {str(e)}"

    redis_status = await shared_store.ping_status()

    return {
        "status": "healthy" if db_status == "connected" else "degraded",
        "service": settings.PROJECT_NAME,
        "version": settings.VERSION,
        "database": db_status,
        "redis": redis_status,
    }


@router.get("/health/live")
async def liveness_probe():
    """
    Kubernetes Liveness Probe: returns HTTP 200 if the Python process is alive.
    If this probe fails, the orchestrator restarts the container.
    """
    return {
        "status": "alive",
        "service": settings.PROJECT_NAME,
        "version": settings.VERSION
    }


@router.get("/health/ready")
async def readiness_probe(db: AsyncSession = Depends(get_db)):
    """
    Kubernetes Readiness Probe: checks database connection (and Redis if REDIS_REQUIRED=true).
    If dependencies are unavailable, returns HTTP 503 so traffic is rerouted.
    """
    try:
        await db.execute(text("SELECT 1"))
    except Exception as exc:
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={
                "status": "not_ready",
                "service": settings.PROJECT_NAME,
                "error": f"Database unavailable: {str(exc)}"
            }
        )

    redis_status = await shared_store.ping_status()
    if settings.REDIS_REQUIRED and redis_status not in ("connected", "dev_in_memory"):
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={
                "status": "not_ready",
                "service": settings.PROJECT_NAME,
                "database": "connected",
                "redis": redis_status,
            },
        )

    return {
        "status": "ready",
        "service": settings.PROJECT_NAME,
        "database": "connected",
        "redis": redis_status,
    }


@router.get("/health/redis")
async def redis_health_probe():
    """
    Shared Redis health probe for multi-worker voice sessions, quotas, and rate limiting.
    Fails closed (HTTP 503) when production shared Redis is unconfigured or unreachable.
    """
    redis_status = await shared_store.ping_status()
    if redis_status not in ("connected", "dev_in_memory"):
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={
                "status": "unhealthy",
                "service": settings.PROJECT_NAME,
                "redis": redis_status,
            },
        )
    return {
        "status": "healthy",
        "service": settings.PROJECT_NAME,
        "redis": redis_status,
    }
