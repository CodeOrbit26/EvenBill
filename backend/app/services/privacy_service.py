"""
EvenBill Privacy & Compliance Service
Handles GDPR/CCPA data export, right-to-be-forgotten account anonymization,
statutory audit retention, and ledger preservation invariants.
"""

from typing import Dict, Any, Optional, List, Tuple, Callable
from datetime import datetime, timezone, date
import csv
import hashlib
import io
from decimal import Decimal
import json
import logging
import httpx
from sqlalchemy import select, update, delete, func, or_, text
from sqlalchemy.orm import selectinload
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.money import quantize_currency
from app.models.user import User, Subscription, RevokedToken
from app.models.admin import AdminSubscriptionGrant
from app.models.group import Group, GroupMember, GroupInvitation, GroupSplitTemplate
from app.models.pending_participant import GroupPendingParticipant
from app.models.friendship import Friendship
from app.models.comment import ExpenseComment
from app.models.expense import Expense, ExpensePayer, ExpenseSplit, ExpenseParticipant, Receipt
from app.models.historical_import import HistoricalBalanceAdjustment
from app.models.settlement import Settlement
from app.models.audit import FinancialAuditLog
from app.models.activity_event import ActivityEvent
from app.models.notification import Notification
from app.models.notification_preference import NotificationPreference
from app.models.push_device_token import PushDeviceToken
from app.models.support import SupportReport, SupportReportAttachment, AccountDeletionJob
from app.services.storage_service import PrivateObjectStorageService

logger = logging.getLogger(__name__)


def _iso(dt: Optional[datetime | date]) -> Optional[str]:
    return dt.isoformat() if dt is not None else None


def _safe_csv_cell(value: Any) -> str:
    if value is None:
        return ""
    text = str(value)
    if text and text[0] in ("=", "+", "-", "@", "\t", "\r"):
        # Preserve negative numbers while neutralizing formula injection strings
        if text[0] == "-":
            try:
                float(text)
                return text
            except ValueError:
                return f"'{text}"
        return f"'{text}"
    return text


class PrivacyService:
    @staticmethod
    async def export_user_data(db: AsyncSession, user: User) -> Dict[str, Any]:
        """
        Compiles all personal and authorized financial data related to the user
        into a portable JSON format adhering to GDPR Article 20 / CCPA portability.
        """
        # 1. Profile information (strictly user's own account fields, zero auth/secret fields)
        profile_data = {
            "id": user.id,
            "email": user.email,
            "full_name": user.full_name,
            "phone_number": user.phone_number,
            "avatar_url": user.avatar_url,
            "default_currency": user.default_currency,
            "is_verified": bool(user.is_verified),
            "is_pro": bool(
                any(getattr(sub, "is_pro", False) for sub in (getattr(user, "subscriptions", None) or []))
                or any(getattr(grant, "is_active", False) for grant in (getattr(user, "admin_subscription_grants", None) or []))
            ),
            "created_at": _iso(user.created_at),
            "updated_at": _iso(user.updated_at),
        }

        # 2. Active groups & memberships
        gm_stmt = (
            select(GroupMember)
            .where(GroupMember.user_id == user.id, GroupMember.is_active == True)
            .options(selectinload(GroupMember.group))
        )
        gm_res = await db.execute(gm_stmt)
        memberships = gm_res.scalars().all()
        active_group_ids = {m.group_id for m in memberships}
        groups_data = [
            {
                "group_id": m.group_id,
                "group_name": m.group.name if m.group else "Unknown",
                "group_type": m.group.group_type if m.group else None,
                "base_currency": m.group.base_currency if m.group else None,
                "role": m.role,
                "joined_at": _iso(m.joined_at),
            }
            for m in memberships
        ]

        # 3. Expenses created by, paid by, or split with the user (excluding deleted rows)
        exp_stmt = (
            select(Expense)
            .where(
                or_(
                    Expense.created_by == user.id,
                    Expense.id.in_(select(ExpensePayer.expense_id).where(ExpensePayer.user_id == user.id)),
                    Expense.id.in_(select(ExpenseSplit.expense_id).where(ExpenseSplit.user_id == user.id)),
                ),
                Expense.is_deleted == False,
            )
            .options(
                selectinload(Expense.payers),
                selectinload(Expense.splits),
            )
            .order_by(Expense.expense_date.desc(), Expense.created_at.desc())
        )
        exp_res = await db.execute(exp_stmt)
        expenses = exp_res.scalars().all()

        expenses_data = []
        for exp in expenses:
            if exp.group_id is not None and exp.group_id not in active_group_ids and exp.created_by != user.id:
                continue
            your_paid = sum((float(p.amount_paid) for p in exp.payers if p.user_id == user.id), 0.0)
            your_owed = sum((float(s.owed_amount) for s in exp.splits if s.user_id == user.id), 0.0)
            expenses_data.append({
                "id": exp.id,
                "description": exp.description,
                "transaction_type": exp.transaction_type,
                "total_amount": float(exp.total_amount),
                "currency": exp.currency,
                "base_currency_amount": float(exp.base_currency_amount),
                "exchange_rate": float(exp.exchange_rate),
                "date": _iso(exp.expense_date),
                "created_at": _iso(exp.created_at),
                "category": exp.category,
                "split_type": exp.split_type,
                "notes": exp.notes,
                "group_id": exp.group_id,
                "created_by": exp.created_by,
                "your_paid_amount": your_paid,
                "your_owed_amount": your_owed,
                "payers": [{"user_id": p.user_id, "amount": float(p.amount_paid)} for p in exp.payers],
                "splits": [{"user_id": s.user_id, "amount": float(s.owed_amount)} for s in exp.splits],
            })

        # 4. Non-deleted settlements where user is payer or recipient
        settle_stmt = (
            select(Settlement)
            .where(
                Settlement.is_deleted == False,
                or_(Settlement.payer_id == user.id, Settlement.recipient_id == user.id),
            )
            .order_by(Settlement.settled_at.desc())
        )
        settle_res = await db.execute(settle_stmt)
        settlements = settle_res.scalars().all()
        settlements_data = [
            {
                "id": s.id,
                "group_id": s.group_id,
                "payer_id": s.payer_id,
                "recipient_id": s.recipient_id,
                "direction": "OUTGOING" if s.payer_id == user.id else "INCOMING",
                "amount": float(s.amount),
                "currency": s.currency,
                "payment_method": s.payment_method,
                "transaction_reference": s.transaction_reference,
                "notes": s.notes,
                "settled_at": _iso(s.settled_at),
                "created_at": _iso(s.settled_at),
            }
            for s in settlements
        ]

        # 5. Non-deleted receipts uploaded by user (uses Receipt.uploaded_at, never created_at)
        rec_stmt = (
            select(Receipt)
            .where(Receipt.user_id == user.id, Receipt.is_deleted == False)
            .order_by(Receipt.uploaded_at.desc())
        )
        rec_res = await db.execute(rec_stmt)
        receipts = rec_res.scalars().all()
        receipts_data = [
            {
                "id": r.id,
                "expense_id": r.expense_id,
                "file_name": r.file_name,
                "mime_type": r.mime_type,
                "file_size_bytes": r.file_size_bytes,
                "ocr_status": r.ocr_status,
                "extracted_merchant": r.extracted_merchant,
                "extracted_total": float(r.extracted_total) if r.extracted_total is not None else None,
                "extracted_currency": r.extracted_currency,
                "uploaded_at": _iso(r.uploaded_at),
            }
            for r in receipts
        ]

        # 6. Notification preferences (booleans only, no device tokens)
        pref_res = await db.execute(
            select(NotificationPreference).where(NotificationPreference.user_id == user.id)
        )
        pref = pref_res.scalar_one_or_none()
        notification_preferences_data = (
            {
                "push_enabled": bool(pref.push_enabled),
                "expense_added": bool(pref.expense_added),
                "settlement_recorded": bool(pref.settlement_recorded),
                "group_invitations": bool(pref.group_invitations),
                "weekly_digest": bool(pref.weekly_digest),
                "updated_at": _iso(pref.updated_at),
            }
            if pref
            else {
                "push_enabled": False,
                "expense_added": True,
                "settlement_recorded": True,
                "group_invitations": True,
                "weekly_digest": True,
                "updated_at": None,
            }
        )

        # 7. Authorized activity events created by user
        act_res = await db.execute(
            select(ActivityEvent)
            .where(ActivityEvent.user_id == user.id)
            .order_by(ActivityEvent.occurred_at.desc())
            .limit(200)
        )
        activity_data = [
            {
                "id": ev.id,
                "group_id": ev.group_id,
                "event_type": ev.event_type,
                "summary": ev.summary,
                "occurred_at": _iso(ev.occurred_at),
            }
            for ev in act_res.scalars().all()
        ]

        # 8. Subscriptions
        sub_stmt = select(Subscription).where(Subscription.user_id == user.id)
        sub_res = await db.execute(sub_stmt)
        subscriptions = sub_res.scalars().all()
        subs_data = [
            {
                "id": sub.id,
                "tier": sub.tier,
                "status": sub.status,
                "created_at": _iso(sub.created_at),
                "expires_at": _iso(sub.expires_at),
            }
            for sub in subscriptions
        ]

        return {
            "export_version": "1.1",
            "exported_at": datetime.now(timezone.utc).isoformat(),
            "profile": profile_data,
            "groups": groups_data,
            "expenses": expenses_data,
            "settlements": settlements_data,
            "receipts": receipts_data,
            "notification_preferences": notification_preferences_data,
            "activity_records": activity_data,
            "subscriptions": subs_data,
        }

    @staticmethod
    def export_to_csv(export_payload: Dict[str, Any]) -> str:
        """Serializes the portable export dictionary into a UTF-8 CSV ledger."""
        buf = io.StringIO()
        writer = csv.writer(buf)
        writer.writerow([
            "record_type",
            "id",
            "date",
            "title_or_method",
            "category_or_status",
            "group_id",
            "amount",
            "currency",
            "your_paid_or_role",
            "your_owed_or_direction",
            "details",
        ])

        for grp in export_payload.get("groups", []):
            writer.writerow([
                "GROUP",
                _safe_csv_cell(grp.get("group_id")),
                _safe_csv_cell(grp.get("joined_at")),
                _safe_csv_cell(grp.get("group_name")),
                _safe_csv_cell(grp.get("group_type")),
                _safe_csv_cell(grp.get("group_id")),
                "",
                _safe_csv_cell(grp.get("base_currency")),
                _safe_csv_cell(grp.get("role")),
                "",
                "",
            ])

        for exp in export_payload.get("expenses", []):
            writer.writerow([
                "EXPENSE",
                _safe_csv_cell(exp.get("id")),
                _safe_csv_cell(exp.get("date")),
                _safe_csv_cell(exp.get("description")),
                _safe_csv_cell(exp.get("category")),
                _safe_csv_cell(exp.get("group_id")),
                _safe_csv_cell(exp.get("total_amount")),
                _safe_csv_cell(exp.get("currency")),
                _safe_csv_cell(exp.get("your_paid_amount")),
                _safe_csv_cell(exp.get("your_owed_amount")),
                _safe_csv_cell(exp.get("notes")),
            ])

        for stl in export_payload.get("settlements", []):
            writer.writerow([
                "SETTLEMENT",
                _safe_csv_cell(stl.get("id")),
                _safe_csv_cell(stl.get("settled_at") or stl.get("created_at")),
                _safe_csv_cell(stl.get("payment_method")),
                _safe_csv_cell(stl.get("transaction_reference")),
                _safe_csv_cell(stl.get("group_id")),
                _safe_csv_cell(stl.get("amount")),
                _safe_csv_cell(stl.get("currency")),
                _safe_csv_cell(stl.get("payer_id")),
                _safe_csv_cell(stl.get("direction")),
                _safe_csv_cell(stl.get("notes")),
            ])

        for rec in export_payload.get("receipts", []):
            writer.writerow([
                "RECEIPT",
                _safe_csv_cell(rec.get("id")),
                _safe_csv_cell(rec.get("uploaded_at")),
                _safe_csv_cell(rec.get("file_name")),
                _safe_csv_cell(rec.get("ocr_status")),
                _safe_csv_cell(rec.get("expense_id")),
                _safe_csv_cell(rec.get("extracted_total")),
                _safe_csv_cell(rec.get("extracted_currency")),
                _safe_csv_cell(rec.get("extracted_merchant")),
                "",
                _safe_csv_cell(rec.get("mime_type")),
            ])

        return buf.getvalue()

    @staticmethod
    async def revoke_all_user_sessions(
        db: AsyncSession,
        user: User,
        *,
        revocation_jti: Optional[str] = None,
        token_exp: Optional[float] = None,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
    ) -> Dict[str, Any]:
        """Revokes all active sessions for a user locally and in Supabase Auth when configured."""
        now = datetime.now(timezone.utc)
        user.session_valid_after = now

        if revocation_jti:
            existing_rev = (
                await db.execute(select(RevokedToken.id).where(RevokedToken.jti == revocation_jti))
            ).scalar_one_or_none()
            if existing_rev is None:
                exp_dt = (
                    datetime.fromtimestamp(float(token_exp), tz=timezone.utc)
                    if token_exp
                    else now
                )
                db.add(
                    RevokedToken(
                        jti=revocation_jti[:64],
                        user_id=user.id,
                        revoked_at=now,
                        expires_at=exp_dt,
                    )
                )

        await db.commit()

        supabase_revoked = False
        if (settings.SUPABASE_URL or "").strip() and (settings.SUPABASE_SERVICE_ROLE_KEY or "").strip():
            base_url = settings.SUPABASE_URL.rstrip("/")
            headers = {
                "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
                "apikey": settings.SUPABASE_SERVICE_ROLE_KEY,
                "Content-Type": "application/json",
            }
            client_ctx = (
                http_client_factory()
                if http_client_factory is not None
                else httpx.AsyncClient(timeout=10.0)
            )
            try:
                async with client_ctx as client:
                    res = await client.post(
                        f"{base_url}/auth/v1/admin/users/{user.id}/logout",
                        headers=headers,
                    )
                    supabase_revoked = res.status_code in (200, 204, 404)
            except Exception as exc:
                logger.warning("[Auth] Supabase global logout failed for %s: %s", user.id, exc)

        return {
            "revoked": True,
            "session_valid_after": now.isoformat(),
            "supabase_sessions_revoked": supabase_revoked,
        }

    @staticmethod
    async def _delete_supabase_auth_user(
        user_id: str,
        *,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
    ) -> Tuple[bool, Optional[str]]:
        if not (settings.SUPABASE_URL or "").strip() or not (settings.SUPABASE_SERVICE_ROLE_KEY or "").strip():
            # Not configured in unit test/local dev mode
            return True, None
        base_url = settings.SUPABASE_URL.rstrip("/")
        headers = {
            "Authorization": f"Bearer {settings.SUPABASE_SERVICE_ROLE_KEY}",
            "apikey": settings.SUPABASE_SERVICE_ROLE_KEY,
        }
        client_ctx = (
            http_client_factory()
            if http_client_factory is not None
            else httpx.AsyncClient(timeout=15.0)
        )
        try:
            async with client_ctx as client:
                res = await client.delete(
                    f"{base_url}/auth/v1/admin/users/{user_id}",
                    headers=headers,
                )
                if res.status_code in (200, 204, 404):
                    return True, None
                return False, f"Supabase Auth deletion returned HTTP {res.status_code}"
        except Exception as exc:
            return False, f"Supabase Auth deletion error: {type(exc).__name__}"

    @staticmethod
    async def _enable_system_group_mutation(db: AsyncSession) -> None:
        """Sets transaction-local GUC permitting trusted backend group lifecycle transitions on PostgreSQL."""
        bind = db.get_bind()
        if bind is not None and bind.dialect.name == "postgresql":
            await db.execute(
                text("SELECT set_config('app.evenbill_system_mutation', 'true', true)")
            )

    @classmethod
    async def check_account_deletion_eligibility(
        cls,
        db: AsyncSession,
        user: User,
    ) -> Dict[str, Any]:
        """
        Inspects Super Admin status, active group balances/sole-ownership obligations,
        and direct 1-on-1 balances to block user self-deletion until settled/transferred.
        """
        from app.api.deps import is_user_super_admin
        from app.services.ledger_service import LedgerService

        clean_email = (user.email or "").strip().lower()
        is_admin = is_user_super_admin(user) or (
            clean_email in settings.super_admin_emails and bool(user.is_active)
        )
        blockers: List[Dict[str, Any]] = []
        if is_admin:
            blockers.append({
                "code": "SUPER_ADMIN_SELF_DELETE_FORBIDDEN",
                "title": "Super Admin protection active",
                "detail": "Super Admin accounts cannot be self-deleted.",
                "action_required": "Super Admin access cannot be removed from this screen.",
                "group_id": None,
                "group_name": None,
                "net_balance": None,
                "currency": None,
            })
            return {
                "eligible": False,
                "blockers": blockers,
                "summary_message": "Super Admin accounts cannot be self-deleted.",
            }

        mem_stmt = (
            select(GroupMember, Group)
            .join(Group, Group.id == GroupMember.group_id)
            .where(
                GroupMember.user_id == user.id,
                GroupMember.is_active == True,
                Group.is_archived == False,
            )
        )
        group_rows = (await db.execute(mem_stmt)).all()
        active_groups = [grp for _, grp in group_rows]

        if active_groups:
            group_ids = [grp.id for grp in active_groups]
            all_gm_rows = (
                await db.execute(
                    select(GroupMember).where(
                        GroupMember.group_id.in_(group_ids),
                        GroupMember.is_active == True,
                    )
                )
            ).scalars().all()
            members_by_group: Dict[str, List[GroupMember]] = {}
            for gm in all_gm_rows:
                members_by_group.setdefault(gm.group_id, []).append(gm)

            batch_balances = await LedgerService.get_groups_net_balances_batch(
                db, active_groups
            )
            for grp in active_groups:
                net_map, currency = batch_balances.get(
                    grp.id, ({}, grp.base_currency or "USD")
                )
                net_val = quantize_currency(net_map.get(user.id, Decimal("0")), currency)
                if abs(net_val) > Decimal("0.01"):
                    if net_val < Decimal("0"):
                        detail = (
                            f"You owe {currency} {abs(net_val):.2f} in \"{grp.name}\"."
                        )
                        action = f"Settle your outstanding balance in \"{grp.name}\" first."
                    else:
                        detail = (
                            f"You are owed {currency} {net_val:.2f} in \"{grp.name}\"."
                        )
                        action = f"Record or settle remaining dues in \"{grp.name}\" first."
                    blockers.append({
                        "code": "UNSETTLED_GROUP_BALANCE",
                        "title": f"Unsettled balance in {grp.name}",
                        "detail": detail,
                        "action_required": action,
                        "group_id": grp.id,
                        "group_name": grp.name,
                        "net_balance": float(net_val),
                        "currency": currency,
                    })

                grp_members = members_by_group.get(grp.id, [])
                active_owners = [
                    m for m in grp_members if (m.role or "").upper() == "OWNER"
                ]
                other_members = [m for m in grp_members if m.user_id != user.id]
                is_sole_owner = (
                    other_members
                    and len(active_owners) == 1
                    and active_owners[0].user_id == user.id
                )
                if is_sole_owner:
                    blockers.append({
                        "code": "SOLE_GROUP_OWNER",
                        "title": f"Group ownership in {grp.name}",
                        "detail": (
                            f"You are the only active owner of \"{grp.name}\" "
                            f"({len(other_members)} other member(s))."
                        ),
                        "action_required": (
                            f"Transfer ownership of \"{grp.name}\" to another member "
                            "or archive the group before deleting your account."
                        ),
                        "group_id": grp.id,
                        "group_name": grp.name,
                        "net_balance": float(net_val),
                        "currency": currency,
                    })

        target_curr = (user.default_currency or "USD").upper().strip()
        bilateral, _, _, _ = await LedgerService.get_direct_bilateral_overview(
            db, user.id, target_currency=target_curr
        )
        unsettled_cids = [
            cid
            for cid, amt in bilateral.items()
            if abs(quantize_currency(amt, target_curr)) > Decimal("0.01")
        ]
        if unsettled_cids:
            cp_rows = (
                await db.execute(select(User.id, User.full_name).where(User.id.in_(unsettled_cids)))
            ).all()
            cp_names = {r[0]: r[1] for r in cp_rows}
            for cid in unsettled_cids:
                amt = quantize_currency(bilateral[cid], target_curr)
                name = cp_names.get(cid, "a friend")
                detail = (
                    f"You owe {name} {target_curr} {abs(amt):.2f} on direct expenses."
                    if amt < Decimal("0")
                    else f"{name} owes you {target_curr} {amt:.2f} on direct expenses."
                )
                blockers.append({
                    "code": "UNSETTLED_DIRECT_BALANCE",
                    "title": f"Unsettled direct balance with {name}",
                    "detail": detail,
                    "action_required": f"Settle direct 1-on-1 balance with {name} first.",
                    "group_id": None,
                    "group_name": None,
                    "net_balance": float(amt),
                    "currency": target_curr,
                })

        if blockers:
            return {
                "eligible": False,
                "blockers": blockers,
                "summary_message": blockers[0]["detail"] + " " + blockers[0]["action_required"],
            }
        return {
            "eligible": True,
            "blockers": [],
            "summary_message": None,
        }

    @staticmethod
    async def _collect_and_transfer_groups(
        db: AsyncSession,
        user_id: str,
    ) -> int:
        """
        Transfers ownership/admin roles on shared groups and deletes empty solo groups
        or archives solo ledger groups cleanly while honoring PostgreSQL triggers.
        """
        await PrivacyService._enable_system_group_mutation(db)
        created_group_ids = set(
            (await db.execute(select(Group.id).where(Group.created_by == user_id))).scalars().all()
        )
        member_group_ids = set(
            (await db.execute(select(GroupMember.group_id).where(GroupMember.user_id == user_id))).scalars().all()
        )
        all_group_ids = created_group_ids | member_group_ids
        deleted_groups = 0

        for group_id in all_group_ids:
            group = await db.get(Group, group_id)
            if group is None:
                continue

            other_active_members = (
                await db.execute(
                    select(GroupMember)
                    .where(
                        GroupMember.group_id == group_id,
                        GroupMember.user_id != user_id,
                        GroupMember.is_active == True,
                    )
                    .order_by(GroupMember.joined_at.asc())
                )
            ).scalars().all()

            if other_active_members:
                # Choose OWNER first, then ADMIN, then earliest MEMBER
                role_rank = {"OWNER": 0, "ADMIN": 1, "MEMBER": 2}
                sorted_candidates = sorted(
                    other_active_members,
                    key=lambda m: (role_rank.get((m.role or "").upper(), 9), m.joined_at),
                )
                successor = sorted_candidates[0]
                # Promote successor to OWNER and flush FIRST so remaining_owners >= 1 holds unconditionally
                if not any((m.role or "").upper() == "OWNER" for m in other_active_members):
                    successor.role = "OWNER"
                    await db.flush()
                if group.created_by == user_id:
                    group.created_by = successor.user_id
                    await db.flush()
                await db.execute(
                    update(GroupSplitTemplate)
                    .where(
                        GroupSplitTemplate.group_id == group_id,
                        GroupSplitTemplate.created_by == user_id,
                    )
                    .values(created_by=successor.user_id)
                )
                await db.execute(
                    update(GroupMember)
                    .where(GroupMember.group_id == group_id, GroupMember.user_id == user_id)
                    .values(is_active=False)
                )
                await db.flush()
            else:
                has_expense = (
                    await db.execute(select(Expense.id).where(Expense.group_id == group_id).limit(1))
                ).scalar_one_or_none() is not None
                has_settlement = (
                    await db.execute(select(Settlement.id).where(Settlement.group_id == group_id).limit(1))
                ).scalar_one_or_none() is not None
                has_hist_adj = (
                    await db.execute(
                        select(HistoricalBalanceAdjustment.id)
                        .where(HistoricalBalanceAdjustment.group_id == group_id)
                        .limit(1)
                    )
                ).scalar_one_or_none() is not None

                if not has_expense and not has_settlement and not has_hist_adj:
                    await db.execute(delete(GroupSplitTemplate).where(GroupSplitTemplate.group_id == group_id))
                    await db.execute(delete(GroupInvitation).where(GroupInvitation.group_id == group_id))
                    await db.execute(delete(GroupPendingParticipant).where(GroupPendingParticipant.group_id == group_id))
                    await db.execute(delete(Notification).where(Notification.group_id == group_id))
                    await db.execute(delete(ActivityEvent).where(ActivityEvent.group_id == group_id))
                    await db.execute(delete(GroupMember).where(GroupMember.group_id == group_id))
                    await db.execute(delete(Group).where(Group.id == group_id))
                    await db.flush()
                    deleted_groups += 1
                else:
                    group.is_archived = True
                    await db.flush()
                    await db.execute(
                        update(GroupMember)
                        .where(GroupMember.group_id == group_id, GroupMember.user_id == user_id)
                        .values(is_active=False)
                    )
                    await db.flush()

        return deleted_groups

    @classmethod
    async def delete_and_anonymize_user(
        cls,
        db: AsyncSession,
        user: User,
        *,
        revocation_jti: Optional[str] = None,
        token_exp: Optional[float] = None,
        force_admin_removal: bool = False,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
    ) -> Dict[str, Any]:
        """
        Implements complete account deletion while enforcing the shared ledger invariant:
        - Rejects user self-deletion if Super Admin or unsettled balances/sole ownership exist
        - Supports Super Admin forced removal (`force_admin_removal=True`) preserving shared debt
        - Deletes all user-owned storage media (avatars, receipts, support attachments)
        - Transfers ownership on active shared groups & cleans empty solo groups
        - Deletes personal/social rows and scrubs profile PII ("Former Member")
        - Removes Supabase Auth identity (`auth.users`) via Admin API with durable retry queue
        """
        from fastapi import HTTPException, status

        user_id = user.id
        orig_email = (user.email or "").lower().strip()
        now = datetime.now(timezone.utc)

        # Idempotent guard if account already anonymized/deleted
        if not user.is_active and orig_email.startswith("deleted_") and "@anonymized.evenbill.app" in orig_email:
            return {
                "status": "anonymized_and_deleted",
                "user_id": user_id,
                "already_deleted": True,
                "message": "Account has already been deleted and anonymized.",
            }

        if not force_admin_removal:
            eligibility = await cls.check_account_deletion_eligibility(db, user)
            if not eligibility["eligible"]:
                blockers = eligibility["blockers"]
                first = blockers[0]
                if first["code"] == "SUPER_ADMIN_SELF_DELETE_FORBIDDEN":
                    raise HTTPException(
                        status_code=status.HTTP_403_FORBIDDEN,
                        detail={
                            "code": first["code"],
                            "message": first["detail"],
                            "blockers": blockers,
                        },
                    )
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail={
                        "code": first["code"],
                        "message": eligibility["summary_message"]
                        or "Resolve unsettled balances and group ownership before deleting your account.",
                        "blockers": blockers,
                    },
                )

        # 1. Collect all storage keys owned by the user prior to DB cleanup
        storage_targets: List[Dict[str, str]] = []
        if getattr(user, "avatar_storage_key", None):
            storage_targets.append(
                {"bucket": settings.STORAGE_PRIVATE_BUCKET, "key": str(user.avatar_storage_key)}
            )

        receipt_keys = (
            await db.execute(select(Receipt.s3_key).where(Receipt.user_id == user_id))
        ).scalars().all()
        for r_key in receipt_keys:
            if isinstance(r_key, str) and r_key.strip() and not r_key.strip().startswith("http"):
                storage_targets.append({"bucket": settings.S3_BUCKET, "key": r_key.strip()})

        support_att_rows = (
            await db.execute(
                select(
                    SupportReportAttachment.storage_bucket,
                    SupportReportAttachment.storage_key,
                ).where(SupportReportAttachment.user_id == user_id)
            )
        ).all()
        for bucket_name, att_key in support_att_rows:
            if isinstance(att_key, str) and att_key.strip():
                storage_targets.append(
                    {
                        "bucket": bucket_name or settings.STORAGE_PRIVATE_BUCKET,
                        "key": att_key.strip(),
                    }
                )

        # 2. Record durable non-PII AccountDeletionJob
        deletion_job = AccountDeletionJob(
            subject_hash=hashlib.sha256(user_id.encode("utf-8")).hexdigest(),
            target_user_id=user_id,
            status="PENDING",
            storage_keys_json=json.dumps(storage_targets),
            auth_deleted=False,
        )
        db.add(deletion_job)
        await db.flush()

        # 3. Transfer ownership on shared groups & delete empty solo groups
        await cls._collect_and_transfer_groups(db, user_id)

        # 4. Delete strictly personal / social rows & scrub references
        await db.execute(
            delete(PushDeviceToken).where(PushDeviceToken.user_id == user_id)
        )
        await db.execute(
            delete(NotificationPreference).where(NotificationPreference.user_id == user_id)
        )
        await db.execute(
            delete(Notification).where(Notification.recipient_user_id == user_id)
        )
        await db.execute(
            update(Notification)
            .where(Notification.actor_user_id == user_id)
            .values(actor_user_id=None)
        )
        await db.execute(
            delete(Friendship).where(
                or_(Friendship.user_id == user_id, Friendship.friend_id == user_id)
            )
        )
        await db.execute(
            delete(GroupInvitation).where(
                or_(
                    GroupInvitation.invited_by == user_id,
                    func.lower(GroupInvitation.email) == orig_email,
                )
            )
        )
        await db.execute(
            update(GroupPendingParticipant)
            .where(GroupPendingParticipant.claimed_by_user_id == user_id)
            .values(
                claimed_by_user_id=None,
                email=None,
                phone_number=None,
                display_name="Former Member",
            )
        )
        await db.execute(
            delete(ActivityEvent).where(ActivityEvent.user_id == user_id)
        )
        await db.execute(
            update(ExpenseComment)
            .where(ExpenseComment.user_id == user_id)
            .values(is_deleted=True, content="[Deleted]", updated_at=now)
        )
        await db.execute(
            delete(SupportReportAttachment).where(SupportReportAttachment.user_id == user_id)
        )
        await db.execute(
            delete(SupportReport).where(SupportReport.user_id == user_id)
        )
        await db.execute(
            delete(ExpenseParticipant).where(ExpenseParticipant.user_id == user_id)
        )

        # Cancel subscriptions & revoke manual grants
        await db.execute(
            update(Subscription)
            .where(Subscription.user_id == user_id)
            .values(
                status="CANCELED",
                expires_at=now,
                cancel_at_period_end=True,
                original_transaction_id=None,
                updated_at=now,
            )
        )
        await db.execute(
            update(AdminSubscriptionGrant)
            .where(
                AdminSubscriptionGrant.user_id == user_id,
                AdminSubscriptionGrant.revoked_at.is_(None),
            )
            .values(
                revoked_at=now,
                revoke_reason="Account permanently deleted by user",
                updated_at=now,
            )
        )

        # Soft-delete and scrub OCR payloads on user receipts
        await db.execute(
            update(Receipt)
            .where(Receipt.user_id == user_id)
            .values(
                is_deleted=True,
                deleted_at=now,
                raw_ocr_payload=None,
                extracted_merchant=None,
                file_name="deleted",
            )
        )

        # Revoke caller token if available
        if revocation_jti:
            existing_rev = (
                await db.execute(select(RevokedToken.id).where(RevokedToken.jti == revocation_jti))
            ).scalar_one_or_none()
            if existing_rev is None:
                exp_dt = (
                    datetime.fromtimestamp(float(token_exp), tz=timezone.utc)
                    if token_exp
                    else now
                )
                db.add(
                    RevokedToken(
                        jti=revocation_jti[:64],
                        user_id=user_id,
                        revoked_at=now,
                        expires_at=exp_dt,
                    )
                )

        # 5. Scrub all PII from Profile while retaining UUID key for ledger integrity ("Former Member")
        user.email = f"deleted_{user_id}@anonymized.evenbill.app"
        user.full_name = "Former Member"
        user.phone_number = None
        user.avatar_url = None
        user.google_avatar_url = None
        user.avatar_storage_key = None
        user.hashed_password = None
        user.is_active = False
        user.is_verified = False
        user.session_valid_after = now

        # Append non-PII financial compliance audit log entry
        db.add(
            FinancialAuditLog(
                entity_type="USER",
                entity_id=user_id,
                action="ANONYMIZE_ACCOUNT_DELETION",
                performed_by=user_id,
                previous_state=json.dumps({"status": "active"}),
                new_state=json.dumps({"status": "anonymized", "is_active": False}),
            )
        )

        await db.commit()
        from app.core.redis_store import shared_store
        affected_cache_uids = {user_id}
        co_member_res = await db.execute(
            select(GroupMember.user_id).where(
                GroupMember.group_id.in_(
                    select(GroupMember.group_id).where(GroupMember.user_id == user_id)
                )
            )
        )
        affected_cache_uids.update(r[0] for r in co_member_res.fetchall() if r[0])
        await shared_store.bump_cache_version("sync", affected_cache_uids)
        await shared_store.bump_cache_version("notif", affected_cache_uids)

        # 6. Execute external cleanups (storage objects + Supabase Auth user delete)
        deleted_storage_count = 0
        remaining_targets: List[Dict[str, str]] = []
        by_bucket: Dict[str, List[str]] = {}
        for item in storage_targets:
            by_bucket.setdefault(item["bucket"], []).append(item["key"])
        for bucket_name, keys in by_bucket.items():
            del_keys, fail_keys = await PrivateObjectStorageService.delete_objects(
                bucket=bucket_name,
                storage_keys=keys,
            )
            deleted_storage_count += len(del_keys)
            for fk in fail_keys:
                remaining_targets.append({"bucket": bucket_name, "key": fk})

        auth_deleted, auth_error = await cls._delete_supabase_auth_user(
            user_id,
            http_client_factory=http_client_factory,
        )

        deletion_job.storage_keys_json = json.dumps(remaining_targets)
        deletion_job.auth_deleted = auth_deleted
        if not remaining_targets and auth_deleted:
            deletion_job.status = "COMPLETED"
            deletion_job.completed_at = datetime.now(timezone.utc)
            deletion_job.last_error = None
        else:
            deletion_job.status = "PARTIAL_RETRY_NEEDED"
            deletion_job.retry_count += 1
            deletion_job.last_error = auth_error or "Pending storage cleanup retry"
        await db.commit()

        return {
            "status": "anonymized_and_deleted",
            "user_id": user_id,
            "deletion_job_id": deletion_job.id,
            "storage_deleted_count": deleted_storage_count,
            "auth_user_deleted": auth_deleted,
            "message": "Account has been permanently deleted, PII erased, and shared financial ledger integrity preserved.",
        }

    @classmethod
    async def retry_pending_deletion_jobs(
        cls,
        db: AsyncSession,
        *,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
    ) -> int:
        """Idempotently retries any incomplete external storage or Supabase Auth deletion jobs."""
        jobs = (
            await db.execute(
                select(AccountDeletionJob).where(
                    AccountDeletionJob.status.in_(["PENDING", "PARTIAL_RETRY_NEEDED"])
                )
            )
        ).scalars().all()
        completed = 0
        for job in jobs:
            try:
                targets = json.loads(job.storage_keys_json or "[]")
            except Exception:
                targets = []
            remaining: List[Dict[str, str]] = []
            by_bucket: Dict[str, List[str]] = {}
            for item in targets:
                if isinstance(item, dict) and item.get("key"):
                    by_bucket.setdefault(item.get("bucket") or settings.STORAGE_PRIVATE_BUCKET, []).append(
                        item["key"]
                    )
            for bucket_name, keys in by_bucket.items():
                _, fail_keys = await PrivateObjectStorageService.delete_objects(
                    bucket=bucket_name,
                    storage_keys=keys,
                )
                for fk in fail_keys:
                    remaining.append({"bucket": bucket_name, "key": fk})

            auth_ok = job.auth_deleted
            auth_err: Optional[str] = None
            if not auth_ok and job.target_user_id:
                auth_ok, auth_err = await cls._delete_supabase_auth_user(
                    job.target_user_id,
                    http_client_factory=http_client_factory,
                )

            job.storage_keys_json = json.dumps(remaining)
            job.auth_deleted = auth_ok
            job.retry_count += 1
            if not remaining and auth_ok:
                job.status = "COMPLETED"
                job.completed_at = datetime.now(timezone.utc)
                job.last_error = None
                completed += 1
            else:
                job.status = "PARTIAL_RETRY_NEEDED"
                job.last_error = auth_err or "Storage cleanup retry pending"
        await db.commit()
        return completed
