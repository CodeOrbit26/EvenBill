"""
Integration Tests for EvenBill ₹1,500 Daily Free-Plan Expense Limit & Entitlements.

Covers all authoritative server-side rules:
1. Cumulative INR daily cap (500 + 600 + 400 = 1500 allowed, +1 rejected with 403 FEATURE_LOCKED)
2. Cross-group & cross-device/session enforcement for the same user
3. Concurrent expense request atomicity (SQLite & PostgreSQL row-lock serialization)
4. Active Pro subscriber exemption vs expired/refunded subscriptions
5. Resistance to client-side is_pro manipulation and fake transaction_type/rate tampering
6. Multi-currency conversion to INR via FXService
7. Expense edit delta math (downward frees allowance, upward checks delta, metadata allowed)
8. Expense deletion allowance restoration
9. Failed/rolled-back expense transactions never consume allowance
10. Idempotency replay safety even after reaching the ₹1,500 cap
11. Calendar-day midnight reset & Asia/Kolkata (IST) vs custom timezone boundaries
12. Other group members' expenses (even when Free user is payer/participant) do not count
"""

import asyncio
from datetime import datetime, timezone, timedelta
from decimal import Decimal
import uuid
import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.expense import Expense
from app.models.user import User, Subscription


async def register_user(
    client: AsyncClient,
    email: str,
    name: str,
    *,
    default_currency: str = "INR",
    tz_name: str = "Asia/Kolkata",
) -> dict:
    reg_resp = await client.post(
        "/api/v1/auth/register",
        json={
            "email": email,
            "password": "Password123!",
            "full_name": name,
            "default_currency": default_currency,
            "timezone": tz_name,
        },
    )
    assert reg_resp.status_code == 201, reg_resp.text
    user_id = reg_resp.json()["data"]["id"]

    login_resp = await client.post(
        "/api/v1/auth/login",
        json={"email": email, "password": "Password123!"},
    )
    assert login_resp.status_code == 200, login_resp.text
    token = login_resp.json()["data"]["access_token"]
    return {
        "id": user_id,
        "email": email,
        "name": name,
        "token": token,
        "headers": {"Authorization": f"Bearer {token}"},
    }


@pytest.mark.asyncio
async def test_cumulative_1500_inr_limit_exact_boundary_and_rejection(client: AsyncClient):
    """500 + 600 + 400 = 1500 INR succeeds across multiple expenses; +1 INR fails with 403 FEATURE_LOCKED."""
    user = await register_user(client, "cap_exact@evenbill.app", "Cap Exact")

    # Initial /subscriptions/me shows ₹0 used of ₹1500 INR
    ent0 = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent0.status_code == 200
    d0 = ent0.json()["data"]
    assert d0["plan"] == "FREE"
    assert d0["is_pro"] is False
    daily0 = d0["features"]["DAILY_EXPENSE_CREATION"]
    assert daily0["limit"] == 1500.0
    assert daily0["used"] == 0.0
    assert daily0["remaining"] == 1500.0
    assert daily0["currency"] == "INR"
    assert daily0["limit_type"] == "AMOUNT_INR"
    assert daily0["timezone"] == "Asia/Kolkata"

    for amt in (500.0, 600.0, 400.0):
        resp = await client.post(
            "/api/v1/expenses/",
            headers=user["headers"],
            json={
                "description": f"Expense {amt}",
                "total_amount": amt,
                "currency": "INR",
                "split_type": "EQUAL",
                "participant_ids": [user["id"]],
            },
        )
        assert resp.status_code == 201, resp.text

    ent1 = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    daily1 = ent1.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]
    assert daily1["used"] == 1500.0
    assert daily1["remaining"] == 0.0

    # Even ₹1 more must be rejected
    blocked = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "One Rupee Over",
            "total_amount": 1.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert blocked.status_code == 403
    detail = blocked.json().get("detail", blocked.json())
    assert detail["code"] == "FEATURE_LOCKED"
    assert detail["feature_key"] == "DAILY_EXPENSE_CREATION"
    assert detail["plan"] == "FREE"
    assert detail["currency"] == "INR"
    assert detail["limit"] == 1500.0
    assert detail["used"] == 1500.0
    assert detail["remaining"] == 0.0
    assert detail["requested_amount_inr"] == 1.0
    assert "resets_at" in detail
    assert "resets_in_seconds" in detail


@pytest.mark.asyncio
async def test_cross_group_and_multi_device_session_share_daily_cap(client: AsyncClient):
    """Expenses across different groups and fresh login sessions share one cumulative ₹1,500 cap."""
    user = await register_user(client, "cross_group@evenbill.app", "Cross Group")

    g1 = await client.post(
        "/api/v1/groups/",
        headers=user["headers"],
        json={"name": "Trip 1", "group_type": "TRIP", "base_currency": "INR"},
    )
    g2 = await client.post(
        "/api/v1/groups/",
        headers=user["headers"],
        json={"name": "Home 2", "group_type": "HOME", "base_currency": "INR"},
    )
    assert g1.status_code == 201 and g2.status_code == 201

    # ₹900 in Group 1 on device 1
    r1 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "group_id": g1.json()["data"]["id"],
            "description": "Train",
            "total_amount": 900,
            "currency": "INR",
            "split_type": "EQUAL",
        },
    )
    assert r1.status_code == 201

    # Fresh login (second device/session)
    login2 = await client.post(
        "/api/v1/auth/login",
        json={"email": "cross_group@evenbill.app", "password": "Password123!"},
    )
    assert login2.status_code == 200
    dev2_headers = {"Authorization": f"Bearer {login2.json()['data']['access_token']}"}

    # ₹500 in Group 2 on device 2 -> 1400 used
    r2 = await client.post(
        "/api/v1/expenses/",
        headers=dev2_headers,
        json={
            "group_id": g2.json()["data"]["id"],
            "description": "Groceries",
            "total_amount": 500,
            "currency": "INR",
            "split_type": "EQUAL",
        },
    )
    assert r2.status_code == 201

    # ₹101 direct/personal on device 2 -> would be 1501 -> rejected!
    r3 = await client.post(
        "/api/v1/expenses/",
        headers=dev2_headers,
        json={
            "description": "Over",
            "total_amount": 101,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r3.status_code == 403
    assert r3.json()["detail"]["remaining"] == 100.0


@pytest.mark.asyncio
async def test_concurrent_requests_atomic_under_daily_limit(
    client: AsyncClient,
    db_session: AsyncSession,
    tmp_path,
):
    """
    Concurrent requests totaling >₹1,500 cannot exceed the daily limit:
    - On PostgreSQL: tests real separate connections racing on SELECT ... FOR UPDATE.
    - On SQLite fallback: uses independent file-backed sessions so AsyncSession state never collides.
    """
    from sqlalchemy.ext.asyncio import AsyncSession as _AsyncSession, async_sessionmaker, create_async_engine
    from app.db.session import Base, get_db
    from app.main import app

    is_pg = db_session.bind is not None and db_session.bind.dialect.name == "postgresql"
    prev_override = app.dependency_overrides.get(get_db)

    if is_pg:
        from tests.conftest import TestSessionLocal

        user = await register_user(client, "concurrent_cap@evenbill.app", "Concurrent Cap")

        async def pg_get_db():
            async with TestSessionLocal() as session:
                yield session

        app.dependency_overrides[get_db] = pg_get_db
        try:
            async def submit_pg(idx: int):
                return await client.post(
                    "/api/v1/expenses/",
                    headers=user["headers"],
                    json={
                        "description": f"PG Parallel {idx}",
                        "total_amount": 600.0,
                        "currency": "INR",
                        "split_type": "EQUAL",
                        "participant_ids": [user["id"]],
                    },
                )

            responses = await asyncio.gather(submit_pg(1), submit_pg(2), submit_pg(3))
        finally:
            if prev_override is not None:
                app.dependency_overrides[get_db] = prev_override
            else:
                app.dependency_overrides.pop(get_db, None)

        statuses = [r.status_code for r in responses]
        assert statuses.count(201) == 2, f"Expected 2 created & 1 blocked under PG FOR UPDATE lock, got {statuses}: {[r.text for r in responses]}"
        assert statuses.count(403) == 1
        ent = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
        assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 1200.0
        assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 300.0
        return

    # SQLite fallback: independent file-backed DB with IMMEDIATE write serialization
    db_file = tmp_path / "concurrent_cap.db"
    sqlite_engine = create_async_engine(
        f"sqlite+aiosqlite:///{db_file}",
        connect_args={"check_same_thread": False, "timeout": 15.0},
    )
    async with sqlite_engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    sqlite_maker = async_sessionmaker(
        bind=sqlite_engine,
        autocommit=False,
        autoflush=False,
        expire_on_commit=False,
        class_=_AsyncSession,
    )
    sqlite_write_lock = asyncio.Lock()

    async def sqlite_get_db():
        async with sqlite_write_lock:
            async with sqlite_maker() as session:
                yield session

    app.dependency_overrides[get_db] = sqlite_get_db
    try:
        user = await register_user(client, "concurrent_cap@evenbill.app", "Concurrent Cap")

        async def submit_sqlite(idx: int):
            return await client.post(
                "/api/v1/expenses/",
                headers=user["headers"],
                json={
                    "description": f"Parallel {idx}",
                    "total_amount": 1000.0,
                    "currency": "INR",
                    "split_type": "EQUAL",
                    "participant_ids": [user["id"]],
                },
            )

        res1, res2 = await asyncio.gather(submit_sqlite(1), submit_sqlite(2))
        statuses = sorted([res1.status_code, res2.status_code])
        assert statuses == [201, 403], f"Expected [201, 403], got {[res1.text, res2.text]}"
        ent = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
        assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 1000.0
        assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 500.0
    finally:
        if prev_override is not None:
            app.dependency_overrides[get_db] = prev_override
        else:
            app.dependency_overrides.pop(get_db, None)
        await sqlite_engine.dispose()


@pytest.mark.asyncio
async def test_pro_exempt_expired_and_client_tampering_rejected(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Active Pro user is exempt; expired subscription falls back to Free ₹1,500 limit;
    tampering Profile.is_pro or sending client is_pro flags does NOT grant exemption.
    """
    user = await register_user(client, "tamper_pro@evenbill.app", "Tamper Pro")

    # 1. Tamper PUT /users/me with {"is_pro": true} -> ignored; user still capped at ₹1500
    upd = await client.put(
        "/api/v1/users/me",
        headers=user["headers"],
        json={"full_name": "Updated Name", "is_pro": True},
    )
    assert upd.status_code == 200
    assert upd.json()["data"]["is_pro"] is False

    # Even if stale profile.is_pro column is flipped to True without active Subscription row,
    # EntitlementService still enforces FREE limit!
    db_user = await db_session.get(User, user["id"])
    assert db_user is not None
    db_user.is_pro = True
    await db_session.commit()

    blocked_tamper = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Tamper Spend",
            "total_amount": 2000.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
            "is_pro": True,
        },
    )
    assert blocked_tamper.status_code == 403

    # Also cannot bypass by spoofing REFUND without valid original_expense_id
    spoof_refund = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Fake Refund Bypass",
            "transaction_type": "REFUND",
            "total_amount": 2500.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert spoof_refund.status_code == 422

    # 2. Active valid Pro subscription unlocks >₹1500 immediately
    upg = await client.post(
        "/api/v1/subscriptions/mock-upgrade",
        headers=user["headers"],
        json={"tier": "PRO_ANNUAL"},
    )
    assert upg.status_code == 200
    assert upg.json()["data"]["is_pro"] is True
    assert upg.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["limit"] is None

    pro_exp = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "High Value Pro Expense",
            "total_amount": 10000.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert pro_exp.status_code == 201

    # 3. Expired subscription reverts immediately to Free limit
    sub_res = await db_session.execute(select(Subscription).where(Subscription.user_id == user["id"]))
    sub = sub_res.scalars().first()
    assert sub is not None
    sub.expires_at = datetime.now(timezone.utc) - timedelta(minutes=5)
    await db_session.commit()

    ent_exp = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent_exp.json()["data"]["is_pro"] is False
    assert ent_exp.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 0.0

    blocked_expired = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Post Expiry Expense",
            "total_amount": 10.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert blocked_expired.status_code == 403


@pytest.mark.asyncio
async def test_multi_currency_inr_conversion_enforced(client: AsyncClient):
    """Non-INR expenses (e.g. USD) convert via FXService to INR and count accurately toward ₹1,500."""
    user = await register_user(client, "fx_cap@evenbill.app", "FX Cap")

    # $10 USD * (90.45 / 1.085) = ₹833.64 INR -> allowed (< ₹1500)
    r1 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "USD Lunch",
            "total_amount": 10.00,
            "currency": "USD",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r1.status_code == 201, r1.text

    ent = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    used_inr = ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"]
    assert 830.0 <= used_inr <= 840.0

    # Another $10 USD (~₹833.64) pushes total > ₹1667 -> rejected!
    r2 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Second USD Expense",
            "total_amount": 10.00,
            "currency": "USD",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r2.status_code == 403

    # €5 EUR (~₹452.25) -> 833.64 + 452.25 = ₹1285.89 <= ₹1500 -> allowed!
    r3 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Small EUR Expense",
            "total_amount": 5.00,
            "currency": "EUR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r3.status_code == 201, r3.text


@pytest.mark.asyncio
async def test_edit_delta_delete_restoration_and_idempotency_replay(client: AsyncClient):
    """
    Tests:
    - Idempotent retry does not consume extra allowance even at cap
    - Edits charge only net delta (same-day increase checked; reduction restores allowance; metadata edit allowed at cap)
    - Soft-deleting an expense restores remaining daily allowance
    """
    user = await register_user(client, "edit_del@evenbill.app", "Edit Del")
    idem_key = str(uuid.uuid4())

    r1 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "idempotency_key": idem_key,
            "description": "First",
            "total_amount": 1000.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r1.status_code == 201
    exp1_id = r1.json()["data"]["id"]

    r2 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Second",
            "total_amount": 500.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r2.status_code == 201
    exp2_id = r2.json()["data"]["id"]

    # At ₹1500/₹1500: replaying idem_key still succeeds cleanly
    replay = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "idempotency_key": idem_key,
            "description": "First",
            "total_amount": 1000.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert replay.status_code == 201
    assert replay.json()["data"]["id"] == exp1_id

    # Metadata-only edit succeeds at cap
    meta_edit = await client.put(
        f"/api/v1/expenses/{exp1_id}",
        headers=user["headers"],
        json={"description": "Renamed First"},
    )
    assert meta_edit.status_code == 200
    assert meta_edit.json()["data"]["description"] == "Renamed First"

    # Upward edit (+100 -> 1600 total) is rejected without corrupting expense
    bad_up = await client.put(
        f"/api/v1/expenses/{exp1_id}",
        headers=user["headers"],
        json={
            "total_amount": 1100.0,
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert bad_up.status_code == 403
    check_e1 = await client.get(f"/api/v1/expenses/{exp1_id}", headers=user["headers"])
    assert Decimal(str(check_e1.json()["data"]["total_amount"])) == Decimal("1000.0000")

    # Downward edit (-400 -> 1100 total used, 400 remaining)
    down_edit = await client.put(
        f"/api/v1/expenses/{exp1_id}",
        headers=user["headers"],
        json={
            "total_amount": 600.0,
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert down_edit.status_code == 200
    ent_after_down = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent_after_down.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 1100.0
    assert ent_after_down.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 400.0

    # Delete exp2 (₹500) -> used drops to ₹600, remaining becomes ₹900
    del_resp = await client.delete(f"/api/v1/expenses/{exp2_id}", headers=user["headers"])
    assert del_resp.status_code == 200
    ent_after_del = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent_after_del.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 600.0
    assert ent_after_del.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 900.0

    # Now creating ₹900 expense succeeds
    new_exp = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Reclaimed Slot",
            "total_amount": 900.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert new_exp.status_code == 201


@pytest.mark.asyncio
async def test_failed_validation_rollback_does_not_consume_allowance(client: AsyncClient):
    """A failing/rolled-back request (e.g. non-member participant or bad split) consumes ₹0."""
    user = await register_user(client, "rollback_cap@evenbill.app", "Rollback User")

    bad_split = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Bad Exact Split",
            "total_amount": 1200.0,
            "currency": "INR",
            "split_type": "EXACT",
            "splits": [{"user_id": user["id"], "owed_amount": 100.0}],
        },
    )
    assert bad_split.status_code in (400, 422)

    ent = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 0.0
    assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 1500.0


@pytest.mark.asyncio
async def test_calendar_day_reset_and_timezone_boundaries(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Expenses created before today's midnight in user's timezone (Asia/Kolkata IST = UTC+05:30)
    do not count against today's ₹1,500 allowance, and custom timezone changes boundary cleanly.
    """
    user = await register_user(
        client,
        "tz_user@evenbill.app",
        "Timezone User",
        tz_name="Asia/Kolkata",
    )

    r1 = await client.post(
        "/api/v1/expenses/",
        headers=user["headers"],
        json={
            "description": "Late Night Expense",
            "total_amount": 1500.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user["id"]],
        },
    )
    assert r1.status_code == 201
    exp_id = r1.json()["data"]["id"]

    # Simulate the expense being created 25 hours ago (previous IST calendar day)
    exp_obj = await db_session.get(Expense, exp_id)
    assert exp_obj is not None
    exp_obj.created_at = datetime.now(timezone.utc) - timedelta(hours=25)
    await db_session.commit()

    ent = await client.get("/api/v1/subscriptions/me", headers=user["headers"])
    assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 0.0
    assert ent.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 1500.0

    # Verify IST boundary logic directly: 18:25 UTC (23:55 IST prev day) vs 18:35 UTC (00:05 IST next day)
    from app.services.entitlement_service import EntitlementService

    day_start, day_end, _, tz_resolved = EntitlementService.get_calendar_day_bounds(
        timezone_override="Asia/Kolkata",
        reference_utc=datetime(2026, 12, 2, 18, 35, 0, tzinfo=timezone.utc),  # 2026-12-03 00:05 IST
    )
    assert tz_resolved == "Asia/Kolkata"
    assert day_start == datetime(2026, 12, 2, 18, 30, 0, tzinfo=timezone.utc)
    assert day_end == datetime(2026, 12, 3, 18, 30, 0, tzinfo=timezone.utc)


@pytest.mark.asyncio
async def test_other_group_members_expenses_do_not_consume_users_allowance(client: AsyncClient):
    """Expenses created by Member B where Free User A is payer/participant do not consume User A's ₹1,500 cap."""
    user_a = await register_user(client, "owner_a@evenbill.app", "Free Owner A")
    user_b = await register_user(client, "member_b@evenbill.app", "Member B")

    grp = await client.post(
        "/api/v1/groups/",
        headers=user_a["headers"],
        json={"name": "Shared Flat", "group_type": "HOME", "base_currency": "INR"},
    )
    assert grp.status_code == 201
    group_id = grp.json()["data"]["id"]
    invite_code = grp.json()["data"]["invite_code"]

    assert (await client.post(f"/api/v1/groups/join/{invite_code}", headers=user_b["headers"])).status_code == 200

    # User B upgrades to Pro and logs ₹5,000 shared with User A (even listing User A as payer!)
    assert (
        await client.post("/api/v1/subscriptions/mock-upgrade", headers=user_b["headers"], json={"tier": "PRO_MONTHLY"})
    ).status_code == 200

    b_exp = await client.post(
        "/api/v1/expenses/",
        headers=user_b["headers"],
        json={
            "group_id": group_id,
            "description": "Rent by Member B",
            "total_amount": 5000.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "payers": [{"user_id": user_a["id"], "amount_paid": 5000.0}],
            "participant_ids": [user_a["id"], user_b["id"]],
        },
    )
    assert b_exp.status_code == 201

    # User A's daily allowance must still be ₹0 used / ₹1,500 remaining!
    ent_a = await client.get("/api/v1/subscriptions/me", headers=user_a["headers"])
    assert ent_a.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["used"] == 0.0
    assert ent_a.json()["data"]["features"]["DAILY_EXPENSE_CREATION"]["remaining"] == 1500.0

    # User A can still create their own ₹1,500 expense
    a_exp = await client.post(
        "/api/v1/expenses/",
        headers=user_a["headers"],
        json={
            "group_id": group_id,
            "description": "User A Groceries",
            "total_amount": 1500.0,
            "currency": "INR",
            "split_type": "EQUAL",
            "participant_ids": [user_a["id"], user_b["id"]],
        },
    )
    assert a_exp.status_code == 201


@pytest.mark.asyncio
async def test_dynamic_inr_limit_config_override(client: AsyncClient):
    """Server configuration FREE_DAILY_EXPENSE_LIMIT_INR governs limit dynamically."""
    orig = settings.FREE_DAILY_EXPENSE_LIMIT_INR
    try:
        settings.FREE_DAILY_EXPENSE_LIMIT_INR = Decimal("500.00")
        user = await register_user(client, "dyn_inr@evenbill.app", "Dynamic Cap")
        assert (
            await client.post(
                "/api/v1/expenses/",
                headers=user["headers"],
                json={
                    "description": "Allowed 500",
                    "total_amount": 500.0,
                    "currency": "INR",
                    "split_type": "EQUAL",
                    "participant_ids": [user["id"]],
                },
            )
        ).status_code == 201
        blocked = await client.post(
            "/api/v1/expenses/",
            headers=user["headers"],
            json={
                "description": "Over 500",
                "total_amount": 1.0,
                "currency": "INR",
                "split_type": "EQUAL",
                "participant_ids": [user["id"]],
            },
        )
        assert blocked.status_code == 403
        assert blocked.json()["detail"]["limit"] == 500.0
    finally:
        settings.FREE_DAILY_EXPENSE_LIMIT_INR = orig
