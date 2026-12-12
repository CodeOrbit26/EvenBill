"""
EvenBill Financial Ledger Service
Executes atomic expense mutations, validation invariants, remainder distribution,
bilateral balances, and debt simplification with strict financial correctness.
"""

import json
from decimal import Decimal
from typing import List, Dict, Tuple, Optional, Any, Set, Iterable
from datetime import datetime, timezone
from sqlalchemy import (
    Numeric,
    String,
    and_,
    cast,
    exists,
    func,
    inspect as sa_inspect,
    literal,
    null,
    or_,
    select,
    union,
    union_all,
)
from sqlalchemy.orm import selectinload, aliased
from sqlalchemy.ext.asyncio import AsyncSession
from fastapi import HTTPException, status

from app.core.money import MoneyEngine, quantize_currency, ItemizedEntry, to_minor_units, from_minor_units
from app.core.redis_store import shared_store
from app.core.simplification import DebtSimplifier, SimplifiedDebt, BilateralDebt
from app.models.user import User
from app.models.friendship import Friendship
from app.models.group import Group, GroupMember
from app.models.expense import Expense, ExpensePayer, ExpenseSplit, ExpenseParticipant
from app.models.historical_import import HistoricalBalanceAdjustment, HistoricalBalanceEntry
from app.models.settlement import Settlement
from app.models.audit import FinancialAuditLog
from app.schemas.expense import ExpenseCreate, ExpenseUpdate
from app.schemas.settlement import SettlementCreate
from app.services.fx_service import FXService, UnsupportedCurrencyPairError


class LedgerService:
    @staticmethod
    def _get_verified_rate(from_currency: str, to_currency: str) -> Decimal:
        """Resolves a verified conversion rate or raises HTTP 422 on unsupported pairs."""
        src = from_currency.upper().strip()
        dst = to_currency.upper().strip()
        if src == dst:
            return Decimal("1.0")
        try:
            rate_info = FXService.get_verified_rate(src, dst)
        except UnsupportedCurrencyPairError as exc:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=str(exc),
            )
        assert rate_info.rate is not None
        return rate_info.rate

    @staticmethod
    def _convert_amount(amount: Decimal, from_currency: str, to_currency: str) -> Decimal:
        """Converts [amount] into [to_currency] using verified FX rates and target quantization."""
        src = from_currency.upper().strip()
        dst = to_currency.upper().strip()
        if src == dst:
            return quantize_currency(amount, dst)
        try:
            return FXService.convert(amount, src, dst).converted_amount
        except UnsupportedCurrencyPairError as exc:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=str(exc),
            )

    @staticmethod
    def _convert_allocations_preserving_total(
        entries: List[Tuple[str, Decimal]],
        rate: Decimal,
        target_total: Decimal,
        target_currency: str,
    ) -> List[Tuple[str, Decimal]]:
        """Converts per-user amounts by [rate] while preserving exact sum == [target_total]."""
        converted: List[Tuple[str, Decimal]] = [
            (uid, quantize_currency(amt * rate, target_currency)) for uid, amt in entries
        ]
        if not converted:
            return converted
        diff = target_total - sum(amt for _, amt in converted)
        if diff != Decimal("0"):
            idx = max(range(len(converted)), key=lambda i: abs(converted[i][1]))
            uid, amt = converted[idx]
            converted[idx] = (uid, quantize_currency(amt + diff, target_currency))
        return converted

    @staticmethod
    async def _validate_referenced_users(
        db: AsyncSession,
        user_ids: Set[str],
        group_id: Optional[str] = None,
    ) -> None:
        """Ensures every payer/split UUID maps to an existing profile (and group member when scoped)."""
        if not user_ids:
            return
        uid_list = list(user_ids)
        u_res = await db.execute(
            select(User.id, User.is_active, User.suspended_at).where(User.id.in_(uid_list))
        )
        rows = u_res.fetchall()
        existing_uids = {row[0] for row in rows}
        missing = sorted(user_ids - existing_uids)
        if missing:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail=f"Referenced user(s) not found: {', '.join(missing)}"
            )
        suspended = sorted(
            row[0] for row in rows if row[2] is not None or not bool(row[1])
        )
        if suspended:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Financial operations cannot include suspended or inactive accounts.",
            )

        if group_id:
            gm_res = await db.execute(
                select(GroupMember.user_id).where(
                    GroupMember.group_id == group_id,
                    GroupMember.user_id.in_(uid_list),
                    GroupMember.is_active == True,
                )
            )
            member_uids = {row[0] for row in gm_res.fetchall()}
            non_members = sorted(user_ids - member_uids)
            if non_members:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail=f"User(s) {', '.join(non_members)} are not members of group {group_id}"
                )

    @staticmethod
    async def create_expense(
        db: AsyncSession,
        creator: User,
        data: ExpenseCreate
    ) -> Expense:
        from app.services.entitlement_service import EntitlementService

        currency = data.currency.upper().strip()
        quantized_total = quantize_currency(data.total_amount, currency)
        if quantized_total <= Decimal("0"):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Expense total amount must be strictly positive"
            )

        tx_type = (data.transaction_type or "EXPENSE").upper().strip()
        if tx_type not in ("EXPENSE", "REIMBURSEMENT", "REFUND"):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=f"Unsupported transaction_type: {data.transaction_type}",
            )

        if tx_type in ("REFUND", "REIMBURSEMENT"):
            if not data.original_expense_id:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail="original_expense_id is required for REFUND or REIMBURSEMENT transactions.",
                )
            orig_res = await db.execute(
                select(Expense.id, Expense.group_id).where(
                    Expense.id == data.original_expense_id,
                    Expense.is_deleted == False,
                )
            )
            orig_row = orig_res.first()
            if not orig_row:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Referenced original expense not found",
                )
            if data.group_id and orig_row[1] and orig_row[1] != data.group_id:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail="Refund/reimbursement must belong to the same group as the original expense",
                )

        # 1. Acquire atomic user allowance row lock, then evaluate idempotency & daily INR cap
        await EntitlementService.lock_user_allowance(db, creator.id)

        if data.idempotency_key:
            existing_stmt = (
                select(Expense)
                .where(Expense.idempotency_key == data.idempotency_key)
                .options(
                    selectinload(Expense.payers).selectinload(ExpensePayer.user),
                    selectinload(Expense.splits).selectinload(ExpenseSplit.user)
                )
            )
            res = await db.execute(existing_stmt)
            existing = res.scalar_one_or_none()
            if existing:
                return existing

        await EntitlementService.check_expense_creation_allowance(
            db,
            creator,
            quantized_total,
            currency,
            transaction_type=tx_type,
            idempotency_key=data.idempotency_key,
            lock_acquired=True,
        )

        # 2. Group Membership and Multi-Currency Resolution
        if data.exchange_rate is not None and data.exchange_rate <= Decimal("0"):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Exchange rate must be strictly positive",
            )

        base_currency = currency
        exchange_rate = data.exchange_rate or Decimal("1.0")
        rate_source = data.exchange_rate_source or "IDENTITY"

        if data.group_id:
            group_stmt = select(Group).where(Group.id == data.group_id, Group.is_archived == False)
            group_res = await db.execute(group_stmt)
            group = group_res.scalar_one_or_none()
            if not group:
                raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found or archived")

            # Verify creator is an active member of the group
            member_stmt = select(GroupMember).where(
                GroupMember.group_id == data.group_id,
                GroupMember.user_id == creator.id,
                GroupMember.is_active == True,
            )
            member_res = await db.execute(member_stmt)
            if not member_res.scalar_one_or_none():
                raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="You are not an active member of this group")

            base_currency = group.base_currency.upper().strip()
            if currency == base_currency:
                if data.exchange_rate is not None and data.exchange_rate != Decimal("1"):
                    raise HTTPException(
                        status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                        detail=f"Exchange rate must be 1.0 when currency matches group base currency ({base_currency}).",
                    )
                exchange_rate = Decimal("1.0")
                rate_source = data.exchange_rate_source or "IDENTITY"
            elif data.exchange_rate is None:
                try:
                    rate_info = FXService.get_verified_rate(currency, base_currency)
                except UnsupportedCurrencyPairError as exc:
                    raise HTTPException(
                        status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                        detail=str(exc),
                    )
                assert rate_info.rate is not None
                exchange_rate = rate_info.rate
                rate_source = data.exchange_rate_source or rate_info.source
            else:
                rate_source = data.exchange_rate_source or "MANUAL"
        elif data.exchange_rate is not None and data.exchange_rate != Decimal("1"):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Exchange rate must be 1.0 or omitted for direct (non-group) expenses.",
            )

        base_currency_amount = quantize_currency(quantized_total * exchange_rate, base_currency)

        # 3. Payer Processing & Validation
        payers_to_insert: List[Tuple[str, Decimal]] = []
        if not data.payers or len(data.payers) == 0:
            payers_to_insert.append((creator.id, quantized_total))
        else:
            total_paid = Decimal("0")
            for p in data.payers:
                p_amt = quantize_currency(p.amount_paid, currency)
                if p_amt <= Decimal("0"):
                    raise HTTPException(
                        status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                        detail=f"Amount paid by user {p.user_id} must be strictly positive"
                    )
                total_paid += p_amt
                payers_to_insert.append((p.user_id, p_amt))

            if total_paid != quantized_total:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail=f"Sum of payer amounts ({total_paid}) does not match total expense amount ({quantized_total})"
                )

        # 4. Split Processing via MoneyEngine
        split_type = data.split_type.upper().strip()
        splits_to_insert: List[Tuple[str, Decimal, Optional[Decimal]]] = []

        try:
            if split_type == "EQUAL":
                participants = data.participant_ids or []
                if not participants:
                    if data.group_id:
                        gm_stmt = select(GroupMember.user_id).where(
                            GroupMember.group_id == data.group_id,
                            GroupMember.is_active == True,
                        )
                        gm_res = await db.execute(gm_stmt)
                        participants = [row[0] for row in gm_res.fetchall()]
                    else:
                        participants = [creator.id]

                split_results = MoneyEngine.split_equally(
                    total_amount=quantized_total,
                    currency=currency,
                    participant_ids=participants
                )
                for sr in split_results:
                    splits_to_insert.append((sr.user_id, sr.amount, sr.share_value))

            elif split_type == "EXACT":
                if not data.splits:
                    raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Exact splits list is required")
                exact_map = {s.user_id: s.owed_amount for s in data.splits}
                split_results = MoneyEngine.validate_exact_splits(
                    total_amount=quantized_total,
                    currency=currency,
                    exact_amounts=exact_map
                )
                for sr in split_results:
                    splits_to_insert.append((sr.user_id, sr.amount, None))

            elif split_type == "PERCENTAGE":
                if not data.percentages:
                    raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Percentages map is required")
                split_results = MoneyEngine.split_by_percentages(
                    total_amount=quantized_total,
                    currency=currency,
                    percentages=data.percentages
                )
                for sr in split_results:
                    splits_to_insert.append((sr.user_id, sr.amount, sr.share_value))

            elif split_type == "SHARES":
                if not data.shares:
                    raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Shares map is required")
                split_results = MoneyEngine.split_by_shares(
                    total_amount=quantized_total,
                    currency=currency,
                    shares=data.shares
                )
                for sr in split_results:
                    splits_to_insert.append((sr.user_id, sr.amount, sr.share_value))

            elif split_type == "ADJUSTMENT":
                participants = data.participant_ids or []
                if not participants:
                    if data.group_id:
                        gm_stmt = select(GroupMember.user_id).where(
                            GroupMember.group_id == data.group_id,
                            GroupMember.is_active == True,
                        )
                        gm_res = await db.execute(gm_stmt)
                        participants = [row[0] for row in gm_res.fetchall()]
                    else:
                        participants = [creator.id]

                adjustments = data.adjustments or {}
                split_results = MoneyEngine.split_with_adjustments(
                    total_amount=quantized_total,
                    currency=currency,
                    participant_ids=participants,
                    adjustments=adjustments
                )
                for sr in split_results:
                    splits_to_insert.append((sr.user_id, sr.amount, sr.share_value))

            elif split_type == "ITEMIZED":
                if not data.items:
                    raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Items list is required for itemized split")

                item_entries = [
                    ItemizedEntry(
                        description=it.description,
                        amount=it.amount,
                        participant_ids=it.participant_ids
                    )
                    for it in data.items
                ]

                calculated_total, split_results = MoneyEngine.split_itemized(
                    currency=currency,
                    items=item_entries,
                    tax=data.tax or Decimal("0"),
                    tip=data.tip or Decimal("0"),
                    fee=data.fee or Decimal("0"),
                    discount=data.discount or Decimal("0")
                )

                if calculated_total != quantized_total:
                    raise HTTPException(
                        status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                        detail=f"Calculated itemized total ({calculated_total}) does not match expense total ({quantized_total})"
                    )

                for sr in split_results:
                    splits_to_insert.append((sr.user_id, sr.amount, sr.share_value))
            else:
                raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"Unsupported split type: {data.split_type}")

        except ValueError as e:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(e))

        # 5. Invariant Verification & Referenced User Validation
        total_owed = sum(s[1] for s in splits_to_insert)
        if total_owed != quantized_total:
            raise AssertionError(f"Split sum ({total_owed}) differs from total expense amount ({quantized_total})")

        referenced_uids = {uid for uid, _ in payers_to_insert} | {uid for uid, _, _ in splits_to_insert}
        await LedgerService._validate_referenced_users(db, referenced_uids, data.group_id)

        # 6. Persist Expense Entity
        expense_date = data.expense_date or datetime.now(timezone.utc).date()
        expense = Expense(
            idempotency_key=data.idempotency_key,
            transaction_type=data.transaction_type.upper().strip(),
            original_expense_id=data.original_expense_id,
            group_id=data.group_id,
            created_by=creator.id,
            description=data.description.strip(),
            total_amount=quantized_total,
            currency=currency,
            base_currency_amount=base_currency_amount,
            exchange_rate=exchange_rate,
            exchange_rate_source=rate_source,
            exchange_rate_timestamp=datetime.now(timezone.utc),
            split_type=split_type,
            category=data.category.upper().strip(),
            expense_date=expense_date,
            notes=data.notes,
            version=1
        )
        db.add(expense)
        await db.flush()

        for uid, amt in payers_to_insert:
            db.add(ExpensePayer(expense_id=expense.id, user_id=uid, amount_paid=amt))

        for uid, amt, share in splits_to_insert:
            db.add(ExpenseSplit(expense_id=expense.id, user_id=uid, owed_amount=amt, share_quantity=share))

        # 7. Audit Log
        audit_payload = {
            "description": expense.description,
            "total_amount": str(expense.total_amount),
            "currency": expense.currency,
            "split_type": expense.split_type,
            "payers": [{"user_id": uid, "amount": str(amt)} for uid, amt in payers_to_insert],
            "splits": [{"user_id": uid, "amount": str(amt)} for uid, amt, _ in splits_to_insert]
        }
        db.add(FinancialAuditLog(
            entity_type="EXPENSE",
            entity_id=expense.id,
            action="CREATE",
            performed_by=creator.id,
            new_state=json.dumps(audit_payload)
        ))

        from app.services.notification_service import NotificationService
        await NotificationService.notify_expense_event(
            db,
            expense_id=expense.id,
            description=expense.description,
            amount_str=str(quantized_total),
            currency=currency,
            group_id=expense.group_id,
            actor=creator,
            recipient_user_ids=list(referenced_uids),
            action="CREATE",
            version=expense.version,
        )

        await db.commit()
        await db.refresh(expense)
        await LedgerService._invalidate_ledger_cache(
            db,
            user_ids={creator.id} | referenced_uids,
            group_id=expense.group_id,
        )
        return expense

    @staticmethod
    async def update_expense(
        db: AsyncSession,
        user: User,
        expense_id: str,
        data: ExpenseUpdate
    ) -> Expense:
        """
        Updates an existing expense atomically.
        Replaces payers and splits, increments version, and captures audit diff.
        """
        stmt = (
            select(Expense)
            .where(Expense.id == expense_id, Expense.is_deleted == False)
            .options(
                selectinload(Expense.payers),
                selectinload(Expense.splits)
            )
        )
        res = await db.execute(stmt)
        expense = res.scalar_one_or_none()
        if not expense:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Expense not found or already deleted")

        # Object-level authorization check
        if expense.group_id:
            mem_stmt = select(GroupMember).where(
                GroupMember.group_id == expense.group_id,
                GroupMember.user_id == user.id,
                GroupMember.is_active == True,
            )
            mem_res = await db.execute(mem_stmt)
            if not mem_res.scalar_one_or_none():
                raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied: Not an active member of this expense's group")
        else:
            is_involved = (
                expense.created_by == user.id
                or any(p.user_id == user.id for p in expense.payers)
                or any(s.user_id == user.id for s in expense.splits)
            )
            if not is_involved:
                raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied: Not a participant in this personal expense")

        # Optimistic concurrency control (explicit conflict detection)
        if data.version is not None and expense.version != data.version:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=f"Resource conflict: Server version is {expense.version}, but client version is {data.version}. Refresh and reconcile your edits."
            )

        # Capture old state for audit
        old_state = {
            "description": expense.description,
            "total_amount": str(expense.total_amount),
            "currency": expense.currency,
            "exchange_rate": str(expense.exchange_rate),
            "exchange_rate_source": expense.exchange_rate_source,
            "base_currency_amount": str(expense.base_currency_amount),
            "split_type": expense.split_type,
            "version": expense.version,
            "payers": [{"user_id": p.user_id, "amount": str(p.amount_paid)} for p in expense.payers],
            "splits": [{"user_id": s.user_id, "amount": str(s.owed_amount)} for s in expense.splits]
        }

        prev_currency = expense.currency.upper().strip()
        prev_total = expense.total_amount
        prev_split_type = expense.split_type.upper().strip()

        raw_total = data.total_amount if data.total_amount is not None else prev_total
        currency = data.currency.upper().strip() if data.currency is not None else prev_currency
        split_type = data.split_type.upper().strip() if data.split_type is not None else prev_split_type

        currency_changed = currency != prev_currency
        quantized_total = quantize_currency(raw_total, currency)
        if quantized_total <= Decimal("0"):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Expense total amount must be strictly positive",
            )
        total_changed = data.total_amount is not None or quantized_total != prev_total

        # Authoritative Free-plan daily INR delta enforcement BEFORE mutating any rows
        from app.services.entitlement_service import EntitlementService
        await EntitlementService.check_expense_update_allowance(
            db,
            actor=user,
            expense=expense,
            prev_total=prev_total,
            prev_currency=prev_currency,
            new_total=quantized_total,
            new_currency=currency,
        )

        # Apply field changes
        if data.description is not None:
            expense.description = data.description.strip()
        if data.category is not None:
            expense.category = data.category.upper().strip()
        if data.notes is not None:
            expense.notes = data.notes
        if data.expense_date is not None:
            expense.expense_date = data.expense_date

        expense.total_amount = quantized_total
        expense.currency = currency
        expense.split_type = split_type

        # Update base currency amount, preserving custom frozen historical rates unless currency actually changed
        base_currency = currency
        if expense.group_id:
            grp_stmt = select(Group).where(Group.id == expense.group_id)
            grp_res = await db.execute(grp_stmt)
            grp = grp_res.scalar_one_or_none()
            if grp:
                base_currency = grp.base_currency.upper().strip()

        if data.exchange_rate is not None:
            if data.exchange_rate <= Decimal("0"):
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail="Exchange rate must be strictly positive",
                )
            if currency == base_currency and data.exchange_rate != Decimal("1"):
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail=f"Exchange rate must be 1.0 when currency matches base currency ({base_currency}).",
                )
            expense.exchange_rate = data.exchange_rate
            expense.exchange_rate_source = (
                data.exchange_rate_source
                or ("IDENTITY" if currency == base_currency else "MANUAL")
            ).strip()
            expense.exchange_rate_timestamp = datetime.now(timezone.utc)
        elif currency == base_currency:
            expense.exchange_rate = Decimal("1.0")
            expense.exchange_rate_source = "IDENTITY"
            expense.exchange_rate_timestamp = datetime.now(timezone.utc)
        elif currency_changed or (
            expense.exchange_rate == Decimal("1.0")
            and expense.exchange_rate_source in ("DEFAULT", "SNAPSHOT_FALLBACK", "UNAVAILABLE_FALLBACK")
        ):
            try:
                rate_info = FXService.get_verified_rate(currency, base_currency)
            except UnsupportedCurrencyPairError as exc:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail=str(exc),
                )
            assert rate_info.rate is not None
            expense.exchange_rate = rate_info.rate
            expense.exchange_rate_source = rate_info.source
            expense.exchange_rate_timestamp = datetime.now(timezone.utc)

        expense.base_currency_amount = quantize_currency(quantized_total * expense.exchange_rate, base_currency)

        # Reconcile Payers if provided, total changed, or currency precision/identity changed
        resulting_payers: List[Tuple[str, Decimal]] = []
        existing_payers = list(expense.payers)
        if data.payers is not None:
            if len(data.payers) == 0:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail="Payers list cannot be empty when explicitly provided",
                )
            total_paid = Decimal("0")
            for p in data.payers:
                p_amt = quantize_currency(p.amount_paid, currency)
                if p_amt <= Decimal("0"):
                    raise HTTPException(
                        status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                        detail=f"Amount paid by user {p.user_id} must be strictly positive",
                    )
                total_paid += p_amt
                resulting_payers.append((p.user_id, p_amt))

            if total_paid != quantized_total:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail=f"Sum of payer amounts ({total_paid}) does not match total expense amount ({quantized_total})"
                )

            for old_p in existing_payers:
                await db.delete(old_p)
            await db.flush()

            for uid, amt in resulting_payers:
                db.add(ExpensePayer(expense_id=expense.id, user_id=uid, amount_paid=amt))

        elif total_changed or currency_changed:
            if len(existing_payers) == 1:
                existing_payers[0].amount_paid = quantized_total
                resulting_payers = [(existing_payers[0].user_id, quantized_total)]
            elif existing_payers:
                requantized = [(p, quantize_currency(p.amount_paid, currency)) for p in existing_payers]
                req_sum = sum(amt for _, amt in requantized)
                if any(amt <= Decimal("0") for _, amt in requantized) or req_sum != quantized_total:
                    raise HTTPException(
                        status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                        detail=(
                            f"Expense updated to {quantized_total} {currency}, "
                            f"but existing multi-payer amounts resolve to {req_sum}. "
                            "Please provide updated payers list."
                        ),
                    )
                for p_obj, q_amt in requantized:
                    p_obj.amount_paid = q_amt
                    resulting_payers.append((p_obj.user_id, q_amt))
        else:
            resulting_payers = [(p.user_id, p.amount_paid) for p in existing_payers]

        # Reconcile Splits whenever split parameters, total_amount, currency, or split_type changed
        existing_splits = list(expense.splits)
        should_reprocess_splits = (
            data.splits is not None
            or data.participant_ids is not None
            or data.percentages is not None
            or data.shares is not None
            or data.adjustments is not None
            or data.items is not None
            or total_changed
            or currency_changed
            or split_type != prev_split_type
        )
        resulting_splits: List[Tuple[str, Decimal, Optional[Decimal]]] = []
        if should_reprocess_splits:
            new_splits: List[Tuple[str, Decimal, Optional[Decimal]]] = []
            try:
                if split_type == "EQUAL":
                    participants = data.participant_ids or [s.user_id for s in existing_splits] or [user.id]
                    split_results = MoneyEngine.split_equally(quantized_total, currency, participants)
                    for sr in split_results:
                        new_splits.append((sr.user_id, sr.amount, sr.share_value))
                elif split_type == "EXACT":
                    if data.splits is not None:
                        exact_map = {s.user_id: s.owed_amount for s in data.splits}
                    elif existing_splits:
                        exact_map = {s.user_id: s.owed_amount for s in existing_splits}
                    else:
                        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail="Splits required for EXACT")
                    split_results = MoneyEngine.validate_exact_splits(quantized_total, currency, exact_map)
                    for sr in split_results:
                        new_splits.append((sr.user_id, sr.amount, None))
                elif split_type == "PERCENTAGE":
                    percentages = data.percentages
                    if not percentages:
                        if existing_splits and all(s.share_quantity is not None for s in existing_splits):
                            percentages = {s.user_id: s.share_quantity for s in existing_splits if s.share_quantity is not None}
                        else:
                            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail="Percentages required")
                    split_results = MoneyEngine.split_by_percentages(quantized_total, currency, percentages)
                    for sr in split_results:
                        new_splits.append((sr.user_id, sr.amount, sr.share_value))
                elif split_type == "SHARES":
                    shares = data.shares
                    if not shares:
                        if existing_splits and all(s.share_quantity is not None for s in existing_splits):
                            shares = {s.user_id: s.share_quantity for s in existing_splits if s.share_quantity is not None}
                        else:
                            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail="Shares required")
                    split_results = MoneyEngine.split_by_shares(quantized_total, currency, shares)
                    for sr in split_results:
                        new_splits.append((sr.user_id, sr.amount, sr.share_value))
                elif split_type == "ADJUSTMENT":
                    participants = data.participant_ids or [s.user_id for s in existing_splits]
                    adjustments = (
                        data.adjustments
                        if data.adjustments is not None
                        else {s.user_id: s.share_quantity for s in existing_splits if s.share_quantity is not None}
                    )
                    split_results = MoneyEngine.split_with_adjustments(quantized_total, currency, participants, adjustments)
                    for sr in split_results:
                        new_splits.append((sr.user_id, sr.amount, sr.share_value))
                elif split_type == "ITEMIZED":
                    if data.items:
                        item_entries = [
                            ItemizedEntry(description=it.description, amount=it.amount, participant_ids=it.participant_ids)
                            for it in data.items
                        ]
                        calculated_total, split_results = MoneyEngine.split_itemized(
                            currency=currency,
                            items=item_entries,
                            tax=data.tax or Decimal("0"),
                            tip=data.tip or Decimal("0"),
                            fee=data.fee or Decimal("0"),
                            discount=data.discount or Decimal("0")
                        )
                        if calculated_total != quantized_total:
                            raise HTTPException(
                                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                                detail=f"Calculated itemized total ({calculated_total}) does not match expense total ({quantized_total})",
                            )
                        for sr in split_results:
                            new_splits.append((sr.user_id, sr.amount, sr.share_value))
                    elif currency_changed and not total_changed and existing_splits:
                        exact_map = {s.user_id: s.owed_amount for s in existing_splits}
                        split_results = MoneyEngine.validate_exact_splits(quantized_total, currency, exact_map)
                        share_map = {s.user_id: s.share_quantity for s in existing_splits}
                        for sr in split_results:
                            q_share = (
                                quantize_currency(share_map[sr.user_id], currency)
                                if share_map.get(sr.user_id) is not None
                                else None
                            )
                            new_splits.append((sr.user_id, sr.amount, q_share))
                    else:
                        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail="Items required for itemized split")
                else:
                    raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"Unsupported split type: {split_type}")
            except ValueError as e:
                raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(e))

            for old_s in existing_splits:
                await db.delete(old_s)
            await db.flush()

            for uid, amt, share in new_splits:
                db.add(ExpenseSplit(expense_id=expense.id, user_id=uid, owed_amount=amt, share_quantity=share))
            resulting_splits = new_splits
        else:
            resulting_splits = [(s.user_id, s.owed_amount, s.share_quantity) for s in existing_splits]

        # Enforce strict conservation after update
        final_paid_sum = sum((amt for _, amt in resulting_payers), Decimal("0"))
        final_owed_sum = sum((amt for _, amt, _ in resulting_splits), Decimal("0"))
        if final_paid_sum != quantized_total:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=f"Sum of payer amounts ({final_paid_sum}) does not match total expense amount ({quantized_total})",
            )
        if final_owed_sum != quantized_total:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=f"Sum of split amounts ({final_owed_sum}) does not match total expense amount ({quantized_total})",
            )

        referenced_uids = (
            {uid for uid, _ in resulting_payers}
            | {uid for uid, _, _ in resulting_splits}
        )
        await LedgerService._validate_referenced_users(db, referenced_uids, expense.group_id)

        expense.version += 1
        expense.updated_at = datetime.now(timezone.utc)

        # Audit Record
        new_state = {
            "description": expense.description,
            "total_amount": str(expense.total_amount),
            "currency": expense.currency,
            "exchange_rate": str(expense.exchange_rate),
            "exchange_rate_source": expense.exchange_rate_source,
            "base_currency_amount": str(expense.base_currency_amount),
            "split_type": expense.split_type,
            "version": expense.version,
            "payers": [{"user_id": uid, "amount": str(amt)} for uid, amt in resulting_payers],
            "splits": [{"user_id": uid, "amount": str(amt)} for uid, amt, _ in resulting_splits],
        }
        db.add(FinancialAuditLog(
            entity_type="EXPENSE",
            entity_id=expense.id,
            action="UPDATE",
            performed_by=user.id,
            previous_state=json.dumps(old_state),
            new_state=json.dumps(new_state)
        ))

        from app.services.notification_service import NotificationService
        await NotificationService.notify_expense_event(
            db,
            expense_id=expense.id,
            description=expense.description,
            amount_str=str(expense.total_amount),
            currency=expense.currency,
            group_id=expense.group_id,
            actor=user,
            recipient_user_ids=list(referenced_uids),
            action="UPDATE",
            version=expense.version,
        )

        await db.commit()
        await db.refresh(expense)
        prior_uids = {p["user_id"] for p in old_state.get("payers", [])} | {
            s["user_id"] for s in old_state.get("splits", [])
        }
        await LedgerService._invalidate_ledger_cache(
            db,
            user_ids={user.id, expense.created_by} | referenced_uids | prior_uids,
            group_id=expense.group_id,
        )
        return expense

    @staticmethod
    async def delete_expense(
        db: AsyncSession,
        user: User,
        expense_id: str
    ) -> bool:
        """
        Soft-deletes an expense so ledger history is preserved and balances recalculate cleanly.
        Enforces object-level authorization.
        """
        stmt = (
            select(Expense)
            .options(
                selectinload(Expense.payers),
                selectinload(Expense.splits)
            )
            .where(Expense.id == expense_id, Expense.is_deleted == False)
        )
        res = await db.execute(stmt)
        expense = res.scalar_one_or_none()
        if not expense:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Expense not found or already deleted")

        # Object-level authorization check
        if expense.group_id:
            membership = await db.execute(
                select(GroupMember).where(
                    GroupMember.group_id == expense.group_id,
                    GroupMember.user_id == user.id,
                    GroupMember.is_active == True
                )
            )
            if not membership.scalar_one_or_none():
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="You must be an active member of the group to delete this expense"
                )
        else:
            is_creator = expense.created_by == user.id
            is_payer = any(p.user_id == user.id for p in expense.payers)
            is_participant = any(s.user_id == user.id for s in expense.splits)
            if not (is_creator or is_payer or is_participant):
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Not authorized to delete this personal expense"
                )

        expense.is_deleted = True
        expense.version += 1
        expense.updated_at = datetime.now(timezone.utc)

        db.add(FinancialAuditLog(
            entity_type="EXPENSE",
            entity_id=expense.id,
            action="DELETE",
            performed_by=user.id,
            previous_state=json.dumps({"is_deleted": False, "version": expense.version - 1}),
            new_state=json.dumps({"is_deleted": True, "version": expense.version})
        ))

        from app.services.notification_service import NotificationService
        del_recipients = (
            {expense.created_by}
            | {p.user_id for p in expense.payers}
            | {s.user_id for s in expense.splits}
        )
        await NotificationService.notify_expense_event(
            db,
            expense_id=expense.id,
            description=expense.description,
            amount_str=str(expense.total_amount),
            currency=expense.currency,
            group_id=expense.group_id,
            actor=user,
            recipient_user_ids=list(del_recipients),
            action="DELETE",
            version=expense.version,
        )

        await db.commit()
        await LedgerService._invalidate_ledger_cache(
            db,
            user_ids=del_recipients,
            group_id=expense.group_id,
        )
        return True

    @staticmethod
    def is_ineligible_settlement_user(user: User) -> bool:
        """Rejects deactivated, GDPR-anonymized, or synthetic offline placeholder accounts."""
        email = (user.email or "").strip().lower()
        return (
            not bool(user.is_active)
            or email.endswith("@member.evenbill.local")
            or email.endswith("@anonymized.evenbill.app")
        )

    @staticmethod
    async def validate_user_not_suspended_for_mutation(
        db: AsyncSession,
        user_id: str,
    ) -> None:
        res = await db.execute(
            select(User.is_active, User.suspended_at).where(User.id == user_id)
        )
        row = res.first()
        if row and (row[1] is not None or not bool(row[0])):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Suspended or inactive accounts cannot perform financial mutations.",
            )

    @staticmethod
    async def has_settlement_relationship(
        db: AsyncSession,
        user_id_1: str,
        user_id_2: str,
    ) -> bool:
        """
        Verifies two users share at least one active non-archived group, accepted
        friendship, mutual non-deleted expense, or prior non-deleted settlement.
        """
        gm1 = aliased(GroupMember)
        gm2 = aliased(GroupMember)
        shared_group_stmt = (
            select(gm1.group_id)
            .join(gm2, gm1.group_id == gm2.group_id)
            .join(Group, Group.id == gm1.group_id)
            .where(
                gm1.user_id == user_id_1,
                gm2.user_id == user_id_2,
                gm1.is_active == True,
                gm2.is_active == True,
                Group.is_archived == False,
            )
            .limit(1)
        )
        if (await db.execute(shared_group_stmt)).scalar_one_or_none():
            return True

        friendship_stmt = (
            select(Friendship.id)
            .where(
                Friendship.status == "ACCEPTED",
                or_(
                    and_(Friendship.user_id == user_id_1, Friendship.friend_id == user_id_2),
                    and_(Friendship.user_id == user_id_2, Friendship.friend_id == user_id_1),
                ),
            )
            .limit(1)
        )
        if (await db.execute(friendship_stmt)).scalar_one_or_none():
            return True

        def _involved(uid: str):
            return or_(
                Expense.created_by == uid,
                Expense.id.in_(select(ExpensePayer.expense_id).where(ExpensePayer.user_id == uid)),
                Expense.id.in_(select(ExpenseSplit.expense_id).where(ExpenseSplit.user_id == uid)),
                Expense.id.in_(select(ExpenseParticipant.expense_id).where(ExpenseParticipant.user_id == uid)),
            )

        shared_expense_stmt = (
            select(Expense.id)
            .where(
                Expense.is_deleted == False,
                _involved(user_id_1),
                _involved(user_id_2),
            )
            .limit(1)
        )
        if (await db.execute(shared_expense_stmt)).scalar_one_or_none():
            return True

        prior_settlement_stmt = (
            select(Settlement.id)
            .where(
                Settlement.is_deleted == False,
                or_(
                    and_(Settlement.payer_id == user_id_1, Settlement.recipient_id == user_id_2),
                    and_(Settlement.payer_id == user_id_2, Settlement.recipient_id == user_id_1),
                ),
            )
            .limit(1)
        )
        return bool((await db.execute(prior_settlement_stmt)).scalar_one_or_none())

    @staticmethod
    async def record_settlement(
        db: AsyncSession,
        creator: User,
        data: SettlementCreate
    ) -> Settlement:
        # Idempotency Protection
        if data.idempotency_key:
            existing_stmt = select(Settlement).where(Settlement.idempotency_key == data.idempotency_key)
            existing_res = await db.execute(existing_stmt)
            existing = existing_res.scalar_one_or_none()
            if existing:
                return existing

        payer_id = data.payer_id or creator.id
        if creator.id not in (payer_id, data.recipient_id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Authenticated user must be either the payer or recipient"
            )

        if payer_id == data.recipient_id:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Payer and recipient cannot be the same user"
            )

        currency = data.currency.upper().strip()
        quantized_amount = quantize_currency(data.amount, currency)
        if quantized_amount <= Decimal("0"):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Settlement amount must be strictly positive"
            )

        # Verify both users exist and are eligible non-synthetic active accounts in one batch
        users_res = await db.execute(
            select(User).where(User.id.in_([payer_id, data.recipient_id]))
        )
        users_by_id = {u.id: u for u in users_res.scalars().all()}
        for uid in (payer_id, data.recipient_id):
            user_obj = users_by_id.get(uid)
            if not user_obj:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail=f"User {uid} not found"
                )
            if LedgerService.is_ineligible_settlement_user(user_obj):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Cannot record settlement with an inactive, deleted, or synthetic offline user"
                )

        # Verify active group membership if group_id is specified, or an eligible bilateral relationship otherwise
        if data.group_id:
            mem_res = await db.execute(
                select(GroupMember.user_id).where(
                    GroupMember.group_id == data.group_id,
                    GroupMember.user_id.in_([payer_id, data.recipient_id]),
                    GroupMember.is_active == True,
                )
            )
            active_uids = {row[0] for row in mem_res.fetchall()}
            for uid in (payer_id, data.recipient_id):
                if uid not in active_uids:
                    raise HTTPException(
                        status_code=status.HTTP_400_BAD_REQUEST,
                        detail=f"User {uid} is not an active member of group {data.group_id}"
                    )
        else:
            if not await LedgerService.has_settlement_relationship(db, payer_id, data.recipient_id):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Settlement partners must share an active group, friendship, or mutual expense"
                )

        settlement = Settlement(
            idempotency_key=data.idempotency_key,
            group_id=data.group_id,
            payer_id=payer_id,
            recipient_id=data.recipient_id,
            amount=quantized_amount,
            currency=currency,
            payment_method=data.payment_method.upper().strip(),
            transaction_reference=data.transaction_reference,
            notes=data.notes,
            created_by=creator.id
        )
        db.add(settlement)
        await db.flush()

        audit_payload = {
            "payer_id": payer_id,
            "recipient_id": data.recipient_id,
            "amount": str(quantized_amount),
            "currency": currency,
            "payment_method": settlement.payment_method,
            "group_id": data.group_id
        }
        db.add(FinancialAuditLog(
            entity_type="SETTLEMENT",
            entity_id=settlement.id,
            action="CREATE",
            performed_by=creator.id,
            new_state=json.dumps(audit_payload)
        ))

        from app.services.notification_service import NotificationService
        await NotificationService.notify_settlement_recorded(
            db,
            settlement_id=settlement.id,
            group_id=settlement.group_id,
            payer_id=payer_id,
            recipient_id=data.recipient_id,
            amount_str=str(quantized_amount),
            currency=currency,
            actor=creator,
        )

        await db.commit()
        await db.refresh(settlement)
        await LedgerService._invalidate_ledger_cache(
            db,
            user_ids={creator.id, payer_id, data.recipient_id},
            group_id=settlement.group_id,
        )
        return settlement

    @staticmethod
    def _resolve_expense_group_rate(exp: Expense, group_currency: str) -> Decimal:
        """Resolves the verified FX rate converting [exp] into [group_currency]."""
        exp_currency = exp.currency.upper().strip()
        if exp_currency == group_currency:
            return Decimal("1.0")
        if exp.exchange_rate != Decimal("1.0") or exp.exchange_rate_source not in (
            "DEFAULT",
            "SNAPSHOT_FALLBACK",
            "UNAVAILABLE_FALLBACK",
        ):
            return exp.exchange_rate
        return LedgerService._get_verified_rate(exp_currency, group_currency)

    @staticmethod
    def _convert_zero_sum_entries(
        entries: List[Tuple[str, Decimal]],
        rate: Decimal,
        target_currency: str,
    ) -> List[Tuple[str, Decimal]]:
        """Converts signed net entries by [rate] while preserving exact zero sum."""
        converted: List[Tuple[str, Decimal]] = [
            (uid, quantize_currency(amt * rate, target_currency)) for uid, amt in entries
        ]
        if not converted:
            return converted
        diff = -sum((amt for _, amt in converted), Decimal("0"))
        if diff != Decimal("0"):
            idx = max(range(len(converted)), key=lambda i: abs(converted[i][1]))
            uid, amt = converted[idx]
            converted[idx] = (uid, quantize_currency(amt + diff, target_currency))
        return converted

    @staticmethod
    def _resolve_adjustment_group_rate(adj: HistoricalBalanceAdjustment, group_currency: str) -> Decimal:
        adj_curr = adj.currency.upper().strip()
        if adj_curr == group_currency:
            return Decimal("1.0")
        if adj.exchange_rate and adj.exchange_rate != Decimal("1.0"):
            return adj.exchange_rate
        return LedgerService._get_verified_rate(adj_curr, group_currency)

    @staticmethod
    def _compute_group_ledger_from_records(
        group: Group,
        expenses: List[Expense],
        settlements: List[Settlement],
        include_debts: bool = True,
        preloaded_members: Optional[List[GroupMember]] = None,
        historical_adjustments: Optional[List[HistoricalBalanceAdjustment]] = None,
    ) -> Tuple[Dict[str, Decimal], List[SimplifiedDebt], List[BilateralDebt], str]:
        """Computes group net balances (and optional debts) from preloaded ORM records."""
        currency = group.base_currency.upper().strip()
        payers_list: List[Tuple[str, Decimal]] = []
        splits_list: List[Tuple[str, Decimal]] = []
        expense_records: List[Dict[str, Any]] = []

        for exp in expenses:
            rate = LedgerService._resolve_expense_group_rate(exp, currency)
            converted_total = quantize_currency(exp.total_amount * rate, currency)
            exp_payers = LedgerService._convert_allocations_preserving_total(
                [(p.user_id, p.amount_paid) for p in exp.payers],
                rate,
                converted_total,
                currency,
            )
            exp_splits = LedgerService._convert_allocations_preserving_total(
                [(s.user_id, s.owed_amount) for s in exp.splits],
                rate,
                converted_total,
                currency,
            )

            payers_list.extend(exp_payers)
            splits_list.extend(exp_splits)
            if include_debts:
                expense_records.append({
                    "payers": exp_payers,
                    "splits": exp_splits,
                    "total_amount": converted_total,
                })

        settle_list: List[Tuple[str, str, Decimal]] = []
        settlement_records: List[Dict[str, Any]] = []
        for s in settlements:
            s_amt = LedgerService._convert_amount(s.amount, s.currency, currency)
            settle_list.append((s.payer_id, s.recipient_id, s_amt))
            if include_debts:
                settlement_records.append({
                    "payer_id": s.payer_id,
                    "recipient_id": s.recipient_id,
                    "amount": s_amt,
                })

        hist_entries_flat: List[Tuple[str, Decimal]] = []
        hist_records: List[Dict[str, Any]] = []
        for adj in (historical_adjustments or ()):
            rate = LedgerService._resolve_adjustment_group_rate(adj, currency)
            conv_entries = LedgerService._convert_zero_sum_entries(
                [(e.user_id, e.net_amount) for e in (adj.entries or ())],
                rate,
                currency,
            )
            hist_entries_flat.extend(conv_entries)
            if include_debts:
                hist_records.append({"entries": conv_entries})

        net_balances = DebtSimplifier.calculate_group_net_balances(
            payers=payers_list,
            splits=splits_list,
            settlements=settle_list,
            currency=currency,
            historical_adjustments=hist_entries_flat,
        )

        # Pad active members with 0.0000 when settled (preserve inactive former members who still have ledger entries)
        members_to_pad = preloaded_members
        if members_to_pad is None and "members" not in sa_inspect(group).unloaded:
            members_to_pad = list(group.members or [])
        if members_to_pad:
            for m in members_to_pad:
                if m.is_active and m.user_id not in net_balances:
                    net_balances[m.user_id] = quantize_currency(Decimal("0"), currency)

        if not include_debts:
            return net_balances, [], [], currency

        bilateral_debts = DebtSimplifier.calculate_pairwise_bilateral_debts(
            expense_records=expense_records,
            settlement_records=settlement_records,
            currency=currency,
            historical_adjustments=hist_records,
        )

        simplified_debts: List[SimplifiedDebt] = []
        if group.simplify_debts:
            simplified_debts = DebtSimplifier.simplify_net_balances(
                net_balances=net_balances,
                currency=currency,
            )

        return net_balances, simplified_debts, bilateral_debts, currency

    @staticmethod
    async def _load_group_historical_adjustments(
        db: AsyncSession,
        group_id: str,
    ) -> List[HistoricalBalanceAdjustment]:
        stmt = (
            select(HistoricalBalanceAdjustment)
            .where(
                HistoricalBalanceAdjustment.group_id == group_id,
                HistoricalBalanceAdjustment.is_deleted == False,
            )
            .options(selectinload(HistoricalBalanceAdjustment.entries))
            .order_by(
                HistoricalBalanceAdjustment.adjustment_date.desc(),
                HistoricalBalanceAdjustment.created_at.desc(),
            )
        )
        return list((await db.execute(stmt)).scalars().all())

    @staticmethod
    async def _load_group_ledger_records(
        db: AsyncSession,
        group_id: str,
        *,
        preloaded_group: Optional[Group] = None,
    ) -> Tuple[Group, List[Expense], List[Settlement], Optional[List[GroupMember]]]:
        """Fetches the group, non-deleted expenses, and non-deleted settlements."""
        group = preloaded_group
        preloaded_members: Optional[List[GroupMember]] = None
        if group is None:
            has_adj_expr = exists().where(
                HistoricalBalanceAdjustment.group_id == Group.id,
                HistoricalBalanceAdjustment.is_deleted == False,
            )
            group_stmt = (
                select(Group, has_adj_expr)
                .where(Group.id == group_id)
                .options(selectinload(Group.members))
            )
            group_res = await db.execute(group_stmt)
            group_row = group_res.one_or_none()
            group = group_row[0] if group_row else None
            if not group:
                raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")
            setattr(group, "_has_historical_adjustments", bool(group_row[1]))
        elif "members" in sa_inspect(group).unloaded:
            gm_res = await db.execute(
                select(GroupMember).where(GroupMember.group_id == group_id)
            )
            preloaded_members = list(gm_res.scalars().all())

        exp_stmt = (
            select(Expense)
            .where(Expense.group_id == group_id, Expense.is_deleted == False)
            .options(selectinload(Expense.payers), selectinload(Expense.splits))
            .order_by(Expense.expense_date.desc(), Expense.created_at.desc())
        )
        exp_res = await db.execute(exp_stmt)
        expenses = list(exp_res.scalars().all())

        settle_stmt = (
            select(Settlement)
            .where(
                Settlement.group_id == group_id,
                Settlement.is_deleted == False,
            )
            .order_by(Settlement.settled_at.desc())
        )
        settle_res = await db.execute(settle_stmt)
        settlements = list(settle_res.scalars().all())
        return group, expenses, settlements, preloaded_members

    @staticmethod
    async def _load_group_historical_adjustments_if_needed(
        db: AsyncSession,
        group_id: str,
        group: Optional[Group],
    ) -> List[HistoricalBalanceAdjustment]:
        if getattr(group, "_has_historical_adjustments", None) is False:
            return []
        return await LedgerService._load_group_historical_adjustments(db, group_id)

    @staticmethod
    async def get_group_balances(
        db: AsyncSession,
        group_id: str,
        *,
        preloaded_group: Optional[Group] = None,
    ) -> Tuple[Dict[str, Decimal], List[SimplifiedDebt], List[BilateralDebt], str]:
        group, expenses, settlements, preloaded_members = await LedgerService._load_group_ledger_records(
            db,
            group_id,
            preloaded_group=preloaded_group,
        )
        historical_adjustments = await LedgerService._load_group_historical_adjustments_if_needed(
            db,
            group_id,
            group,
        )
        return LedgerService._compute_group_ledger_from_records(
            group=group,
            expenses=expenses,
            settlements=settlements,
            include_debts=True,
            preloaded_members=preloaded_members,
            historical_adjustments=historical_adjustments,
        )

    @staticmethod
    def _summarize_group_from_records(
        group: Group,
        expenses: List[Expense],
        settlements: List[Settlement],
        preloaded_members: Optional[List[GroupMember]] = None,
        historical_adjustments: Optional[List[HistoricalBalanceAdjustment]] = None,
    ) -> Tuple[Dict[str, Decimal], List[SimplifiedDebt], List[BilateralDebt], str, Decimal, int]:
        net_balances, simplified_debts, bilateral_debts, currency = LedgerService._compute_group_ledger_from_records(
            group=group,
            expenses=expenses,
            settlements=settlements,
            include_debts=True,
            preloaded_members=preloaded_members,
            historical_adjustments=historical_adjustments,
        )

        total_expenses_amount = Decimal("0")
        expense_count = 0
        for exp in expenses:
            tx_type = (exp.transaction_type or "EXPENSE").upper().strip()
            if tx_type != "EXPENSE":
                continue
            rate = LedgerService._resolve_expense_group_rate(exp, currency)
            total_expenses_amount += quantize_currency(exp.total_amount * rate, currency)
            expense_count += 1

        for adj in (historical_adjustments or ()):
            rate = LedgerService._resolve_adjustment_group_rate(adj, currency)
            total_expenses_amount += quantize_currency(adj.original_amount * rate, currency)
            expense_count += 1

        return (
            net_balances,
            simplified_debts,
            bilateral_debts,
            currency,
            quantize_currency(total_expenses_amount, currency),
            expense_count,
        )

    @staticmethod
    async def get_group_dashboard_summary(
        db: AsyncSession,
        group_id: str,
        *,
        preloaded_group: Optional[Group] = None,
    ) -> Tuple[Dict[str, Decimal], List[SimplifiedDebt], List[BilateralDebt], str, Decimal, int]:
        """
        Computes authoritative group balances plus base-currency total expense volume
        and non-deleted expense count in a single ledger load.
        """
        group, expenses, settlements, preloaded_members = await LedgerService._load_group_ledger_records(
            db,
            group_id,
            preloaded_group=preloaded_group,
        )
        historical_adjustments = await LedgerService._load_group_historical_adjustments_if_needed(
            db,
            group_id,
            group,
        )
        return LedgerService._summarize_group_from_records(
            group=group,
            expenses=expenses,
            settlements=settlements,
            preloaded_members=preloaded_members,
            historical_adjustments=historical_adjustments,
        )

    @staticmethod
    async def get_group_dashboard_bundle(
        db: AsyncSession,
        group_id: str,
        *,
        preloaded_group: Optional[Group] = None,
        expense_limit: int = 20,
    ) -> Tuple[
        Dict[str, Decimal],
        List[SimplifiedDebt],
        List[BilateralDebt],
        str,
        Decimal,
        int,
        List[Expense],
        bool,
    ]:
        """
        Loads authoritative group summary AND the newest [expense_limit] expenses in one pass,
        eliminating duplicate queries on Group Details initialization.
        """
        (
            net_balances,
            simplified_debts,
            bilateral_debts,
            currency,
            total_expenses_amount,
            expense_count,
            page_expenses,
            has_more_expenses,
            _,
            _,
        ) = await LedgerService.get_group_full_dashboard_bundle(
            db,
            group_id,
            preloaded_group=preloaded_group,
            expense_limit=expense_limit,
        )
        return (
            net_balances,
            simplified_debts,
            bilateral_debts,
            currency,
            total_expenses_amount,
            expense_count,
            page_expenses,
            has_more_expenses,
        )

    @staticmethod
    async def get_group_full_dashboard_bundle(
        db: AsyncSession,
        group_id: str,
        *,
        preloaded_group: Optional[Group] = None,
        expense_limit: int = 20,
    ) -> Tuple[
        Dict[str, Decimal],
        List[SimplifiedDebt],
        List[BilateralDebt],
        str,
        Decimal,
        int,
        List[Expense],
        bool,
        List[Settlement],
        List[HistoricalBalanceAdjustment],
    ]:
        """
        Loads authoritative group summary, first-page expenses, group settlements, and
        audited historical balance adjustments in one pass.
        """
        group, expenses, settlements, preloaded_members = await LedgerService._load_group_ledger_records(
            db,
            group_id,
            preloaded_group=preloaded_group,
        )
        historical_adjustments = await LedgerService._load_group_historical_adjustments_if_needed(
            db,
            group_id,
            group,
        )
        (
            net_balances,
            simplified_debts,
            bilateral_debts,
            currency,
            total_expenses_amount,
            expense_count,
        ) = LedgerService._summarize_group_from_records(
            group=group,
            expenses=expenses,
            settlements=settlements,
            preloaded_members=preloaded_members,
            historical_adjustments=historical_adjustments,
        )
        page_expenses = expenses[:expense_limit]
        has_more_expenses = len(expenses) > expense_limit
        return (
            net_balances,
            simplified_debts,
            bilateral_debts,
            currency,
            total_expenses_amount,
            expense_count,
            page_expenses,
            has_more_expenses,
            settlements,
            historical_adjustments,
        )

    @staticmethod
    async def _invalidate_ledger_cache(
        db: AsyncSession,
        *,
        user_ids: Iterable[Optional[str]],
        group_id: Optional[str] = None,
    ) -> None:
        """Invalidates cached sync/overview/notification read state after committed writes."""
        affected: Set[str] = {str(uid) for uid in user_ids if uid}
        if group_id:
            gm_res = await db.execute(
                select(GroupMember.user_id).where(
                    GroupMember.group_id == group_id,
                    GroupMember.is_active == True,
                )
            )
            affected.update(row[0] for row in gm_res.fetchall() if row[0])
        if affected:
            await shared_store.bump_cache_version("sync", affected)
            await shared_store.bump_cache_version("notif", affected)

    @staticmethod
    def _coerce_sql_decimal(raw_val: Any) -> Decimal:
        if raw_val is None:
            return Decimal("0")
        if isinstance(raw_val, Decimal):
            return raw_val
        if isinstance(raw_val, float):
            return Decimal(str(raw_val)).quantize(Decimal("0.0001"))
        return Decimal(str(raw_val))

    @staticmethod
    async def get_groups_net_balances_batch(
        db: AsyncSession,
        groups: List[Group],
        *,
        preloaded_member_ids: Optional[Dict[str, Set[str]]] = None,
        out_groups_with_adjustments: Optional[Set[str]] = None,
    ) -> Dict[str, Tuple[Dict[str, Decimal], str]]:
        """
        Batch-computes per-member net balances and base currency for multiple [groups].
        Aggregates same-currency expenses & settlements directly in SQL (`SUM/GROUP BY`)
        and only loads rare cross-currency rows if sentinel counts flag them.
        """
        if not groups:
            return {}

        group_ids = [g.id for g in groups]
        _KIND_LEDGER = "LEDGER"
        _KIND_FX_EXP = "FX_EXP"
        _KIND_FX_STL = "FX_STL"
        _KIND_FX_HIST = "FX_HIST"
        _KIND_HIST_PRESENCE = "HIST_PRESENCE"

        payers_sel = (
            select(
                literal(_KIND_LEDGER).label("kind"),
                Expense.group_id.label("group_id"),
                ExpensePayer.user_id.label("user_id"),
                cast(func.sum(ExpensePayer.amount_paid), Numeric(18, 4)).label("delta"),
            )
            .join(Expense, Expense.id == ExpensePayer.expense_id)
            .join(Group, Group.id == Expense.group_id)
            .where(
                Expense.group_id.in_(group_ids),
                Expense.is_deleted == False,
                func.upper(Expense.currency) == func.upper(Group.base_currency),
            )
            .group_by(Expense.group_id, ExpensePayer.user_id)
        )
        splits_sel = (
            select(
                literal(_KIND_LEDGER).label("kind"),
                Expense.group_id.label("group_id"),
                ExpenseSplit.user_id.label("user_id"),
                cast(func.sum(-ExpenseSplit.owed_amount), Numeric(18, 4)).label("delta"),
            )
            .join(Expense, Expense.id == ExpenseSplit.expense_id)
            .join(Group, Group.id == Expense.group_id)
            .where(
                Expense.group_id.in_(group_ids),
                Expense.is_deleted == False,
                func.upper(Expense.currency) == func.upper(Group.base_currency),
            )
            .group_by(Expense.group_id, ExpenseSplit.user_id)
        )
        s_payer_sel = (
            select(
                literal(_KIND_LEDGER).label("kind"),
                Settlement.group_id.label("group_id"),
                Settlement.payer_id.label("user_id"),
                cast(func.sum(Settlement.amount), Numeric(18, 4)).label("delta"),
            )
            .join(Group, Group.id == Settlement.group_id)
            .where(
                Settlement.group_id.in_(group_ids),
                Settlement.is_deleted == False,
                func.upper(Settlement.currency) == func.upper(Group.base_currency),
            )
            .group_by(Settlement.group_id, Settlement.payer_id)
        )
        s_recip_sel = (
            select(
                literal(_KIND_LEDGER).label("kind"),
                Settlement.group_id.label("group_id"),
                Settlement.recipient_id.label("user_id"),
                cast(func.sum(-Settlement.amount), Numeric(18, 4)).label("delta"),
            )
            .join(Group, Group.id == Settlement.group_id)
            .where(
                Settlement.group_id.in_(group_ids),
                Settlement.is_deleted == False,
                func.upper(Settlement.currency) == func.upper(Group.base_currency),
            )
            .group_by(Settlement.group_id, Settlement.recipient_id)
        )
        fx_exp_sentinel = (
            select(
                literal(_KIND_FX_EXP).label("kind"),
                Expense.group_id.label("group_id"),
                cast(null(), ExpensePayer.user_id.type).label("user_id"),
                cast(func.count(Expense.id), Numeric(18, 4)).label("delta"),
            )
            .join(Group, Group.id == Expense.group_id)
            .where(
                Expense.group_id.in_(group_ids),
                Expense.is_deleted == False,
                func.upper(Expense.currency) != func.upper(Group.base_currency),
            )
            .group_by(Expense.group_id)
        )
        fx_stl_sentinel = (
            select(
                literal(_KIND_FX_STL).label("kind"),
                Settlement.group_id.label("group_id"),
                cast(null(), ExpensePayer.user_id.type).label("user_id"),
                cast(func.count(Settlement.id), Numeric(18, 4)).label("delta"),
            )
            .join(Group, Group.id == Settlement.group_id)
            .where(
                Settlement.group_id.in_(group_ids),
                Settlement.is_deleted == False,
                func.upper(Settlement.currency) != func.upper(Group.base_currency),
            )
            .group_by(Settlement.group_id)
        )
        hist_sel = (
            select(
                literal(_KIND_LEDGER).label("kind"),
                HistoricalBalanceAdjustment.group_id.label("group_id"),
                HistoricalBalanceEntry.user_id.label("user_id"),
                cast(func.sum(HistoricalBalanceEntry.net_amount), Numeric(18, 4)).label("delta"),
            )
            .join(
                HistoricalBalanceAdjustment,
                HistoricalBalanceAdjustment.id == HistoricalBalanceEntry.adjustment_id,
            )
            .join(Group, Group.id == HistoricalBalanceAdjustment.group_id)
            .where(
                HistoricalBalanceAdjustment.group_id.in_(group_ids),
                HistoricalBalanceAdjustment.is_deleted == False,
                func.upper(HistoricalBalanceAdjustment.currency) == func.upper(Group.base_currency),
            )
            .group_by(HistoricalBalanceAdjustment.group_id, HistoricalBalanceEntry.user_id)
        )
        fx_hist_sentinel = (
            select(
                literal(_KIND_FX_HIST).label("kind"),
                HistoricalBalanceAdjustment.group_id.label("group_id"),
                cast(null(), ExpensePayer.user_id.type).label("user_id"),
                cast(func.count(HistoricalBalanceAdjustment.id), Numeric(18, 4)).label("delta"),
            )
            .join(Group, Group.id == HistoricalBalanceAdjustment.group_id)
            .where(
                HistoricalBalanceAdjustment.group_id.in_(group_ids),
                HistoricalBalanceAdjustment.is_deleted == False,
                func.upper(HistoricalBalanceAdjustment.currency) != func.upper(Group.base_currency),
            )
            .group_by(HistoricalBalanceAdjustment.group_id)
        )
        hist_presence_sentinel = (
            select(
                literal(_KIND_HIST_PRESENCE).label("kind"),
                HistoricalBalanceAdjustment.group_id.label("group_id"),
                cast(null(), ExpensePayer.user_id.type).label("user_id"),
                cast(func.count(HistoricalBalanceAdjustment.id), Numeric(18, 4)).label("delta"),
            )
            .where(
                HistoricalBalanceAdjustment.group_id.in_(group_ids),
                HistoricalBalanceAdjustment.is_deleted == False,
            )
            .group_by(HistoricalBalanceAdjustment.group_id)
        )

        combined = union_all(
            payers_sel,
            splits_sel,
            s_payer_sel,
            s_recip_sel,
            fx_exp_sentinel,
            fx_stl_sentinel,
            hist_sel,
            fx_hist_sentinel,
            hist_presence_sentinel,
        ).alias("group_ledger_agg")
        agg_res = await db.execute(
            select(
                combined.c.kind,
                combined.c.group_id,
                combined.c.user_id,
                func.sum(combined.c.delta).label("net_delta"),
            ).group_by(combined.c.kind, combined.c.group_id, combined.c.user_id)
        )

        raw_balances: Dict[str, Dict[str, Decimal]] = {gid: {} for gid in group_ids}
        fx_exp_group_ids: Set[str] = set()
        fx_stl_group_ids: Set[str] = set()
        fx_hist_group_ids: Set[str] = set()

        for kind, gid, uid, net_delta in agg_res.fetchall():
            if not gid:
                continue
            if kind == _KIND_FX_EXP:
                fx_exp_group_ids.add(gid)
            elif kind == _KIND_FX_STL:
                fx_stl_group_ids.add(gid)
            elif kind == _KIND_FX_HIST:
                fx_hist_group_ids.add(gid)
                if out_groups_with_adjustments is not None:
                    out_groups_with_adjustments.add(gid)
            elif kind == _KIND_HIST_PRESENCE:
                if out_groups_with_adjustments is not None:
                    out_groups_with_adjustments.add(gid)
            elif uid:
                bal_map = raw_balances.setdefault(gid, {})
                bal_map[uid] = bal_map.get(uid, Decimal("0")) + LedgerService._coerce_sql_decimal(net_delta)

        group_currency_by_id = {g.id: g.base_currency.upper().strip() for g in groups}

        if fx_exp_group_ids:
            fx_exp_stmt = (
                select(Expense)
                .join(Group, Group.id == Expense.group_id)
                .where(
                    Expense.group_id.in_(list(fx_exp_group_ids)),
                    Expense.is_deleted == False,
                    func.upper(Expense.currency) != func.upper(Group.base_currency),
                )
                .options(selectinload(Expense.payers), selectinload(Expense.splits))
            )
            for exp in (await db.execute(fx_exp_stmt)).scalars().all():
                if not exp.group_id or exp.group_id not in group_currency_by_id:
                    continue
                g_curr = group_currency_by_id[exp.group_id]
                rate = LedgerService._resolve_expense_group_rate(exp, g_curr)
                converted_total = quantize_currency(exp.total_amount * rate, g_curr)
                conv_payers = LedgerService._convert_allocations_preserving_total(
                    [(p.user_id, p.amount_paid) for p in exp.payers],
                    rate,
                    converted_total,
                    g_curr,
                )
                conv_splits = LedgerService._convert_allocations_preserving_total(
                    [(s.user_id, s.owed_amount) for s in exp.splits],
                    rate,
                    converted_total,
                    g_curr,
                )
                bal_map = raw_balances.setdefault(exp.group_id, {})
                for p_uid, p_amt in conv_payers:
                    bal_map[p_uid] = bal_map.get(p_uid, Decimal("0")) + p_amt
                for s_uid, s_amt in conv_splits:
                    bal_map[s_uid] = bal_map.get(s_uid, Decimal("0")) - s_amt

        if fx_stl_group_ids:
            fx_stl_stmt = (
                select(Settlement)
                .join(Group, Group.id == Settlement.group_id)
                .where(
                    Settlement.group_id.in_(list(fx_stl_group_ids)),
                    Settlement.is_deleted == False,
                    func.upper(Settlement.currency) != func.upper(Group.base_currency),
                )
            )
            for s in (await db.execute(fx_stl_stmt)).scalars().all():
                if not s.group_id or s.group_id not in group_currency_by_id:
                    continue
                g_curr = group_currency_by_id[s.group_id]
                s_amt = LedgerService._convert_amount(s.amount, s.currency, g_curr)
                bal_map = raw_balances.setdefault(s.group_id, {})
                bal_map[s.payer_id] = bal_map.get(s.payer_id, Decimal("0")) + s_amt
                bal_map[s.recipient_id] = bal_map.get(s.recipient_id, Decimal("0")) - s_amt

        if fx_hist_group_ids:
            fx_hist_stmt = (
                select(HistoricalBalanceAdjustment)
                .join(Group, Group.id == HistoricalBalanceAdjustment.group_id)
                .where(
                    HistoricalBalanceAdjustment.group_id.in_(list(fx_hist_group_ids)),
                    HistoricalBalanceAdjustment.is_deleted == False,
                    func.upper(HistoricalBalanceAdjustment.currency) != func.upper(Group.base_currency),
                )
                .options(selectinload(HistoricalBalanceAdjustment.entries))
            )
            for adj in (await db.execute(fx_hist_stmt)).scalars().all():
                if not adj.group_id or adj.group_id not in group_currency_by_id:
                    continue
                g_curr = group_currency_by_id[adj.group_id]
                rate = LedgerService._resolve_adjustment_group_rate(adj, g_curr)
                conv_entries = LedgerService._convert_zero_sum_entries(
                    [(e.user_id, e.net_amount) for e in (adj.entries or ())],
                    rate,
                    g_curr,
                )
                bal_map = raw_balances.setdefault(adj.group_id, {})
                for uid, amt in conv_entries:
                    bal_map[uid] = bal_map.get(uid, Decimal("0")) + amt

        member_ids_by_group: Dict[str, Set[str]] = {}
        missing_member_gids: List[str] = []
        for g in groups:
            if preloaded_member_ids is not None and g.id in preloaded_member_ids:
                member_ids_by_group[g.id] = set(preloaded_member_ids[g.id])
            elif "members" not in sa_inspect(g).unloaded:
                member_ids_by_group[g.id] = {
                    m.user_id for m in (g.members or []) if m.is_active
                }
            else:
                missing_member_gids.append(g.id)

        if missing_member_gids:
            gm_res = await db.execute(
                select(GroupMember.group_id, GroupMember.user_id).where(
                    GroupMember.group_id.in_(missing_member_gids),
                    GroupMember.is_active == True,
                )
            )
            for gid, uid in gm_res.fetchall():
                member_ids_by_group.setdefault(gid, set()).add(uid)

        results: Dict[str, Tuple[Dict[str, Decimal], str]] = {}
        for g in groups:
            currency = group_currency_by_id[g.id]
            bal_map = dict(raw_balances.get(g.id, {}))
            for active_uid in member_ids_by_group.get(g.id, ()):
                if active_uid not in bal_map:
                    bal_map[active_uid] = Decimal("0")
            quantized = {
                uid: quantize_currency(amt, currency)
                for uid, amt in sorted(bal_map.items(), key=lambda x: x[0])
            }
            results[g.id] = (quantized, currency)
        return results

    @staticmethod
    async def get_direct_bilateral_overview(
        db: AsyncSession,
        user_id: str,
        target_currency: str = "USD",
    ) -> Tuple[Dict[str, Decimal], Decimal, Decimal, Set[str]]:
        """
        Computes per-counterparty bilateral net balances for all direct (non-group)
        expenses and settlements involving [user_id], converted to [target_currency].
        Uses SQL CTE + aggregate queries for single-payer same-currency rows and
        falls back to exact ORM flow allocation only for multi-payer / FX rows.
        Returns: (per_counterparty_net, you_are_owed_total, you_owe_total, counterparty_ids).
        """
        dst_currency = target_currency.upper().strip()

        involved_exp_ids = union(
            select(ExpensePayer.expense_id.label("expense_id")).where(ExpensePayer.user_id == user_id),
            select(ExpenseSplit.expense_id.label("expense_id")).where(ExpenseSplit.user_id == user_id),
        ).cte("u_direct_exp_ids")

        payer_summary = (
            select(
                ExpensePayer.expense_id.label("expense_id"),
                Expense.currency.label("currency"),
                func.count(ExpensePayer.id).label("p_cnt"),
                cast(func.min(cast(ExpensePayer.user_id, String)), ExpensePayer.user_id.type).label("sole_payer"),
            )
            .join(Expense, Expense.id == ExpensePayer.expense_id)
            .where(
                Expense.group_id.is_(None),
                Expense.is_deleted == False,
                Expense.id.in_(select(involved_exp_ids.c.expense_id)),
            )
            .group_by(ExpensePayer.expense_id, Expense.currency)
            .cte("direct_payer_sum")
        )

        b_owed_by_other = (
            select(
                literal("OWED_BY_OTHER").label("kind"),
                ExpenseSplit.user_id.label("ref_id"),
                func.sum(ExpenseSplit.owed_amount).label("amount"),
            )
            .join(payer_summary, payer_summary.c.expense_id == ExpenseSplit.expense_id)
            .where(
                payer_summary.c.p_cnt == 1,
                payer_summary.c.sole_payer == user_id,
                func.upper(payer_summary.c.currency) == dst_currency,
                ExpenseSplit.user_id != user_id,
            )
            .group_by(ExpenseSplit.user_id)
        )

        b_i_owe_other = (
            select(
                literal("I_OWE_OTHER").label("kind"),
                payer_summary.c.sole_payer.label("ref_id"),
                func.sum(ExpenseSplit.owed_amount).label("amount"),
            )
            .join(payer_summary, payer_summary.c.expense_id == ExpenseSplit.expense_id)
            .where(
                payer_summary.c.p_cnt == 1,
                payer_summary.c.sole_payer != user_id,
                func.upper(payer_summary.c.currency) == dst_currency,
                ExpenseSplit.user_id == user_id,
            )
            .group_by(payer_summary.c.sole_payer)
        )

        b_part_payers = (
            select(
                literal("PARTICIPANT").label("kind"),
                ExpensePayer.user_id.label("ref_id"),
                cast(literal(0), Numeric(18, 4)).label("amount"),
            )
            .where(
                ExpensePayer.expense_id.in_(select(payer_summary.c.expense_id)),
                ExpensePayer.user_id != user_id,
            )
        )
        b_part_splits = (
            select(
                literal("PARTICIPANT").label("kind"),
                ExpenseSplit.user_id.label("ref_id"),
                cast(literal(0), Numeric(18, 4)).label("amount"),
            )
            .where(
                ExpenseSplit.expense_id.in_(select(payer_summary.c.expense_id)),
                ExpenseSplit.user_id != user_id,
            )
        )

        b_complex_exps = (
            select(
                literal("COMPLEX_EXP").label("kind"),
                payer_summary.c.expense_id.label("ref_id"),
                cast(literal(0), Numeric(18, 4)).label("amount"),
            )
            .where(
                or_(
                    payer_summary.c.p_cnt > 1,
                    func.upper(payer_summary.c.currency) != dst_currency,
                )
            )
        )

        b_stl_sent = (
            select(
                literal("STL_SENT").label("kind"),
                Settlement.recipient_id.label("ref_id"),
                func.sum(Settlement.amount).label("amount"),
            )
            .where(
                Settlement.group_id.is_(None),
                Settlement.is_deleted == False,
                Settlement.payer_id == user_id,
                Settlement.recipient_id != user_id,
                func.upper(Settlement.currency) == dst_currency,
            )
            .group_by(Settlement.recipient_id)
        )
        b_stl_recv = (
            select(
                literal("STL_RECV").label("kind"),
                Settlement.payer_id.label("ref_id"),
                func.sum(Settlement.amount).label("amount"),
            )
            .where(
                Settlement.group_id.is_(None),
                Settlement.is_deleted == False,
                Settlement.recipient_id == user_id,
                Settlement.payer_id != user_id,
                func.upper(Settlement.currency) == dst_currency,
            )
            .group_by(Settlement.payer_id)
        )

        b_complex_stls = (
            select(
                literal("COMPLEX_STL").label("kind"),
                Settlement.id.label("ref_id"),
                cast(literal(0), Numeric(18, 4)).label("amount"),
            )
            .where(
                Settlement.group_id.is_(None),
                Settlement.is_deleted == False,
                or_(Settlement.payer_id == user_id, Settlement.recipient_id == user_id),
                func.upper(Settlement.currency) != dst_currency,
            )
        )

        agg_rows = (
            await db.execute(
                union_all(
                    b_owed_by_other,
                    b_i_owe_other,
                    b_part_payers,
                    b_part_splits,
                    b_complex_exps,
                    b_stl_sent,
                    b_stl_recv,
                    b_complex_stls,
                )
            )
        ).fetchall()

        counterparties: Set[str] = set()
        pairwise_raw: Dict[Tuple[str, str], int] = {}
        complex_exp_ids: List[str] = []
        complex_stl_ids: List[str] = []

        def _add_flow_minor(debtor: str, creditor: str, minor_amt: int) -> None:
            if debtor == creditor or minor_amt <= 0:
                return
            key = (debtor, creditor)
            pairwise_raw[key] = pairwise_raw.get(key, 0) + minor_amt

        for kind, ref_id, raw_amt in agg_rows:
            if not ref_id:
                continue
            if kind == "PARTICIPANT":
                counterparties.add(ref_id)
            elif kind == "OWED_BY_OTHER":
                counterparties.add(ref_id)
                dec = LedgerService._coerce_sql_decimal(raw_amt)
                _add_flow_minor(ref_id, user_id, to_minor_units(dec, dst_currency))
            elif kind == "I_OWE_OTHER":
                counterparties.add(ref_id)
                dec = LedgerService._coerce_sql_decimal(raw_amt)
                _add_flow_minor(user_id, ref_id, to_minor_units(dec, dst_currency))
            elif kind == "STL_SENT":
                counterparties.add(ref_id)
                dec = LedgerService._coerce_sql_decimal(raw_amt)
                _add_flow_minor(ref_id, user_id, to_minor_units(dec, dst_currency))
            elif kind == "STL_RECV":
                counterparties.add(ref_id)
                dec = LedgerService._coerce_sql_decimal(raw_amt)
                _add_flow_minor(user_id, ref_id, to_minor_units(dec, dst_currency))
            elif kind == "COMPLEX_EXP":
                complex_exp_ids.append(ref_id)
            elif kind == "COMPLEX_STL":
                complex_stl_ids.append(ref_id)

        if complex_exp_ids:
            ce_stmt = (
                select(Expense)
                .where(Expense.id.in_(complex_exp_ids))
                .options(selectinload(Expense.payers), selectinload(Expense.splits))
            )
            for exp in (await db.execute(ce_stmt)).scalars().all():
                rate = LedgerService._get_verified_rate(exp.currency.upper().strip(), dst_currency)
                converted_total = quantize_currency(exp.total_amount * rate, dst_currency)
                if to_minor_units(converted_total, dst_currency) == 0:
                    continue
                conv_payers = LedgerService._convert_allocations_preserving_total(
                    [(p.user_id, p.amount_paid) for p in exp.payers],
                    rate,
                    converted_total,
                    dst_currency,
                )
                conv_splits = LedgerService._convert_allocations_preserving_total(
                    [(s.user_id, s.owed_amount) for s in exp.splits],
                    rate,
                    converted_total,
                    dst_currency,
                )
                for d_uid, c_uid, flow_minor in DebtSimplifier._allocate_expense_bilateral_flows(
                    payers=conv_payers,
                    splits=conv_splits,
                    currency=dst_currency,
                ):
                    _add_flow_minor(d_uid, c_uid, flow_minor)

        if complex_stl_ids:
            cs_stmt = select(Settlement).where(Settlement.id.in_(complex_stl_ids))
            for s in (await db.execute(cs_stmt)).scalars().all():
                other_uid = s.recipient_id if s.payer_id == user_id else s.payer_id
                if other_uid != user_id:
                    counterparties.add(other_uid)
                conv_amt = LedgerService._convert_amount(s.amount, s.currency, dst_currency)
                _add_flow_minor(s.recipient_id, s.payer_id, to_minor_units(conv_amt, dst_currency))

        all_pairs: Set[Tuple[str, str]] = {
            (min(u1, u2), max(u1, u2)) for (u1, u2) in pairwise_raw
        }
        per_counterparty: Dict[str, Decimal] = {}
        you_are_owed = Decimal("0")
        you_owe = Decimal("0")
        for u1, u2 in sorted(all_pairs):
            net_minor = pairwise_raw.get((u1, u2), 0) - pairwise_raw.get((u2, u1), 0)
            if net_minor == 0:
                continue
            debtor_id, creditor_id, abs_minor = (
                (u1, u2, net_minor) if net_minor > 0 else (u2, u1, -net_minor)
            )
            amt = from_minor_units(abs_minor, dst_currency)
            if creditor_id == user_id and debtor_id != user_id:
                per_counterparty[debtor_id] = per_counterparty.get(debtor_id, Decimal("0")) + amt
                you_are_owed += amt
            elif debtor_id == user_id and creditor_id != user_id:
                per_counterparty[creditor_id] = per_counterparty.get(creditor_id, Decimal("0")) - amt
                you_owe += amt

        return (
            per_counterparty,
            quantize_currency(you_are_owed, dst_currency),
            quantize_currency(you_owe, dst_currency),
            counterparties,
        )

    @staticmethod
    async def get_1on1_friend_balances(
        db: AsyncSession,
        user_id_1: str,
        user_id_2: str,
        currency: str = "USD"
    ) -> Decimal:
        """
        Calculates the exact net 1-on-1 bilateral balance between two users.
        Positive = user_id_1 is owed money by user_id_2.
        Negative = user_id_1 owes money to user_id_2.
        Never double-counts the payer's own share.
        """
        per_counterparty, _, _, _ = await LedgerService.get_direct_bilateral_overview(
            db, user_id_1, currency
        )
        return quantize_currency(per_counterparty.get(user_id_2, Decimal("0")), currency)
