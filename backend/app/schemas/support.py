"""
EvenBill Support Reporting Schemas
"""

from datetime import datetime
from typing import Dict, List, Literal, Optional

from pydantic import BaseModel, ConfigDict, Field

SupportIssueCategory = Literal[
    "app_crash",
    "login_auth",
    "groups_members",
    "expenses_settlements",
    "payments_qr",
    "notifications",
    "subscription_pro",
    "ui_display",
    "performance",
    "other",
]

ALLOWED_SUPPORT_CATEGORIES: tuple[str, ...] = (
    "app_crash",
    "login_auth",
    "groups_members",
    "expenses_settlements",
    "payments_qr",
    "notifications",
    "subscription_pro",
    "ui_display",
    "performance",
    "other",
)


class SupportReportAttachmentResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    file_name: str
    mime_type: str
    file_size_bytes: int
    signed_url: str
    expires_in_seconds: int
    created_at: datetime


class SupportReportResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    reference_code: str
    user_id: Optional[str]
    category: str
    title: str
    description: str
    reproduction_steps: Optional[str] = None
    expected_behavior: Optional[str] = None
    actual_behavior: Optional[str] = None
    status: str
    support_response: Optional[str] = None
    app_version: Optional[str] = None
    platform: Optional[str] = None
    device_os_version: Optional[str] = None
    diagnostics: Dict[str, str] = Field(default_factory=dict)
    attachments: List[SupportReportAttachmentResponse] = Field(default_factory=list)
    created_at: datetime
    updated_at: datetime


class SupportReportListResponse(BaseModel):
    items: List[SupportReportResponse]
    total_count: int
    has_more: bool
