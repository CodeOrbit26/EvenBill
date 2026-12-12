"""
Comprehensive Integration & Edge-Case Tests for Splitwise Historical CSV Import.

Covers:
- CSV parsing & exact summary-row exclusion (including export.csv when present)
- Name-based member identity matching across differing emails, case & whitespace
- Ambiguous member detection + manual resolution (without similar-name auto-merge)
- Missing member detection (without synthetic user creation)
- Invalid rows & <= 0.01 rounding tolerance handling
- Payment import as authoritative Settlement rows & non-fabricated HistoricalBalanceAdjustment
- Duplicate protection & idempotent replay
- Atomic rollback on partial failure & safe resume
- Full 10-point ledger reconciliation & free-tier quota exclusion
- Existing group preservation vs opt-in new group creation & RBAC enforcement
"""

from __future__ import annotations

from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.money import quantize_currency
from app.models.expense import Expense
from app.models.group import Group, GroupMember
from app.models.historical_import import (
    HistoricalBalanceAdjustment,
    HistoricalBalanceEntry,
    HistoricalImportBatch,
    HistoricalImportRow,
)
from app.models.settlement import Settlement
from app.models.user import User
from app.services.ledger_service import LedgerService
from app.services.notification_service import NotificationService
from app.services.splitwise_import_service import SplitwiseImportService


REAL_EXPORT_CSV_PATH = Path(
    "/Users/abhay/Library/Containers/net.whatsapp.WhatsApp/Data/tmp/documents/"
    "EE501F5E-DC3B-4F7E-9BF3-157A17C8673C/export.csv"
)

SAMPLE_CSV_WITH_ROUNDING_AND_AMBIGUITY = """Date,Description,Category,Cost,Currency,Sudhanshu Patel,Yash Kushwah,Abhay Gupta,somraj lodhi
2026-02-01,Wifi bill,Utilities,300.00,INR,200.00,-100.00,-100.00,0.00
2026-02-05,Auto fare,Transportation,100.00,INR,-33.33,-33.33,66.67,0.00
2026-02-10,Instamart,General,320.00,INR,-36.67,-106.67,143.34,0.00
2026-02-12,Yash Kushwah paid Sudhanshu Patel,Payment,100.00,INR,-100.00,100.00,0.00,0.00
2026-02-15,Abhay Gupta paid somraj lodhi,Payment,50.00,INR,0.00,0.00,50.00,-50.00
2026-02-15,Total balance, , ,INR,30.00,-140.00,160.00,-50.00
"""

SAMPLE_BALANCED_MINI_CSV = """Date,Description,Category,Cost,Currency,Sudhanshu Patel,Yash Kushwah,Abhay Gupta,somraj lodhi
2026-02-01,Wifi bill,Utilities,300.00,INR,200.00,-100.00,-100.00,0.00
2026-02-05,Three way snack,Food,100.00,INR,-33.33,-33.33,66.66,0.00
2026-02-10,Instamart,General,320.00,INR,-36.67,-106.67,143.34,0.00
2026-02-12,Yash Kushwah paid Sudhanshu Patel,Payment,100.00,INR,-100.00,100.00,0.00,0.00
2026-02-12,Total balance, , ,INR,30.00,-140.00,110.00,0.00
"""


def _mint_jwt(user_id: str, email: str, full_name: str = "Test User") -> str:
    payload = {
        "sub": user_id,
        "email": email,
        "aud": "authenticated",
        "role": "authenticated",
        "email_verified": True,
        "email_confirmed_at": datetime.now(timezone.utc).isoformat(),
        "user_metadata": {"full_name": full_name},
        "exp": int(datetime.now(timezone.utc).timestamp()) + 3600,
    }
    return jwt.encode(payload, settings.SECRET_KEY, algorithm="HS256")


def _auth_headers(user: User) -> dict[str, str]:
    tok = _mint_jwt(user.id, user.email, user.full_name)
    return {"Authorization": f"Bearer {tok}"}


async def _seed_user(
    db: AsyncSession,
    *,
    full_name: str,
    email: str,
) -> User:
    u = User(
        id=str(uuid.uuid4()),
        email=email,
        full_name=full_name,
        default_currency="INR",
        is_active=True,
    )
    db.add(u)
    await db.flush()
    return u


async def _seed_ghr_ka_loan_group(
    db: AsyncSession,
    *,
    group_name: str = "Ghr Ka loan!!",
) -> tuple[Group, dict[str, User]]:
    abhay = await _seed_user(
        db,
        full_name="Abhay Gupta",
        email="abhay.evenbill@example.com",
    )
    sudhanshu = await _seed_user(
        db,
        full_name="Sudhanshu Patel",
        email="sudhanshu.different@example.org",
    )
    yash = await _seed_user(
        db,
        full_name="Yash Kushwah",
        email="yash.other@example.net",
    )
    somraj = await _seed_user(
        db,
        full_name="  Somraj   Lodhi ",
        email="somraj.alt@example.in",
    )

    grp = Group(
        id=str(uuid.uuid4()),
        name=group_name,
        created_by=abhay.id,
        base_currency="INR",
        simplify_debts=True,
        invite_code="GHR12345",
        is_archived=False,
    )
    db.add(grp)
    await db.flush()

    db.add_all(
        [
            GroupMember(group_id=grp.id, user_id=abhay.id, role="OWNER", is_active=True),
            GroupMember(group_id=grp.id, user_id=sudhanshu.id, role="MEMBER", is_active=True),
            GroupMember(group_id=grp.id, user_id=yash.id, role="MEMBER", is_active=True),
            GroupMember(group_id=grp.id, user_id=somraj.id, role="MEMBER", is_active=True),
        ]
    )
    await db.commit()
    return grp, {
        "abhay": abhay,
        "sudhanshu": sudhanshu,
        "yash": yash,
        "somraj": somraj,
    }


def test_parse_mini_csv_and_rounding_tolerance():
    parsed = SplitwiseImportService.parse_csv(SAMPLE_CSV_WITH_ROUNDING_AND_AMBIGUITY)
    assert parsed.currency == "INR"
    assert parsed.summary_row_found is True
    assert parsed.expense_rows_count == 3
    assert parsed.payment_rows_count == 2
    assert parsed.reconstructed_expense_count == 2
    assert parsed.adjustment_expense_count == 1
    assert len(parsed.invalid_rows) == 0
    assert len(parsed.rounding_adjustments) == 1
    assert parsed.rounding_adjustments[0].issue_type == "ROUNDING_ADJUSTED"
    assert len(parsed.ambiguous_transactions) == 1
    assert parsed.ambiguous_transactions[0].description == "Instamart"
    # Every valid row sums strictly to 0.00 after <=0.01 normalization
    for row in parsed.valid_rows:
        assert sum(row.contributions.values(), Decimal("0.00")) == Decimal("0.00")


def test_parse_invalid_csv_rows_flagged_cleanly():
    bad_csv = """Date,Description,Category,Cost,Currency,Alice,Bob,Carol
not-a-date,Dinner,Food,90.00,INR,-30.00,-30.00,60.00
2026-03-01,Unbalanced,General,100.00,INR,-40.00,-40.00,79.90
2026-03-02,Negative cost,General,-10.00,INR,-5.00,-5.00,10.00
2026-03-03,ShortRow,General
2026-03-03,Total balance, , ,INR,0.00,0.00,0.00
"""
    parsed = SplitwiseImportService.parse_csv(bad_csv)
    assert len(parsed.valid_rows) == 0
    assert parsed.summary_row_found is True
    assert len(parsed.invalid_rows) == 4
    reasons = " | ".join(r.reason for r in parsed.invalid_rows)
    assert "Invalid date format" in reasons
    assert "rounding tolerance" in reasons
    assert "positive" in reasons
    assert "Expected 8 columns" in reasons


def test_parse_real_export_csv_when_present():
    if not REAL_EXPORT_CSV_PATH.exists():
        pytest.skip("Real export.csv not present in environment")

    csv_text = REAL_EXPORT_CSV_PATH.read_text(encoding="utf-8")
    parsed = SplitwiseImportService.parse_csv(csv_text)

    assert parsed.currency == "INR"
    assert len(parsed.invalid_rows) == 0
    assert parsed.summary_row_found is True
    assert len(parsed.valid_rows) == 134
    assert parsed.expense_rows_count == 116
    assert parsed.payment_rows_count == 18
    assert parsed.reconstructed_expense_count == 115
    assert parsed.adjustment_expense_count == 1
    assert parsed.total_expense_amount == Decimal("16968.00")
    assert parsed.total_payment_amount == Decimal("5976.77")
    assert parsed.date_start.isoformat() == "2026-01-21"
    assert parsed.date_end.isoformat() == "2026-12-12"

    expected_balances = {
        "Sudhanshu Patel": Decimal("1132.33"),
        "Yash Kushwah": Decimal("-539.51"),
        "Abhay Gupta": Decimal("30.68"),
        "somraj lodhi": Decimal("-623.50"),
    }
    assert parsed.computed_csv_balances == expected_balances
    assert parsed.summary_row_balances == expected_balances
    assert len(parsed.ambiguous_transactions) == 1
    assert parsed.ambiguous_transactions[0].line_number == 61
    assert parsed.ambiguous_transactions[0].description == "Instamart"


@pytest.mark.asyncio
async def test_name_matching_different_emails_case_whitespace_and_no_synthetic_users(
    client: AsyncClient,
    db_session: AsyncSession,
):
    grp, users = await _seed_ghr_ka_loan_group(db_session)
    user_count_before = (await db_session.execute(select(func.count(User.id)))).scalar_one()

    res = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=_auth_headers(users["abhay"]),
        json={
            "csv_content": SAMPLE_BALANCED_MINI_CSV,
            "group_id": grp.id,
        },
    )
    assert res.status_code == 200
    data = res.json()["data"]
    assert data["can_import"] is True
    assert data["target_group"]["mode"] == "EXISTING_GROUP"
    assert data["target_group"]["group_id"] == grp.id

    mappings = {m["csv_name"]: m for m in data["member_mappings"]}
    assert mappings["Sudhanshu Patel"]["target_user_id"] == users["sudhanshu"].id
    assert mappings["Sudhanshu Patel"]["matched_via_different_email"] is True
    assert mappings["Yash Kushwah"]["target_user_id"] == users["yash"].id
    assert mappings["Abhay Gupta"]["target_user_id"] == users["abhay"].id
    # Case-insensitive & normalized extra whitespace match for somraj lodhi -> "  Somraj   Lodhi "
    assert mappings["somraj lodhi"]["target_user_id"] == users["somraj"].id
    assert mappings["somraj lodhi"]["status"] == "MATCHED"

    user_count_after = (await db_session.execute(select(func.count(User.id)))).scalar_one()
    assert user_count_after == user_count_before


@pytest.mark.asyncio
async def test_ambiguous_missing_and_no_similar_name_automerge(
    client: AsyncClient,
    db_session: AsyncSession,
):
    abhay = await _seed_user(db_session, full_name="Abhay Gupta", email="abhay@example.com")
    # Two users named "Yash Kushwah" plus a lookalike "Yash Kumar" that must NEVER auto-merge
    yash_1 = await _seed_user(db_session, full_name="Yash Kushwah", email="yash1@example.com")
    yash_2 = await _seed_user(db_session, full_name="Yash Kushwah", email="yash2@example.com")
    sudhanshu = await _seed_user(db_session, full_name="Sudhanshu Patel", email="sud@example.com")
    somraj_lookalike = await _seed_user(db_session, full_name="Somraj Verma", email="verma@example.com")

    grp = Group(
        id=str(uuid.uuid4()),
        name="Ambiguous Team",
        created_by=abhay.id,
        base_currency="INR",
        invite_code="AMB12345",
    )
    db_session.add(grp)
    await db_session.flush()
    db_session.add_all(
        [
            GroupMember(group_id=grp.id, user_id=abhay.id, role="OWNER", is_active=True),
            GroupMember(group_id=grp.id, user_id=yash_1.id, role="MEMBER", is_active=True),
            GroupMember(group_id=grp.id, user_id=yash_2.id, role="MEMBER", is_active=True),
            GroupMember(group_id=grp.id, user_id=sudhanshu.id, role="MEMBER", is_active=True),
            GroupMember(group_id=grp.id, user_id=somraj_lookalike.id, role="MEMBER", is_active=True),
        ]
    )
    await db_session.commit()
    abhay_headers = _auth_headers(abhay)
    group_id = grp.id
    yash_1_id = yash_1.id

    # 1. Ambiguous Yash Kushwah & Missing somraj lodhi (not auto-merged with Somraj Verma)
    prev_res = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=abhay_headers,
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": group_id},
    )
    assert prev_res.status_code == 200
    pdata = prev_res.json()["data"]
    assert pdata["can_import"] is False
    mappings = {m["csv_name"]: m for m in pdata["member_mappings"]}
    assert mappings["Yash Kushwah"]["status"] == "AMBIGUOUS"
    assert len(mappings["Yash Kushwah"]["candidates"]) == 2
    assert mappings["somraj lodhi"]["status"] == "MISSING"

    # Attempting execute must fail cleanly without creating synthetic users
    exec_fail = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=abhay_headers,
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": group_id},
    )
    assert exec_fail.status_code == 422

    # 2. Add real Somraj Lodhi and provide manual mapping ONLY for ambiguous Yash Kushwah
    somraj_real = await _seed_user(db_session, full_name="Somraj Lodhi", email="somraj@example.com")
    db_session.add(GroupMember(group_id=group_id, user_id=somraj_real.id, role="MEMBER", is_active=True))
    await db_session.commit()

    prev_resolved = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=abhay_headers,
        json={
            "csv_content": SAMPLE_BALANCED_MINI_CSV,
            "group_id": group_id,
            "manual_member_mappings": {"Yash Kushwah": yash_1_id},
        },
    )
    assert prev_resolved.status_code == 200
    assert prev_resolved.json()["data"]["can_import"] is True


@pytest.mark.asyncio
async def test_full_real_export_import_reconciliation_and_dashboard_parity(
    client: AsyncClient,
    db_session: AsyncSession,
):
    if not REAL_EXPORT_CSV_PATH.exists():
        pytest.skip("Real export.csv not present in environment")

    csv_text = REAL_EXPORT_CSV_PATH.read_text(encoding="utf-8")
    # Default FREE tier (no subscription row) proves historical import is exempt from daily 3-expense quota
    grp, users = await _seed_ghr_ka_loan_group(db_session)
    headers = _auth_headers(users["abhay"])

    # 1. Preview using group name matching existing Ghr Ka loan!!
    preview_res = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=headers,
        json={"csv_content": csv_text, "group_name": "Ghr Ka loan!!", "file_name": "export.csv"},
    )
    assert preview_res.status_code == 200
    preview = preview_res.json()["data"]
    assert preview["can_import"] is True
    assert preview["target_group"]["mode"] == "EXISTING_GROUP"
    assert preview["target_group"]["group_id"] == grp.id
    assert preview["total_transaction_rows"] == 134
    assert preview["expense_rows_count"] == 116
    assert preview["payment_rows_count"] == 18
    assert preview["reconstructed_expense_count"] == 115
    assert preview["adjustment_expense_count"] == 1
    assert Decimal(str(preview["total_expense_amount"])) == Decimal("16968.00")
    assert Decimal(str(preview["total_payment_amount"])) == Decimal("5976.77")
    assert preview["summary_row_found"] is True
    assert preview["summary_row_excluded"] is True
    assert len(preview["invalid_rows"]) == 0

    # 2. Execute atomic import
    exec_res = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=headers,
        json={"csv_content": csv_text, "group_name": "Ghr Ka loan!!", "file_name": "export.csv"},
    )
    assert exec_res.status_code == 201
    ex = exec_res.json()["data"]
    assert ex["idempotent_replay"] is False
    assert ex["created_new_group"] is False
    assert ex["group_id"] == grp.id
    assert ex["imported_expense_count"] == 115
    assert ex["imported_adjustment_count"] == 1
    assert ex["imported_settlement_count"] == 18
    assert ex["skipped_duplicate_count"] == 0
    assert ex["total_expense_records_represented"] == 116
    assert ex["total_payment_records_represented"] == 18
    assert ex["reconciliation_passed"] is True
    assert all(ex["reconciliation_checks"]["checks"].values())

    # 3. Verify database state directly
    exp_cnt = (
        await db_session.execute(select(func.count(Expense.id)).where(Expense.group_id == grp.id))
    ).scalar_one()
    stl_cnt = (
        await db_session.execute(select(func.count(Settlement.id)).where(Settlement.group_id == grp.id))
    ).scalar_one()
    adj_cnt = (
        await db_session.execute(
            select(func.count(HistoricalBalanceAdjustment.id)).where(
                HistoricalBalanceAdjustment.group_id == grp.id
            )
        )
    ).scalar_one()
    row_cnt = (
        await db_session.execute(
            select(func.count(HistoricalImportRow.id)).where(HistoricalImportRow.group_id == grp.id)
        )
    ).scalar_one()
    assert exp_cnt == 115
    assert stl_cnt == 18
    assert adj_cnt == 1
    assert row_cnt == 134

    # Check summary row was NEVER stored as an Expense
    summary_exp = (
        await db_session.execute(
            select(Expense).where(Expense.group_id == grp.id, Expense.description == "Total balance")
        )
    ).scalar_one_or_none()
    assert summary_exp is None

    # Verify Line 61 Instamart preserved as non-fabricated HistoricalBalanceAdjustment
    adj = (
        await db_session.execute(
            select(HistoricalBalanceAdjustment).where(HistoricalBalanceAdjustment.group_id == grp.id)
        )
    ).scalar_one()
    assert adj.description == "Instamart"
    assert quantize_currency(adj.original_amount, "INR") == Decimal("320.00")
    entries = (
        await db_session.execute(
            select(HistoricalBalanceEntry).where(HistoricalBalanceEntry.adjustment_id == adj.id)
        )
    ).scalars().all()
    entry_by_uid = {e.user_id: quantize_currency(e.net_amount, "INR") for e in entries}
    assert entry_by_uid[users["sudhanshu"].id] == Decimal("-36.67")
    assert entry_by_uid[users["yash"].id] == Decimal("-106.67")
    assert entry_by_uid[users["abhay"].id] == Decimal("143.34")

    # 4. Verify authoritative ledger balances & Group Dashboard endpoint match to the paisa
    net_balances, _, _, curr = await LedgerService.get_group_balances(db_session, grp.id)
    assert curr == "INR"
    assert quantize_currency(net_balances[users["sudhanshu"].id], "INR") == Decimal("1132.33")
    assert quantize_currency(net_balances[users["yash"].id], "INR") == Decimal("-539.51")
    assert quantize_currency(net_balances[users["abhay"].id], "INR") == Decimal("30.68")
    assert quantize_currency(net_balances[users["somraj"].id], "INR") == Decimal("-623.50")

    dash_res = await client.get(f"/api/v1/groups/{grp.id}/dashboard?expense_limit=20", headers=headers)
    assert dash_res.status_code == 200
    dash = dash_res.json()["data"]
    assert dash["detail"]["expense_count"] == 116
    assert Decimal(str(dash["detail"]["total_expenses_amount"])) == Decimal("16968.00")
    assert len(dash["settlements"]) == 18
    assert len(dash["historical_adjustments"]) == 1
    assert dash["settlement_count"] == 18
    dash_net_by_uid = {
        nb["user_id"]: Decimal(str(nb["net_balance"])) for nb in dash["detail"]["net_balances"]
    }
    assert dash_net_by_uid[users["sudhanshu"].id] == Decimal("1132.33")
    assert dash_net_by_uid[users["yash"].id] == Decimal("-539.51")
    assert dash_net_by_uid[users["abhay"].id] == Decimal("30.68")
    assert dash_net_by_uid[users["somraj"].id] == Decimal("-623.50")

    # Verify Activity Overview & Import History audit endpoints agree completely
    ov_res = await client.get("/api/v1/activity/overview", headers=headers)
    assert ov_res.status_code == 200
    ov = ov_res.json()["data"]
    assert Decimal(str(ov["summary"]["total_net_balance"])) == Decimal("30.68")

    hist_res = await client.get(f"/api/v1/groups/imports/group/{grp.id}", headers=headers)
    assert hist_res.status_code == 200
    batches = hist_res.json()["data"]
    assert len(batches) == 1
    assert batches[0]["status"] == "COMPLETED"
    assert batches[0]["expense_rows_count"] == 116
    assert batches[0]["payment_rows_count"] == 18

    # 5. Idempotent replay MUST NOT duplicate any transactions
    replay_res = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=headers,
        json={"csv_content": csv_text, "group_id": grp.id, "file_name": "export.csv"},
    )
    assert replay_res.status_code == 201
    rep = replay_res.json()["data"]
    assert rep["idempotent_replay"] is True
    assert rep["imported_expense_count"] == 0
    assert rep["imported_adjustment_count"] == 0
    assert rep["imported_settlement_count"] == 0
    assert rep["skipped_duplicate_count"] == 134

    exp_cnt_after = (
        await db_session.execute(select(func.count(Expense.id)).where(Expense.group_id == grp.id))
    ).scalar_one()
    stl_cnt_after = (
        await db_session.execute(select(func.count(Settlement.id)).where(Settlement.group_id == grp.id))
    ).scalar_one()
    assert exp_cnt_after == 115
    assert stl_cnt_after == 18


@pytest.mark.asyncio
async def test_atomic_rollback_on_partial_failure_and_safe_resume(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch: pytest.MonkeyPatch,
):
    grp, users = await _seed_ghr_ka_loan_group(db_session)
    group_id = grp.id
    user_ids = {k: u.id for k, u in users.items()}
    headers = _auth_headers(users["abhay"])

    async def boom(*args, **kwargs):
        raise RuntimeError("Simulated midpoint commit failure")

    # 1. Failure inside transaction must roll back EVERYTHING (0 batches, 0 expenses, 0 settlements, 0 adjustments)
    monkeypatch.setattr(NotificationService, "notify_historical_import_completed", boom)
    fail_res = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=headers,
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": group_id},
    )
    assert fail_res.status_code == 500

    assert (await db_session.execute(select(func.count(HistoricalImportBatch.id)))).scalar_one() == 0
    assert (await db_session.execute(select(func.count(Expense.id)))).scalar_one() == 0
    assert (await db_session.execute(select(func.count(Settlement.id)))).scalar_one() == 0
    assert (await db_session.execute(select(func.count(HistoricalBalanceAdjustment.id)))).scalar_one() == 0

    # 2. Retry succeeds cleanly after transient failure clears
    monkeypatch.undo()
    ok_res = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=headers,
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": group_id},
    )
    assert ok_res.status_code == 201
    ex = ok_res.json()["data"]
    assert ex["reconciliation_passed"] is True
    assert ex["imported_expense_count"] == 2
    assert ex["imported_adjustment_count"] == 1
    assert ex["imported_settlement_count"] == 1

    # 3. Partial overlap / resume: append one new expense to the already-imported CSV
    extended_csv = SAMPLE_BALANCED_MINI_CSV.replace(
        "2026-02-12,Total balance, , ,INR,30.00,-140.00,110.00,0.00",
        "2026-02-20,Snacks,Food,80.00,INR,-20.00,-20.00,60.00,-20.00\n"
        "2026-02-20,Total balance, , ,INR,10.00,-160.00,170.00,-20.00",
    )
    preview_delta = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=headers,
        json={"csv_content": extended_csv, "group_id": group_id},
    )
    assert preview_delta.status_code == 200
    pdata = preview_delta.json()["data"]
    assert pdata["already_imported_count"] == 4
    assert pdata["new_rows_to_import_count"] == 1

    exec_delta = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=headers,
        json={"csv_content": extended_csv, "group_id": group_id},
    )
    assert exec_delta.status_code == 201
    ddata = exec_delta.json()["data"]
    assert ddata["imported_expense_count"] == 1
    assert ddata["skipped_duplicate_count"] == 4
    assert ddata["reconciliation_passed"] is True

    post_bals, _, _, _ = await LedgerService.get_group_balances(db_session, group_id)
    assert quantize_currency(post_bals[user_ids["sudhanshu"]], "INR") == Decimal("10.00")
    assert quantize_currency(post_bals[user_ids["yash"]], "INR") == Decimal("-160.00")
    assert quantize_currency(post_bals[user_ids["abhay"]], "INR") == Decimal("170.00")
    assert quantize_currency(post_bals[user_ids["somraj"]], "INR") == Decimal("-20.00")


@pytest.mark.asyncio
async def test_import_rbac_and_opt_in_group_creation(
    client: AsyncClient,
    db_session: AsyncSession,
):
    grp, users = await _seed_ghr_ka_loan_group(db_session)
    outsider = await _seed_user(db_session, full_name="Outsider User", email="out@example.com")

    # Non-member cannot preview or execute
    outsider_res = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=_auth_headers(outsider),
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": grp.id},
    )
    assert outsider_res.status_code == 403

    # Ordinary MEMBER (not OWNER/ADMIN) cannot import into existing group
    member_prev = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=_auth_headers(users["sudhanshu"]),
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": grp.id},
    )
    assert member_prev.status_code == 200
    assert member_prev.json()["data"]["can_import"] is False
    assert any("owners or admins" in err.lower() for err in member_prev.json()["data"]["validation_errors"])

    # Suspended user cannot preview or execute
    users["abhay"].suspended_at = datetime.now(timezone.utc)
    await db_session.commit()
    suspended_res = await client.post(
        "/api/v1/groups/imports/splitwise/preview",
        headers=_auth_headers(users["abhay"]),
        json={"csv_content": SAMPLE_BALANCED_MINI_CSV, "group_id": grp.id},
    )
    assert suspended_res.status_code == 403
    users["abhay"].suspended_at = None
    await db_session.commit()

    # Opt-in creation for a brand new group name when connected users exist
    new_grp_res = await client.post(
        "/api/v1/groups/imports/splitwise/execute",
        headers=_auth_headers(users["abhay"]),
        json={
            "csv_content": SAMPLE_BALANCED_MINI_CSV,
            "group_name": "Splitwise Archive 2026",
            "create_group_if_missing": True,
        },
    )
    assert new_grp_res.status_code == 201
    created = new_grp_res.json()["data"]
    assert created["created_new_group"] is True
    assert created["group_id"] != grp.id
    assert created["reconciliation_passed"] is True
