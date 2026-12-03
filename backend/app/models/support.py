"""
EvenBill Support Reports, Screenshot Attachments, and Durable Account Deletion Models
"""

import uuid
from datetime import datetime, timezone
from typing import Optional

from sqlalchemy import Boolean, DateTime, ForeignKey, Index, Integer, String, Text
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.session import Base, UID_TYPE


class SupportReport(Base):
    __tablename__ = "support_reports"

    id: Mapped[str] = mapped_column(
        UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4())
    )
    user_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    category: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    title: Mapped[str] = mapped_column(String(200), nullable=False)
    description: Mapped[str] = mapped_column(Text, nullable=False)
    reproduction_steps: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    expected_behavior: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    actual_behavior: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    status: Mapped[str] = mapped_column(
        String(32), default="OPEN", nullable=False, index=True
    )
    support_response: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    app_version: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)
    platform: Mapped[Optional[str]] = mapped_column(String(32), nullable=True)
    device_os_version: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)
    diagnostics_json: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
        index=True,
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    attachments = relationship(
        "SupportReportAttachment",
        back_populates="report",
        cascade="all, delete-orphan",
        order_by="SupportReportAttachment.created_at",
    )

    __table_args__ = (
        Index("ix_support_reports_user_created", "user_id", "created_at"),
    )


class SupportReportAttachment(Base):
    __tablename__ = "support_report_attachments"

    id: Mapped[str] = mapped_column(
        UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4())
    )
    report_id: Mapped[str] = mapped_column(
        UID_TYPE,
        ForeignKey("support_reports.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    user_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    storage_bucket: Mapped[str] = mapped_column(String(128), nullable=False)
    storage_key: Mapped[str] = mapped_column(String(512), nullable=False)
    file_name: Mapped[str] = mapped_column(String(255), nullable=False)
    mime_type: Mapped[str] = mapped_column(String(64), nullable=False)
    file_size_bytes: Mapped[int] = mapped_column(Integer, nullable=False)
    content_sha256: Mapped[str] = mapped_column(String(64), nullable=False)

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    report = relationship("SupportReport", back_populates="attachments")


class AccountDeletionJob(Base):
    """
    Non-PII durable cleanup record for external object storage and auth-provider removal
    during account deletion, enabling safe idempotent retries on partial external failures.
    """

    __tablename__ = "account_deletion_jobs"

    id: Mapped[str] = mapped_column(
        UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4())
    )
    subject_hash: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    target_user_id: Mapped[Optional[str]] = mapped_column(UID_TYPE, nullable=True, index=True)
    status: Mapped[str] = mapped_column(
        String(32), default="PENDING", nullable=False, index=True
    )
    storage_keys_json: Mapped[str] = mapped_column(Text, default="[]", nullable=False)
    auth_deleted: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    retry_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    last_error: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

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
    completed_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
