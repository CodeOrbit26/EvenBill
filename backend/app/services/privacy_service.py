"""
EvenBill Privacy & Compliance Service
Handles GDPR/CCPA data export, right-to-be-forgotten account anonymization,
statutory audit retention, and ledger preservation invariants.
"""

from typing import Dict, Any, Optional
from datetime import datetime, timezone, date
import csv
import io
import json
from sqlalchemy import select, update, or_
from sqlalchemy.orm import selectinload
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.user import User, Subscription
from app.models.group import GroupMember
from app.models.expense import Expense, ExpensePayer, ExpenseSplit, Receipt
from app.models.settlement import Settlement
from app.models.audit import FinancialAuditLog
from app.models.activity_event import ActivityEvent
from app.models.notification_preference import NotificationPreference
from app.models.push_device_token import PushDeviceToken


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
    async def delete_and_anonymize_user(db: AsyncSession, user: User) -> Dict[str, Any]:
        """
        Implements GDPR Article 17 Right to Erasure while enforcing the
        CRITICAL FINANCIAL INVARIANT:
        Ledger balance conservation requires that historical transaction rows
        remain immutable so other group members' balances are not corrupted.
        
        The user profile is scrubbed of all PII, password hash is destroyed,
        and account is deactivated.
        """
        old_email = user.email
        anonymized_tag = user.id[:8]

        # Scrub PII
        user.email = f"deleted_{anonymized_tag}@anonymized.evenbill.app"
        user.full_name = "Former Member"
        user.phone_number = None
        user.avatar_url = None
        user.hashed_password = None
        user.is_active = False
        user.is_verified = False

        # Soft-delete all receipts owned by this user
        now = datetime.now(timezone.utc)
        await db.execute(
            update(Receipt)
            .where(Receipt.user_id == user.id)
            .values(is_deleted=True, deleted_at=now)
        )

        # Deactivate group memberships and push tokens
        await db.execute(
            update(GroupMember)
            .where(GroupMember.user_id == user.id)
            .values(is_active=False)
        )
        await db.execute(
            update(PushDeviceToken)
            .where(PushDeviceToken.user_id == user.id, PushDeviceToken.is_active == True)
            .values(is_active=False, updated_at=now)
        )

        # Audit log of anonymization
        db.add(FinancialAuditLog(
            entity_type="USER",
            entity_id=user.id,
            action="ANONYMIZE_ACCOUNT_DELETION",
            performed_by=user.id,
            previous_state=json.dumps({"status": "active"}),
            new_state=json.dumps({"status": "anonymized", "is_active": False})
        ))

        await db.commit()

        return {
            "status": "anonymized_and_deleted",
            "user_id": user.id,
            "message": "Account has been scrubbed of PII and permanently deactivated. Historical ledger invariant preserved."
        }
