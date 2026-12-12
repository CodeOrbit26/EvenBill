"""
EvenBill Activity Feed & Dashboard Summary REST Endpoints
"""

from typing import Dict, List, Optional, Set
from datetime import datetime, date, timezone
from decimal import Decimal
from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, ConfigDict
from sqlalchemy import func, select, or_, and_, union_all, literal
from sqlalchemy.orm import selectinload
from sqlalchemy.ext.asyncio import AsyncSession
from app.db.session import get_db
from app.api.deps import get_current_user
from app.core.config import settings
from app.core.redis_store import shared_store
from app.models.user import User
from app.models.group import Group, GroupMember
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.historical_import import HistoricalBalanceAdjustment
from app.models.settlement import Settlement
from app.schemas.common import APIResponse
from app.schemas.group import GroupResponse
from app.services.ledger_service import LedgerService
from app.core.money import quantize_currency

router = APIRouter(prefix="/activity", tags=["Activity"])


class ActivityItem(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    item_type: str  # EXPENSE, SETTLEMENT, REFUND
    title: str
    description: str
    category: str
    total_amount: Decimal
    currency: str
    user_net_share: Decimal  # Positive = user lent / received, Negative = user borrowed / owes
    user_paid_amount: Decimal = Decimal("0")
    user_owed_amount: Decimal = Decimal("0")
    is_user_involved: bool = False
    group_id: Optional[str] = None
    group_name: Optional[str] = None
    created_by_name: str
    timestamp: datetime


class ActivitySummaryResponse(BaseModel):
    total_net_balance: Decimal
    you_are_owed_total: Decimal
    you_owe_total: Decimal
    monthly_spending: Decimal
    currency: str
    active_groups_count: int
    active_friends_count: int


class ActivityOverviewResponse(BaseModel):
    summary: ActivitySummaryResponse
    groups: List[GroupResponse]
    activities: List[ActivityItem]


async def _fetch_user_activity_items(
    *,
    db: AsyncSession,
    current_user: User,
    group_id: Optional[str] = None,
    category: Optional[str] = None,
    search: Optional[str] = None,
    limit: int = 50,
    offset: int = 0,
    preloaded_group_ids: Optional[List[str]] = None,
    preloaded_groups: Optional[Dict[str, Group]] = None,
    preloaded_groups_with_adjustments: Optional[Set[str]] = None,
) -> List[ActivityItem]:
    fetch_window = limit + offset

    exp_stmt = (
        select(Expense)
        .where(Expense.is_deleted == False)
        .order_by(Expense.expense_date.desc(), Expense.created_at.desc())
    )

    user_group_ids: List[str] = []
    if group_id:
        mem_stmt = select(GroupMember).where(
            GroupMember.group_id == group_id,
            GroupMember.user_id == current_user.id,
            GroupMember.is_active == True,
        )
        mem_res = await db.execute(mem_stmt)
        if not mem_res.scalar_one_or_none():
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Access denied to group activity"
            )
        exp_stmt = exp_stmt.where(Expense.group_id == group_id)
    else:
        if preloaded_group_ids is not None:
            user_group_ids = preloaded_group_ids
        else:
            user_group_ids_stmt = select(GroupMember.group_id).where(
                GroupMember.user_id == current_user.id,
                GroupMember.is_active == True,
            )
            user_group_ids_res = await db.execute(user_group_ids_stmt)
            user_group_ids = [r[0] for r in user_group_ids_res.fetchall()]

        involvement_conditions = [
            Expense.created_by == current_user.id,
            Expense.id.in_(select(ExpensePayer.expense_id).where(ExpensePayer.user_id == current_user.id)),
            Expense.id.in_(select(ExpenseSplit.expense_id).where(ExpenseSplit.user_id == current_user.id))
        ]
        if user_group_ids:
            exp_stmt = exp_stmt.where(or_(Expense.group_id.in_(user_group_ids), *involvement_conditions))
        else:
            exp_stmt = exp_stmt.where(or_(*involvement_conditions))

    if category:
        exp_stmt = exp_stmt.where(Expense.category == category.upper().strip())
    if search:
        exp_stmt = exp_stmt.where(
            or_(
                Expense.description.ilike(f"%{search}%"),
                Expense.notes.ilike(f"%{search}%")
            )
        )

    exp_res = await db.execute(exp_stmt.limit(fetch_window))
    user_expenses = list(exp_res.scalars().all())

    settle_stmt = (
        select(Settlement)
        .where(Settlement.is_deleted == False)
        .order_by(Settlement.settled_at.desc())
    )
    if group_id:
        settle_stmt = settle_stmt.where(Settlement.group_id == group_id)
    else:
        if user_group_ids:
            settle_stmt = settle_stmt.where(
                or_(
                    Settlement.payer_id == current_user.id,
                    Settlement.recipient_id == current_user.id,
                    Settlement.group_id.in_(user_group_ids)
                )
            )
        else:
            settle_stmt = settle_stmt.where(
                or_(Settlement.payer_id == current_user.id, Settlement.recipient_id == current_user.id)
            )

    settle_res = await db.execute(settle_stmt.limit(fetch_window))
    all_settlements = list(settle_res.scalars().all())

    should_query_adjustments = (
        preloaded_groups_with_adjustments is None
        or (group_id is not None and group_id in preloaded_groups_with_adjustments)
        or (group_id is None and len(preloaded_groups_with_adjustments) > 0)
    )
    all_adjustments: List[HistoricalBalanceAdjustment] = []
    if should_query_adjustments:
        adj_stmt = (
            select(HistoricalBalanceAdjustment)
            .where(HistoricalBalanceAdjustment.is_deleted == False)
            .options(selectinload(HistoricalBalanceAdjustment.entries))
            .order_by(
                HistoricalBalanceAdjustment.adjustment_date.desc(),
                HistoricalBalanceAdjustment.created_at.desc(),
            )
        )
        if group_id:
            adj_stmt = adj_stmt.where(HistoricalBalanceAdjustment.group_id == group_id)
        elif user_group_ids:
            adj_stmt = adj_stmt.where(HistoricalBalanceAdjustment.group_id.in_(user_group_ids))
        else:
            adj_stmt = adj_stmt.where(HistoricalBalanceAdjustment.created_by == current_user.id)

        if category:
            adj_stmt = adj_stmt.where(HistoricalBalanceAdjustment.category == category.upper().strip())
        if search:
            adj_stmt = adj_stmt.where(
                or_(
                    HistoricalBalanceAdjustment.description.ilike(f"%{search}%"),
                    HistoricalBalanceAdjustment.notes.ilike(f"%{search}%"),
                )
            )
        all_adjustments = list((await db.execute(adj_stmt.limit(fetch_window))).scalars().all())

    payers_by_exp: Dict[str, List[tuple[str, Decimal]]] = {}
    splits_by_exp: Dict[str, List[tuple[str, Decimal]]] = {}
    needed_user_ids: Set[str] = set()
    needed_group_ids: Set[str] = set()

    exp_ids = [exp.id for exp in user_expenses]
    if exp_ids:
        p_sel = select(
            literal("P").label("kind"),
            ExpensePayer.expense_id.label("expense_id"),
            ExpensePayer.user_id.label("user_id"),
            ExpensePayer.amount_paid.label("amount"),
        ).where(ExpensePayer.expense_id.in_(exp_ids))
        s_sel = select(
            literal("S").label("kind"),
            ExpenseSplit.expense_id.label("expense_id"),
            ExpenseSplit.user_id.label("user_id"),
            ExpenseSplit.owed_amount.label("amount"),
        ).where(ExpenseSplit.expense_id.in_(exp_ids))
        alloc_rows = (await db.execute(union_all(p_sel, s_sel))).fetchall()
        for kind, eid, uid, amt in alloc_rows:
            dec_amt = LedgerService._coerce_sql_decimal(amt)
            if kind == "P":
                payers_by_exp.setdefault(eid, []).append((uid, dec_amt))
                needed_user_ids.add(uid)
            else:
                splits_by_exp.setdefault(eid, []).append((uid, dec_amt))

    for exp in user_expenses:
        if exp.created_by:
            needed_user_ids.add(exp.created_by)
        if exp.group_id:
            needed_group_ids.add(exp.group_id)

    for s in all_settlements:
        if s.payer_id:
            needed_user_ids.add(s.payer_id)
        if s.recipient_id:
            needed_user_ids.add(s.recipient_id)
        if s.group_id:
            needed_group_ids.add(s.group_id)

    for adj in all_adjustments:
        if adj.created_by:
            needed_user_ids.add(adj.created_by)
        if adj.group_id:
            needed_group_ids.add(adj.group_id)

    user_names: Dict[str, str] = {}
    if needed_user_ids:
        u_rows = (
            await db.execute(
                select(User.id, User.full_name).where(User.id.in_(list(needed_user_ids)))
            )
        ).fetchall()
        user_names = {uid: (fname or "User") for uid, fname in u_rows}

    group_names: Dict[str, str] = (
        {gid: g.name for gid, g in preloaded_groups.items()}
        if preloaded_groups
        else {}
    )
    missing_group_ids = needed_group_ids - set(group_names.keys())
    if missing_group_ids:
        g_rows = (
            await db.execute(
                select(Group.id, Group.name).where(Group.id.in_(list(missing_group_ids)))
            )
        ).fetchall()
        for gid, gname in g_rows:
            group_names[gid] = gname

    items: List[ActivityItem] = []

    for exp in user_expenses:
        exp_payers = payers_by_exp.get(exp.id, [])
        exp_splits = splits_by_exp.get(exp.id, [])
        paid_by_me = sum((amt for uid, amt in exp_payers if uid == current_user.id), Decimal("0"))
        owed_by_me = sum((amt for uid, amt in exp_splits if uid == current_user.id), Decimal("0"))
        user_net = paid_by_me - owed_by_me
        is_involved = (
            paid_by_me > Decimal("0")
            or owed_by_me > Decimal("0")
            or any(uid == current_user.id for uid, _ in exp_payers)
            or any(uid == current_user.id for uid, _ in exp_splits)
        )

        creator_name = user_names.get(exp.created_by, "User")
        group_name = group_names.get(exp.group_id) if exp.group_id else None
        payer_names = [user_names[uid] for uid, _ in exp_payers if uid in user_names]
        if len(payer_names) > 1:
            other_word = "other" if len(payer_names) == 2 else "others"
            payer_desc = f"Paid by {payer_names[0]} (+{len(payer_names) - 1} {other_word})"
        elif len(payer_names) == 1:
            payer_desc = f"Paid by {payer_names[0]}"
        else:
            payer_desc = f"Paid by {creator_name}"

        items.append(ActivityItem(
            id=exp.id,
            item_type=exp.transaction_type,
            title=exp.description,
            description=payer_desc,
            category=exp.category,
            total_amount=exp.total_amount,
            currency=exp.currency,
            user_net_share=user_net,
            user_paid_amount=paid_by_me,
            user_owed_amount=owed_by_me,
            is_user_involved=is_involved,
            group_id=exp.group_id,
            group_name=group_name,
            created_by_name=creator_name,
            timestamp=exp.created_at
        ))

    for s in all_settlements:
        payer_name = user_names.get(s.payer_id, "Someone")
        recipient_name = user_names.get(s.recipient_id, "Someone")

        if s.payer_id == current_user.id:
            user_net = s.amount
            user_paid = s.amount
            user_owed = Decimal("0")
            is_involved = True
            desc = f"You paid {recipient_name}"
        elif s.recipient_id == current_user.id:
            user_net = -s.amount
            user_paid = Decimal("0")
            user_owed = s.amount
            is_involved = True
            desc = f"{payer_name} paid you"
        else:
            user_net = Decimal("0")
            user_paid = Decimal("0")
            user_owed = Decimal("0")
            is_involved = False
            desc = f"{payer_name} paid {recipient_name}"

        items.append(ActivityItem(
            id=s.id,
            item_type="SETTLEMENT",
            title=f"Settlement: {desc}",
            description=f"via {s.payment_method}",
            category="PAYMENT",
            total_amount=s.amount,
            currency=s.currency,
            user_net_share=user_net,
            user_paid_amount=user_paid,
            user_owed_amount=user_owed,
            is_user_involved=is_involved,
            group_id=s.group_id,
            group_name=group_names.get(s.group_id) if s.group_id else None,
            created_by_name=payer_name,
            timestamp=s.settled_at
        ))

    for adj in all_adjustments:
        user_net = Decimal("0")
        involved = False
        for entry in adj.entries or ():
            if entry.user_id == current_user.id:
                user_net += entry.net_amount
                involved = True
        items.append(ActivityItem(
            id=adj.id,
            item_type="HISTORICAL_ADJUSTMENT",
            title=adj.description,
            description="Historical balance adjustment (Splitwise import)",
            category=adj.category,
            total_amount=adj.original_amount,
            currency=adj.currency,
            user_net_share=user_net,
            user_paid_amount=max(Decimal("0"), user_net),
            user_owed_amount=max(Decimal("0"), -user_net),
            is_user_involved=involved,
            group_id=adj.group_id,
            group_name=group_names.get(adj.group_id) if adj.group_id else None,
            created_by_name=user_names.get(adj.created_by, "User"),
            timestamp=adj.created_at,
        ))

    items.sort(
        key=lambda x: x.timestamp.replace(tzinfo=timezone.utc)
        if x.timestamp.tzinfo is None
        else x.timestamp,
        reverse=True,
    )
    return items[offset : offset + limit]


@router.get("/", response_model=APIResponse[List[ActivityItem]])
async def list_activity(
    group_id: Optional[str] = Query(None, description="Filter by group"),
    category: Optional[str] = Query(None, description="Filter by category"),
    search: Optional[str] = Query(None, description="Search term in description or notes"),
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    items = await _fetch_user_activity_items(
        db=db,
        current_user=current_user,
        group_id=group_id,
        category=category,
        search=search,
        limit=limit,
        offset=offset,
    )
    return APIResponse(data=items)


async def _load_active_groups_with_member_ids(
    db: AsyncSession,
    user_id: str,
) -> tuple[List[Group], Dict[str, Set[str]], Dict[str, Group]]:
    """
    Loads all active non-archived groups for [user_id] together with active member user IDs
    in a single SQL JOIN instead of nested ORM selectinload passes.
    """
    my_group_ids_sq = select(GroupMember.group_id).where(
        GroupMember.user_id == user_id,
        GroupMember.is_active == True,
    )
    stmt = (
        select(Group, GroupMember.user_id)
        .join(
            GroupMember,
            and_(GroupMember.group_id == Group.id, GroupMember.is_active == True),
        )
        .where(Group.id.in_(my_group_ids_sq), Group.is_archived == False)
        .order_by(Group.created_at.desc())
    )
    groups_by_id: Dict[str, Group] = {}
    ordered_groups: List[Group] = []
    member_ids_by_group: Dict[str, Set[str]] = {}
    for g, mem_uid in (await db.execute(stmt)).fetchall():
        if g.id not in groups_by_id:
            groups_by_id[g.id] = g
            ordered_groups.append(g)
        member_ids_by_group.setdefault(g.id, set()).add(mem_uid)
    return ordered_groups, member_ids_by_group, groups_by_id


@router.get("/summary", response_model=APIResponse[ActivitySummaryResponse])
async def get_activity_summary(
    currency: Optional[str] = Query(None, description="Preferred currency code"),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    selected_currency = currency.upper().strip() if currency else (current_user.default_currency or "USD")
    cache_subkey = f"summary:{selected_currency}"
    cache_ver, cached_raw = (
        await shared_store.get_versioned_json("sync", current_user.id, cache_subkey)
        if settings.SYNC_CACHE_TTL_SECONDS > 0
        else ("0", None)
    )
    if cached_raw:
        return APIResponse(data=ActivitySummaryResponse.model_validate_json(cached_raw))

    active_groups, member_ids_by_group, _ = await _load_active_groups_with_member_ids(
        db, current_user.id
    )

    total_owed_to_user = Decimal("0")
    total_owed_by_user = Decimal("0")

    groups_with_adjustments: Set[str] = set()
    batch_group_balances = await LedgerService.get_groups_net_balances_batch(
        db,
        active_groups,
        preloaded_member_ids=member_ids_by_group,
        out_groups_with_adjustments=groups_with_adjustments,
    )
    for g in active_groups:
        net_bals, group_currency = batch_group_balances.get(g.id, ({}, g.base_currency))
        bal = net_bals.get(current_user.id, Decimal("0"))
        converted_bal = LedgerService._convert_amount(bal, group_currency, selected_currency)
        if converted_bal > Decimal("0"):
            total_owed_to_user += converted_bal
        elif converted_bal < Decimal("0"):
            total_owed_by_user += abs(converted_bal)

    _, direct_owed_to, direct_owed_by, direct_friends = (
        await LedgerService.get_direct_bilateral_overview(db, current_user.id, selected_currency)
    )
    total_owed_to_user += direct_owed_to
    total_owed_by_user += direct_owed_by

    today = date.today()
    start_of_month = date(today.year, today.month, 1)

    spending_stmt = (
        select(
            func.coalesce(func.sum(ExpenseSplit.owed_amount), 0),
            Expense.currency,
        )
        .join(Expense, Expense.id == ExpenseSplit.expense_id)
        .where(
            ExpenseSplit.user_id == current_user.id,
            Expense.is_deleted == False,
            Expense.expense_date >= start_of_month
        )
        .group_by(Expense.currency)
    )
    spend_res = await db.execute(spending_stmt)
    monthly_spending = sum(
        (
            LedgerService._convert_amount(
                LedgerService._coerce_sql_decimal(amt), exp_curr, selected_currency
            )
            for amt, exp_curr in spend_res.fetchall()
        ),
        Decimal("0"),
    )

    friend_ids = set(direct_friends)
    for g in active_groups:
        for mem_uid in member_ids_by_group.get(g.id, ()):
            if mem_uid != current_user.id:
                friend_ids.add(mem_uid)

    net_total = total_owed_to_user - total_owed_by_user

    summary = ActivitySummaryResponse(
        total_net_balance=quantize_currency(net_total, selected_currency),
        you_are_owed_total=quantize_currency(total_owed_to_user, selected_currency),
        you_owe_total=quantize_currency(total_owed_by_user, selected_currency),
        monthly_spending=quantize_currency(Decimal(str(monthly_spending)), selected_currency),
        currency=selected_currency,
        active_groups_count=len(active_groups),
        active_friends_count=len(friend_ids)
    )
    if settings.SYNC_CACHE_TTL_SECONDS > 0:
        await shared_store.set_versioned_json(
            "sync",
            current_user.id,
            cache_ver,
            cache_subkey,
            summary.model_dump_json(),
            ttl_seconds=settings.SYNC_CACHE_TTL_SECONDS,
        )
    return APIResponse(data=summary)


@router.get("/overview", response_model=APIResponse[ActivityOverviewResponse])
async def get_activity_overview(
    currency: Optional[str] = Query(None, description="Preferred currency code"),
    limit: int = Query(20, ge=1, le=50),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Composite startup overview endpoint: computes summary balances, active groups
    with net balances (sharing a single batch ledger pass), and recent activity in one request.
    """
    selected_currency = currency.upper().strip() if currency else (current_user.default_currency or "USD")
    cache_subkey = f"overview:{selected_currency}:{limit}"
    cache_ver, cached_raw = (
        await shared_store.get_versioned_json("sync", current_user.id, cache_subkey)
        if settings.SYNC_CACHE_TTL_SECONDS > 0
        else ("0", None)
    )
    if cached_raw:
        return APIResponse(data=ActivityOverviewResponse.model_validate_json(cached_raw))

    active_groups, member_ids_by_group, preloaded_groups = await _load_active_groups_with_member_ids(
        db, current_user.id
    )

    groups_with_adjustments: Set[str] = set()
    batch_group_balances = await LedgerService.get_groups_net_balances_batch(
        db,
        active_groups,
        preloaded_member_ids=member_ids_by_group,
        out_groups_with_adjustments=groups_with_adjustments,
    )

    total_owed_to_user = Decimal("0")
    total_owed_by_user = Decimal("0")
    group_responses: List[GroupResponse] = []
    friend_ids: set[str] = set()
    active_group_ids: List[str] = []

    for g in active_groups:
        active_group_ids.append(g.id)
        net_bals, group_currency = batch_group_balances.get(g.id, ({}, g.base_currency))
        bal = net_bals.get(current_user.id, Decimal("0"))
        converted_bal = LedgerService._convert_amount(bal, group_currency, selected_currency)
        if converted_bal > Decimal("0"):
            total_owed_to_user += converted_bal
        elif converted_bal < Decimal("0"):
            total_owed_by_user += abs(converted_bal)

        active_member_uids = member_ids_by_group.get(g.id, set())
        for mem_uid in active_member_uids:
            if mem_uid != current_user.id:
                friend_ids.add(mem_uid)

        group_responses.append(
            GroupResponse(
                id=g.id,
                name=g.name,
                group_type=g.group_type,
                base_currency=g.base_currency,
                simplify_debts=g.simplify_debts,
                invite_code=g.invite_code,
                avatar_url=g.avatar_url,
                icon_key=g.icon_key,
                accent_color=g.accent_color,
                created_by=g.created_by,
                is_archived=g.is_archived,
                created_at=g.created_at,
                member_count=len(active_member_uids),
                net_balance=bal,
            )
        )

    _, direct_owed_to, direct_owed_by, direct_friends = (
        await LedgerService.get_direct_bilateral_overview(db, current_user.id, selected_currency)
    )
    total_owed_to_user += direct_owed_to
    total_owed_by_user += direct_owed_by
    friend_ids.update(direct_friends)

    today = date.today()
    start_of_month = date(today.year, today.month, 1)
    spending_stmt = (
        select(
            func.coalesce(func.sum(ExpenseSplit.owed_amount), 0),
            Expense.currency,
        )
        .join(Expense, Expense.id == ExpenseSplit.expense_id)
        .where(
            ExpenseSplit.user_id == current_user.id,
            Expense.is_deleted == False,
            Expense.expense_date >= start_of_month,
        )
        .group_by(Expense.currency)
    )
    spend_res = await db.execute(spending_stmt)
    monthly_spending = sum(
        (
            LedgerService._convert_amount(
                LedgerService._coerce_sql_decimal(amt), exp_curr, selected_currency
            )
            for amt, exp_curr in spend_res.fetchall()
        ),
        Decimal("0"),
    )

    activities = await _fetch_user_activity_items(
        db=db,
        current_user=current_user,
        limit=limit,
        offset=0,
        preloaded_group_ids=active_group_ids,
        preloaded_groups=preloaded_groups,
        preloaded_groups_with_adjustments=groups_with_adjustments,
    )

    net_total = total_owed_to_user - total_owed_by_user
    summary = ActivitySummaryResponse(
        total_net_balance=quantize_currency(net_total, selected_currency),
        you_are_owed_total=quantize_currency(total_owed_to_user, selected_currency),
        you_owe_total=quantize_currency(total_owed_by_user, selected_currency),
        monthly_spending=quantize_currency(Decimal(str(monthly_spending)), selected_currency),
        currency=selected_currency,
        active_groups_count=len(active_groups),
        active_friends_count=len(friend_ids),
    )
    overview_payload = ActivityOverviewResponse(
        summary=summary,
        groups=group_responses,
        activities=activities,
    )
    if settings.SYNC_CACHE_TTL_SECONDS > 0:
        await shared_store.set_versioned_json(
            "sync",
            current_user.id,
            cache_ver,
            cache_subkey,
            overview_payload.model_dump_json(),
            ttl_seconds=settings.SYNC_CACHE_TTL_SECONDS,
        )
    return APIResponse(data=overview_payload)
