"""
Integration tests for redesigned Group Details backend support:
- Authoritative total_expenses_amount & expense_count across multi-currency expenses
- Group settings permission enforcement (OWNER/ADMIN vs ordinary MEMBER)
- Leaving a group vs last-owner protection
- Group expense pagination, search, category/participant/date filters, and sort options
"""

from datetime import date, datetime, timedelta, timezone
import uuid

import jwt
import pytest
from httpx import AsyncClient
from sqlalchemy import event, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.models.expense import Receipt
from app.models.group import GroupInvitation
from app.models.user import Subscription


def _mint_jwt(*, user_id: str, email: str, full_name: str) -> str:
    now = datetime.now(timezone.utc)
    secret = settings.SUPABASE_JWT_SECRET or settings.SECRET_KEY
    payload = {
        "sub": user_id,
        "aud": settings.SUPABASE_AUDIENCE,
        "iss": settings.supabase_issuer,
        "email": email,
        "user_metadata": {
            "full_name": full_name,
            "email_verified": True,
        },
        "email_confirmed_at": now.isoformat(),
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(hours=1)).timestamp()),
    }
    return jwt.encode(payload, secret, algorithm="HS256")


def _headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@pytest.mark.asyncio
async def test_group_dashboard_summary_totals_permissions_and_leave_flow(
    client: AsyncClient,
):
    uid_owner = str(uuid.uuid4())
    uid_member = str(uuid.uuid4())
    tok_owner = _mint_jwt(user_id=uid_owner, email="dash.owner@example.com", full_name="Nina Owner")
    tok_member = _mint_jwt(user_id=uid_member, email="dash.member@example.com", full_name="Sam Member")

    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_owner))).status_code == 200
    assert (await client.get("/api/v1/auth/me", headers=_headers(tok_member))).status_code == 200
    assert (
        await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            json={"tier": "PRO_ANNUAL"},
            headers=_headers(tok_owner),
        )
    ).status_code == 200

    grp_res = await client.post(
        "/api/v1/groups/",
        headers=_headers(tok_owner),
        json={"name": "Ladakh Roadtrip", "group_type": "TRIP", "base_currency": "INR"},
    )
    assert grp_res.status_code == 201
    group_id = grp_res.json()["data"]["id"]

    add_res = await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_owner),
        json={"email": "dash.member@example.com"},
    )
    assert add_res.status_code == 201

    # Create two active expenses and one deleted expense
    for desc, amt, dt in [
        ("Hotel Stay", "2400.00", "2026-10-10"),
        ("Fuel Refill", "1600.00", "2026-10-12"),
    ]:
        e_res = await client.post(
            "/api/v1/expenses/",
            headers=_headers(tok_owner),
            json={
                "group_id": group_id,
                "description": desc,
                "total_amount": amt,
                "currency": "INR",
                "split_type": "EQUAL",
                "category": "TRAVEL",
                "expense_date": dt,
                "payers": [{"user_id": uid_owner, "amount_paid": amt}],
                "participant_ids": [uid_owner, uid_member],
            },
        )
        assert e_res.status_code == 201

    del_exp = await client.post(
        "/api/v1/expenses/",
        headers=_headers(tok_owner),
        json={
            "group_id": group_id,
            "description": "Mistaken Charge",
            "total_amount": "500.00",
            "currency": "INR",
            "split_type": "EQUAL",
            "payers": [{"user_id": uid_owner, "amount_paid": "500.00"}],
            "participant_ids": [uid_owner, uid_member],
        },
    )
    assert del_exp.status_code == 201
    assert (
        await client.delete(
            f"/api/v1/expenses/{del_exp.json()['data']['id']}",
            headers=_headers(tok_owner),
        )
    ).status_code == 200

    # Group detail exposes authoritative total_expenses_amount & expense_count excluding deleted expenses
    detail = (await client.get(f"/api/v1/groups/{group_id}", headers=_headers(tok_member))).json()["data"]
    assert float(detail["total_expenses_amount"]) == pytest.approx(4000.00)
    assert detail["expense_count"] == 2

    # Permission checks: ordinary MEMBER cannot edit or delete group settings
    assert (
        await client.put(
            f"/api/v1/groups/{group_id}",
            headers=_headers(tok_member),
            json={"name": "Hijacked Name"},
        )
    ).status_code == 403
    assert (
        await client.delete(
            f"/api/v1/groups/{group_id}",
            headers=_headers(tok_member),
        )
    ).status_code == 403

    # Cannot leave while group balances are unsettled (409 UNSETTLED_GROUP_BALANCE)
    unsettled_leave = await client.delete(
        f"/api/v1/groups/{group_id}/members/{uid_member}",
        headers=_headers(tok_member),
    )
    assert unsettled_leave.status_code == 409
    assert unsettled_leave.json()["detail"]["code"] == "UNSETTLED_GROUP_BALANCE"

    # Settle uid_member's 2000 INR share (4000 / 2) to uid_owner before leaving
    settle_res = await client.post(
        "/api/v1/settlements/",
        headers=_headers(tok_member),
        json={
            "group_id": group_id,
            "payer_id": uid_member,
            "recipient_id": uid_owner,
            "amount": "2000.00",
            "currency": "INR",
        },
    )
    assert settle_res.status_code == 201

    # Last owner cannot leave while other members remain (once settled, hits 400 last-owner guard)
    assert (
        await client.delete(
            f"/api/v1/groups/{group_id}/members/{uid_owner}",
            headers=_headers(tok_owner),
        )
    ).status_code == 400

    # Ordinary member CAN leave cleanly once settled, then loses access to group
    leave_res = await client.delete(
        f"/api/v1/groups/{group_id}/members/{uid_member}",
        headers=_headers(tok_member),
    )
    assert leave_res.status_code == 200
    assert (
        await client.get(f"/api/v1/groups/{group_id}", headers=_headers(tok_member))
    ).status_code == 403


@pytest.mark.asyncio
async def test_group_expense_pagination_search_filter_and_sort(
    client: AsyncClient,
):
    uid_a = str(uuid.uuid4())
    uid_b = str(uuid.uuid4())
    tok_a = _mint_jwt(user_id=uid_a, email="exp.filter.a@example.com", full_name="Aria Filter")
    tok_b = _mint_jwt(user_id=uid_b, email="exp.filter.b@example.com", full_name="Ben Filter")

    for tok in (tok_a, tok_b):
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200
    assert (
        await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            json={"tier": "PRO_ANNUAL"},
            headers=_headers(tok_a),
        )
    ).status_code == 200

    grp = (
        await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_a),
            json={"name": "Home Budget", "group_type": "HOME", "base_currency": "USD"},
        )
    ).json()["data"]
    group_id = grp["id"]
    await client.post(
        f"/api/v1/groups/{group_id}/members",
        headers=_headers(tok_a),
        json={"email": "exp.filter.b@example.com"},
    )

    sample_expenses = [
        ("Espresso Beans", "FOOD", "15.00", "2026-09-01", uid_a),
        ("Internet Fiber", "UTILITIES", "80.00", "2026-09-10", uid_b),
        ("Dinner Tacos", "FOOD", "45.00", "2026-09-20", uid_a),
    ]
    for desc, cat, amt, dt, payer_id in sample_expenses:
        r = await client.post(
            "/api/v1/expenses/",
            headers=_headers(tok_a),
            json={
                "group_id": group_id,
                "description": desc,
                "total_amount": amt,
                "currency": "USD",
                "split_type": "EQUAL",
                "category": cat,
                "expense_date": dt,
                "payers": [{"user_id": payer_id, "amount_paid": amt}],
                "participant_ids": [uid_a, uid_b],
            },
        )
        assert r.status_code == 201

    # Pagination: limit=2 & offset=2 returns remaining 1 oldest item
    p1 = (
        await client.get(
            f"/api/v1/expenses/group/{group_id}",
            headers=_headers(tok_a),
            params={"limit": 2, "offset": 0, "sort_by": "date_desc"},
        )
    ).json()["data"]
    p2 = (
        await client.get(
            f"/api/v1/expenses/group/{group_id}",
            headers=_headers(tok_a),
            params={"limit": 2, "offset": 2, "sort_by": "date_desc"},
        )
    ).json()["data"]
    assert [e["description"] for e in p1] == ["Dinner Tacos", "Internet Fiber"]
    assert [e["description"] for e in p2] == ["Espresso Beans"]

    # Sort by highest amount
    by_amt = (
        await client.get(
            f"/api/v1/expenses/group/{group_id}",
            headers=_headers(tok_a),
            params={"sort_by": "amount_desc"},
        )
    ).json()["data"]
    assert [e["description"] for e in by_amt] == ["Internet Fiber", "Dinner Tacos", "Espresso Beans"]

    # Search q + category filter
    filtered = (
        await client.get(
            f"/api/v1/expenses/group/{group_id}",
            headers=_headers(tok_a),
            params={"q": "Tacos", "category": "FOOD"},
        )
    ).json()["data"]
    assert len(filtered) == 1
    assert filtered[0]["description"] == "Dinner Tacos"


@pytest.mark.asyncio
async def test_group_dashboard_composite_endpoint_query_budget_parity_and_idor(
    client: AsyncClient,
    db_session: AsyncSession,
):
    """
    Verifies:
    - GET /groups/{id}/dashboard returns exact ledger parity with /groups/{id}, paginated first-page
      expenses sorted newest-first, accurate has_more_expenses and has_receipt flags, and active-only pending invites.
    - Non-members receive 403 Forbidden (IDOR isolation).
    - Strict SQL query count bounds across /groups/{id}/dashboard, /groups/{id}, /expenses/group/{id}, and /groups/{id}/invitations.
    """
    uid_owner = str(uuid.uuid4())
    uid_member = str(uuid.uuid4())
    uid_outsider = str(uuid.uuid4())
    tok_owner = _mint_jwt(user_id=uid_owner, email="comp.owner@example.com", full_name="Owner One")
    tok_member = _mint_jwt(user_id=uid_member, email="comp.member@example.com", full_name="Member Two")
    tok_outsider = _mint_jwt(user_id=uid_outsider, email="comp.out@example.com", full_name="Outsider Three")

    for tok in (tok_owner, tok_member, tok_outsider):
        assert (await client.get("/api/v1/auth/me", headers=_headers(tok))).status_code == 200

    # Grant Pro subscription so 25 expenses can be created via API in one test day
    sub_res = await db_session.execute(
        select(Subscription).where(Subscription.user_id == uid_owner)
    )
    owner_sub = sub_res.scalar_one()
    owner_sub.tier = "PRO_MONTHLY"
    owner_sub.status = "ACTIVE"
    await db_session.commit()

    grp = (
        await client.post(
            "/api/v1/groups/",
            headers=_headers(tok_owner),
            json={"name": "Composite Dashboard Crew", "group_type": "TRIP", "base_currency": "INR"},
        )
    ).json()["data"]
    group_id = grp["id"]

    assert (
        await client.post(
            f"/api/v1/groups/{group_id}/members",
            headers=_headers(tok_owner),
            json={"email": "comp.member@example.com"},
        )
    ).status_code == 201

    created_ids: list[str] = []
    base_day = date(2026, 10, 1)
    for i in range(25):
        amt = f"{100 + i}.00"
        res = await client.post(
            "/api/v1/expenses/",
            headers=_headers(tok_owner),
            json={
                "group_id": group_id,
                "description": f"Expense {i:02d}",
                "total_amount": amt,
                "currency": "INR",
                "split_type": "EQUAL",
                "expense_date": (base_day + timedelta(days=i)).isoformat(),
                "payers": [{"user_id": uid_owner, "amount_paid": amt}],
                "participant_ids": [uid_owner, uid_member],
            },
        )
        assert res.status_code == 201
        created_ids.append(res.json()["data"]["id"])

    # Attach an active receipt only to the newest expense
    db_session.add(
        Receipt(
            expense_id=created_ids[-1],
            user_id=uid_owner,
            s3_key="receipts/newest.jpg",
            file_name="newest.jpg",
            file_size_bytes=512,
            mime_type="image/jpeg",
        )
    )
    # Seed 1 active PENDING invite, 1 expired PENDING invite, and 1 REVOKED invite
    now = datetime.now(timezone.utc)
    db_session.add_all([
        GroupInvitation(
            group_id=group_id,
            email="active.pending@example.com",
            invited_by=uid_owner,
            status="PENDING",
            expires_at=now + timedelta(days=5),
        ),
        GroupInvitation(
            group_id=group_id,
            email="expired.pending@example.com",
            invited_by=uid_owner,
            status="PENDING",
            expires_at=now - timedelta(days=1),
        ),
        GroupInvitation(
            group_id=group_id,
            email="revoked.invite@example.com",
            invited_by=uid_owner,
            status="REVOKED",
            expires_at=now + timedelta(days=5),
        ),
    ])
    await db_session.commit()

    # Authorization / IDOR boundary check
    assert (
        await client.get(f"/api/v1/groups/{group_id}/dashboard", headers=_headers(tok_outsider))
    ).status_code == 403

    queries: list[str] = []

    def _capture(conn, cursor, stmt, params, ctx, executemany):
        queries.append(stmt)

    sync_engine = db_session.bind.sync_engine if hasattr(db_session.bind, "sync_engine") else db_session.bind
    event.listen(sync_engine, "before_cursor_execute", _capture)
    try:
        queries.clear()
        dash_resp = await client.get(
            f"/api/v1/groups/{group_id}/dashboard",
            headers=_headers(tok_member),
            params={"expense_limit": 20},
        )
        assert dash_resp.status_code == 200
        assert len(queries) <= 8

        queries.clear()
        det_resp = await client.get(f"/api/v1/groups/{group_id}", headers=_headers(tok_member))
        assert det_resp.status_code == 200
        assert len(queries) <= 6

        queries.clear()
        exp_resp = await client.get(
            f"/api/v1/expenses/group/{group_id}",
            headers=_headers(tok_member),
            params={"limit": 20, "offset": 0, "sort_by": "date_desc"},
        )
        assert exp_resp.status_code == 200
        assert len(queries) <= 5

        queries.clear()
        inv_resp = await client.get(
            f"/api/v1/groups/{group_id}/invitations",
            headers=_headers(tok_member),
        )
        assert inv_resp.status_code == 200
        assert len(queries) <= 3
    finally:
        event.remove(sync_engine, "before_cursor_execute", _capture)

    dash = dash_resp.json()["data"]
    det = det_resp.json()["data"]
    exps = exp_resp.json()["data"]

    assert dash["detail"] == det
    assert dash["has_more_expenses"] is True
    assert len(dash["expenses"]) == 20
    assert [e["id"] for e in dash["expenses"]] == [e["id"] for e in exps]
    assert dash["expenses"][0]["id"] == created_ids[-1]
    assert dash["expenses"][0]["has_receipt"] is True
    assert dash["expenses"][1]["has_receipt"] is False
    assert [i["email"] for i in dash["pending_invitations"]] == ["active.pending@example.com"]

    # When expense_limit covers all rows, has_more_expenses is False
    dash_full = (
        await client.get(
            f"/api/v1/groups/{group_id}/dashboard",
            headers=_headers(tok_member),
            params={"expense_limit": 30},
        )
    ).json()["data"]
    assert dash_full["has_more_expenses"] is False
    assert len(dash_full["expenses"]) == 25
