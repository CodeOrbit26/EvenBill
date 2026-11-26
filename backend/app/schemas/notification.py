"""
EvenBill Notification & Notification Preference Pydantic Schemas
"""

from datetime import datetime
from typing import Any, Dict, List, Optional
from pydantic import BaseModel, ConfigDict


class NotificationResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    recipient_user_id: str
    actor_user_id: Optional[str] = None
    group_id: Optional[str] = None
    invitation_id: Optional[str] = None
    notification_type: str
    title: str
    body: str
    deep_link: Optional[str] = None
    metadata: Dict[str, Any] = {}
    is_read: bool
    read_at: Optional[datetime] = None
    created_at: datetime


class NotificationListResponse(BaseModel):
    items: List[NotificationResponse]
    unread_count: int
    total_count: int
    has_more: bool
    push_configured: bool = False


class NotificationUnreadCountResponse(BaseModel):
    unread_count: int
    push_configured: bool = False


class NotificationPreferenceResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    user_id: str
    email_enabled: bool
    push_enabled: bool
    expense_added: bool
    settlement_recorded: bool
    group_invitations: bool
    weekly_digest: bool
    push_configured: bool = False
    updated_at: datetime


class NotificationPreferenceUpdate(BaseModel):
    email_enabled: Optional[bool] = None
    push_enabled: Optional[bool] = None
    expense_added: Optional[bool] = None
    settlement_recorded: Optional[bool] = None
    group_invitations: Optional[bool] = None
    weekly_digest: Optional[bool] = None
