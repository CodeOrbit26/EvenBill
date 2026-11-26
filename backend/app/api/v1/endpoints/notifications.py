"""
EvenBill In-App Notification & Notification Preference REST Endpoints
"""

from datetime import datetime, timezone
import json
from typing import Any, Dict, List
from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import func, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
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
)
from app.services.notification_service import NotificationService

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


@router.get("/", response_model=APIResponse[NotificationListResponse])
async def list_notifications(
    unread_only: bool = Query(False, description="Return only unread notifications"),
    limit: int = Query(30, ge=1, le=100),
    offset: int = Query(0, ge=0),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Lists in-app notifications scoped strictly to current_user."""
    if await NotificationService.materialize_pending_invitation_notifications(db, current_user):
        await db.commit()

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
    if await NotificationService.materialize_pending_invitation_notifications(db, current_user):
        await db.commit()

    stmt = select(func.count()).select_from(Notification).where(
        Notification.recipient_user_id == current_user.id,
        Notification.is_read == False,
    )
    unread_count = int((await db.execute(stmt)).scalar() or 0)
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
            weekly_digest=prefs.weekly_digest,
            push_configured=NotificationService.is_push_configured(),
            updated_at=prefs.updated_at,
        )
    )
