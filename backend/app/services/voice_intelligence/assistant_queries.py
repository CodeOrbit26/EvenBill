"""
Read-only Voice Financial Query & Settlement Proposal Resolver.
Computes verified balances, spending summaries, recent expenses, and settlement
proposals strictly from the authenticated user's authorized ledger records.
Never mutates any financial or group database table.
"""

from datetime import date
from decimal import Decimal
from typing import Dict, List, Optional, Tuple
from sqlalchemy import func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core.money import quantize_currency
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.group import Group, GroupMember
from app.models.user import User
from app.schemas.voice_draft import (
    DraftGroupRef,
    StructuredExtractionOutput,
    VoiceQueryResult,
    VoiceSettlementProposal,
)
from app.services.ledger_service import LedgerService
from app.services.voice_intelligence.entity_resolver import (
    ContactRecord,
    UserVoiceCatalog,
    match_group,
    match_person,
)


async def _collect_user_debts_by_counterparty(
    db: AsyncSession,
    current_user: User,
    catalog: UserVoiceCatalog,
    target_currency: str,
    *,
    filter_group_id: Optional[str] = None,
) -> Tuple[Dict[str, Decimal], Dict[str, Tuple[DraftGroupRef, Decimal]]]:
    """
    Returns:
    - net_by_person: positive = person owes current_user; negative = current_user owes person
      (in target_currency across active groups + direct bilateral).
    - owed_group_source: per creditor user_id, best (group, positive owed amount in group's currency).
    """
    net_by_person: Dict[str, Decimal] = {}
    owed_group_source: Dict[str, Tuple[DraftGroupRef, Decimal]] = {}

    if filter_group_id is None:
        direct_map, _, _, _ = await LedgerService.get_direct_bilateral_overview(
            db, current_user.id, target_currency
        )
        for uid, val in direct_map.items():
            if val != Decimal("0"):
                net_by_person[uid] = net_by_person.get(uid, Decimal("0")) + val

    for grecord in catalog.groups:
        if filter_group_id and grecord.group_id != filter_group_id:
            continue
        _, simplified, bilateral, g_curr = await LedgerService.get_group_balances(
            db, grecord.group_id
        )
        edges = simplified if simplified else bilateral
        g_ref = DraftGroupRef(
            group_id=grecord.group_id,
            name=grecord.name,
            base_currency=g_curr,
        )
        for edge in edges:
            if edge.debtor_id == current_user.id and edge.creditor_id != current_user.id:
                conv = LedgerService._convert_amount(edge.amount, g_curr, target_currency)
                net_by_person[edge.creditor_id] = (
                    net_by_person.get(edge.creditor_id, Decimal("0")) - conv
                )
                prev = owed_group_source.get(edge.creditor_id)
                if prev is None or edge.amount > prev[1]:
                    owed_group_source[edge.creditor_id] = (g_ref, edge.amount)
            elif edge.creditor_id == current_user.id and edge.debtor_id != current_user.id:
                conv = LedgerService._convert_amount(edge.amount, g_curr, target_currency)
                net_by_person[edge.debtor_id] = (
                    net_by_person.get(edge.debtor_id, Decimal("0")) + conv
                )

    return net_by_person, owed_group_source


def _format_money(amount: Decimal, currency: str) -> str:
    q = quantize_currency(amount, currency)
    return f"{currency.upper()} {q}"


async def build_settlement_proposal(
    *,
    db: AsyncSession,
    current_user: User,
    catalog: UserVoiceCatalog,
    extracted: StructuredExtractionOutput,
    default_currency: str,
) -> Tuple[Optional[VoiceSettlementProposal], Optional[str], str]:
    """
    Prepares a read-only settlement proposal verified against current backend balances.
    Returns (proposal, clarification_question, assistant_speech).
    """
    resolved_group: Optional[DraftGroupRef] = None
    if extracted.group_mention:
        grp, grp_amb, grp_unres = match_group(extracted.group_mention, catalog)
        if grp_amb is not None:
            names = ", ".join(c.display_name for c in grp_amb.candidates)
            msg = f"Multiple groups match '{grp_amb.mention}': {names}. Which group would you like to settle in?"
            return None, msg, msg
        if grp_unres is not None:
            msg = f"I couldn't find group '{grp_unres}'. Please specify an existing group or omit the group name."
            return None, msg, msg
        resolved_group = grp

    target_currency = (
        extracted.currency.upper().strip()
        if extracted.currency and len(extracted.currency.strip()) == 3
        else (resolved_group.base_currency if resolved_group else default_currency.upper())
    )

    net_by_person, owed_group_source = await _collect_user_debts_by_counterparty(
        db,
        current_user,
        catalog,
        target_currency,
        filter_group_id=resolved_group.group_id if resolved_group else None,
    )

    recipient: Optional[ContactRecord] = None
    if extracted.recipient_mention:
        person, amb, unres = match_person(
            extracted.recipient_mention,
            catalog,
            role="participant",
            preferred_group_id=resolved_group.group_id if resolved_group else None,
        )
        if amb is not None:
            names = ", ".join(c.display_name for c in amb.candidates)
            msg = f"Multiple people match '{amb.mention}': {names}. Who would you like to settle with?"
            return None, msg, msg
        if unres is not None or person is None:
            msg = f"I couldn't find '{extracted.recipient_mention}' in your EvenBill contacts or groups."
            return None, msg, msg
        if person.user_id == current_user.id:
            msg = "You cannot prepare a settlement to yourself. Who would you like to pay?"
            return None, msg, msg
        recipient = person
    else:
        creditors = [
            (uid, quantize_currency(abs(val), target_currency))
            for uid, val in net_by_person.items()
            if val < Decimal("-0.01")
        ]
        creditors.sort(key=lambda item: item[1], reverse=True)
        if not creditors:
            msg = "You don't have any outstanding balances you owe right now."
            return None, msg, msg
        if len(creditors) == 1:
            uid, _ = creditors[0]
            recipient = catalog.contacts_by_id.get(uid)
        else:
            top_names = [
                f"{catalog.contacts_by_id[u].full_name} ({_format_money(amt, target_currency)})"
                for u, amt in creditors[:4]
                if u in catalog.contacts_by_id
            ]
            msg = f"Who would you like to settle with? You currently owe {', '.join(top_names)}."
            return None, msg, msg

    if recipient is None:
        msg = "Who would you like to prepare a settlement with?"
        return None, msg, msg

    raw_net = net_by_person.get(recipient.user_id, Decimal("0"))
    verified_owed = (
        quantize_currency(abs(raw_net), target_currency)
        if raw_net < Decimal("0")
        else Decimal("0")
    )

    requested_amount: Optional[Decimal] = None
    if extracted.amount:
        try:
            requested_amount = quantize_currency(Decimal(extracted.amount), target_currency)
        except Exception:
            requested_amount = None

    if requested_amount is not None and requested_amount <= Decimal("0"):
        msg = "Please specify a settlement amount greater than zero."
        return None, msg, msg

    final_amount = requested_amount if requested_amount is not None else verified_owed
    if final_amount <= Decimal("0"):
        msg = (
            f"You are currently settled with {recipient.full_name}. "
            "Specify an exact amount if you still want to prepare a payment record."
        )
        return None, msg, msg

    group_for_proposal = resolved_group
    if group_for_proposal is None and recipient.user_id in owed_group_source:
        group_for_proposal = owed_group_source[recipient.user_id][0]

    note: Optional[str] = None
    if verified_owed > Decimal("0") and final_amount > verified_owed:
        note = (
            f"Requested amount exceeds verified owed balance of "
            f"{_format_money(verified_owed, target_currency)}."
        )
    elif verified_owed == Decimal("0"):
        note = f"Note: Your verified balance with {recipient.full_name} is settled."
    else:
        note = f"Verified owed balance: {_format_money(verified_owed, target_currency)}"

    proposal = VoiceSettlementProposal(
        recipient_id=recipient.user_id,
        recipient_name=recipient.full_name,
        amount=quantize_currency(final_amount, target_currency),
        currency=target_currency,
        verified_owed_amount=verified_owed,
        group=group_for_proposal,
        payment_method="UPI",
        draft_only=True,
        ready_for_confirmation=True,
        note=note,
    )
    speech = (
        f"Prepared a settlement proposal to pay {recipient.full_name} "
        f"{_format_money(proposal.amount, proposal.currency)}. "
        "Review and confirm on screen to record it."
    )
    return proposal, None, speech


async def answer_financial_query(
    *,
    db: AsyncSession,
    current_user: User,
    catalog: UserVoiceCatalog,
    extracted: StructuredExtractionOutput,
    default_currency: str,
) -> VoiceQueryResult:
    """Answers read-only financial, balance, group, spending, or help questions."""
    topic = (extracted.query_topic or "APP_HELP").upper().strip()
    currency = default_currency.upper()

    if topic == "OVERALL_BALANCE":
        gm_stmt = (
            select(GroupMember)
            .where(GroupMember.user_id == current_user.id, GroupMember.is_active == True)
            .options(selectinload(GroupMember.group).selectinload(Group.members))
        )
        gm_res = await db.execute(gm_stmt)
        active_groups = [
            m.group for m in gm_res.scalars().all() if m.group and not m.group.is_archived
        ]
        batch_bal = await LedgerService.get_groups_net_balances_batch(db, active_groups)
        owed_to = Decimal("0")
        owed_by = Decimal("0")
        for g in active_groups:
            net_bals, g_curr = batch_bal.get(g.id, ({}, g.base_currency))
            conv = LedgerService._convert_amount(
                net_bals.get(current_user.id, Decimal("0")), g_curr, currency
            )
            if conv > Decimal("0"):
                owed_to += conv
            elif conv < Decimal("0"):
                owed_by += abs(conv)
        _, d_to, d_by, _ = await LedgerService.get_direct_bilateral_overview(
            db, current_user.id, currency
        )
        owed_to = quantize_currency(owed_to + d_to, currency)
        owed_by = quantize_currency(owed_by + d_by, currency)
        net = quantize_currency(owed_to - owed_by, currency)
        if net < Decimal("0"):
            summary = f"Overall you owe {_format_money(abs(net), currency)} (you owe {_format_money(owed_by, currency)} and are owed {_format_money(owed_to, currency)})."
        elif net > Decimal("0"):
            summary = f"Overall you are owed {_format_money(net, currency)} (owed {_format_money(owed_to, currency)} vs owing {_format_money(owed_by, currency)})."
        else:
            summary = f"You are all settled overall ({_format_money(Decimal('0'), currency)})."
        return VoiceQueryResult(
            topic=topic,
            headline="Overall Balance",
            summary=summary,
            suggested_route="NONE",
            highlights=[
                f"You owe: {_format_money(owed_by, currency)}",
                f"You are owed: {_format_money(owed_to, currency)}",
            ],
        )

    if topic == "PERSON_BALANCE":
        if not extracted.recipient_mention:
            return VoiceQueryResult(
                topic=topic,
                headline="Person Balance",
                summary="Tell me the person's name so I can check your balance with them.",
                suggested_route="NONE",
            )
        person, amb, unres = match_person(
            extracted.recipient_mention,
            catalog,
            role="participant",
        )
        if amb is not None:
            names = ", ".join(c.display_name for c in amb.candidates)
            return VoiceQueryResult(
                topic=topic,
                headline="Clarify Person",
                summary=f"Multiple contacts match '{amb.mention}': {names}. Which one did you mean?",
                suggested_route="NONE",
            )
        if unres is not None or person is None:
            return VoiceQueryResult(
                topic=topic,
                headline="Contact Not Found",
                summary=f"I couldn't find '{extracted.recipient_mention}' in your shared groups or contacts.",
                suggested_route="NONE",
            )
        net_by_person, _ = await _collect_user_debts_by_counterparty(
            db, current_user, catalog, currency
        )
        bal = quantize_currency(net_by_person.get(person.user_id, Decimal("0")), currency)
        if bal < Decimal("0"):
            summary = f"You owe {person.full_name} {_format_money(abs(bal), currency)}."
            route = "SETTLE_UP"
        elif bal > Decimal("0"):
            summary = f"{person.full_name} owes you {_format_money(bal, currency)}."
            route = "NONE"
        else:
            summary = f"You and {person.full_name} are completely settled."
            route = "NONE"
        return VoiceQueryResult(
            topic=topic,
            headline=f"Balance with {person.full_name}",
            summary=summary,
            suggested_route=route,
        )

    if topic == "WHO_TO_PAY":
        net_by_person, _ = await _collect_user_debts_by_counterparty(
            db, current_user, catalog, currency
        )
        creditors = [
            (uid, quantize_currency(abs(val), currency))
            for uid, val in net_by_person.items()
            if val < Decimal("-0.01")
        ]
        creditors.sort(key=lambda item: item[1], reverse=True)
        if not creditors:
            return VoiceQueryResult(
                topic=topic,
                headline="Who You Owe",
                summary="You don't owe anyone right now — all caught up!",
                suggested_route="NONE",
            )
        lines = [
            f"{catalog.contacts_by_id[uid].full_name}: {_format_money(amt, currency)}"
            for uid, amt in creditors[:5]
            if uid in catalog.contacts_by_id
        ]
        return VoiceQueryResult(
            topic=topic,
            headline="Who You Need to Pay",
            summary=f"You owe {', '.join(lines)}.",
            suggested_route="SETTLE_UP",
            highlights=lines,
        )

    if topic == "HIGHEST_GROUP":
        group_ids = [g.group_id for g in catalog.groups]
        if not group_ids:
            return VoiceQueryResult(
                topic=topic,
                headline="Highest Expense Group",
                summary="You aren't in any active groups yet.",
                suggested_route="GROUPS",
            )
        stmt = (
            select(
                Expense.group_id,
                Expense.currency,
                func.coalesce(func.sum(Expense.total_amount), 0),
            )
            .where(Expense.group_id.in_(group_ids), Expense.is_deleted == False)
            .group_by(Expense.group_id, Expense.currency)
        )
        rows = (await db.execute(stmt)).fetchall()
        totals: Dict[str, Decimal] = {}
        for gid, exp_curr, amt in rows:
            if not gid:
                continue
            conv = LedgerService._convert_amount(Decimal(str(amt or 0)), exp_curr, currency)
            totals[gid] = totals.get(gid, Decimal("0")) + conv
        if not totals:
            return VoiceQueryResult(
                topic=topic,
                headline="Highest Expense Group",
                summary="None of your groups have recorded expenses yet.",
                suggested_route="GROUPS",
            )
        ranked = sorted(totals.items(), key=lambda x: x[1], reverse=True)
        group_names = {g.group_id: g.name for g in catalog.groups}
        top_gid, top_amt = ranked[0]
        top_name = group_names.get(top_gid, "Group")
        highlights = [
            f"{group_names.get(gid, 'Group')}: {_format_money(amt, currency)}"
            for gid, amt in ranked[:3]
        ]
        return VoiceQueryResult(
            topic=topic,
            headline="Highest Expense Group",
            summary=f"{top_name} has the highest total expenses at {_format_money(top_amt, currency)}.",
            suggested_route="GROUPS",
            highlights=highlights,
        )

    if topic == "TOP_PAYER_MONTH":
        today = date.today()
        start_of_month = date(today.year, today.month, 1)
        group_ids = [g.group_id for g in catalog.groups]
        involvement = [
            Expense.created_by == current_user.id,
            Expense.id.in_(
                select(ExpensePayer.expense_id).where(ExpensePayer.user_id == current_user.id)
            ),
            Expense.id.in_(
                select(ExpenseSplit.expense_id).where(ExpenseSplit.user_id == current_user.id)
            ),
        ]
        if group_ids:
            scope_cond = or_(Expense.group_id.in_(group_ids), *involvement)
        else:
            scope_cond = or_(*involvement)

        stmt = (
            select(
                ExpensePayer.user_id,
                Expense.currency,
                func.coalesce(func.sum(ExpensePayer.amount_paid), 0),
            )
            .join(Expense, Expense.id == ExpensePayer.expense_id)
            .where(
                Expense.is_deleted == False,
                Expense.expense_date >= start_of_month,
                scope_cond,
            )
            .group_by(ExpensePayer.user_id, Expense.currency)
        )
        rows = (await db.execute(stmt)).fetchall()
        totals_by_user: Dict[str, Decimal] = {}
        for uid, exp_curr, amt in rows:
            conv = LedgerService._convert_amount(Decimal(str(amt or 0)), exp_curr, currency)
            totals_by_user[uid] = totals_by_user.get(uid, Decimal("0")) + conv
        if not totals_by_user:
            return VoiceQueryResult(
                topic=topic,
                headline="Top Payer This Month",
                summary="No expenses have been recorded this month yet.",
                suggested_route="RECENT_EXPENSES",
            )
        ranked = sorted(totals_by_user.items(), key=lambda x: x[1], reverse=True)
        top_uid, top_amt = ranked[0]
        contact = catalog.contacts_by_id.get(top_uid)
        top_name = "You" if (top_uid == current_user.id) else (contact.full_name if contact else "Member")
        highlights = [
            f"{'You' if uid == current_user.id else (catalog.contacts_by_id[uid].full_name if uid in catalog.contacts_by_id else 'Member')}: {_format_money(amt, currency)}"
            for uid, amt in ranked[:3]
        ]
        return VoiceQueryResult(
            topic=topic,
            headline="Top Payer This Month",
            summary=f"{top_name} paid the most this month ({_format_money(top_amt, currency)}).",
            suggested_route="RECENT_EXPENSES",
            highlights=highlights,
        )

    if topic == "RECENT_EXPENSES":
        group_ids = [g.group_id for g in catalog.groups]
        involvement = [
            Expense.created_by == current_user.id,
            Expense.id.in_(
                select(ExpensePayer.expense_id).where(ExpensePayer.user_id == current_user.id)
            ),
            Expense.id.in_(
                select(ExpenseSplit.expense_id).where(ExpenseSplit.user_id == current_user.id)
            ),
        ]
        scope_cond = or_(Expense.group_id.in_(group_ids), *involvement) if group_ids else or_(*involvement)
        stmt = (
            select(Expense)
            .where(Expense.is_deleted == False, scope_cond)
            .order_by(Expense.expense_date.desc(), Expense.created_at.desc())
            .limit(4)
        )
        exps = list((await db.execute(stmt)).scalars().all())
        if not exps:
            return VoiceQueryResult(
                topic=topic,
                headline="Recent Expenses",
                summary="You don't have any recent expenses recorded yet.",
                suggested_route="RECENT_EXPENSES",
            )
        lines = [
            f"{e.description}: {_format_money(e.total_amount, e.currency)}"
            for e in exps
        ]
        return VoiceQueryResult(
            topic=topic,
            headline="Recent Expenses",
            summary=f"Your latest expenses: {'; '.join(lines)}.",
            suggested_route="RECENT_EXPENSES",
            highlights=lines,
        )

    if topic == "GROUPS_LIST":
        if not catalog.groups:
            return VoiceQueryResult(
                topic=topic,
                headline="Your Groups",
                summary="You haven't joined or created any groups yet. Open the Groups tab to start one.",
                suggested_route="GROUPS",
            )
        names = [g.name for g in catalog.groups[:5]]
        return VoiceQueryResult(
            topic=topic,
            headline=f"Your Groups ({len(catalog.groups)})",
            summary=f"You have {len(catalog.groups)} active groups: {', '.join(names)}.",
            suggested_route="GROUPS",
            highlights=names,
        )

    # APP_HELP or general fallback
    help_text = (extracted.direct_reply or "").strip()
    if not help_text:
        help_text = (
            "Hold the voice button to add an expense, prepare a settlement, "
            "or ask about your balances and groups. To create a group, open the Groups tab and tap New Group."
        )
    return VoiceQueryResult(
        topic="APP_HELP",
        headline="EvenBill Assistant",
        summary=help_text,
        suggested_route="NONE",
    )
