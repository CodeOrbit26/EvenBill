"""
EvenBill Historical Group Import & Balance Adjustment ORM Models
Supports Splitwise CSV preview/execution idempotency, row-level provenance,
audited historical balance adjustments, and mandatory post-import reconciliation.
"""

import uuid
from datetime import datetime, timezone, date
from decimal import Decimal
from typing import Optional
from sqlalchemy import (
    Boolean,
    Date,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    Numeric,
    String,
    Text,
    UniqueConstraint,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship
from app.db.session import Base, UID_TYPE


class HistoricalImportBatch(Base):
    __tablename__ = "historical_import_batches"
    __table_args__ = (
        UniqueConstraint("group_id", "batch_key", name="uq_import_batch_group_key"),
        Index("ix_import_batches_group_created", "group_id", "created_at"),
    )

    id: Mapped[str] = mapped_column(UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4()))
    group_id: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("groups.id", ondelete="CASCADE"), nullable=False, index=True
    )
    created_by: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("profiles.id"), nullable=False, index=True
    )
    source_provider: Mapped[str] = mapped_column(String(32), default="SPLITWISE_CSV", nullable=False)
    batch_key: Mapped[str] = mapped_column(String(128), nullable=False)
    source_file_name: Mapped[Optional[str]] = mapped_column(String(255), nullable=True)
    source_file_sha256: Mapped[str] = mapped_column(String(64), nullable=False)
    currency: Mapped[str] = mapped_column(String(3), nullable=False)
    status: Mapped[str] = mapped_column(String(32), default="COMPLETED", nullable=False)

    total_rows_parsed: Mapped[int] = mapped_column(Integer, nullable=False)
    expense_rows_count: Mapped[int] = mapped_column(Integer, nullable=False)
    payment_rows_count: Mapped[int] = mapped_column(Integer, nullable=False)
    reconstructed_expense_count: Mapped[int] = mapped_column(Integer, nullable=False)
    adjustment_expense_count: Mapped[int] = mapped_column(Integer, nullable=False)
    imported_expense_amount: Mapped[Decimal] = mapped_column(Numeric(18, 4), nullable=False)
    imported_payment_amount: Mapped[Decimal] = mapped_column(Numeric(18, 4), nullable=False)

    date_start: Mapped[Optional[date]] = mapped_column(Date, nullable=True)
    date_end: Mapped[Optional[date]] = mapped_column(Date, nullable=True)

    member_mapping_json: Mapped[str] = mapped_column(Text, nullable=False)
    reconciliation_json: Mapped[str] = mapped_column(Text, nullable=False)
    error_message: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
    completed_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)

    group = relationship("Group")
    creator = relationship("Profile")
    rows = relationship("HistoricalImportRow", back_populates="batch", cascade="all, delete-orphan")


class HistoricalImportRow(Base):
    __tablename__ = "historical_import_rows"
    __table_args__ = (
        UniqueConstraint("group_id", "source_row_key", name="uq_import_row_group_source_key"),
        Index("ix_import_rows_batch_idx", "batch_id", "source_row_index"),
    )

    id: Mapped[str] = mapped_column(UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4()))
    batch_id: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("historical_import_batches.id", ondelete="CASCADE"), nullable=False, index=True
    )
    group_id: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("groups.id", ondelete="CASCADE"), nullable=False, index=True
    )
    source_row_index: Mapped[int] = mapped_column(Integer, nullable=False)
    source_row_key: Mapped[str] = mapped_column(String(128), nullable=False)
    row_kind: Mapped[str] = mapped_column(String(32), nullable=False)  # EXPENSE | PAYMENT
    reconstruction_mode: Mapped[str] = mapped_column(String(48), nullable=False)
    target_entity_type: Mapped[str] = mapped_column(String(32), nullable=False)
    target_entity_id: Mapped[str] = mapped_column(UID_TYPE, nullable=False, index=True)

    transaction_date: Mapped[date] = mapped_column(Date, nullable=False)
    description: Mapped[str] = mapped_column(String(255), nullable=False)
    category: Mapped[str] = mapped_column(String(64), nullable=False)
    amount: Mapped[Decimal] = mapped_column(Numeric(18, 4), nullable=False)
    currency: Mapped[str] = mapped_column(String(3), nullable=False)
    contributions_json: Mapped[str] = mapped_column(Text, nullable=False)

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    batch = relationship("HistoricalImportBatch", back_populates="rows")


class HistoricalBalanceAdjustment(Base):
    """
    Audited net balance-contribution record for historical imported expenses whose
    exact multi-payer or custom-split structure cannot be uniquely reconstructed from CSV.
    Guarantees zero fabricated payers/splits while preserving exact member balances and metadata.
    """

    __tablename__ = "historical_balance_adjustments"
    __table_args__ = (
        Index("ix_hist_adj_group_deleted_date", "group_id", "is_deleted", "adjustment_date", "created_at"),
    )

    id: Mapped[str] = mapped_column(UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4()))
    idempotency_key: Mapped[Optional[str]] = mapped_column(String(128), nullable=True, unique=True, index=True)
    batch_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE, ForeignKey("historical_import_batches.id", ondelete="SET NULL"), nullable=True, index=True
    )
    group_id: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("groups.id", ondelete="CASCADE"), nullable=False, index=True
    )
    created_by: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("profiles.id"), nullable=False, index=True
    )
    description: Mapped[str] = mapped_column(String(255), nullable=False)
    category: Mapped[str] = mapped_column(String(64), default="GENERAL", nullable=False)
    original_amount: Mapped[Decimal] = mapped_column(Numeric(18, 4), nullable=False)
    currency: Mapped[str] = mapped_column(String(3), nullable=False)
    base_currency_amount: Mapped[Decimal] = mapped_column(Numeric(18, 4), nullable=False)
    exchange_rate: Mapped[Decimal] = mapped_column(Numeric(18, 8), default=Decimal("1.0"), nullable=False)
    adjustment_date: Mapped[date] = mapped_column(Date, nullable=False)
    source_provider: Mapped[str] = mapped_column(String(32), default="SPLITWISE_CSV", nullable=False)
    notes: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    is_deleted: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False, index=True)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    group = relationship("Group")
    creator = relationship("Profile", foreign_keys=[created_by])
    entries = relationship(
        "HistoricalBalanceEntry",
        back_populates="adjustment",
        cascade="all, delete-orphan",
    )


class HistoricalBalanceEntry(Base):
    __tablename__ = "historical_balance_entries"
    __table_args__ = (
        UniqueConstraint("adjustment_id", "user_id", name="uq_hist_adj_user"),
        Index("ix_hist_entries_user_adj", "user_id", "adjustment_id"),
    )

    id: Mapped[str] = mapped_column(UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4()))
    adjustment_id: Mapped[str] = mapped_column(
        UID_TYPE,
        ForeignKey("historical_balance_adjustments.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    user_id: Mapped[str] = mapped_column(
        UID_TYPE, ForeignKey("profiles.id"), nullable=False, index=True
    )
    # Signed net contribution in adjustment currency (+ owed to user, - user owes)
    net_amount: Mapped[Decimal] = mapped_column(Numeric(18, 4), nullable=False)

    adjustment = relationship("HistoricalBalanceAdjustment", back_populates="entries")
    user = relationship("Profile")
