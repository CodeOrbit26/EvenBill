"""
EvenBill In-App Notification & Notification Preference REST Endpoints
"""

from datetime import datetime, timezone
import json
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Body, Depends, HTTPException, Query, status
from sqlalchemy import func, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.config import settings
from app.core.redis_store import shared_store
from app.db.session import get_db
from app.models.notification import Notification
from app.models.user import User
from app.schemas.common import APIResponse
from app.schemas.notification import (
    NotificationListResponse,
    NotificationPreferenceResponse,
    NotificationPreferenceUpdate,
    NotificationResponse,
    NotificationUnreadCountResponse,
    PushDeviceRegisterRequest,
    PushDeviceTokenResponse,
    PushDeviceUnregisterRequest,
    PushStatusResponse,
)
from app.services.notification_service import NotificationService
from app.services.push_service import PushService, serialize_device_token

router = APIRouter(prefix="/notifications", tags=["Notifications"])


def _serialize_notification(n: Notification) -> NotificationResponse:
    meta: Dict[str, Any] = {}
    if n.metadata_json:
        try:
            parsed = json.loads(n.metadata_json)
            if isinstance(parsed, dict):
                meta = parsed
        except Exception:
            meta = {}
    return NotificationResponse(
        id=n.id,
        recipient_user_id=n.recipient_user_id,
        actor_user_id=n.actor_user_id,
        group_id=n.group_id,
        invitation_id=n.invitation_id,
        notification_type=n.notification_type,
        title=n.title,
        body=n.body,
        deep_link=n.deep_link,
        metadata=meta,
        is_read=n.is_read,
        read_at=n.read_at,
        created_at=n.created_at,
    )


@router.get("", response_model=APIResponse[NotificationListResponse], include_in_schema=False)
@router.get("/", response_model=APIResponse[NotificationListResponse])
async def list_notifications(
    unread_only: bool = Query(False, description="Return only unread notifications"),
    limit: int = Query(30, ge=1, le=100),
    offset: int = Query(0, ge=0),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Lists in-app notifications scoped strictly to current_user (pure read-only)."""
    base_filter = [Notification.recipient_user_id == current_user.id]
    unread_stmt = select(func.count()).select_from(Notification).where(
        Notification.recipient_user_id == current_user.id,
        Notification.is_read == False,
    )
    unread_count = int((await db.execute(unread_stmt)).scalar() or 0)

    list_filters = list(base_filter)
    if unread_only:
        list_filters.append(Notification.is_read == False)

    total_stmt = select(func.count()).select_from(Notification).where(*list_filters)
    total_count = int((await db.execute(total_stmt)).scalar() or 0)

    stmt = (
        select(Notification)
        .where(*list_filters)
        .order_by(Notification.created_at.desc())
        .offset(offset)
        .limit(limit)
    )
    rows: List[Notification] = list((await db.execute(stmt)).scalars().all())
    return APIResponse(
        data=NotificationListResponse(
            items=[_serialize_notification(n) for n in rows],
            unread_count=unread_count,
            total_count=total_count,
            has_more=(offset + len(rows)) < total_count,
            push_configured=NotificationService.is_push_configured(),
        )
    )


@router.get("/unread-count", response_model=APIResponse[NotificationUnreadCountResponse])
async def get_unread_notification_count(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Pure read-only unread notification counter with versioned short-lived cache."""
    cache_ver, cached_raw = (
        await shared_store.get_versioned_json("notif", current_user.id, "unread_count")
        if settings.SYNC_CACHE_TTL_SECONDS > 0
        else ("0", None)
    )
    if cached_raw is not None:
        return APIResponse(
            data=NotificationUnreadCountResponse(
                unread_count=int(cached_raw),
                push_configured=NotificationService.is_push_configured(),
            )
        )

    stmt = select(func.count()).select_from(Notification).where(
        Notification.recipient_user_id == current_user.id,
        Notification.is_read == False,
    )
    unread_count = int((await db.execute(stmt)).scalar() or 0)
    if settings.SYNC_CACHE_TTL_SECONDS > 0:
        await shared_store.set_versioned_json(
            "notif",
            current_user.id,
            cache_ver,
            "unread_count",
            str(unread_count),
            ttl_seconds=settings.SYNC_CACHE_TTL_SECONDS,
        )
    return APIResponse(
        data=NotificationUnreadCountResponse(
            unread_count=unread_count,
            push_configured=NotificationService.is_push_configured(),
        )
    )


@router.post("/{notification_id}/read", response_model=APIResponse[NotificationResponse])
async def mark_notification_read(
    notification_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    stmt = select(Notification).where(Notification.id == notification_id)
    notif = (await db.execute(stmt)).scalar_one_or_none()
    if not notif:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Notification not found")
    if notif.recipient_user_id != current_user.id:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied")

    if not notif.is_read:
        notif.is_read = True
        notif.read_at = datetime.now(timezone.utc)
        await db.commit()
        await db.refresh(notif)
        await shared_store.bump_cache_version("notif", [current_user.id])

    return APIResponse(data=_serialize_notification(notif))


@router.post("/read-all", response_model=APIResponse[dict])
async def mark_all_notifications_read(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    now = datetime.now(timezone.utc)
    stmt = (
        update(Notification)
        .where(
            Notification.recipient_user_id == current_user.id,
            Notification.is_read == False,
        )
        .values(is_read=True, read_at=now)
    )
    res = await db.execute(stmt)
    await db.commit()
    await shared_store.bump_cache_version("notif", [current_user.id])
    return APIResponse(data={"marked_read": int(res.rowcount or 0)})


@router.get("/preferences", response_model=APIResponse[NotificationPreferenceResponse])
async def get_notification_preferences(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    prefs = await NotificationService.get_or_create_preferences(db, current_user.id, commit=True)
    return APIResponse(
        data=NotificationPreferenceResponse(
            user_id=prefs.user_id,
            email_enabled=prefs.email_enabled,
            push_enabled=prefs.push_enabled,
            expense_added=prefs.expense_added,
            settlement_recorded=prefs.settlement_recorded,
            group_invitations=prefs.group_invitations,
            friend_requests=prefs.friend_requests,
            weekly_digest=prefs.weekly_digest,
            push_configured=NotificationService.is_push_configured(),
            updated_at=prefs.updated_at,
        )
    )


@router.put("/preferences", response_model=APIResponse[NotificationPreferenceResponse])
async def update_notification_preferences(
    data: NotificationPreferenceUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    prefs = await NotificationService.get_or_create_preferences(db, current_user.id, commit=False)
    if data.email_enabled is not None:
        prefs.email_enabled = data.email_enabled
    if data.push_enabled is not None:
        prefs.push_enabled = data.push_enabled
    if data.expense_added is not None:
        prefs.expense_added = data.expense_added
    if data.settlement_recorded is not None:
        prefs.settlement_recorded = data.settlement_recorded
    if data.group_invitations is not None:
        prefs.group_invitations = data.group_invitations
    if data.friend_requests is not None:
        prefs.friend_requests = data.friend_requests
    if data.weekly_digest is not None:
        prefs.weekly_digest = data.weekly_digest

    await db.commit()
    await db.refresh(prefs)
    return APIResponse(
        data=NotificationPreferenceResponse(
            user_id=prefs.user_id,
            email_enabled=prefs.email_enabled,
            push_enabled=prefs.push_enabled,
            expense_added=prefs.expense_added,
            settlement_recorded=prefs.settlement_recorded,
            group_invitations=prefs.group_invitations,
            friend_requests=prefs.friend_requests,
            weekly_digest=prefs.weekly_digest,
            push_configured=NotificationService.is_push_configured(),
            updated_at=prefs.updated_at,
        )
    )


@router.get("/push-status", response_model=APIResponse[PushStatusResponse])
async def get_push_status(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    status_data = await PushService.get_user_push_status(db, user_id=current_user.id)
    return APIResponse(data=PushStatusResponse(**status_data))


@router.post("/devices", response_model=APIResponse[PushDeviceTokenResponse])
async def register_push_device(
    data: PushDeviceRegisterRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Registers or refreshes an FCM/APNs push device token for the authenticated user."""
    row = await PushService.register_device_token(
        db,
        user_id=current_user.id,
        token=data.token,
        platform=data.platform,
        device_id=data.device_id,
        app_version=data.app_version,
    )
    return APIResponse(data=PushDeviceTokenResponse(**serialize_device_token(row)))


@router.delete("/devices", response_model=APIResponse[dict])
async def unregister_push_device(
    token: Optional[str] = Query(None),
    device_id: Optional[str] = Query(None),
    data: Optional[PushDeviceUnregisterRequest] = Body(default=None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Deactivates registered push token(s) on sign-out or revocation."""
    target_token = token or (data.token if data else None)
    target_device_id = device_id or (data.device_id if data else None)
    removed = await PushService.unregister_device_token(
        db,
        user_id=current_user.id,
        token=target_token,
        device_id=target_device_id,
    )
    return APIResponse(data={"deactivated": removed})
