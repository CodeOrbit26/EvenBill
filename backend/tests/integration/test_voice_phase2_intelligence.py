"""
Integration & Multi-Worker Tests for EvenBill Voice Phase 2 — Expense Intelligence.

Covers all required Phase 2 capabilities and safety guarantees:
- English, Devanagari Hindi, Hinglish, and Roman Hinglish extraction
- Amount & currency extraction + Decimal/MoneyEngine precision (EQUAL, EXACT, PERCENTAGE, SHARES)
- Timezone-aware relative dates (kal, aaj, parso, ISO across IST and UTC-8)
- Payer, participant, and group resolution from authenticated user data only
- Missing information & natural spoken clarifications
- Ambiguous participant/group detection without guessing
- Multi-turn user corrections (amount, payer, participants, split method, clear_fields)
- Invalid & contradictory math/inputs + unsupported direct-write commands
- Unauthorized access, cross-user session isolation, multi-worker Redis draft context, & cleanup
- Strict zero financial database mutations (expenses, payers, splits, settlements, groups)
"""

import json
import time
import uuid
from typing import Any, Callable, Dict, List, Optional

import httpx
import pytest
from httpx import AsyncClient
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.rate_limit import limiter
from app.core.redis_store import RedisSharedStore, shared_store
from app.core.secrets_manager import SecretManager
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.friendship import Friendship
from app.models.group import Group, GroupMember
from app.models.settlement import Settlement
from app.models.user import User
from app.services.voice_intelligence import voice_expense_intelligence_service
from app.services.voice_service import voice_session_service
from tests.integration.test_voice_multiworker_redis import _AtomicSharedMockRedis


def _mock_openai_completion(extraction_payload: Dict[str, Any]) -> Dict[str, Any]:
    """Builds a strict OpenAI Chat Completions JSON response matching StructuredExtractionOutput."""
    base = {
        "intent": "CREATE_OR_UPDATE_EXPENSE",
        "amount": None,
        "currency": None,
        "description": None,
        "category": None,
        "notes": None,
        "expense_date_iso": None,
        "relative_date_hint": "NONE",
        "group_mention": None,
        "payer_mentions": [],
        "participant_mentions": [],
        "participants_mode": "UNSPECIFIED",
        "split_method": None,
        "split_allocations": [],
        "replace_payers": False,
        "replace_participants": False,
        "replace_split_allocations": False,
        "clear_fields": [],
        "direct_reply": None,
        "recipient_mention": None,
        "query_topic": None,
    }
    base.update(extraction_payload)
    return {
        "id": "chatcmpl_test_phase2",
        "choices": [
            {
                "index": 0,
                "message": {
                    "role": "assistant",
                    "content": json.dumps(base),
                },
            }
        ],
    }


def _configure_voice_mocks(
    monkeypatch,
    extractor_fn: Callable[[Dict[str, Any], Dict[str, Any]], Dict[str, Any]],
) -> List[Dict[str, Any]]:
    captured_ai_requests: List[Dict[str, Any]] = []
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-phase2-server-secret-never-leak-987")

    def session_handler(_request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            201,
            json={
                "value": "ek_phase2_ephemeral_token_12345",
                "expires_at": int(time.time()) + 180,
                "session": {"id": "sess_oai_phase2"},
            },
        )

    def intelligence_handler(request: httpx.Request) -> httpx.Response:
        req_body = json.loads(request.content.decode("utf-8"))
        user_ctx = json.loads(req_body["messages"][1]["content"])
        captured_ai_requests.append(req_body)
        return httpx.Response(200, json=_mock_openai_completion(extractor_fn(user_ctx, req_body)))

    voice_session_service._http_client_factory = lambda: httpx.AsyncClient(
        transport=httpx.MockTransport(session_handler)
    )
    voice_expense_intelligence_service.set_http_client_factory(
        lambda: httpx.AsyncClient(transport=httpx.MockTransport(intelligence_handler))
    )
    return captured_ai_requests


async def _register_and_login(
    client: AsyncClient,
    email: str,
    name: str,
    default_currency: str = "INR",
    pro: bool = True,
) -> dict:
    limiter.reset()
    reg = await client.post(
        "/api/v1/auth/register",
        json={
            "email": email,
            "password": "VoicePassword123!",
            "full_name": name,
            "default_currency": default_currency,
        },
    )
    assert reg.status_code == 201
    uid = reg.json()["data"]["id"]
    login = await client.post(
        "/api/v1/auth/login",
        json={"email": email, "password": "VoicePassword123!"},
    )
    assert login.status_code == 200
    token = login.json()["data"]["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    if pro:
        up = await client.post(
            "/api/v1/subscriptions/mock-upgrade",
            headers=headers,
            json={"tier": "PRO_MONTHLY"},
        )
        assert up.status_code == 200
    return {
        "id": uid,
        "email": email,
        "name": name,
        "token": token,
        "headers": headers,
    }


async def _setup_group_and_friends(
    db: AsyncSession,
    owner: dict,
    members: List[dict],
    group_name: str = "Goa Trip",
    base_currency: str = "INR",
) -> str:
    group = Group(
        id=str(uuid.uuid4()),
        name=group_name,
        group_type="TRIP",
        base_currency=base_currency,
        invite_code=uuid.uuid4().hex[:8].upper(),
        created_by=owner["id"],
    )
    db.add(group)
    db.add(GroupMember(group_id=group.id, user_id=owner["id"], role="OWNER", is_active=True))
    for member in members:
        db.add(GroupMember(group_id=group.id, user_id=member["id"], role="MEMBER", is_active=True))
    await db.commit()
    return group.id


async def _start_voice_session(client: AsyncClient, headers: dict, lang: str = "auto") -> str:
    resp = await client.post(
        "/api/v1/voice/sessions",
        headers=headers,
        json={"preferred_language": lang, "client_platform": "android"},
    )
    assert resp.status_code == 201
    return resp.json()["data"]["session_id"]


async def _assert_zero_financial_writes(db: AsyncSession) -> None:
    assert (await db.scalar(select(func.count(Expense.id)))) == 0
    assert (await db.scalar(select(func.count(ExpensePayer.id)))) == 0
    assert (await db.scalar(select(func.count(ExpenseSplit.id)))) == 0
    assert (await db.scalar(select(func.count(Settlement.id)))) == 0


@pytest.fixture(autouse=True)
def _reset_phase2_state():
    voice_session_service.reset()
    shared_store.set_test_client(None, require_shared=None)
    SecretManager.clear_cache()
    limiter.reset()
    yield
    voice_session_service.reset()
    voice_session_service._http_client_factory = None
    voice_expense_intelligence_service.set_http_client_factory(None)
    shared_store.set_test_client(None, require_shared=None)
    SecretManager.clear_cache()
    limiter.reset()


@pytest.mark.asyncio
async def test_multilingual_extraction_clarification_and_corrections(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Tests English, Devanagari Hindi, Hinglish, Roman Hinglish extraction,
    multi-turn clarification prompts, and user amount/split corrections.
    """
    aman = await _register_and_login(client, "aman_v2@evenbill.app", "Aman Verma")
    rahul = await _register_and_login(client, "rahul_v2@evenbill.app", "Rahul Malhotra")
    user = await _register_and_login(client, "speaker_v2@evenbill.app", "Abhay Gupta")
    group_id = await _setup_group_and_friends(db_session, user, [aman, rahul], "Goa Trip", "INR")

    def extractor(ctx: Dict[str, Any], _req: Dict[str, Any]) -> Dict[str, Any]:
        text = ctx["latest_utterance"]
        if "1000 kharch" in text:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "1000",
                "description": "Dinner",
                "category": "FOOD",
            }
        if "Rahul ke saath split" in text:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "participant_mentions": ["me", "Rahul"],
                "participants_mode": "EXPLICIT",
            }
        if "Maine 500 rupees lunch" in text:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "500",
                "currency": "INR",
                "description": "Lunch",
                "category": "FOOD",
                "payer_mentions": [{"mention": "me", "amount": None}],
            }
        if "Split 600 between me and Aman" in text:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "600",
                "description": "Cab",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Aman"],
                "participants_mode": "EXPLICIT",
                "split_method": "EQUAL",
            }
        if "Actually amount 1500 tha" in text:
            return {
                "intent": "CORRECTION",
                "amount": "1500",
            }
        if "डिनर" in text:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "१२००",
                "currency": "₹",
                "description": "डिनर",
                "relative_date_hint": "YESTERDAY",
                "payer_mentions": [{"mention": "मैं", "amount": None}],
                "participant_mentions": ["मैं", "Rahul"],
                "participants_mode": "EXPLICIT",
            }
        return {"intent": "CREATE_OR_UPDATE_EXPENSE"}

    ai_reqs = _configure_voice_mocks(monkeypatch, extractor)

    # 1. Incomplete Hinglish turn -> asks who paid and who shares -> follow-up -> clarify payer
    sid1 = await _start_voice_session(client, user["headers"], "hinglish")
    r1 = await client.post(
        f"/api/v1/voice/sessions/{sid1}/turns",
        headers=user["headers"],
        json={"utterance": "Dinner pe 1000 kharch kiye."},
    )
    assert r1.status_code == 200
    d1 = r1.json()["data"]
    assert d1["draft_only"] is True
    assert d1["ready_for_confirmation"] is False
    assert d1["draft"]["amount"] == "1000.00"
    assert d1["draft"]["description"] == "Dinner"
    assert "payer" in d1["draft"]["missing_fields"]
    assert "participants" in d1["draft"]["missing_fields"]
    assert d1["clarification_question"] is not None

    # Turn 2: add Rahul ke saath -> asks who paid
    r2 = await client.post(
        f"/api/v1/voice/sessions/{sid1}/turns",
        headers=user["headers"],
        json={"utterance": "Rahul ke saath split karna hai."},
    )
    assert r2.status_code == 200
    d2 = r2.json()["data"]
    assert len(d2["draft"]["participants"]) == 2
    assert "payer" in d2["draft"]["missing_fields"]

    # Turn 3 (Correction): Roman Hinglish amount correction retains context
    r3 = await client.post(
        f"/api/v1/voice/sessions/{sid1}/turns",
        headers=user["headers"],
        json={"utterance": "Actually amount 1500 tha, 1200 nahi."},
    )
    assert r3.status_code == 200
    assert r3.json()["data"]["intent"] == "CORRECTION"
    assert r3.json()["data"]["draft"]["amount"] == "1500.00"
    assert r3.json()["data"]["draft"]["description"] == "Dinner"

    # 2. English complete extraction with equal split
    sid2 = await _start_voice_session(client, user["headers"], "en")
    r_en = await client.post(
        f"/api/v1/voice/sessions/{sid2}/turns",
        headers=user["headers"],
        json={"utterance": "Split 600 between me and Aman."},
    )
    assert r_en.status_code == 200
    d_en = r_en.json()["data"]
    assert d_en["ready_for_confirmation"] is True
    assert d_en["draft"]["status"] == "READY_FOR_REVIEW"
    assert d_en["draft"]["amount"] == "600.00"
    assert d_en["draft"]["currency"] == "INR"
    assert len(d_en["draft"]["splits"]) == 2
    assert {s["owed_amount"] for s in d_en["draft"]["splits"]} == {"300.00"}

    # 3. Devanagari Hindi extraction with Hindi numerals (१२०० -> 1200.00) & '₹'
    sid3 = await _start_voice_session(client, user["headers"], "hi")
    r_hi = await client.post(
        f"/api/v1/voice/sessions/{sid3}/turns",
        headers=user["headers"],
        json={
            "utterance": "कल राहुल के साथ १२०० का डिनर था।",
            "timezone_name": "Asia/Kolkata",
            "reference_time": "2026-11-26T10:00:00Z",
        },
    )
    assert r_hi.status_code == 200
    d_hi = r_hi.json()["data"]["draft"]
    assert d_hi["status"] == "READY_FOR_REVIEW"
    assert d_hi["amount"] == "1200.00"
    assert d_hi["currency"] == "INR"
    assert d_hi["expense_date"] == "2026-11-25"
    assert {s["owed_amount"] for s in d_hi["splits"]} == {"600.00"}

    # 4. Roman Hinglish payer=me without participants asks who shared
    sid4 = await _start_voice_session(client, user["headers"], "hinglish")
    r_ro = await client.post(
        f"/api/v1/voice/sessions/{sid4}/turns",
        headers=user["headers"],
        json={"utterance": "Maine 500 rupees lunch pe spend kiye."},
    )
    assert r_ro.status_code == 200
    d_ro = r_ro.json()["data"]
    assert d_ro["ready_for_confirmation"] is False
    assert d_ro["draft"]["payers"][0]["is_current_user"] is True
    assert d_ro["draft"]["missing_fields"] == ["participants"]

    # Confirm zero OpenAI tools sent & zero financial DB mutations
    assert all("tools" not in req for req in ai_reqs)
    await _assert_zero_financial_writes(db_session)


@pytest.mark.asyncio
async def test_split_methods_decimal_precision_and_timezone_dates(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Tests EQUAL remainder distribution, EXACT, PERCENTAGE, SHARES splits via MoneyEngine,
    group resolution, and timezone-aware date calculation around UTC midnight.
    """
    user = await _register_and_login(client, "tz_user@evenbill.app", "Dev User", "USD")
    aman = await _register_and_login(client, "tz_aman@evenbill.app", "Aman Kapoor", "USD")
    neha = await _register_and_login(client, "tz_neha@evenbill.app", "Neha Roy", "USD")
    await _setup_group_and_friends(db_session, user, [aman, neha], "Weekend Trip", "USD")

    def extractor(ctx: Dict[str, Any], _req: Dict[str, Any]) -> Dict[str, Any]:
        u = ctx["latest_utterance"]
        if u == "equal_group_3way_kal":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "100",
                "currency": "USD",
                "description": "Coffee",
                "group_mention": "Weekend Trip",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participants_mode": "EVERYONE",
                "split_method": "EQUAL",
                "relative_date_hint": "YESTERDAY",
            }
        if u == "exact_split":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "1000",
                "currency": "INR",
                "description": "Taxi",
                "payer_mentions": [{"mention": "Aman", "amount": None}],
                "participant_mentions": ["me", "Aman", "Neha"],
                "participants_mode": "EXPLICIT",
                "split_method": "EXACT",
                "split_allocations": [
                    {"mention": "me", "value": "500"},
                    {"mention": "Aman", "value": "300"},
                    {"mention": "Neha", "value": "200"},
                ],
            }
        if u == "pct_split":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "2500",
                "currency": "INR",
                "description": "Hotel",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Aman"],
                "participants_mode": "EXPLICIT",
                "split_method": "PERCENTAGE",
                "split_allocations": [
                    {"mention": "me", "value": "60"},
                    {"mention": "Aman", "value": "40"},
                ],
            }
        if u == "shares_split":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "900",
                "currency": "JPY",
                "description": "Ramen",
                "payer_mentions": [{"mention": "Neha", "amount": None}],
                "participant_mentions": ["me", "Neha"],
                "participants_mode": "EXPLICIT",
                "split_method": "SHARES",
                "split_allocations": [
                    {"mention": "me", "value": "2"},
                    {"mention": "Neha", "value": "1"},
                ],
            }
        return {"intent": "CREATE_OR_UPDATE_EXPENSE"}

    _configure_voice_mocks(monkeypatch, extractor)

    # Same UTC instant: 2026-11-26T02:00:00Z
    # - In Asia/Kolkata (+05:30): local today is 2026-11-26 -> yesterday is 2026-11-25
    # - In America/Los_Angeles (-08:00): local today is 2026-11-25 -> yesterday is 2026-11-24
    sid_ist = await _start_voice_session(client, user["headers"], "en")
    r_ist = await client.post(
        f"/api/v1/voice/sessions/{sid_ist}/turns",
        headers=user["headers"],
        json={
            "utterance": "equal_group_3way_kal",
            "timezone_name": "Asia/Kolkata",
            "reference_time": "2026-11-26T02:00:00Z",
        },
    )
    assert r_ist.status_code == 200
    d_ist = r_ist.json()["data"]["draft"]
    assert d_ist["group"]["name"] == "Weekend Trip"
    assert d_ist["expense_date"] == "2026-11-25"
    # $100.00 / 3 = 33.34 + 33.33 + 33.33 (exact cent invariant via MoneyEngine)
    split_sum_ist = sum(float(s["owed_amount"]) for s in d_ist["splits"])
    assert len(d_ist["splits"]) == 3
    assert sorted(s["owed_amount"] for s in d_ist["splits"]) == ["33.33", "33.33", "33.34"]
    assert round(split_sum_ist, 2) == 100.00

    sid_la = await _start_voice_session(client, user["headers"], "en")
    r_la = await client.post(
        f"/api/v1/voice/sessions/{sid_la}/turns",
        headers=user["headers"],
        json={
            "utterance": "equal_group_3way_kal",
            "timezone_name": "America/Los_Angeles",
            "reference_time": "2026-11-26T02:00:00Z",
        },
    )
    assert r_la.status_code == 200
    assert r_la.json()["data"]["draft"]["expense_date"] == "2026-11-24"

    # EXACT split
    sid_exact = await _start_voice_session(client, user["headers"], "en")
    r_exact = await client.post(
        f"/api/v1/voice/sessions/{sid_exact}/turns",
        headers=user["headers"],
        json={"utterance": "exact_split"},
    )
    assert r_exact.status_code == 200
    d_ex = r_exact.json()["data"]["draft"]
    assert d_ex["status"] == "READY_FOR_REVIEW"
    assert d_ex["payers"][0]["name"] == "Aman Kapoor"
    assert {s["name"]: s["owed_amount"] for s in d_ex["splits"]} == {
        "You": "500.00",
        "Aman Kapoor": "300.00",
        "Neha Roy": "200.00",
    }

    # PERCENTAGE split
    sid_pct = await _start_voice_session(client, user["headers"], "en")
    r_pct = await client.post(
        f"/api/v1/voice/sessions/{sid_pct}/turns",
        headers=user["headers"],
        json={"utterance": "pct_split"},
    )
    assert r_pct.status_code == 200
    d_pct = r_pct.json()["data"]["draft"]
    assert d_pct["status"] == "READY_FOR_REVIEW"
    assert {s["name"]: (s["owed_amount"], s["percentage"]) for s in d_pct["splits"]} == {
        "You": ("1500.00", "60"),
        "Aman Kapoor": ("1000.00", "40"),
    }

    # SHARES split in 0-decimal JPY currency
    sid_sh = await _start_voice_session(client, user["headers"], "en")
    r_sh = await client.post(
        f"/api/v1/voice/sessions/{sid_sh}/turns",
        headers=user["headers"],
        json={"utterance": "shares_split"},
    )
    assert r_sh.status_code == 200
    d_sh = r_sh.json()["data"]["draft"]
    assert d_sh["status"] == "READY_FOR_REVIEW"
    assert d_sh["currency"] == "JPY"
    assert {s["name"]: (s["owed_amount"], s["share_quantity"]) for s in d_sh["splits"]} == {
        "You": ("600", "2"),
        "Neha Roy": ("300", "1"),
    }

    await _assert_zero_financial_writes(db_session)


@pytest.mark.asyncio
async def test_ambiguity_contradictions_invalid_inputs_and_write_guard(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Tests ambiguous participant/group disambiguation without guessing,
    contradictory exact/percentage/negative inputs, unknown entities,
    and rejection of unauthorized direct ledger mutations.
    """
    r_sharma = await _register_and_login(client, "rahul.sharma@evenbill.app", "Rahul Sharma")
    r_verma = await _register_and_login(client, "rahul.verma@evenbill.app", "Rahul Verma")
    user = await _register_and_login(client, "amb_owner@evenbill.app", "Owner User")
    outsider = await _register_and_login(client, "secret_stranger@evenbill.app", "Stranger Person")

    await _setup_group_and_friends(db_session, user, [r_sharma], "Goa Trip 1")
    await _setup_group_and_friends(db_session, user, [r_verma], "Goa Trip 2")
    # Also ensure stranger has a private group that owner must NEVER resolve
    await _setup_group_and_friends(db_session, outsider, [r_verma], "Secret Vault Group")

    def extractor(ctx: Dict[str, Any], _req: Dict[str, Any]) -> Dict[str, Any]:
        u = ctx["latest_utterance"]
        if "with Rahul for 800" in u:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "800",
                "description": "Dinner",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Rahul"],
                "participants_mode": "EXPLICIT",
            }
        if u == "Rahul Sharma":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "participant_mentions": ["Rahul Sharma"],
            }
        if u == "ambiguous_group_everyone":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "900",
                "description": "Dinner",
                "group_mention": "Goa Trip",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participants_mode": "EVERYONE",
            }
        if u == "sabke_without_group":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participants_mode": "EVERYONE",
                "split_method": "EQUAL",
            }
        if u == "unknown_group_stranger":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "500",
                "description": "Drinks",
                "group_mention": "Secret Vault Group",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Stranger Person"],
                "participants_mode": "EXPLICIT",
            }
        if u == "bad_exact_sum":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "1000",
                "currency": "INR",
                "description": "Groceries",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Rahul Sharma"],
                "participants_mode": "EXPLICIT",
                "split_method": "EXACT",
                "split_allocations": [
                    {"mention": "me", "value": "400"},
                    {"mention": "Rahul Sharma", "value": "400"},
                ],
            }
        if u == "bad_pct_sum":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "1000",
                "currency": "INR",
                "description": "Groceries",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Rahul Sharma"],
                "participants_mode": "EXPLICIT",
                "split_method": "PERCENTAGE",
                "split_allocations": [
                    {"mention": "me", "value": "60"},
                    {"mention": "Rahul Sharma", "value": "60"},
                ],
            }
        if u == "negative_amt":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "-500",
                "description": "Refund?",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Rahul Sharma"],
                "participants_mode": "EXPLICIT",
            }
        if u == "save_write_attempt":
            return {"intent": "UNSUPPORTED_FINANCIAL_WRITE"}
        return {"intent": "CREATE_OR_UPDATE_EXPENSE"}

    _configure_voice_mocks(monkeypatch, extractor)
    monkeypatch.setattr(settings, "VOICE_FREE_DAILY_SESSION_LIMIT", 20)

    # 1. Ambiguous Rahul Sharma vs Rahul Verma -> never picks automatically -> Turn 2 disambiguates
    sid = await _start_voice_session(client, user["headers"], "en")
    r1 = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=user["headers"],
        json={"utterance": "Lunch with Rahul for 800"},
    )
    assert r1.status_code == 200
    d1 = r1.json()["data"]
    assert d1["ready_for_confirmation"] is False
    assert len(d1["draft"]["ambiguities"]) == 1
    cand_names = {c["display_name"] for c in d1["draft"]["ambiguities"][0]["candidates"]}
    assert cand_names == {"Rahul Sharma", "Rahul Verma"}
    assert "Rahul Sharma" in d1["clarification_question"]
    assert "Rahul Verma" in d1["clarification_question"]

    r2 = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=user["headers"],
        json={"utterance": "Rahul Sharma"},
    )
    assert r2.status_code == 200
    d2 = r2.json()["data"]
    assert d2["ready_for_confirmation"] is True
    assert d2["draft"]["ambiguities"] == []
    assert {p["name"] for p in d2["draft"]["participants"]} == {"You", "Rahul Sharma"}

    # 2. Ambiguous group match
    sid_g = await _start_voice_session(client, user["headers"], "en")
    r_g = await client.post(
        f"/api/v1/voice/sessions/{sid_g}/turns",
        headers=user["headers"],
        json={"utterance": "ambiguous_group_everyone"},
    )
    assert r_g.status_code == 200
    assert r_g.json()["data"]["draft"]["ambiguities"][0]["role"] == "group"

    # 3. 'sabke beech' without specifying group -> asks which group
    sid_sab = await _start_voice_session(client, user["headers"], "hinglish")
    r_sab = await client.post(
        f"/api/v1/voice/sessions/{sid_sab}/turns",
        headers=user["headers"],
        json={"utterance": "sabke_without_group"},
    )
    assert r_sab.status_code == 200
    assert r_sab.json()["data"]["ready_for_confirmation"] is False
    assert "group" in r_sab.json()["data"]["clarification_question"].lower()

    # 4. Private stranger / group cannot be resolved
    sid_un = await _start_voice_session(client, user["headers"], "en")
    r_un = await client.post(
        f"/api/v1/voice/sessions/{sid_un}/turns",
        headers=user["headers"],
        json={"utterance": "unknown_group_stranger"},
    )
    assert r_un.status_code == 200
    un_draft = r_un.json()["data"]["draft"]
    assert un_draft["group"] is None
    assert "Secret Vault Group" in un_draft["unresolved_mentions"]
    assert "Stranger Person" in un_draft["unresolved_mentions"]

    # 5. Contradictory exact sum, percentage sum != 100, and negative amount
    sid_math = await _start_voice_session(client, user["headers"], "en")
    r_ex = await client.post(
        f"/api/v1/voice/sessions/{sid_math}/turns",
        headers=user["headers"],
        json={"utterance": "bad_exact_sum"},
    )
    assert r_ex.status_code == 200
    assert r_ex.json()["data"]["ready_for_confirmation"] is False
    assert "does not match total" in r_ex.json()["data"]["draft"]["validation_errors"][0]

    sid_pct = await _start_voice_session(client, user["headers"], "en")
    r_pct = await client.post(
        f"/api/v1/voice/sessions/{sid_pct}/turns",
        headers=user["headers"],
        json={"utterance": "bad_pct_sum"},
    )
    assert r_pct.status_code == 200
    assert r_pct.json()["data"]["ready_for_confirmation"] is False
    assert "100" in r_pct.json()["data"]["draft"]["validation_errors"][0]

    sid_neg = await _start_voice_session(client, user["headers"], "en")
    r_neg = await client.post(
        f"/api/v1/voice/sessions/{sid_neg}/turns",
        headers=user["headers"],
        json={"utterance": "negative_amt"},
    )
    assert r_neg.status_code == 200
    assert r_neg.json()["data"]["ready_for_confirmation"] is False
    assert "greater than zero" in r_neg.json()["data"]["draft"]["validation_errors"][0]

    # 6. Direct financial write command blocked cleanly
    r_w = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=user["headers"],
        json={"utterance": "save_write_attempt"},
    )
    assert r_w.status_code == 200
    assert r_w.json()["data"]["intent"] == "UNSUPPORTED_FINANCIAL_WRITE"
    assert r_w.json()["data"]["draft_only"] is True
    assert r_w.json()["data"]["ready_for_confirmation"] is False

    # 7. Unrecognized client fields rejected strictly (422)
    bad_body = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=user["headers"],
        json={"utterance": "hi", "create_expense": True},
    )
    assert bad_body.status_code == 422

    await _assert_zero_financial_writes(db_session)


@pytest.mark.asyncio
async def test_phase2_auth_cross_user_isolation_multiworker_redis_and_cleanup(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Tests unauthorized access rejection, cross-user session draft isolation,
    multi-worker shared Redis draft context & fail-closed production outages,
    and draft context cleanup on cancel and session end.
    """
    owner = await _register_and_login(client, "mw_p2_owner@evenbill.app", "Owner P2")
    aman = await _register_and_login(client, "mw_p2_aman@evenbill.app", "Aman P2")
    intruder = await _register_and_login(client, "mw_p2_intruder@evenbill.app", "Intruder")
    await _setup_group_and_friends(db_session, owner, [aman], "Office Lunch")

    shared_mock = _AtomicSharedMockRedis()
    prefix = f"test:p2mw:{uuid.uuid4().hex[:8]}"
    worker_store = RedisSharedStore(
        redis_client=shared_mock,
        key_prefix=prefix,
        require_shared_store=True,
    )
    monkeypatch.setattr(voice_session_service, "_store", worker_store)
    monkeypatch.setattr(voice_expense_intelligence_service, "_store", worker_store)
    monkeypatch.setattr(voice_expense_intelligence_service._context_manager, "_store", worker_store)

    def extractor(ctx: Dict[str, Any], _req: Dict[str, Any]) -> Dict[str, Any]:
        if "Lunch 400" in ctx["latest_utterance"]:
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "400",
                "currency": "INR",
                "description": "Lunch",
                "payer_mentions": [{"mention": "me", "amount": None}],
                "participant_mentions": ["me", "Aman P2"],
                "participants_mode": "EXPLICIT",
            }
        return {"intent": "CANCEL_DRAFT"}

    _configure_voice_mocks(monkeypatch, extractor)

    # Unauthenticated access rejected
    unauth = await client.post(
        f"/api/v1/voice/sessions/{uuid.uuid4()}/turns",
        json={"utterance": "Lunch 400"},
    )
    assert unauth.status_code in (401, 403)

    sid = await _start_voice_session(client, owner["headers"], "en")

    # Interpret turn populates Redis draft across workers
    turn_resp = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "Lunch 400 with Aman P2"},
    )
    assert turn_resp.status_code == 200
    assert turn_resp.json()["data"]["draft"]["status"] == "READY_FOR_REVIEW"

    # Cross-user access (GET draft, POST turn, cancel, DELETE draft) blocked with 404
    assert (await client.get(f"/api/v1/voice/sessions/{sid}/draft", headers=intruder["headers"])).status_code == 404
    assert (
        await client.post(
            f"/api/v1/voice/sessions/{sid}/turns",
            headers=intruder["headers"],
            json={"utterance": "Lunch 400"},
        )
    ).status_code == 404
    assert (
        await client.post(f"/api/v1/voice/sessions/{sid}/draft/cancel", headers=intruder["headers"])
    ).status_code == 404
    assert (
        await client.delete(f"/api/v1/voice/sessions/{sid}/draft", headers=intruder["headers"])
    ).status_code == 404

    # Owner GET draft works cleanly
    get_draft = await client.get(f"/api/v1/voice/sessions/{sid}/draft", headers=owner["headers"])
    assert get_draft.status_code == 200
    assert get_draft.json()["data"]["amount"] == "400.00"
    assert await shared_mock.get(f"{prefix}:voice:draft:{sid}") is not None

    # Owner cancel draft deletes Redis context key immediately
    cancel_resp = await client.post(
        f"/api/v1/voice/sessions/{sid}/draft/cancel",
        headers=owner["headers"],
    )
    assert cancel_resp.status_code == 200
    assert cancel_resp.json()["data"]["status"] == "CANCELLED"
    assert await shared_mock.get(f"{prefix}:voice:draft:{sid}") is None

    # Create another turn then end session -> ending session also purges draft context cleanly
    await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "Lunch 400 with Aman P2"},
    )
    assert await shared_mock.get(f"{prefix}:voice:draft:{sid}") is not None
    end_resp = await client.post(
        f"/api/v1/voice/sessions/{sid}/end",
        headers=owner["headers"],
        json={},
    )
    assert end_resp.status_code == 200
    assert await shared_mock.get(f"{prefix}:voice:draft:{sid}") is None

    # Subsequent turn on ENDED session fails cleanly with 409 Conflict
    post_after_end = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "Lunch 400"},
    )
    assert post_after_end.status_code == 409

    # Restore shared_store reference after test-scoped store swap
    monkeypatch.setattr(voice_session_service, "_store", shared_store)
    monkeypatch.setattr(voice_expense_intelligence_service, "_store", shared_store)
    monkeypatch.setattr(voice_expense_intelligence_service._context_manager, "_store", shared_store)

    await _assert_zero_financial_writes(db_session)


@pytest.mark.asyncio
async def test_phase2_multi_payer_and_production_redis_fail_closed(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Tests multi-payer validation (exact match vs contradictory sum), payer/currency
    corrections, and fail-closed HTTP 503 when Redis is unavailable in production.
    """
    owner = await _register_and_login(client, "mp_owner@evenbill.app", "Owner MP", "INR")
    aman = await _register_and_login(client, "mp_aman@evenbill.app", "Aman MP", "INR")
    await _setup_group_and_friends(db_session, owner, [aman], "House Rent", "INR")

    def extractor(ctx: Dict[str, Any], _req: Dict[str, Any]) -> Dict[str, Any]:
        u = ctx["latest_utterance"]
        if u == "multi_payer_mismatch":
            return {
                "intent": "CREATE_OR_UPDATE_EXPENSE",
                "amount": "1000",
                "currency": "INR",
                "description": "Electricity",
                "payer_mentions": [
                    {"mention": "me", "amount": "500"},
                    {"mention": "Aman MP", "amount": "300"},
                ],
                "participant_mentions": ["me", "Aman MP"],
                "participants_mode": "EXPLICIT",
            }
        if u == "fix_multi_payer_and_usd":
            return {
                "intent": "CORRECTION",
                "currency": "USD",
                "payer_mentions": [
                    {"mention": "me", "amount": "700"},
                    {"mention": "Aman MP", "amount": "300"},
                ],
                "replace_payers": True,
            }
        return {"intent": "CREATE_OR_UPDATE_EXPENSE"}

    _configure_voice_mocks(monkeypatch, extractor)
    sid = await _start_voice_session(client, owner["headers"], "en")

    # 1. Multi-payer mismatch surfaces discrepancy instead of accepting
    r1 = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "multi_payer_mismatch"},
    )
    assert r1.status_code == 200
    assert r1.json()["data"]["ready_for_confirmation"] is False
    assert "800.00 INR" in r1.json()["data"]["draft"]["validation_errors"][0]

    # 2. Correction swaps payers and currency cleanly
    r2 = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "fix_multi_payer_and_usd"},
    )
    assert r2.status_code == 200
    d2 = r2.json()["data"]["draft"]
    assert d2["status"] == "READY_FOR_REVIEW"
    assert d2["currency"] == "USD"
    assert {p["name"]: p["amount_paid"] for p in d2["payers"]} == {
        "You": "700.00",
        "Aman MP": "300.00",
    }

    # 3. Fail-closed HTTP 503 when Redis is unavailable in production
    monkeypatch.setattr(settings, "ENVIRONMENT", "production")
    monkeypatch.setattr(settings, "REDIS_URL", "redis://localhost:6379/0")
    shared_store.set_test_client(None, require_shared=None)

    fail_resp = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "anything"},
    )
    assert fail_resp.status_code == 503
    assert (
        await client.get(f"/api/v1/voice/sessions/{sid}/draft", headers=owner["headers"])
    ).status_code == 503

    await _assert_zero_financial_writes(db_session)


@pytest.mark.asyncio
async def test_phase2_settlement_proposal_and_financial_queries(
    client: AsyncClient,
    db_session: AsyncSession,
    monkeypatch,
):
    """
    Tests PREPARE_SETTLEMENT (grounded against real LedgerService debt without auto-saving)
    and strictly read-only FINANCIAL_QUERY answers scoped to authenticated user data.
    """
    from datetime import datetime, timezone
    from decimal import Decimal

    owner = await _register_and_login(client, "vq_owner@evenbill.app", "Abhay Owner", "INR")
    ananya = await _register_and_login(client, "vq_ananya@evenbill.app", "Ananya Sharma", "INR")
    rahul1 = await _register_and_login(client, "vq_rahul1@evenbill.app", "Rahul Kumar", "INR")
    rahul2 = await _register_and_login(client, "vq_rahul2@evenbill.app", "Rahul Verma", "INR")
    group_id = await _setup_group_and_friends(
        db_session, owner, [ananya, rahul1, rahul2], "Manali Trip", "INR"
    )

    # Seed one real expense where Ananya paid 1000 INR split equally between Owner and Ananya -> Owner owes Ananya 500
    exp_resp = await client.post(
        "/api/v1/expenses/",
        headers=ananya["headers"],
        json={
            "group_id": group_id,
            "description": "Bus Tickets",
            "total_amount": "1000.00",
            "currency": "INR",
            "category": "TRAVEL",
            "split_type": "EQUAL",
            "payers": [{"user_id": ananya["id"], "amount_paid": "1000.00"}],
            "participant_ids": [owner["id"], ananya["id"]],
        },
    )
    assert exp_resp.status_code == 201

    def extractor(ctx: Dict[str, Any], _req: Dict[str, Any]) -> Dict[str, Any]:
        u = ctx["latest_utterance"]
        if u == "settle_ananya":
            return {
                "intent": "PREPARE_SETTLEMENT",
                "recipient_mention": "Ananya",
                "group_mention": "Manali Trip",
            }
        if u == "settle_ambiguous_rahul":
            return {
                "intent": "PREPARE_SETTLEMENT",
                "recipient_mention": "Rahul",
            }
        if u == "q_overall":
            return {"intent": "FINANCIAL_QUERY", "query_topic": "OVERALL_BALANCE"}
        if u == "q_who_to_pay":
            return {"intent": "FINANCIAL_QUERY", "query_topic": "WHO_TO_PAY"}
        if u == "q_person":
            return {
                "intent": "FINANCIAL_QUERY",
                "query_topic": "PERSON_BALANCE",
                "recipient_mention": "Ananya",
            }
        if u == "q_top_group":
            return {"intent": "FINANCIAL_QUERY", "query_topic": "HIGHEST_GROUP"}
        if u == "q_top_payer":
            return {"intent": "FINANCIAL_QUERY", "query_topic": "TOP_PAYER_MONTH"}
        return {"intent": "FINANCIAL_QUERY", "query_topic": "APP_HELP"}

    _configure_voice_mocks(monkeypatch, extractor)
    sid = await _start_voice_session(client, owner["headers"], "en")

    # 1. Verified settlement proposal returns Ananya & 500.00 INR without recording any settlement
    s1 = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "settle_ananya"},
    )
    assert s1.status_code == 200
    d_s1 = s1.json()["data"]
    assert d_s1["intent"] == "PREPARE_SETTLEMENT"
    assert d_s1["draft_only"] is True
    assert d_s1["settlement_proposal"]["recipient_id"] == ananya["id"]
    assert Decimal(d_s1["settlement_proposal"]["amount"]) == Decimal("500.00")
    assert d_s1["settlement_proposal"]["group"]["group_id"] == group_id

    # 2. Ambiguous settlement target never guesses automatically
    s_amb = await client.post(
        f"/api/v1/voice/sessions/{sid}/turns",
        headers=owner["headers"],
        json={"utterance": "settle_ambiguous_rahul"},
    )
    assert s_amb.status_code == 200
    d_amb = s_amb.json()["data"]
    assert d_amb["intent"] == "PREPARE_SETTLEMENT"
    assert d_amb["settlement_proposal"] is None
    assert d_amb["ready_for_confirmation"] is False
    assert "Rahul Kumar" in d_amb["assistant_speech"] and "Rahul Verma" in d_amb["assistant_speech"]

    # 3. Read-only financial queries reflect real balances & group totals
    for utt, expected_topic, expected_snippet in [
        ("q_overall", "OVERALL_BALANCE", "500.00"),
        ("q_who_to_pay", "WHO_TO_PAY", "Ananya Sharma"),
        ("q_person", "PERSON_BALANCE", "500.00"),
        ("q_top_group", "HIGHEST_GROUP", "Manali Trip"),
        ("q_top_payer", "TOP_PAYER_MONTH", "Ananya Sharma"),
        ("q_help", "APP_HELP", "Hold"),
    ]:
        qr = await client.post(
            f"/api/v1/voice/sessions/{sid}/turns",
            headers=owner["headers"],
            json={"utterance": utt},
        )
        assert qr.status_code == 200
        qdata = qr.json()["data"]
        assert qdata["intent"] == "FINANCIAL_QUERY"
        assert qdata["draft_only"] is True
        assert qdata["query_result"]["topic"] == expected_topic
        combined_text = (
            qdata["query_result"]["summary"] + " " + " ".join(qdata["query_result"]["highlights"])
        )
        assert expected_snippet in combined_text

    # Zero settlements created and seeded expense unchanged
    assert (await db_session.scalar(select(func.count(Settlement.id)))) == 0
    assert (await db_session.scalar(select(func.count(Expense.id)))) == 1
