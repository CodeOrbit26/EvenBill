"""
EvenBill In-App Notification ORM Model
Supports recipient-isolated unread/read tracking, deep links, history, and idempotent deduplication.
"""

import uuid
from datetime import datetime, timezone
from typing import Optional
from sqlalchemy import String, Boolean, DateTime, Text, ForeignKey, Index, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column, relationship
from app.db.session import Base, UID_TYPE


class Notification(Base):
    __tablename__ = "notifications"
    __table_args__ = (
        UniqueConstraint("recipient_user_id", "dedupe_key", name="uq_notification_recipient_dedupe"),
        Index("ix_notifications_recipient_read_created", "recipient_user_id", "is_read", "created_at"),
    )

    id: Mapped[str] = mapped_column(UID_TYPE, primary_key=True, default=lambda: str(uuid.uuid4()))
    recipient_user_id: Mapped[str] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    actor_user_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("profiles.id", ondelete="SET NULL"),
        nullable=True,
    )
    group_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("groups.id", ondelete="CASCADE"),
        nullable=True,
        index=True,
    )
    invitation_id: Mapped[Optional[str]] = mapped_column(
        UID_TYPE,
        ForeignKey("invitations.id", ondelete="CASCADE"),
        nullable=True,
        index=True,
    )
    notification_type: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    title: Mapped[str] = mapped_column(String(160), nullable=False)
    body: Mapped[str] = mapped_column(Text, nullable=False)
    deep_link: Mapped[Optional[str]] = mapped_column(String(255), nullable=True)
    metadata_json: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    dedupe_key: Mapped[Optional[str]] = mapped_column(String(128), nullable=True)
    is_read: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False, index=True)
    read_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
        index=True,
    )

    recipient = relationship("Profile", foreign_keys=[recipient_user_id])
    actor = relationship("Profile", foreign_keys=[actor_user_id])
    group = relationship("Group")
    invitation = relationship("GroupInvitation")
