"""
EvenBill Super Admin Subscription Grants & Immutable Audit Log ORM Models
"""

import uuid
from datetime import datetime, timezone
from decimal import Decimal
from typing import Optional
from sqlalchemy import (
    String,
    Boolean,
    DateTime,
    ForeignKey,
    Integer,
    Numeric,
    Text,
    Index,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship
from app.db.session import Base, UID_TYPE


def _ensure_utc(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


class AdminSubscriptionGrant(Base):
    """
    Manual Pro subscription entitlement granted by an authorized Super Admin.
    Kept strictly separate from billing-provider `subscriptions` rows so granting
    or revoking manual Pro never overwrites App Store, Google Play, Stripe, or
    RevenueCat receipts or webhooks.
    """

    __tablename__ = "admin_subscription_grants"
    __table_args__ = (
        Index(
            "ix_admin_grants_user_active",
            "user_id",
            "revoked_at",
            "is_lifetime",
            "expires_at",
        ),
    )

    id: Mapped[str] = mapped_column(
        UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4())
    )
    user_id: Mapped[str] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    entitlement_source: Mapped[str] = mapped_column(
        String(32), default="ADMIN_MANUAL", nullable=False
    )
    tier: Mapped[str] = mapped_column(
        String(32), default="PRO_ADMIN", nullable=False
    )
    is_lifetime: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    starts_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
    expires_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    granted_by: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    granted_by_email: Mapped[str] = mapped_column(String(255), nullable=False)
    grant_reason: Mapped[str] = mapped_column(Text, nullable=False)

    revoked_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    revoked_by: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
    )
    revoked_by_email: Mapped[Optional[str]] = mapped_column(String(255), nullable=True)
    revoke_reason: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    idempotency_key: Mapped[Optional[str]] = mapped_column(
        String(128), unique=True, nullable=True
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    user = relationship(
        "Profile",
        foreign_keys=[user_id],
        back_populates="admin_subscription_grants",
    )

    @property
    def is_active(self) -> bool:
        if self.revoked_at is not None:
            return False
        now = datetime.now(timezone.utc)
        starts = _ensure_utc(self.starts_at)
        if starts is not None and starts > now:
            return False
        if self.is_lifetime:
            return True
        exp = _ensure_utc(self.expires_at)
        return exp is not None and exp > now

    @property
    def computed_status(self) -> str:
        if self.revoked_at is not None:
            return "REVOKED"
        now = datetime.now(timezone.utc)
        starts = _ensure_utc(self.starts_at)
        if starts is not None and starts > now:
            return "SCHEDULED"
        if self.is_lifetime:
            return "ACTIVE"
        exp = _ensure_utc(self.expires_at)
        if exp is None or exp <= now:
            return "EXPIRED"
        return "ACTIVE"


class AdminAuditLog(Base):
    """
    Append-only Super Admin audit ledger tracking manual entitlement mutations.
    Protected against client access via strict PostgreSQL RLS and immutability triggers.
    """

    __tablename__ = "admin_audit_logs"

    id: Mapped[str] = mapped_column(
        UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4())
    )
    acting_admin_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    acting_admin_email: Mapped[str] = mapped_column(String(255), nullable=False)
    target_user_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    target_email_snapshot: Mapped[str] = mapped_column(String(255), nullable=False)
    action_type: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    previous_state_json: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    new_state_json: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    reason: Mapped[str] = mapped_column(Text, nullable=False)
    idempotency_key: Mapped[Optional[str]] = mapped_column(
        String(128), nullable=True, index=True
    )
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
        index=True,
    )


DEFAULT_FREE_FEATURES_JSON = (
    '{"RECEIPT_OCR": false, "CROSS_GROUP_SIMPLIFICATION": false, '
    '"ADVANCED_ANALYTICS_EXPORT": true, "RECURRING_EXPENSES": true, '
    '"MULTI_CURRENCY_CONVERSION": true, "SEARCH_AND_FILTER": false, '
    '"SAVED_SPLIT_TEMPLATES": false, "AD_FREE": false, "BANK_IMPORT": false, '
    '"VOICE_ASSISTANT": false, "SCAN_AND_PAY": false}'
)
DEFAULT_PRO_FEATURES_JSON = (
    '{"RECEIPT_OCR": true, "CROSS_GROUP_SIMPLIFICATION": true, '
    '"ADVANCED_ANALYTICS_EXPORT": true, "RECURRING_EXPENSES": true, '
    '"MULTI_CURRENCY_CONVERSION": true, "SEARCH_AND_FILTER": true, '
    '"SAVED_SPLIT_TEMPLATES": true, "AD_FREE": true, "BANK_IMPORT": true, '
    '"VOICE_ASSISTANT": true, "SCAN_AND_PAY": true}'
)
DEFAULT_DURATION_PRESETS_JSON = '["30d", "90d", "1y", "lifetime"]'


class PlanConfiguration(Base):
    """
    Server-authoritative dynamic Free and Pro plan configuration managed by Super Admin.
    Protected by PostgreSQL RLS and strictly inaccessible directly to client roles.
    """

    __tablename__ = "plan_configurations"

    id: Mapped[str] = mapped_column(String(64), primary_key=True, default="default")
    free_daily_expense_limit_inr: Mapped[Decimal] = mapped_column(
        Numeric(12, 2), default=Decimal("1500.00"), nullable=False
    )
    pro_daily_expense_limit_inr: Mapped[Optional[Decimal]] = mapped_column(
        Numeric(12, 2), default=None, nullable=True
    )
    free_ocr_limit_monthly: Mapped[int] = mapped_column(
        Integer, default=3, nullable=False
    )
    pro_ocr_limit_monthly: Mapped[Optional[int]] = mapped_column(
        Integer, default=None, nullable=True
    )
    free_features_json: Mapped[str] = mapped_column(
        Text, default=DEFAULT_FREE_FEATURES_JSON, nullable=False
    )
    pro_features_json: Mapped[str] = mapped_column(
        Text, default=DEFAULT_PRO_FEATURES_JSON, nullable=False
    )
    default_grant_duration_preset: Mapped[str] = mapped_column(
        String(16), default="30d", nullable=False
    )
    duration_presets_json: Mapped[str] = mapped_column(
        Text, default=DEFAULT_DURATION_PRESETS_JSON, nullable=False
    )
    pro_price_monthly_usd: Mapped[Decimal] = mapped_column(
        Numeric(10, 2), default=Decimal("4.99"), nullable=False
    )
    pro_price_annual_usd: Mapped[Decimal] = mapped_column(
        Numeric(10, 2), default=Decimal("39.99"), nullable=False
    )
    updated_by: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
    )
    updated_by_email: Mapped[Optional[str]] = mapped_column(String(255), nullable=True)
    last_update_reason: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

