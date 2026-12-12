"""
EvenBill Group Pydantic Schemas
"""

import re
from typing import Any, List, Optional
from datetime import date, datetime
from decimal import Decimal
from pydantic import BaseModel, Field, ConfigDict, EmailStr, field_validator

from app.schemas.expense import ExpenseResponse
from app.schemas.settlement import SettlementResponse


ALLOWED_GROUP_ICON_KEYS = {
    "home",
    "flight",
    "luggage",
    "restaurant",
    "shopping_bag",
    "work",
    "people",
    "favorite",
    "receipt",
    "weekend",
    "sports",
    "coffee",
    "sparkles",
    "group",
}

_HEX_COLOR_PATTERN = re.compile(r"^#[0-9A-Fa-f]{6}$")


def _clean_optional_icon_key(v: Any) -> Optional[str]:
    if v is None:
        return None
    if isinstance(v, str):
        cleaned = v.strip().lower()
        if not cleaned:
            return None
        if cleaned not in ALLOWED_GROUP_ICON_KEYS:
            raise ValueError(f"Unsupported group icon_key: {cleaned}")
        return cleaned
    raise ValueError("icon_key must be a string")


def _clean_optional_accent_color(v: Any) -> Optional[str]:
    if v is None:
        return None
    if isinstance(v, str):
        cleaned = v.strip()
        if not cleaned:
            return None
        if not _HEX_COLOR_PATTERN.match(cleaned):
            raise ValueError("accent_color must be a 6-digit hex color such as #153C32")
        return cleaned.upper()
    raise ValueError("accent_color must be a string")


class GroupCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=150)
    group_type: str = Field(
        default="OTHER",
        description="HOME, TRIP, FOOD, SHOPPING, WORK, FRIENDS, COUPLE, OTHER",
    )
    base_currency: str = Field(default="USD", min_length=3, max_length=3)
    simplify_debts: bool = True
    icon_key: Optional[str] = Field(default=None, max_length=48)
    accent_color: Optional[str] = Field(default=None, max_length=16)

    @field_validator("icon_key", mode="before")
    @classmethod
    def validate_icon_key(cls, v: Any) -> Optional[str]:
        return _clean_optional_icon_key(v)

    @field_validator("accent_color", mode="before")
    @classmethod
    def validate_accent_color(cls, v: Any) -> Optional[str]:
        return _clean_optional_accent_color(v)


class GroupUpdate(BaseModel):
    name: Optional[str] = Field(None, min_length=1, max_length=150)
    group_type: Optional[str] = None
    simplify_debts: Optional[bool] = None
    avatar_url: Optional[str] = None
    icon_key: Optional[str] = Field(default=None, max_length=48)
    accent_color: Optional[str] = Field(default=None, max_length=16)
    clear_customization: bool = False

    @field_validator("icon_key", mode="before")
    @classmethod
    def validate_icon_key(cls, v: Any) -> Optional[str]:
        return _clean_optional_icon_key(v)

    @field_validator("accent_color", mode="before")
    @classmethod
    def validate_accent_color(cls, v: Any) -> Optional[str]:
        return _clean_optional_accent_color(v)


class GroupMemberResolveRequest(BaseModel):
    email: EmailStr

    @field_validator("email", mode="before")
    @classmethod
    def normalize_email(cls, v: Any) -> Any:
        if isinstance(v, str):
            return v.strip().lower()
        return v


class GroupMemberResolveResponse(BaseModel):
    status: str  # REGISTERED | UNREGISTERED | ALREADY_MEMBER
    email: str
    full_name: Optional[str] = None
    message: str


class GroupMemberAdd(BaseModel):
    full_name: Optional[str] = Field(None, max_length=120)
    email: EmailStr
    phone_number: Optional[str] = Field(None, max_length=32)

    @field_validator("email", mode="before")
    @classmethod
    def normalize_email(cls, v: Any) -> Any:
        if isinstance(v, str):
            return v.strip().lower()
        return v


class GroupOwnershipTransferRequest(BaseModel):
    new_owner_user_id: str = Field(..., min_length=1, max_length=64)
    demote_current_owner_to: str = Field(default="ADMIN", max_length=16)

    @field_validator("demote_current_owner_to")
    @classmethod
    def validate_target_role(cls, v: str) -> str:
        clean = (v or "ADMIN").strip().upper()
        if clean not in ("ADMIN", "MEMBER"):
            raise ValueError("demote_current_owner_to must be 'ADMIN' or 'MEMBER'")
        return clean


class GroupMemberResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: Optional[str] = None
    user_id: Optional[str] = None
    full_name: str
    email: str
    avatar_url: Optional[str] = None
    role: str = "MEMBER"
    joined_at: Optional[datetime] = None
    membership_status: str = "ADDED"  # ADDED | INVITATION_PENDING
    invitation: Optional["GroupInvitationResponse"] = None
    message: Optional[str] = None


class GroupResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    name: str
    group_type: str
    base_currency: str
    simplify_debts: bool
    invite_code: str
    avatar_url: Optional[str] = None
    icon_key: Optional[str] = None
    accent_color: Optional[str] = None
    created_by: str
    is_archived: bool
    created_at: datetime
    member_count: int = 0
    net_balance: Decimal = Decimal("0")


class SimplifiedDebtItem(BaseModel):
    debtor_id: str
    debtor_name: str
    creditor_id: str
    creditor_name: str
    amount: Decimal
    currency: str


class BilateralDebtItem(BaseModel):
    debtor_id: str
    debtor_name: str
    creditor_id: str
    creditor_name: str
    amount: Decimal
    currency: str


class NetBalanceItem(BaseModel):
    user_id: str
    full_name: str
    net_balance: Decimal
    currency: str


class GroupDetailResponse(BaseModel):
    group: GroupResponse
    members: List[GroupMemberResponse]
    net_balances: List[NetBalanceItem]
    simplified_debts: List[SimplifiedDebtItem]
    bilateral_debts: List[BilateralDebtItem] = []
    total_expenses_amount: Decimal = Decimal("0")
    expense_count: int = 0


class GroupInvitationCreate(BaseModel):
    email: EmailStr

    @field_validator("email", mode="before")
    @classmethod
    def normalize_invite_email(cls, v: Any) -> Any:
        if isinstance(v, str):
            return v.strip().lower()
        return v


class GroupInvitationResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    group_id: str
    email: str
    invited_by: str
    inviter_name: Optional[str] = None
    group_name: Optional[str] = None
    group_type: Optional[str] = None
    base_currency: Optional[str] = None
    invite_code: Optional[str] = None
    invite_link: Optional[str] = None
    email_delivered: Optional[bool] = None
    email_delivery_status: Optional[str] = None
    email_delivery_message: Optional[str] = None
    status: str  # PENDING, ACCEPTED, EXPIRED, REVOKED
    created_at: datetime
    expires_at: datetime


class GroupJoinPreviewResponse(BaseModel):
    group_id: str
    group_name: str
    group_type: str
    base_currency: str
    invite_code: str
    member_count: int
    inviter_name: Optional[str] = None
    already_member: bool = False
    can_join: bool = True
    invitation_status: str = "VALID"  # VALID | ALREADY_MEMBER | EXPIRED | REVOKED | ACCEPTED | EMAIL_MISMATCH | EMAIL_UNVERIFIED
    invitation_id: Optional[str] = None
    expires_at: Optional[datetime] = None
    message: str


class HistoricalAdjustmentEntryResponse(BaseModel):
    user_id: str
    full_name: str
    net_amount: Decimal


class HistoricalAdjustmentResponse(BaseModel):
    id: str
    idempotency_key: Optional[str] = None
    batch_id: Optional[str] = None
    group_id: str
    created_by: str
    creator_name: Optional[str] = None
    description: str
    category: str
    original_amount: Decimal
    currency: str
    base_currency_amount: Decimal
    exchange_rate: Decimal
    adjustment_date: date
    source_provider: str = "SPLITWISE_CSV"
    notes: Optional[str] = None
    is_historical_import: bool = True
    created_at: datetime
    entries: List[HistoricalAdjustmentEntryResponse] = []


class GroupDashboardResponse(BaseModel):
    detail: GroupDetailResponse
    expenses: List[ExpenseResponse] = []
    has_more_expenses: bool = False
    pending_invitations: List[GroupInvitationResponse] = []
    settlements: List[SettlementResponse] = []
    historical_adjustments: List[HistoricalAdjustmentResponse] = []
    settlement_count: int = 0
    total_settlements_amount: Decimal = Decimal("0")


GroupMemberResponse.model_rebuild()
GroupDashboardResponse.model_rebuild()
