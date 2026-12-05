"""
EvenBill User and Subscription Pydantic Schemas
"""

from typing import Optional
from datetime import datetime
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError
from pydantic import BaseModel, EmailStr, Field, ConfigDict, field_validator


class UserCreate(BaseModel):
    email: EmailStr
    password: str = Field(..., min_length=8, description="Minimum 8 characters")
    full_name: str = Field(..., min_length=1, max_length=120)
    phone_number: Optional[str] = Field(None, max_length=32, description="Optional phone number")
    default_currency: str = Field(default="USD", min_length=3, max_length=3)
    timezone: str = Field(default="Asia/Kolkata", max_length=64)

    @field_validator("timezone")
    @classmethod
    def validate_create_timezone(cls, v: str) -> str:
        cleaned = (v or "").strip() or "Asia/Kolkata"
        try:
            ZoneInfo(cleaned)
        except ZoneInfoNotFoundError as exc:
            raise ValueError(f"Unsupported IANA timezone: {cleaned}") from exc
        return cleaned

    @field_validator("password")
    @classmethod
    def validate_password_strength(cls, v: str) -> str:
        if len(v) < 8:
            raise ValueError("Password must be at least 8 characters long")
        if not any(char.isdigit() for char in v):
            raise ValueError("Password must contain at least one numeral")
        if not any(char.isalpha() for char in v):
            raise ValueError("Password must contain at least one alphabetical letter")
        return v


class UserLogin(BaseModel):
    email: str = Field(..., description="Email address or phone number")
    password: str


class OAuthLoginRequest(BaseModel):
    provider: str = Field(..., description="OAuth provider: google, apple")
    id_token: Optional[str] = Field(None, description="ID token or authorization credential")
    email: Optional[EmailStr] = Field(None, description="User email address")
    full_name: Optional[str] = Field(None, description="User full name")
    avatar_url: Optional[str] = Field(None, description="Profile avatar URL")
    phone_number: Optional[str] = Field(None, description="User phone number")
    password: Optional[str] = Field(None, min_length=8, description="Optional password to enable direct writing-in login")


class SetPasswordRequest(BaseModel):
    password: str = Field(..., min_length=8, description="Password (min 8 characters)")
    phone_number: Optional[str] = Field(None, max_length=32)
    full_name: Optional[str] = Field(None, max_length=120)


class UserUpdate(BaseModel):
    full_name: Optional[str] = Field(None, min_length=1, max_length=120)
    phone_number: Optional[str] = Field(None, max_length=32)
    default_currency: Optional[str] = Field(None, min_length=3, max_length=3)
    timezone: Optional[str] = Field(None, max_length=64)
    avatar_url: Optional[str] = Field(None, max_length=512)

    @field_validator("timezone")
    @classmethod
    def validate_update_timezone(cls, v: Optional[str]) -> Optional[str]:
        if v is None:
            return None
        cleaned = str(v).strip()
        if not cleaned:
            return "Asia/Kolkata"
        try:
            ZoneInfo(cleaned)
        except ZoneInfoNotFoundError as exc:
            raise ValueError(f"Unsupported IANA timezone: {cleaned}") from exc
        return cleaned

    @field_validator("phone_number", mode="before")
    @classmethod
    def normalize_phone_number(cls, v: Optional[str]) -> Optional[str]:
        if v is None:
            return None
        cleaned = str(v).strip()
        return cleaned or None

    @field_validator("avatar_url", mode="before")
    @classmethod
    def validate_avatar_url(cls, v: Optional[str]) -> Optional[str]:
        if v is None:
            return None
        cleaned = str(v).strip()
        if not cleaned:
            return None
        if not cleaned.lower().startswith("https://"):
            raise ValueError("avatar_url must use https://")
        return cleaned


class UserResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    email: str
    full_name: str
    phone_number: Optional[str] = None
    avatar_url: Optional[str] = None
    google_avatar_url: Optional[str] = None
    uploaded_avatar_url: Optional[str] = None
    default_currency: str
    timezone: str = "Asia/Kolkata"
    is_active: bool
    is_verified: bool
    has_password: bool = False
    auth_providers: list[str] = Field(default_factory=list)
    is_pro: bool = False
    is_super_admin: bool = False
    is_suspended: bool = False
    suspension_reason: Optional[str] = None
    created_at: datetime


class AccountDeletionBlocker(BaseModel):
    code: str  # UNSETTLED_GROUP_BALANCE, UNSETTLED_DIRECT_BALANCE, SOLE_GROUP_OWNER
    title: str
    detail: str
    action_required: str
    group_id: Optional[str] = None
    group_name: Optional[str] = None
    net_balance: Optional[float] = None
    currency: Optional[str] = None


class AccountDeletionEligibilityResponse(BaseModel):
    eligible: bool
    blockers: list[AccountDeletionBlocker] = Field(default_factory=list)
    summary_message: Optional[str] = None


class AccountDeleteRequest(BaseModel):
    confirmation_text: str = Field(..., min_length=1, max_length=16)
    password: Optional[str] = Field(default=None, max_length=256)
    reason: Optional[str] = Field(default=None, max_length=500)

    @field_validator("confirmation_text")
    @classmethod
    def validate_confirmation_text(cls, v: str) -> str:
        cleaned = (v or "").strip()
        if cleaned != "DELETE":
            raise ValueError("Please type DELETE in uppercase to confirm account deletion.")
        return cleaned


def apply_user_profile_update(user: object, data: UserUpdate) -> None:
    """Apply validated editable profile fields without touching restricted privilege attributes."""
    if data.full_name is not None:
        user.full_name = data.full_name.strip()
    if "phone_number" in data.model_fields_set:
        user.phone_number = data.phone_number
    if data.default_currency is not None:
        user.default_currency = data.default_currency.upper().strip()
    if data.timezone is not None:
        user.timezone = data.timezone
    if "avatar_url" in data.model_fields_set:
        user.avatar_url = data.avatar_url


def build_user_response(user: object) -> UserResponse:
    """Serialize ORM User + authoritative entitlement & Super Admin capability into UserResponse."""
    from sqlalchemy import inspect as sa_inspect
    from app.api.deps import is_user_super_admin
    from app.services.storage_service import PrivateObjectStorageService

    unloaded = sa_inspect(user).unloaded if hasattr(user, "_sa_instance_state") else set()
    subs = [] if "subscriptions" in unloaded else (getattr(user, "subscriptions", None) or [])
    grants = (
        []
        if "admin_subscription_grants" in unloaded
        else (getattr(user, "admin_subscription_grants", None) or [])
    )
    is_pro = any(sub.is_pro for sub in subs) or any(grant.is_active for grant in grants)
    avatar_storage_key = getattr(user, "avatar_storage_key", None)
    uploaded_avatar_url = (
        PrivateObjectStorageService.build_avatar_access_url(str(user.id), avatar_storage_key)
        if avatar_storage_key
        else None
    )
    google_avatar_url = getattr(user, "google_avatar_url", None)
    raw_avatar_url = getattr(user, "avatar_url", None)
    effective_avatar_url = raw_avatar_url or uploaded_avatar_url
    providers = list(getattr(user, "_token_providers", None) or [])
    if not providers and (getattr(user, "hashed_password", None) or getattr(user, "_token_has_password", False)):
        providers = ["email"]
    if google_avatar_url and "google" not in providers:
        providers = [*providers, "google"]
    return UserResponse(
        id=user.id,
        email=user.email,
        full_name=user.full_name,
        phone_number=user.phone_number,
        avatar_url=effective_avatar_url,
        google_avatar_url=google_avatar_url,
        uploaded_avatar_url=uploaded_avatar_url,
        default_currency=user.default_currency,
        timezone=(getattr(user, "timezone", None) or "Asia/Kolkata"),
        is_active=user.is_active,
        is_verified=user.is_verified,
        has_password=bool(user.hashed_password or getattr(user, "_token_has_password", False)),
        auth_providers=providers,
        is_pro=is_pro,
        is_super_admin=is_user_super_admin(user),
        is_suspended=bool(
            (not bool(user.is_active))
            and getattr(user, "suspended_at", None) is not None
        ),
        suspension_reason=getattr(user, "suspension_reason", None),
        created_at=user.created_at,
    )


class Token(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    expires_in: int


class RefreshTokenRequest(BaseModel):
    refresh_token: str
