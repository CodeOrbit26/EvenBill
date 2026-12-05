"""
EvenBill Notification & Notification Preference Pydantic Schemas
"""

from datetime import datetime
from typing import Any, Dict, List, Literal, Optional
from pydantic import BaseModel, ConfigDict, Field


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
    friend_requests: bool = True
    weekly_digest: bool
    push_configured: bool = False
    updated_at: datetime


class NotificationPreferenceUpdate(BaseModel):
    email_enabled: Optional[bool] = None
    push_enabled: Optional[bool] = None
    expense_added: Optional[bool] = None
    settlement_recorded: Optional[bool] = None
    group_invitations: Optional[bool] = None
    friend_requests: Optional[bool] = None
    weekly_digest: Optional[bool] = None


class PushDeviceRegisterRequest(BaseModel):
    token: str = Field(..., min_length=16, max_length=512)
    platform: Literal["android", "ios", "web"]
    device_id: Optional[str] = Field(default=None, max_length=128)
    app_version: Optional[str] = Field(default=None, max_length=32)


class PushDeviceUnregisterRequest(BaseModel):
    token: Optional[str] = Field(default=None, min_length=8, max_length=512)
    device_id: Optional[str] = Field(default=None, max_length=128)


class PushDeviceTokenResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    platform: str
    device_id: Optional[str] = None
    is_active: bool
    token_preview: str
    last_seen_at: datetime
    push_configured: bool = False


class PushStatusResponse(BaseModel):
    push_configured: bool = False
    registered_devices_count: int = 0
    active_devices_count: int = 0
    push_enabled: bool = True
    provider: Optional[str] = None
    device_token_registered: bool = False
    push_operational: bool = False
    push_enabled_on_server: bool = False
    credential_source: Optional[str] = None
    credential_file_readable: bool = False
    project_id_match: bool = False
    fcm_auth_initialized: bool = False
    initialization_error: Optional[str] = None
