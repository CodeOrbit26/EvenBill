"""
EvenBill In-App Notification Service
Handles preference enforcement, recipient isolation, idempotent deduplication, and deep links.
"""

import hashlib
import json
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional
from sqlalchemy import event, func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import Session, selectinload

from app.models.group import Group, GroupInvitation, GroupMember
from app.models.notification import Notification
from app.models.notification_preference import NotificationPreference
from app.models.push_device_token import PushDeviceToken
from app.models.user import User
from app.services.push_service import PendingPushDispatch, PushService

_LISTENERS_REGISTERED = False


def _ensure_session_push_listeners() -> None:
    global _LISTENERS_REGISTERED
    if _LISTENERS_REGISTERED:
        return
    _LISTENERS_REGISTERED = True

    @event.listens_for(Session, "after_commit")
    def _after_commit_push(session: Session) -> None:
        queued = session.info.pop("_pending_push_notifications", None)
        if queued:
            PushService.schedule_delivery(list(queued))

    @event.listens_for(Session, "after_rollback")
    def _after_rollback_push(session: Session) -> None:
        session.info.pop("_pending_push_notifications", None)


_ensure_session_push_listeners()


class NotificationType:
    GROUP_MEMBER_ADDED = "GROUP_MEMBER_ADDED"
    GROUP_INVITATION_SENT = "GROUP_INVITATION_SENT"
    GROUP_INVITATION_ACCEPTED = "GROUP_INVITATION_ACCEPTED"
    GROUP_MEMBERSHIP_CHANGED = "GROUP_MEMBERSHIP_CHANGED"
    GROUP_UPDATED = "GROUP_UPDATED"
    EXPENSE_ADDED = "EXPENSE_ADDED"
    EXPENSE_UPDATED = "EXPENSE_UPDATED"
    EXPENSE_DELETED = "EXPENSE_DELETED"
    SETTLEMENT_RECORDED = "SETTLEMENT_RECORDED"
    FRIEND_REQUEST_SENT = "FRIEND_REQUEST_SENT"
    FRIEND_REQUEST_ACCEPTED = "FRIEND_REQUEST_ACCEPTED"
    PRO_GRANTED = "PRO_GRANTED"
    ADMIN_NOTICE = "ADMIN_NOTICE"
    HISTORICAL_IMPORT_COMPLETED = "HISTORICAL_IMPORT_COMPLETED"


class NotificationService:
    """Service layer for EvenBill notifications and preferences."""

    @staticmethod
    def is_push_configured() -> bool:
        """True only when valid FCM credentials are provisioned and enabled."""
        return PushService.is_push_configured()

    @staticmethod
    async def get_or_create_preferences(
        db: AsyncSession,
        user_id: str,
        *,
        commit: bool = False,
    ) -> NotificationPreference:
        res = await db.execute(
            select(NotificationPreference).where(NotificationPreference.user_id == user_id)
        )
        prefs = res.scalar_one_or_none()
        if not prefs:
            prefs = NotificationPreference(
                user_id=user_id,
                email_enabled=True,
                push_enabled=True,
                expense_added=True,
                settlement_recorded=True,
                group_invitations=True,
                friend_requests=True,
                weekly_digest=True,
            )
            db.add(prefs)
            await db.flush()
            if commit:
                await db.commit()
                await db.refresh(prefs)
        return prefs

    @staticmethod
    async def _get_recipient_delivery_flags(
        db: AsyncSession,
        recipient_user_id: str,
        notification_type: str,
    ) -> tuple[bool, bool]:
        """Returns (category_enabled, push_enabled) for a recipient in one query."""
        res = await db.execute(
            select(NotificationPreference).where(
                NotificationPreference.user_id == recipient_user_id
            )
        )
        prefs = res.scalar_one_or_none()
        if not prefs:
            return True, True
        push_enabled = bool(prefs.push_enabled)
        if notification_type in (
            NotificationType.GROUP_MEMBER_ADDED,
            NotificationType.GROUP_INVITATION_SENT,
            NotificationType.GROUP_INVITATION_ACCEPTED,
            NotificationType.GROUP_MEMBERSHIP_CHANGED,
            NotificationType.GROUP_UPDATED,
        ):
            return bool(prefs.group_invitations), push_enabled
        if notification_type in (
            NotificationType.EXPENSE_ADDED,
            NotificationType.EXPENSE_UPDATED,
            NotificationType.EXPENSE_DELETED,
        ):
            return bool(prefs.expense_added), push_enabled
        if notification_type == NotificationType.SETTLEMENT_RECORDED:
            return bool(prefs.settlement_recorded), push_enabled
        if notification_type in (
            NotificationType.FRIEND_REQUEST_SENT,
            NotificationType.FRIEND_REQUEST_ACCEPTED,
        ):
            return bool(getattr(prefs, "friend_requests", True)), push_enabled
        return True, push_enabled

    @staticmethod
    async def _is_category_enabled(
        db: AsyncSession,
        recipient_user_id: str,
        notification_type: str,
    ) -> bool:
        enabled, _ = await NotificationService._get_recipient_delivery_flags(
            db, recipient_user_id, notification_type
        )
        return enabled

    @classmethod
    async def create_notification(
        cls,
        db: AsyncSession,
        *,
        recipient_user_id: str,
        notification_type: str,
        title: str,
        body: str,
        deep_link: Optional[str] = None,
        actor_user_id: Optional[str] = None,
        group_id: Optional[str] = None,
        invitation_id: Optional[str] = None,
        metadata: Optional[Dict[str, Any]] = None,
        dedupe_key: Optional[str] = None,
    ) -> Optional[Notification]:
        if not recipient_user_id:
            return None

        category_enabled, push_enabled = await cls._get_recipient_delivery_flags(
            db, recipient_user_id, notification_type
        )
        if not category_enabled:
            return None

        if dedupe_key:
            # Keep keys within Notification.dedupe_key String(128) bound strictly
            # enforced by PostgreSQL while preserving deterministic deduplication.
            if len(dedupe_key) > 120:
                dedupe_key = f"sha256:{hashlib.sha256(dedupe_key.encode('utf-8')).hexdigest()}"
            existing = await db.execute(
                select(Notification).where(
                    Notification.recipient_user_id == recipient_user_id,
                    Notification.dedupe_key == dedupe_key,
                )
            )
            found = existing.scalar_one_or_none()
            if found:
                return found

        notif = Notification(
            id=str(uuid.uuid4()),
            recipient_user_id=recipient_user_id,
            actor_user_id=actor_user_id,
            group_id=group_id,
            invitation_id=invitation_id,
            notification_type=notification_type,
            title=title[:160],
            body=body,
            deep_link=deep_link[:255] if deep_link else None,
            metadata_json=json.dumps(metadata or {}),
            dedupe_key=dedupe_key,
            is_read=False,
        )
        try:
            async with db.begin_nested():
                db.add(notif)
                await db.flush()
        except IntegrityError:
            if dedupe_key:
                existing = await db.execute(
                    select(Notification).where(
                        Notification.recipient_user_id == recipient_user_id,
                        Notification.dedupe_key == dedupe_key,
                    )
                )
                return existing.scalar_one_or_none()
            return None

        if push_enabled and PushService.is_push_configured():
            try:
                tok_res = await db.execute(
                    select(PushDeviceToken.token, PushDeviceToken.platform).where(
                        PushDeviceToken.user_id == recipient_user_id,
                        PushDeviceToken.is_active == True,
                    )
                )
                device_tokens = tuple((t, p) for t, p in tok_res.fetchall())
                if device_tokens:
                    db.info.setdefault("_pending_push_notifications", []).append(
                        PendingPushDispatch(
                            notification_id=notif.id,
                            recipient_user_id=recipient_user_id,
                            notification_type=notif.notification_type,
                            title=notif.title,
                            body=notif.body,
                            deep_link=notif.deep_link,
                            group_id=notif.group_id,
                            invitation_id=notif.invitation_id,
                            tokens=device_tokens,
                        )
                    )
            except Exception:
                # Push lookup errors never roll back or break in-app notifications.
                pass
        return notif

    @classmethod
    async def notify_member_added(
        cls,
        db: AsyncSession,
        *,
        group: Group,
        added_user: User,
        actor: User,
        was_existing_group: bool = False,
        version_token: Optional[str] = None,
    ) -> None:
        """
        Notifies the added user (GROUP_MEMBER_ADDED) and active co-members (GROUP_MEMBERSHIP_CHANGED)
        when a registered user is added directly to a group.
        """
        event_ref = version_token or f"v1:{added_user.id}"
        if added_user.id != actor.id:
            await cls.create_notification(
                db,
                recipient_user_id=added_user.id,
                actor_user_id=actor.id,
                group_id=group.id,
                notification_type=NotificationType.GROUP_MEMBER_ADDED,
                title=f"Added to {group.name}",
                body=f"{actor.full_name} added you to '{group.name}'.",
                deep_link=f"/groups/{group.id}",
                metadata={
                    "group_id": group.id,
                    "group_name": group.name,
                    "actor_id": actor.id,
                    "actor_name": actor.full_name,
                    "existing_group": was_existing_group,
                },
                dedupe_key=f"group_added:{group.id}:{added_user.id}:{event_ref}",
            )

        # Notify other existing active members about the membership change
        co_res = await db.execute(
            select(GroupMember.user_id).where(
                GroupMember.group_id == group.id,
                GroupMember.is_active == True,
                GroupMember.user_id.notin_([actor.id, added_user.id]),
            )
        )
        for (member_uid,) in co_res.fetchall():
            await cls.create_notification(
                db,
                recipient_user_id=member_uid,
                actor_user_id=actor.id,
                group_id=group.id,
                notification_type=NotificationType.GROUP_MEMBERSHIP_CHANGED,
                title=f"New member in {group.name}",
                body=f"{actor.full_name} added {added_user.full_name} to '{group.name}'.",
                deep_link=f"/groups/{group.id}",
                metadata={
                    "group_id": group.id,
                    "group_name": group.name,
                    "subject_user_id": added_user.id,
                    "subject_user_name": added_user.full_name,
                    "change": "ADDED",
                },
                dedupe_key=f"group_change_add:{group.id}:{added_user.id}:{member_uid}:{event_ref}",
            )

    @classmethod
    async def notify_invitation_sent(
        cls,
        db: AsyncSession,
        *,
        group: Group,
        invitation: GroupInvitation,
        inviter: User,
    ) -> None:
        """
        Creates an in-app notification for the invited verified user (if already registered),
        using a deterministic dedupe_key so repeated invitation calls do not spam duplicates.
        """
        clean_email = invitation.email.lower().strip()
        target_res = await db.execute(
            select(User).where(
                func.lower(User.email) == clean_email,
                User.is_active == True,
                User.is_verified == True,
            )
        )
        recipient = target_res.scalar_one_or_none()
        if not recipient or recipient.id == inviter.id:
            return

        await cls.create_notification(
            db,
            recipient_user_id=recipient.id,
            actor_user_id=inviter.id,
            group_id=group.id,
            invitation_id=invitation.id,
            notification_type=NotificationType.GROUP_INVITATION_SENT,
            title=f"Group invitation: {group.name}",
            body=f"{inviter.full_name} invited you to join '{group.name}'.",
            deep_link=f"/invitations/{invitation.id}",
            metadata={
                "group_id": group.id,
                "group_name": group.name,
                "invitation_id": invitation.id,
                "inviter_id": inviter.id,
                "inviter_name": inviter.full_name,
            },
            dedupe_key=f"inv_sent:{invitation.id}",
        )

    @classmethod
    async def notify_invitation_accepted(
        cls,
        db: AsyncSession,
        *,
        group: Group,
        invitation: Optional[GroupInvitation],
        accepted_user: User,
    ) -> None:
        """Notifies the original inviter (and active admins/members) when an invitation is accepted or code joined."""
        notified_uids: set[str] = {accepted_user.id}

        if invitation and invitation.invited_by and invitation.invited_by not in notified_uids:
            notified_uids.add(invitation.invited_by)
            await cls.create_notification(
                db,
                recipient_user_id=invitation.invited_by,
                actor_user_id=accepted_user.id,
                group_id=group.id,
                invitation_id=invitation.id,
                notification_type=NotificationType.GROUP_INVITATION_ACCEPTED,
                title=f"Invitation accepted in {group.name}",
                body=f"{accepted_user.full_name} accepted your invitation to join '{group.name}'.",
                deep_link=f"/groups/{group.id}",
                metadata={
                    "group_id": group.id,
                    "group_name": group.name,
                    "invitation_id": invitation.id,
                    "member_id": accepted_user.id,
                    "member_name": accepted_user.full_name,
                },
                dedupe_key=f"inv_accepted:{invitation.id}",
            )

        co_res = await db.execute(
            select(GroupMember).where(
                GroupMember.group_id == group.id,
                GroupMember.is_active == True,
                GroupMember.user_id.notin_(list(notified_uids)),
            )
        )
        ref_id = invitation.id if invitation else f"code:{accepted_user.id}"
        for member in co_res.scalars().all():
            if invitation is None and member.role in ("OWNER", "ADMIN"):
                ntype = NotificationType.GROUP_INVITATION_ACCEPTED
                title = f"Member joined {group.name}"
            else:
                ntype = NotificationType.GROUP_MEMBERSHIP_CHANGED
                title = f"Group membership updated in {group.name}"
            await cls.create_notification(
                db,
                recipient_user_id=member.user_id,
                actor_user_id=accepted_user.id,
                group_id=group.id,
                invitation_id=invitation.id if invitation else None,
                notification_type=ntype,
                title=title,
                body=f"{accepted_user.full_name} joined '{group.name}'.",
                deep_link=f"/groups/{group.id}",
                metadata={
                    "group_id": group.id,
                    "group_name": group.name,
                    "member_id": accepted_user.id,
                    "member_name": accepted_user.full_name,
                    "change": "JOINED",
                },
                dedupe_key=f"group_joined:{group.id}:{accepted_user.id}:{member.user_id}:{ref_id}",
            )

    @classmethod
    async def notify_membership_removed(
        cls,
        db: AsyncSession,
        *,
        group: Group,
        removed_user: User,
        actor: User,
    ) -> None:
        if removed_user.id != actor.id:
            await cls.create_notification(
                db,
                recipient_user_id=removed_user.id,
                actor_user_id=actor.id,
                group_id=group.id,
                notification_type=NotificationType.GROUP_MEMBERSHIP_CHANGED,
                title=f"Removed from {group.name}",
                body=f"{actor.full_name} removed you from '{group.name}'.",
                deep_link=f"/groups/{group.id}",
                metadata={
                    "group_id": group.id,
                    "group_name": group.name,
                    "change": "REMOVED",
                },
                dedupe_key=f"group_removed:{group.id}:{removed_user.id}:{datetime.now(timezone.utc).strftime('%Y%m%d%H%M%S')}",
            )

    @classmethod
    async def materialize_pending_invitation_notifications(
        cls,
        db: AsyncSession,
        user: User,
    ) -> int:
        """
        For a verified authenticated user, creates any missing deduplicated in-app notifications
        for active PENDING invitations addressed to their email before registration.
        """
        if not user.is_verified or not user.email or user.email.endswith("@member.evenbill.local"):
            return 0

        now = datetime.now(timezone.utc)
        inv_res = await db.execute(
            select(GroupInvitation)
            .where(
                func.lower(GroupInvitation.email) == user.email.lower().strip(),
                GroupInvitation.status == "PENDING",
            )
            .options(selectinload(GroupInvitation.group), selectinload(GroupInvitation.inviter))
        )
        created_count = 0
        for inv in inv_res.scalars().all():
            exp_at = inv.expires_at
            if exp_at and exp_at.tzinfo is None:
                exp_at = exp_at.replace(tzinfo=timezone.utc)
            if exp_at and exp_at < now:
                continue
            if not inv.group or inv.group.is_archived:
                continue
            inviter_name = inv.inviter.full_name if inv.inviter else "A group member"
            notif = await cls.create_notification(
                db,
                recipient_user_id=user.id,
                actor_user_id=inv.invited_by,
                group_id=inv.group_id,
                invitation_id=inv.id,
                notification_type=NotificationType.GROUP_INVITATION_SENT,
                title=f"Group invitation: {inv.group.name}",
                body=f"{inviter_name} invited you to join '{inv.group.name}'.",
                deep_link=f"/invitations/{inv.id}",
                metadata={
                    "group_id": inv.group_id,
                    "group_name": inv.group.name,
                    "invitation_id": inv.id,
                    "inviter_id": inv.invited_by,
                    "inviter_name": inviter_name,
                },
                dedupe_key=f"inv_sent:{inv.id}",
            )
            if notif:
                created_count += 1
        if created_count > 0:
            await db.flush()
        return created_count

    @classmethod
    async def notify_group_updated(
        cls,
        db: AsyncSession,
        *,
        group: Group,
        actor: User,
    ) -> None:
        co_res = await db.execute(
            select(GroupMember.user_id).where(
                GroupMember.group_id == group.id,
                GroupMember.is_active == True,
                GroupMember.user_id != actor.id,
            )
        )
        stamp = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
        for (member_uid,) in co_res.fetchall():
            await cls.create_notification(
                db,
                recipient_user_id=member_uid,
                actor_user_id=actor.id,
                group_id=group.id,
                notification_type=NotificationType.GROUP_UPDATED,
                title=f"Group updated: {group.name}",
                body=f"{actor.full_name} updated settings for '{group.name}'.",
                deep_link=f"/groups/{group.id}",
                metadata={
                    "group_id": group.id,
                    "group_name": group.name,
                    "actor_id": actor.id,
                },
                dedupe_key=f"grp_upd:{group.id}:{member_uid}:{stamp}",
            )

    @classmethod
    async def notify_expense_event(
        cls,
        db: AsyncSession,
        *,
        expense_id: str,
        description: str,
        amount_str: str,
        currency: str,
        group_id: Optional[str],
        actor: User,
        recipient_user_ids: List[str],
        action: str,
        version: int,
    ) -> None:
        group_name: Optional[str] = None
        if group_id:
            grp_res = await db.execute(select(Group.name).where(Group.id == group_id))
            group_name = grp_res.scalar_one_or_none()

        clean_recipients = sorted({uid for uid in recipient_user_ids if uid and uid != actor.id})
        if not clean_recipients:
            return

        if action == "DELETE":
            ntype = NotificationType.EXPENSE_DELETED
            title = f"Expense deleted: {description}"
            body = f"{actor.full_name} deleted '{description}' ({currency} {amount_str})."
        elif action == "UPDATE":
            ntype = NotificationType.EXPENSE_UPDATED
            title = f"Expense updated: {description}"
            body = f"{actor.full_name} updated '{description}' ({currency} {amount_str})."
        else:
            ntype = NotificationType.EXPENSE_ADDED
            title = f"New expense: {description}"
            ctx_label = f" in {group_name}" if group_name else ""
            body = f"{actor.full_name} added '{description}' ({currency} {amount_str}){ctx_label}."

        for uid in clean_recipients:
            await cls.create_notification(
                db,
                recipient_user_id=uid,
                actor_user_id=actor.id,
                group_id=group_id,
                notification_type=ntype,
                title=title,
                body=body,
                deep_link=f"/expenses/{expense_id}",
                metadata={
                    "expense_id": expense_id,
                    "group_id": group_id,
                    "group_name": group_name,
                    "currency": currency,
                    "amount": amount_str,
                    "action": action,
                },
                dedupe_key=f"exp:{action}:{expense_id}:v{version}:{uid}",
            )

    @classmethod
    async def notify_settlement_recorded(
        cls,
        db: AsyncSession,
        *,
        settlement_id: str,
        group_id: Optional[str],
        payer_id: str,
        recipient_id: str,
        amount_str: str,
        currency: str,
        actor: User,
    ) -> None:
        other_uid = recipient_id if actor.id == payer_id else payer_id
        if not other_uid or other_uid == actor.id:
            return
        body = (
            f"{actor.full_name} recorded a settlement of {currency} {amount_str} to you."
            if actor.id == payer_id
            else f"{actor.full_name} confirmed receiving {currency} {amount_str} from you."
        )
        await cls.create_notification(
            db,
            recipient_user_id=other_uid,
            actor_user_id=actor.id,
            group_id=group_id,
            notification_type=NotificationType.SETTLEMENT_RECORDED,
            title="Settlement recorded",
            body=body,
            deep_link=f"/groups/{group_id}" if group_id else "/overview",
            metadata={
                "settlement_id": settlement_id,
                "group_id": group_id,
                "payer_id": payer_id,
                "recipient_id": recipient_id,
                "amount": amount_str,
                "currency": currency,
            },
            dedupe_key=f"settlement:{settlement_id}:{other_uid}",
        )

    @classmethod
    async def notify_friend_request_sent(
        cls,
        db: AsyncSession,
        *,
        friendship_id: str,
        sender: User,
        recipient: User,
    ) -> Optional[Notification]:
        if not recipient.id or recipient.id == sender.id:
            return None
        return await cls.create_notification(
            db,
            recipient_user_id=recipient.id,
            actor_user_id=sender.id,
            notification_type=NotificationType.FRIEND_REQUEST_SENT,
            title="New friend request",
            body=f"{sender.full_name} sent you a friend request on EvenBill.",
            deep_link="/friends",
            metadata={
                "friendship_id": friendship_id,
                "sender_id": sender.id,
                "sender_name": sender.full_name,
            },
            dedupe_key=f"friend_req:{friendship_id}",
        )

    @classmethod
    async def notify_friend_request_accepted(
        cls,
        db: AsyncSession,
        *,
        friendship_id: str,
        accepter: User,
        requester_id: str,
    ) -> Optional[Notification]:
        if not requester_id or requester_id == accepter.id:
            return None
        return await cls.create_notification(
            db,
            recipient_user_id=requester_id,
            actor_user_id=accepter.id,
            notification_type=NotificationType.FRIEND_REQUEST_ACCEPTED,
            title="Friend request accepted",
            body=f"{accepter.full_name} accepted your friend request.",
            deep_link=f"/friends/{accepter.id}",
            metadata={
                "friendship_id": friendship_id,
                "friend_id": accepter.id,
                "friend_name": accepter.full_name,
            },
            dedupe_key=f"friend_acc:{friendship_id}",
        )

    @classmethod
    async def notify_pro_granted(
        cls,
        db: AsyncSession,
        *,
        recipient_user_id: str,
        admin_user: User,
        grant_id: str,
        horizon_label: str,
        is_extension: bool = False,
        expires_at: Optional[datetime] = None,
        is_lifetime: bool = False,
        dedupe_suffix: Optional[str] = None,
    ) -> Optional[Notification]:
        if not recipient_user_id:
            return None
        title = "Your Pro membership was extended!" if is_extension else "You're now a Pro member!"
        body = (
            f"Your EvenBill Pro access has been extended ({horizon_label}). Enjoy unlimited daily expenses, Voice AI, and Scan & Pay."
            if is_extension
            else f"An EvenBill administrator unlocked Pro access for your account ({horizon_label}). Explore Voice AI, Scan & Pay, and unlimited splits."
        )
        dedupe_key = (
            f"pro_grant:{grant_id}:{dedupe_suffix}" if dedupe_suffix else f"pro_grant:{grant_id}"
        )
        return await cls.create_notification(
            db,
            recipient_user_id=recipient_user_id,
            actor_user_id=admin_user.id,
            notification_type=NotificationType.PRO_GRANTED,
            title=title,
            body=body,
            deep_link="/account",
            metadata={
                "action": "PRO_EXTENDED" if is_extension else "PRO_GRANTED",
                "grant_id": grant_id,
                "horizon": horizon_label,
                "is_lifetime": bool(is_lifetime),
                "expires_at": expires_at.isoformat() if expires_at else None,
            },
            dedupe_key=dedupe_key,
        )

    @classmethod
    async def notify_historical_import_completed(
        cls,
        db: AsyncSession,
        *,
        batch_id: str,
        group_id: str,
        group_name: str,
        actor: User,
        recipient_user_ids: List[str],
        expense_count: int,
        payment_count: int,
        currency: str,
    ) -> None:
        unique_recipients = {uid for uid in recipient_user_ids if uid and uid != actor.id}
        if not unique_recipients:
            return
        body = (
            f"{actor.full_name} imported {expense_count} historical expenses and "
            f"{payment_count} payments into {group_name} ({currency})."
        )
        for uid in unique_recipients:
            await cls.create_notification(
                db,
                recipient_user_id=uid,
                actor_user_id=actor.id,
                group_id=group_id,
                notification_type=NotificationType.HISTORICAL_IMPORT_COMPLETED,
                title=f"Group history imported: {group_name}",
                body=body,
                deep_link=f"/groups/{group_id}",
                metadata={
                    "batch_id": batch_id,
                    "group_id": group_id,
                    "expense_count": expense_count,
                    "payment_count": payment_count,
                    "currency": currency,
                },
                dedupe_key=f"hist_import:{batch_id}:{uid}",
            )
