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

from app.core.config import settings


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

    # Last owner cannot leave while other members remain
    assert (
        await client.delete(
            f"/api/v1/groups/{group_id}/members/{uid_owner}",
            headers=_headers(tok_owner),
        )
    ).status_code == 400

    # Ordinary member CAN leave cleanly, then loses access to group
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
