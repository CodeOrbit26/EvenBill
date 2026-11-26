"""
EvenBill Group Pydantic Schemas
"""

from typing import Any, List, Optional, Dict
from datetime import datetime
from decimal import Decimal
from pydantic import BaseModel, Field, ConfigDict, EmailStr, field_validator


class GroupCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=150)
    group_type: str = Field(default="OTHER", description="HOME, TRIP, COUPLE, OTHER")
    base_currency: str = Field(default="USD", min_length=3, max_length=3)
    simplify_debts: bool = True


class GroupUpdate(BaseModel):
    name: Optional[str] = Field(None, min_length=1, max_length=150)
    group_type: Optional[str] = None
    simplify_debts: Optional[bool] = None
    avatar_url: Optional[str] = None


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
    status: str  # PENDING, ACCEPTED, EXPIRED, REVOKED
    created_at: datetime
    expires_at: datetime


GroupMemberResponse.model_rebuild()

