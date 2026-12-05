"""
EvenBill Super Admin Panel Pydantic Schemas
"""

from datetime import datetime, timezone
from typing import Any, Dict, List, Literal, Optional
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


DurationPreset = Literal["7d", "30d", "90d", "180d", "1y", "lifetime", "custom"]

PRESET_DAYS_MAP: Dict[str, int] = {
    "7d": 7,
    "30d": 30,
    "90d": 90,
    "180d": 180,
    "1y": 365,
}


def _clean_reason(raw: str) -> str:
    cleaned = " ".join(str(raw or "").strip().split())
    if len(cleaned) < 3:
        raise ValueError("Reason must be at least 3 non-whitespace characters.")
    if len(cleaned) > 500:
        raise ValueError("Reason must not exceed 500 characters.")
    return cleaned


def _normalize_utc(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


class GrantProRequest(BaseModel):
    duration_preset: Optional[DurationPreset] = Field(
        default=None,
        description="Preset duration: 7d, 30d, 90d, 180d, 1y, lifetime, or custom",
    )
    duration_days: Optional[int] = Field(
        default=None,
        ge=1,
        le=3650,
        description="Explicit number of days for custom duration",
    )
    expires_at: Optional[datetime] = Field(
        default=None,
        description="Custom UTC expiration timestamp",
    )
    is_lifetime: bool = Field(
        default=False,
        description="Whether this manual Pro grant does not expire",
    )
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("reason")
    @classmethod
    def validate_reason(cls, v: str) -> str:
        return _clean_reason(v)

    @field_validator("expires_at")
    @classmethod
    def validate_expires_at(cls, v: Optional[datetime]) -> Optional[datetime]:
        return _normalize_utc(v)

    @model_validator(mode="after")
    def validate_grant_horizon(self) -> "GrantProRequest":
        if self.duration_preset == "lifetime":
            self.is_lifetime = True
        if self.is_lifetime:
            if self.expires_at is not None or self.duration_days is not None:
                raise ValueError(
                    "Lifetime grants must not specify expires_at or duration_days."
                )
            return self

        has_preset = self.duration_preset in PRESET_DAYS_MAP
        has_days = self.duration_days is not None
        has_date = self.expires_at is not None
        if not (has_preset or has_days or has_date):
            raise ValueError(
                "Provide duration_preset, duration_days, expires_at, or set is_lifetime=true."
            )
        if has_date and self.expires_at <= datetime.now(timezone.utc):
            raise ValueError("Custom expiration timestamp must be in the future (UTC).")
        return self


class ExtendProRequest(BaseModel):
    duration_preset: Optional[DurationPreset] = None
    extend_days: Optional[int] = Field(default=None, ge=1, le=3650)
    expires_at: Optional[datetime] = None
    is_lifetime: bool = False
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("reason")
    @classmethod
    def validate_reason(cls, v: str) -> str:
        return _clean_reason(v)

    @field_validator("expires_at")
    @classmethod
    def validate_expires_at(cls, v: Optional[datetime]) -> Optional[datetime]:
        return _normalize_utc(v)

    @model_validator(mode="after")
    def validate_extension(self) -> "ExtendProRequest":
        if self.duration_preset == "lifetime":
            self.is_lifetime = True
        if self.is_lifetime:
            return self
        has_preset = self.duration_preset in PRESET_DAYS_MAP
        has_days = self.extend_days is not None
        has_date = self.expires_at is not None
        if not (has_preset or has_days or has_date):
            raise ValueError(
                "Provide extend_days, duration_preset, custom expires_at, or is_lifetime=true."
            )
        if has_date and self.expires_at <= datetime.now(timezone.utc):
            raise ValueError("Updated expiration timestamp must be in the future (UTC).")
        return self


class RevokeProRequest(BaseModel):
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("reason")
    @classmethod
    def validate_reason(cls, v: str) -> str:
        return _clean_reason(v)


class AdminSubscriptionGrantItem(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    user_id: str
    entitlement_source: str
    tier: str
    status: str
    is_lifetime: bool
    starts_at: datetime
    expires_at: Optional[datetime] = None
    granted_by: Optional[str] = None
    granted_by_email: str
    grant_reason: str
    revoked_at: Optional[datetime] = None
    revoked_by: Optional[str] = None
    revoked_by_email: Optional[str] = None
    revoke_reason: Optional[str] = None
    created_at: datetime
    updated_at: datetime


class AdminPaidSubscriptionSummary(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    tier: str
    status: str
    store: Optional[str] = None
    expires_at: Optional[datetime] = None
    grace_period_until: Optional[datetime] = None
    cancel_at_period_end: bool
    is_sandbox: bool
    is_active: bool
    created_at: datetime


class AdminUserGroupMembershipItem(BaseModel):
    group_id: str
    group_name: str
    role: str
    is_active: bool
    is_archived: bool
    joined_at: datetime


class AdminUserListItem(BaseModel):
    id: str
    email: str
    full_name: str
    default_currency: str
    timezone: str
    is_active: bool
    is_verified: bool
    is_super_admin: bool
    is_suspended: bool = False
    suspended_at: Optional[datetime] = None
    suspension_reason: Optional[str] = None
    plan: str
    is_pro: bool
    subscription_status: str
    entitlement_source: str
    is_lifetime: bool
    expires_at: Optional[datetime] = None
    granted_by_email: Optional[str] = None
    last_grant_reason: Optional[str] = None
    created_at: datetime
    last_modified_at: Optional[datetime] = None


class AdminAuditLogItem(BaseModel):
    id: str
    acting_admin_id: Optional[str] = None
    acting_admin_email: str
    target_user_id: Optional[str] = None
    target_email_snapshot: str
    action_type: str
    previous_state: Optional[Dict[str, Any]] = None
    new_state: Optional[Dict[str, Any]] = None
    reason: str
    idempotency_key: Optional[str] = None
    created_at: datetime


class AdminUserDetail(BaseModel):
    id: str
    email: str
    full_name: str
    phone_number: Optional[str] = None
    avatar_url: Optional[str] = None
    default_currency: str
    timezone: str
    is_active: bool
    is_verified: bool
    is_super_admin: bool
    is_suspended: bool = False
    suspended_at: Optional[datetime] = None
    suspended_by: Optional[str] = None
    suspended_by_email: Optional[str] = None
    suspension_reason: Optional[str] = None
    plan: str
    is_pro: bool
    subscription_status: str
    entitlement_source: str
    is_lifetime: bool
    effective_starts_at: Optional[datetime] = None
    effective_expires_at: Optional[datetime] = None
    daily_limit_inr: Optional[float] = None
    daily_used_inr: float = 0.0
    daily_remaining_inr: Optional[float] = None
    daily_resets_at: datetime
    active_admin_grant: Optional[AdminSubscriptionGrantItem] = None
    latest_admin_grant: Optional[AdminSubscriptionGrantItem] = None
    active_paid_subscription: Optional[AdminPaidSubscriptionSummary] = None
    grant_history: List[AdminSubscriptionGrantItem] = []
    group_memberships: List[AdminUserGroupMembershipItem] = []
    recent_audit_logs: List[AdminAuditLogItem] = []
    created_at: datetime
    last_modified_at: Optional[datetime] = None


class AdminSuspendUserRequest(BaseModel):
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("reason")
    @classmethod
    def validate_suspend_reason(cls, v: str) -> str:
        return _clean_reason(v)


class AdminReactivateUserRequest(BaseModel):
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("reason")
    @classmethod
    def validate_reactivate_reason(cls, v: str) -> str:
        return _clean_reason(v)


class AdminUserAccountActionResponse(BaseModel):
    message: str
    idempotent_replay: bool = False
    user: AdminUserDetail
    audit_log: Optional[AdminAuditLogItem] = None


class AdminForceRemoveUnresolvedBalanceItem(BaseModel):
    scope: str  # GROUP or DIRECT
    group_id: Optional[str] = None
    group_name: Optional[str] = None
    counterparty_name: Optional[str] = None
    net_balance: float
    currency: str


class AdminForceRemoveOwnedGroupPreview(BaseModel):
    group_id: str
    group_name: str
    active_member_count: int
    successor_name: Optional[str] = None
    successor_email: Optional[str] = None
    resolution_action: str  # TRANSFER_OWNERSHIP, ARCHIVE_SOLO_LEDGER, DELETE_EMPTY_SOLO


class AdminForceRemovePreviewResponse(BaseModel):
    user_id: str
    email: str
    full_name: str
    can_force_remove: bool
    block_reason: Optional[str] = None
    has_active_paid_subscription: bool = False
    unresolved_balances: List[AdminForceRemoveUnresolvedBalanceItem] = []
    owned_groups: List[AdminForceRemoveOwnedGroupPreview] = []
    group_memberships_count: int = 0


class AdminForceRemoveUserRequest(BaseModel):
    confirmation_text: str = Field(..., min_length=1, max_length=16)
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("confirmation_text")
    @classmethod
    def validate_remove_confirmation(cls, v: str) -> str:
        cleaned = (v or "").strip()
        if cleaned != "REMOVE":
            raise ValueError("Please type REMOVE in uppercase to confirm forced account removal.")
        return cleaned

    @field_validator("reason")
    @classmethod
    def validate_force_remove_reason(cls, v: str) -> str:
        return _clean_reason(v)


class AdminForceRemoveUserResponse(BaseModel):
    message: str
    idempotent_replay: bool = False
    user_id: str
    status: str
    storage_deleted_count: int = 0
    auth_user_deleted: bool = False
    audit_log: Optional[AdminAuditLogItem] = None


class AdminSubscriptionDetail(BaseModel):
    user_id: str
    email: str
    full_name: str
    plan: str
    is_pro: bool
    status: str
    entitlement_source: str
    is_lifetime: bool
    effective_starts_at: Optional[datetime] = None
    effective_expires_at: Optional[datetime] = None
    active_admin_grant: Optional[AdminSubscriptionGrantItem] = None
    latest_admin_grant: Optional[AdminSubscriptionGrantItem] = None
    active_paid_subscription: Optional[AdminPaidSubscriptionSummary] = None
    paid_subscriptions: List[AdminPaidSubscriptionSummary] = []
    grant_history: List[AdminSubscriptionGrantItem] = []


class AdminSubscriptionActionResponse(BaseModel):
    message: str
    idempotent_replay: bool = False
    subscription: AdminSubscriptionDetail
    audit_log: Optional[AdminAuditLogItem] = None


class AdminOverviewResponse(BaseModel):
    total_users: int
    active_pro_users: int
    free_users: int
    expired_subscriptions: int = 0
    manual_pro_grants: int
    paid_pro_users: int
    revoked_or_expired_manual_grants: int
    recent_created_users: List[AdminUserListItem] = []
    recent_upgraded_users: List[AdminUserListItem] = []
    recent_audit_logs: List[AdminAuditLogItem] = []


class PaginatedAdminUsersResponse(BaseModel):
    items: List[AdminUserListItem]
    total: int
    limit: int
    offset: int
    has_more: bool


class PaginatedAdminAuditLogsResponse(BaseModel):
    items: List[AdminAuditLogItem]
    total: int
    limit: int
    offset: int
    has_more: bool


ALLOWED_FEATURE_KEYS = {
    "RECEIPT_OCR",
    "CROSS_GROUP_SIMPLIFICATION",
    "ADVANCED_ANALYTICS_EXPORT",
    "RECURRING_EXPENSES",
    "MULTI_CURRENCY_CONVERSION",
    "SEARCH_AND_FILTER",
    "SAVED_SPLIT_TEMPLATES",
    "AD_FREE",
    "BANK_IMPORT",
    "VOICE_ASSISTANT",
    "SCAN_AND_PAY",
}

ALLOWED_PRESET_KEYS = {"7d", "30d", "90d", "180d", "1y", "lifetime"}


class PlanConfigurationResponse(BaseModel):
    id: str = "default"
    free_daily_expense_limit_inr: float
    pro_daily_expense_limit_inr: Optional[float] = None
    free_ocr_limit_monthly: int
    pro_ocr_limit_monthly: Optional[int] = None
    free_features: Dict[str, bool]
    pro_features: Dict[str, bool]
    default_grant_duration_preset: str
    duration_presets: List[str]
    pro_price_monthly_usd: float
    pro_price_annual_usd: float
    updated_by_email: Optional[str] = None
    last_update_reason: Optional[str] = None
    updated_at: Optional[datetime] = None


class PlanConfigurationUpdateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    free_daily_expense_limit_inr: float = Field(..., ge=0.0, le=1000000.0)
    pro_daily_expense_limit_inr: Optional[float] = Field(default=None, gt=0.0, le=10000000.0)
    free_ocr_limit_monthly: int = Field(default=3, ge=0, le=1000)
    pro_ocr_limit_monthly: Optional[int] = Field(default=None, ge=1, le=100000)
    free_features: Dict[str, bool]
    pro_features: Dict[str, bool]
    default_grant_duration_preset: str = Field(default="30d", max_length=16)
    duration_presets: List[str] = Field(
        default_factory=lambda: ["30d", "90d", "1y", "lifetime"],
        min_length=1,
        max_length=6,
    )
    pro_price_monthly_usd: float = Field(default=4.99, gt=0.0, le=999.0)
    pro_price_annual_usd: float = Field(default=39.99, gt=0.0, le=9999.0)
    reason: str = Field(..., min_length=3, max_length=500)
    idempotency_key: Optional[str] = Field(default=None, max_length=128)

    @field_validator("reason")
    @classmethod
    def validate_config_reason(cls, v: str) -> str:
        return _clean_reason(v)

    @field_validator("free_features", "pro_features")
    @classmethod
    def validate_feature_keys(cls, v: Dict[str, bool]) -> Dict[str, bool]:
        unknown = set(v.keys()) - ALLOWED_FEATURE_KEYS
        if unknown:
            raise ValueError(f"Unsupported feature key(s): {sorted(unknown)}")
        return {k: bool(val) for k, val in v.items()}

    @field_validator("duration_presets")
    @classmethod
    def validate_presets(cls, v: List[str]) -> List[str]:
        cleaned: List[str] = []
        for item in v:
            norm = str(item).strip().lower()
            if norm not in ALLOWED_PRESET_KEYS:
                raise ValueError(f"Unsupported duration preset: {norm}")
            if norm not in cleaned:
                cleaned.append(norm)
        return cleaned

    @model_validator(mode="after")
    def validate_default_preset(self) -> "PlanConfigurationUpdateRequest":
        norm_def = (self.default_grant_duration_preset or "").strip().lower()
        if norm_def not in ALLOWED_PRESET_KEYS:
            raise ValueError(f"Unsupported default duration preset: {norm_def}")
        if norm_def not in self.duration_presets:
            raise ValueError("default_grant_duration_preset must be included in duration_presets.")
        self.default_grant_duration_preset = norm_def
        return self


class PlanConfigurationActionResponse(BaseModel):
    message: str
    idempotent_replay: bool = False
    configuration: PlanConfigurationResponse
    audit_log: Optional[AdminAuditLogItem] = None
