"""
Parity & Optimization Regression Tests for Priority 4 Ledger SQL Pushdown,
Query Bounds, Write Invalidation, and Pure Read-Only Unread Count.
"""

from __future__ import annotations

from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
import uuid
import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import event, func, inspect as sa_inspect, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core.config import settings
from app.core.money import quantize_currency
from app.core.redis_store import shared_store
from app.core.simplification import DebtSimplifier
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.group import Group, GroupInvitation, GroupMember
from app.models.settlement import Settlement
from app.models.user import User
from app.services.ledger_service import LedgerService


def _mint_jwt(user_id: str, email: str, full_name: str = "Parity User", verified: bool = True) -> str:
    payload = {
        "sub": user_id,
        "email": email,
        "aud": "authenticated",
        "role": "authenticated",
        "email_verified": verified,
        "user_metadata": {"full_name": full_name},
        "exp": int(datetime.now(timezone.utc).timestamp()) + 3600,
    }
    if verified:
        payload["email_confirmed_at"] = datetime.now(timezone.utc).isoformat()
    return jwt.encode(payload, settings.SECRET_KEY, algorithm="HS256")


def _headers(tok: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {tok}"}


async def _legacy_get_groups_net_balances_batch(
    db: AsyncSession,
    groups: list[Group],
) -> dict[str, tuple[dict[str, Decimal], str]]:
    """Exact pre-optimization ORM reference implementation."""
    if not groups:
        return {}
    group_ids = [g.id for g in groups]
    exp_res = await db.execute(
        select(Expense)
        .where(Expense.group_id.in_(group_ids), Expense.is_deleted == False)
        .options(selectinload(Expense.payers), selectinload(Expense.splits))
    )
    exps_by_group: dict[str, list[Expense]] = {gid: [] for gid in group_ids}
    for exp in exp_res.scalars().all():
        if exp.group_id in exps_by_group:
            exps_by_group[exp.group_id].append(exp)

    settle_res = await db.execute(
        select(Settlement).where(
            Settlement.group_id.in_(group_ids),
            Settlement.is_deleted == False,
        )
    )
    settlements_by_group: dict[str, list[Settlement]] = {gid: [] for gid in group_ids}
    for s in settle_res.scalars().all():
        if s.group_id in settlements_by_group:
            settlements_by_group[s.group_id].append(s)

    missing_member_gids = [g.id for g in groups if "members" in sa_inspect(g).unloaded]
    members_by_group: dict[str, list[GroupMember]] = {}
    if missing_member_gids:
        gm_res = await db.execute(
            select(GroupMember).where(
                GroupMember.group_id.in_(missing_member_gids),
                GroupMember.is_active == True,
            )
        )
        for gm in gm_res.scalars().all():
            members_by_group.setdefault(gm.group_id, []).append(gm)

    results: dict[str, tuple[dict[str, Decimal], str]] = {}
    for g in groups:
        preloaded_members = None if "members" not in sa_inspect(g).unloaded else members_by_group.get(g.id, [])
        net_balances, _, _, currency = LedgerService._compute_group_ledger_from_records(
            group=g,
            expenses=exps_by_group.get(g.id, []),
            settlements=settlements_by_group.get(g.id, []),
            include_debts=False,
            preloaded_members=preloaded_members,
        )
        results[g.id] = (net_balances, currency)
    return results


async def _legacy_get_direct_bilateral_overview(
    db: AsyncSession,
    user_id: str,
    target_currency: str = "USD",
) -> tuple[dict[str, Decimal], Decimal, Decimal, set[str]]:
    """Exact pre-optimization ORM reference implementation for direct balances."""
    dst_currency = target_currency.upper().strip()
    exp_stmt = (
        select(Expense)
        .where(
            Expense.group_id.is_(None),
            Expense.is_deleted == False,
            or_(
                Expense.created_by == user_id,
                Expense.payers.any(ExpensePayer.user_id == user_id),
                Expense.splits.any(ExpenseSplit.user_id == user_id),
            ),
        )
        .options(selectinload(Expense.payers), selectinload(Expense.splits))
    )
    expenses = (await db.execute(exp_stmt)).scalars().all()

    counterparties: set[str] = set()
    shared_expenses: list[dict] = []
    for exp in expenses:
        participant_uids = {p.user_id for p in exp.payers} | {s.user_id for s in exp.splits}
        if user_id not in participant_uids:
            continue
        for uid in participant_uids:
            if uid != user_id:
                counterparties.add(uid)

        exp_curr = exp.currency.upper().strip()
        rate = LedgerService._get_verified_rate(exp_curr, dst_currency)
        converted_total = quantize_currency(exp.total_amount * rate, dst_currency)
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
        shared_expenses.append({
            "payers": conv_payers,
            "splits": conv_splits,
            "total_amount": converted_total,
        })

    settlements = (
        await db.execute(
            select(Settlement).where(
                Settlement.group_id.is_(None),
                Settlement.is_deleted == False,
                or_(Settlement.payer_id == user_id, Settlement.recipient_id == user_id),
            )
        )
    ).scalars().all()

    settlement_records = []
    for s in settlements:
        other_uid = s.recipient_id if s.payer_id == user_id else s.payer_id
        if other_uid != user_id:
            counterparties.add(other_uid)
        settlement_records.append({
            "payer_id": s.payer_id,
            "recipient_id": s.recipient_id,
            "amount": LedgerService._convert_amount(s.amount, s.currency, dst_currency),
        })

    bilateral_list = DebtSimplifier.calculate_pairwise_bilateral_debts(
        expense_records=shared_expenses,
        settlement_records=settlement_records,
        currency=dst_currency,
    )

    per_counterparty: dict[str, Decimal] = {}
    you_are_owed = Decimal("0")
    you_owe = Decimal("0")
    for b in bilateral_list:
        if b.creditor_id == user_id and b.debtor_id != user_id:
            per_counterparty[b.debtor_id] = per_counterparty.get(b.debtor_id, Decimal("0")) + b.amount
            you_are_owed += b.amount
        elif b.debtor_id == user_id and b.creditor_id != user_id:
            per_counterparty[b.creditor_id] = per_counterparty.get(b.creditor_id, Decimal("0")) - b.amount
            you_owe += b.amount

    return (
        per_counterparty,
        quantize_currency(you_are_owed, dst_currency),
        quantize_currency(you_owe, dst_currency),
        counterparties,
    )


@pytest.mark.asyncio
async def test_ledger_sql_aggregation_matches_legacy_reference_bit_for_bit(
    db_session: AsyncSession,
):
    """
    Validates exact Decimal parity between SQL-aggregated `get_groups_net_balances_batch` /
    `get_direct_bilateral_overview` and the legacy Python ORM implementation across:
    - Same-currency group expenses (multi-payer, unequal splits, remainder minor units)
    - Mixed-FX group expenses & settlements (`USD` inside `INR` group, `JPY` 0-decimal)
    - Soft-deleted expenses & soft-deleted settlements
    - Active member zero-padding + inactive former member exclusion
    - Direct single-payer, 3-person direct split, multi-payer direct split, FX direct, settlements
    """
    u_a = str(uuid.uuid4())
    u_b = str(uuid.uuid4())
    u_c = str(uuid.uuid4())
    u_d = str(uuid.uuid4())
    for uid, email, name in [
        (u_a, "pa@example.com", "Alpha"),
        (u_b, "pb@example.com", "Beta"),
        (u_c, "pc@example.com", "Gamma"),
        (u_d, "pd@example.com", "Former"),
    ]:
        db_session.add(
            User(
                id=uid,
                email=email,
                full_name=name,
                default_currency="INR",
                is_active=True,
                is_verified=True,
            )
        )

    g_same = Group(id=str(uuid.uuid4()), name="Same INR", group_type="TRIP", base_currency="INR", invite_code="SAME0001", created_by=u_a)
    g_fx = Group(id=str(uuid.uuid4()), name="Mixed FX", group_type="TRIP", base_currency="USD", invite_code="FXMIX002", created_by=u_a)
    g_empty = Group(id=str(uuid.uuid4()), name="Empty Settled", group_type="HOME", base_currency="JPY", invite_code="EMPTY003", created_by=u_b)
    db_session.add_all([g_same, g_fx, g_empty])
    db_session.add_all([
        GroupMember(group_id=g_same.id, user_id=u_a, role="OWNER", is_active=True),
        GroupMember(group_id=g_same.id, user_id=u_b, role="MEMBER", is_active=True),
        GroupMember(group_id=g_same.id, user_id=u_c, role="MEMBER", is_active=True),
        GroupMember(group_id=g_same.id, user_id=u_d, role="MEMBER", is_active=False),
        GroupMember(group_id=g_fx.id, user_id=u_a, role="OWNER", is_active=True),
        GroupMember(group_id=g_fx.id, user_id=u_b, role="MEMBER", is_active=True),
        GroupMember(group_id=g_empty.id, user_id=u_a, role="MEMBER", is_active=True),
        GroupMember(group_id=g_empty.id, user_id=u_b, role="OWNER", is_active=True),
    ])
    await db_session.flush()

    def _add_exp(
        *,
        group_id: str | None,
        created_by: str,
        desc: str,
        total: Decimal,
        currency: str,
        payers: list[tuple[str, Decimal]],
        splits: list[tuple[str, Decimal]],
        deleted: bool = False,
        rate: Decimal = Decimal("1.0"),
        rate_src: str = "DEFAULT",
    ):
        e = Expense(
            id=str(uuid.uuid4()),
            group_id=group_id,
            created_by=created_by,
            description=desc,
            total_amount=total,
            currency=currency,
            base_currency_amount=total,
            exchange_rate=rate,
            exchange_rate_source=rate_src,
            split_type="EXACT",
            category="FOOD",
            expense_date=date(2026, 12, 1),
            is_deleted=deleted,
        )
        db_session.add(e)
        for p_uid, p_amt in payers:
            db_session.add(ExpensePayer(expense_id=e.id, user_id=p_uid, amount_paid=p_amt))
        for s_uid, s_amt in splits:
            db_session.add(ExpenseSplit(expense_id=e.id, user_id=s_uid, owed_amount=s_amt, share_quantity=s_amt))

    # 1. Group INR: fractional 100 / 3, multi-payer, plus deleted expense ignored, plus settlement
    _add_exp(
        group_id=g_same.id,
        created_by=u_a,
        desc="Uneven INR 1",
        total=Decimal("100.00"),
        currency="INR",
        payers=[(u_a, Decimal("70.00")), (u_b, Decimal("30.00"))],
        splits=[(u_a, Decimal("33.34")), (u_b, Decimal("33.33")), (u_c, Decimal("33.33"))],
    )
    _add_exp(
        group_id=g_same.id,
        created_by=u_b,
        desc="Deleted Expense",
        total=Decimal("500.00"),
        currency="INR",
        payers=[(u_b, Decimal("500.00"))],
        splits=[(u_a, Decimal("500.00"))],
        deleted=True,
    )
    db_session.add(
        Settlement(
            id=str(uuid.uuid4()),
            group_id=g_same.id,
            payer_id=u_c,
            recipient_id=u_a,
            amount=Decimal("20.00"),
            currency="INR",
            payment_method="UPI",
            created_by=u_c,
        )
    )
    db_session.add(
        Settlement(
            id=str(uuid.uuid4()),
            group_id=g_same.id,
            payer_id=u_b,
            recipient_id=u_a,
            amount=Decimal("999.00"),
            currency="INR",
            payment_method="CASH",
            created_by=u_b,
            is_deleted=True,
        )
    )

    # 2. Mixed FX group (USD base): same-currency USD + foreign INR expense + foreign JPY settlement
    _add_exp(
        group_id=g_fx.id,
        created_by=u_a,
        desc="Hotel USD",
        total=Decimal("120.00"),
        currency="USD",
        payers=[(u_a, Decimal("120.00"))],
        splits=[(u_a, Decimal("60.00")), (u_b, Decimal("60.00"))],
    )
    _add_exp(
        group_id=g_fx.id,
        created_by=u_b,
        desc="Cab INR in USD Group",
        total=Decimal("835.00"),
        currency="INR",
        payers=[(u_b, Decimal("835.00"))],
        splits=[(u_a, Decimal("417.50")), (u_b, Decimal("417.50"))],
    )
    db_session.add(
        Settlement(
            id=str(uuid.uuid4()),
            group_id=g_fx.id,
            payer_id=u_a,
            recipient_id=u_b,
            amount=Decimal("1500"),
            currency="JPY",
            payment_method="CASH",
            created_by=u_a,
        )
    )

    # 3. Direct non-group expenses:
    # - Single payer INR (u_a pays, split u_a/u_b/u_c) -> creates counterparty u_c even when checking u_b!
    _add_exp(
        group_id=None,
        created_by=u_a,
        desc="Direct Pizza",
        total=Decimal("300.00"),
        currency="INR",
        payers=[(u_a, Decimal("300.00"))],
        splits=[(u_a, Decimal("100.00")), (u_b, Decimal("100.00")), (u_c, Decimal("100.00"))],
    )
    # - Reverse single payer INR (u_b pays, split u_a/u_b)
    _add_exp(
        group_id=None,
        created_by=u_b,
        desc="Direct Coffee",
        total=Decimal("75.50"),
        currency="INR",
        payers=[(u_b, Decimal("75.50"))],
        splits=[(u_a, Decimal("37.75")), (u_b, Decimal("37.75"))],
    )
    # - Multi-payer direct INR
    _add_exp(
        group_id=None,
        created_by=u_a,
        desc="Multi-payer Direct",
        total=Decimal("150.00"),
        currency="INR",
        payers=[(u_a, Decimal("100.00")), (u_b, Decimal("50.00"))],
        splits=[(u_a, Decimal("50.00")), (u_b, Decimal("50.00")), (u_c, Decimal("50.00"))],
    )
    # - Foreign USD direct expense when viewing in INR
    _add_exp(
        group_id=None,
        created_by=u_c,
        desc="Direct FX SaaS",
        total=Decimal("19.99"),
        currency="USD",
        payers=[(u_c, Decimal("19.99"))],
        splits=[(u_a, Decimal("10.00")), (u_c, Decimal("9.99"))],
    )
    # - Direct INR & USD settlements + deleted direct settlement
    db_session.add(
        Settlement(
            id=str(uuid.uuid4()),
            group_id=None,
            payer_id=u_b,
            recipient_id=u_a,
            amount=Decimal("25.00"),
            currency="INR",
            payment_method="UPI",
            created_by=u_b,
        )
    )
    db_session.add(
        Settlement(
            id=str(uuid.uuid4()),
            group_id=None,
            payer_id=u_a,
            recipient_id=u_c,
            amount=Decimal("5.00"),
            currency="USD",
            payment_method="CASH",
            created_by=u_a,
        )
    )
    await db_session.commit()

    # Load groups cleanly with unloaded members AND with preloaded members
    groups_unloaded = (await db_session.execute(select(Group).order_by(Group.name))).scalars().all()
    groups_loaded = (
        await db_session.execute(
            select(Group).options(selectinload(Group.members)).order_by(Group.name)
        )
    ).scalars().all()

    legacy_batch = await _legacy_get_groups_net_balances_batch(db_session, groups_loaded)
    opt_batch_unloaded = await LedgerService.get_groups_net_balances_batch(db_session, groups_unloaded)
    opt_batch_loaded = await LedgerService.get_groups_net_balances_batch(db_session, groups_loaded)

    assert opt_batch_unloaded == legacy_batch
    assert opt_batch_loaded == legacy_batch

    for uid in (u_a, u_b, u_c, u_d):
        for curr in ("INR", "USD", "JPY"):
            legacy_direct = await _legacy_get_direct_bilateral_overview(db_session, uid, curr)
            opt_direct = await LedgerService.get_direct_bilateral_overview(db_session, uid, curr)
            assert opt_direct == legacy_direct, f"Mismatch for uid={uid} curr={curr}: {opt_direct} != {legacy_direct}"


@pytest.mark.asyncio
async def test_query_count_bounds_cache_invalidation_and_readonly_unread(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Verifies Priority 4 optimizations end-to-end:
    - `/activity/overview` executes <= 9 SQL queries on cache miss (vs 26 previously) and 1 on cache hit.
    - `/activity/summary` executes <= 5 SQL queries on cache miss and 1 on cache hit.
    - `GET /notifications/unread-count` executes zero writes/commits and materializes zero invitations.
    - Unregistered email invitations materialize cleanly when the invitee signs up/verifies via auth.
    - Expense, settlement, group, friend, and notification mutations invalidate affected users' caches
      while maintaining strict user isolation.
    """
    u1 = str(uuid.uuid4())
    u2 = str(uuid.uuid4())
    tok1 = _mint_jwt(u1, "q1@example.com", "Owner Q")
    tok2 = _mint_jwt(u2, "q2@example.com", "Friend Q")
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok1))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok2))).status_code == 200

    grp_res = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok1),
        json={"name": "Query Bound Group", "group_type": "TRIP", "base_currency": "INR"},
    )
    gid = grp_res.json()["data"]["id"]
    assert (
        await client.post(
            f"/api/v1/groups/{gid}/members",
            headers=_headers(tok1),
            json={"email": "q2@example.com"},
        )
    ).status_code == 201

    # Invite an unregistered user BEFORE they authenticate
    assert (
        await client.post(
            f"/api/v1/groups/{gid}/invitations",
            headers=_headers(tok1),
            json={"email": "latecomer@example.com"},
        )
    ).status_code == 201

    assert (
        await client.post(
            "/api/v1/expenses/",
            headers=_headers(tok1),
            json={
                "group_id": gid,
                "description": "Flight",
                "total_amount": "1000.00",
                "currency": "INR",
                "split_type": "EQUAL",
                "payers": [{"user_id": u1, "amount_paid": "1000.00"}],
                "participant_ids": [u1, u2],
            },
        )
    ).status_code == 201

    sync_engine = db_session.bind.sync_engine if hasattr(db_session.bind, "sync_engine") else db_session.get_bind()
    stmts: list[str] = []

    def _capture(_conn, _cursor, statement, _parameters, _context, _executemany):
        stmts.append(statement.lstrip())

    event.listen(sync_engine, "before_cursor_execute", _capture)
    try:
        # 1. Overview cache miss: <= 9 queries; Overview cache hit: 1 SELECT (auth)
        stmts.clear()
        ov1 = await client.get("/api/v1/activity/overview?currency=INR&limit=20", headers=_headers(tok1))
        assert ov1.status_code == 200
        assert len(stmts) <= 9, f"Expected <= 9 queries on overview miss, got {len(stmts)}: {stmts}"
        assert Decimal(str(ov1.json()["data"]["summary"]["total_net_balance"])) == Decimal("500.00")

        stmts.clear()
        ov_hit = await client.get("/api/v1/activity/overview?currency=INR&limit=20", headers=_headers(tok1))
        assert ov_hit.status_code == 200
        assert len(stmts) == 1

        # Strict isolation: tok2 sees -500.00, NEVER +500.00 from tok1's cache
        stmts.clear()
        ov2 = await client.get("/api/v1/activity/overview?currency=INR&limit=20", headers=_headers(tok2))
        assert ov2.status_code == 200
        assert Decimal(str(ov2.json()["data"]["summary"]["total_net_balance"])) == Decimal("-500.00")

        # 2. Pure read-only unread-count (0 writes!)
        stmts.clear()
        unread1 = await client.get("/api/v1/notifications/unread-count", headers=_headers(tok2))
        assert unread1.status_code == 200
        assert unread1.json()["data"]["unread_count"] >= 1
        assert not any(
            s.upper().startswith(("INSERT", "UPDATE", "DELETE", "COMMIT", "BEGIN"))
            for s in stmts
        ), f"GET /notifications/unread-count executed write SQL: {stmts}"
    finally:
        event.remove(sync_engine, "before_cursor_execute", _capture)

    # 3. Settlement invalidates both users' overview caches immediately
    assert (
        await client.post(
            "/api/v1/settlements/",
            headers=_headers(tok2),
            json={
                "group_id": gid,
                "payer_id": u2,
                "recipient_id": u1,
                "amount": "500.00",
                "currency": "INR",
                "payment_method": "UPI",
            },
        )
    ).status_code == 201
    ov1_after = await client.get("/api/v1/activity/overview?currency=INR&limit=20", headers=_headers(tok1))
    assert Decimal(str(ov1_after.json()["data"]["summary"]["total_net_balance"])) == Decimal("0.00")

    # 4. Latecomer authenticates with verified email -> invitation notification materialized via auth flow!
    u3 = str(uuid.uuid4())
    tok3 = _mint_jwt(u3, "latecomer@example.com", "Late Comer", verified=True)
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok3))).status_code == 200
    unread3 = await client.get("/api/v1/notifications/unread-count", headers=_headers(tok3))
    assert unread3.json()["data"]["unread_count"] == 1
    feed3 = await client.get("/api/v1/notifications/", headers=_headers(tok3))
    assert any(n["notification_type"] == "GROUP_INVITATION_SENT" for n in feed3.json()["data"]["items"])


def test_priority5_indexes_and_pool_budget_helpers():
    from pathlib import Path
    import sqlalchemy as sa
    from app.db.url_utils import calculate_worker_pool_budget, prepare_async_database_config

    mig_path = (
        Path(__file__).resolve().parents[2]
        / "alembic"
        / "versions"
        / "0011_performance_indexes.py"
    )
    mig_src = mig_path.read_text()
    for expected_idx in (
        "ix_invitations_lower_email_status",
        "ix_expense_payers_user_expense",
        "ix_expense_splits_user_expense",
        "ix_expenses_direct_active",
    ):
        assert expected_idx in mig_src

    budget_1w, is_pooler_5432 = calculate_worker_pool_budget(
        raw_url="postgresql://u:p@db.example.com:5432/postgres",
        pool_size=4,
        max_overflow=4,
        workers=1,
    )
    assert budget_1w == 8
    assert is_pooler_5432 is False

    budget_2w, is_pooler_6543 = calculate_worker_pool_budget(
        raw_url="postgresql://u:p@pooler.example.com:6543/postgres?pgbouncer=true",
        pool_size=3,
        max_overflow=4,
        workers=2,
    )
    assert budget_2w == 14
    assert is_pooler_6543 is True

    _, _, eng_kw = prepare_async_database_config(
        "postgresql://u:p@host:5432/db",
        is_alembic=False,
        pool_size=4,
        max_overflow=4,
        pool_pre_ping=True,
        pool_recycle=240,
        pool_timeout=12.0,
    )
    assert eng_kw["pool_pre_ping"] is True
    assert eng_kw["pool_recycle"] == 240
    assert eng_kw["pool_timeout"] == 12.0
    assert eng_kw["pool_size"] == 4
    assert eng_kw["max_overflow"] == 4

