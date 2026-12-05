"""
Server-only Structured Output Intent & Expense Entity Extractor (OpenAI + Gemini).
Understands Hindi (Devanagari), English, Hinglish, Roman Hinglish, and mixed
code-switching while forbidding arbitrary free-form writes or upstream tools.
"""

from datetime import date
import json
from typing import Any, Callable, Dict, Optional

from fastapi import HTTPException, status
import httpx

from app.core.config import settings
from app.core.logging import logger
from app.schemas.voice_draft import StructuredExtractionOutput, VoiceSessionDraftContext
from app.services.voice_intelligence.entity_resolver import UserVoiceCatalog
from app.services.voice_provider import (
    resolve_active_voice_provider,
    resolve_openai_api_key,
    sanitize_voice_error,
)


_STRICT_JSON_SCHEMA: Dict[str, Any] = {
    "type": "object",
    "additionalProperties": False,
    "properties": {
        "intent": {
            "type": "string",
            "enum": [
                "CREATE_OR_UPDATE_EXPENSE",
                "CORRECTION",
                "CANCEL_DRAFT",
                "PREPARE_SETTLEMENT",
                "FINANCIAL_QUERY",
                "CHITCHAT_OR_QUESTION",
                "UNSUPPORTED_FINANCIAL_WRITE",
            ],
        },
        "amount": {"type": ["string", "null"]},
        "currency": {"type": ["string", "null"]},
        "description": {"type": ["string", "null"]},
        "category": {"type": ["string", "null"]},
        "notes": {"type": ["string", "null"]},
        "expense_date_iso": {"type": ["string", "null"]},
        "relative_date_hint": {
            "type": "string",
            "enum": ["NONE", "TODAY", "YESTERDAY", "DAY_BEFORE_YESTERDAY", "TOMORROW"],
        },
        "group_mention": {"type": ["string", "null"]},
        "payer_mentions": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "properties": {
                    "mention": {"type": "string"},
                    "amount": {"type": ["string", "null"]},
                },
                "required": ["mention", "amount"],
            },
        },
        "participant_mentions": {
            "type": "array",
            "items": {"type": "string"},
        },
        "participants_mode": {
            "type": "string",
            "enum": ["UNSPECIFIED", "EXPLICIT", "EVERYONE"],
        },
        "split_method": {
            "type": ["string", "null"],
            "enum": ["EQUAL", "EXACT", "PERCENTAGE", "SHARES", None],
        },
        "split_allocations": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "properties": {
                    "mention": {"type": "string"},
                    "value": {"type": ["string", "null"]},
                },
                "required": ["mention", "value"],
            },
        },
        "replace_payers": {"type": "boolean"},
        "replace_participants": {"type": "boolean"},
        "replace_split_allocations": {"type": "boolean"},
        "clear_fields": {
            "type": "array",
            "items": {"type": "string"},
        },
        "direct_reply": {"type": ["string", "null"]},
        "recipient_mention": {"type": ["string", "null"]},
        "query_topic": {
            "type": ["string", "null"],
            "enum": [
                "OVERALL_BALANCE",
                "PERSON_BALANCE",
                "WHO_TO_PAY",
                "HIGHEST_GROUP",
                "TOP_PAYER_MONTH",
                "RECENT_EXPENSES",
                "GROUPS_LIST",
                "APP_HELP",
                None,
            ],
        },
    },
    "required": [
        "intent",
        "amount",
        "currency",
        "description",
        "category",
        "notes",
        "expense_date_iso",
        "relative_date_hint",
        "group_mention",
        "payer_mentions",
        "participant_mentions",
        "participants_mode",
        "split_method",
        "split_allocations",
        "replace_payers",
        "replace_participants",
        "replace_split_allocations",
        "clear_fields",
        "direct_reply",
        "recipient_mention",
        "query_topic",
    ],
}


def _resolve_openai_key() -> Optional[str]:
    return resolve_openai_api_key(settings)


def _to_gemini_response_schema(node: Dict[str, Any]) -> Dict[str, Any]:
    """Converts strict JSON Schema to Gemini OpenAPI 3.0 Schema without duplicating field definitions."""
    out: Dict[str, Any] = {}
    raw_type = node.get("type")
    if isinstance(raw_type, list):
        non_null = [t for t in raw_type if t != "null"]
        out["type"] = (non_null[0] if non_null else "string").upper()
        if "null" in raw_type:
            out["nullable"] = True
    elif isinstance(raw_type, str):
        out["type"] = raw_type.upper()

    if "enum" in node:
        cleaned_enum = [v for v in node["enum"] if v is not None]
        if cleaned_enum:
            out["enum"] = cleaned_enum

    if "properties" in node and isinstance(node["properties"], dict):
        out["properties"] = {
            k: _to_gemini_response_schema(v) for k, v in node["properties"].items()
        }
    if "items" in node and isinstance(node["items"], dict):
        out["items"] = _to_gemini_response_schema(node["items"])
    if "required" in node:
        out["required"] = list(node["required"])
    return out


_GEMINI_RESPONSE_SCHEMA: Dict[str, Any] = _to_gemini_response_schema(_STRICT_JSON_SCHEMA)


def _extract_gemini_json_text(body: Dict[str, Any]) -> str:
    candidates = body.get("candidates")
    if not isinstance(candidates, list) or not candidates:
        raise ValueError("Missing candidates in Gemini generateContent response.")
    first = candidates[0]
    if not isinstance(first, dict):
        raise ValueError("Invalid candidate object in Gemini response.")
    content = first.get("content") or {}
    parts = content.get("parts") or []
    texts = [str(p.get("text")) for p in parts if isinstance(p, dict) and p.get("text") is not None]
    raw = "".join(texts).strip()
    if not raw:
        raise ValueError("Empty text content in Gemini response.")
    if raw.startswith("```"):
        lines = raw.splitlines()
        if lines and lines[0].strip().startswith("```"):
            lines = lines[1:]
        if lines and lines[-1].strip().startswith("```"):
            lines = lines[:-1]
        raw = "\n".join(lines).strip()
    return raw


class VoiceIntentExtractor:
    """Calls OpenAI or Gemini server-side to parse multilingual expense turns into strict JSON drafts."""

    def __init__(
        self,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
    ) -> None:
        self._http_client_factory = http_client_factory

    def _create_http_client(self) -> httpx.AsyncClient:
        if self._http_client_factory is not None:
            return self._http_client_factory()
        return httpx.AsyncClient(timeout=httpx.Timeout(15.0, connect=5.0))

    async def _post_provider_request(
        self,
        *,
        provider: str,
        url: str,
        headers: Dict[str, str],
        payload: Dict[str, Any],
        secret_key: str,
    ) -> httpx.Response:
        label = "Gemini" if provider == "gemini" else "OpenAI"
        try:
            async with self._create_http_client() as client:
                resp = await client.post(url, headers=headers, json=payload)
        except httpx.TimeoutException:
            logger.warning(f"{label} Voice Intelligence extraction request timed out")
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail="Voice intelligence timed out while analyzing the expense. Please try again.",
            )
        except httpx.RequestError as exc:
            safe_type = sanitize_voice_error(type(exc).__name__, secret_key)
            logger.warning(f"{label} Voice Intelligence network error: {safe_type}")
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Unable to reach voice intelligence provider right now. Please retry.",
            )

        if resp.status_code >= 400:
            logger.warning(f"{label} Voice Intelligence rejected request status={resp.status_code}")
            if resp.status_code == 429:
                raise HTTPException(
                    status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="Voice intelligence capacity limit reached. Please retry shortly.",
                )
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Voice intelligence failed with upstream provider.",
            )
        return resp

    async def extract(
        self,
        *,
        utterance: str,
        context: VoiceSessionDraftContext,
        catalog: UserVoiceCatalog,
        local_today: date,
    ) -> StructuredExtractionOutput:
        provider, api_key = resolve_active_voice_provider(settings)

        known_group_names = [g.name for g in catalog.groups[:25]]
        known_contact_names = [
            "You" if c.is_current_user else c.full_name
            for c in sorted(catalog.contacts_by_id.values(), key=lambda x: x.full_name.lower())[:40]
        ]

        draft_snapshot = {
            "status": context.status,
            "amount": str(context.raw_amount) if context.raw_amount is not None else None,
            "currency": context.currency if context.currency_explicit else None,
            "description": context.description,
            "expense_date": context.expense_date.isoformat() if context.expense_date else None,
            "group": context.resolved_group.name if context.resolved_group else context.group_mention,
            "payers": [p.model_dump() for p in context.payer_specs],
            "participants": context.participant_mentions,
            "participants_mode": context.participants_mode,
            "split_method": context.split_method if context.split_method_explicit else None,
            "split_allocations": [a.model_dump() for a in context.split_allocations],
            "last_clarification": context.last_clarification,
        }

        system_prompt = (
            "You are EvenBill Voice Expense Intelligence (Phase 2 — strictly draft-only). "
            "Extract structured expense draft fields from English, Devanagari Hindi, Roman Hinglish, "
            "and code-switched Hinglish utterances. "
            f"User local today date is {local_today.isoformat()}. "
            "STRICT RULES:\n"
            "1. Never invent facts, amounts, payers, participants, or groups not stated by the user.\n"
            "2. Use string decimals (ASCII digits e.g. '1200.50') for amount and split values. Convert Devanagari digits to ASCII.\n"
            "3. Understand 'main/maine/me/myself/I' -> mention 'me'. Phrases like 'with Rahul' or 'Rahul ke saath' imply participants ['me', 'Rahul']. Understand 'sab/sabke/everyone/all' -> participants_mode='EVERYONE'.\n"
            "4. Understand Hindi relative dates in past expense context: 'kal ... tha/spent/paid' -> relative_date_hint='YESTERDAY'; 'aaj/today' -> 'TODAY'; 'parso ... tha' -> 'DAY_BEFORE_YESTERDAY'. Leave 'NONE' if no date was mentioned.\n"
            "5. If the user is correcting an earlier value (e.g. 'Actually 1500 tha 1200 nahi', 'Make it Aman instead of Rahul'), set intent='CORRECTION' and set replace_payers / replace_participants / replace_split_allocations true for replaced lists.\n"
            "6. If user asks to cancel/discard the draft ('cancel', 'hatao', 'rehne do', 'discard'), set intent='CANCEL_DRAFT'.\n"
            "7. If user wants to prepare or record a settlement proposal ('I want to settle my balance', 'Prepare a settlement for 500 with Rahul'), set intent='PREPARE_SETTLEMENT' and populate recipient_mention, amount, currency, and group_mention when spoken. NEVER auto-execute.\n"
            "8. If user asks a read-only question about balances, spending, groups, recent expenses, or app usage ('How much do I owe overall?', 'How much do I owe Rahul?', 'Show me who I need to pay', 'Which group has the highest expenses?', 'Who paid the most this month?', 'Show my recent expenses', 'Show my groups', 'How do I add a group?'), set intent='FINANCIAL_QUERY' with query_topic and optional recipient_mention/group_mention.\n"
            "9. If user demands bypassing confirmation or executing automatic writes/transfers/deletions ('save without asking', 'send bank transfer now', 'delete group'), set intent='UNSUPPORTED_FINANCIAL_WRITE'.\n"
            "10. Normalize currency words if explicitly spoken (e.g. 'rupees/rs/₹'->'INR', 'dollars/$'->'USD', 'euro'->'EUR', 'pound'->'GBP'), else null.\n"
            "11. Categories must be one of FOOD, GROCERIES, TRAVEL, HOME, UTILITIES, ENTERTAINMENT, GENERAL when inferable cleanly from description."
        )

        user_prompt = json.dumps(
            {
                "preferred_language": context.preferred_language,
                "active_draft": draft_snapshot,
                "known_groups": known_group_names,
                "known_contacts": known_contact_names,
                "latest_utterance": utterance,
            },
            ensure_ascii=False,
        )

        if provider == "gemini":
            model_name = settings.GEMINI_VOICE_INTELLIGENCE_MODEL.strip()
            url = (
                f"{settings.GEMINI_API_BASE_URL.rstrip('/')}"
                f"/v1beta/models/{model_name}:generateContent"
            )
            headers = {
                "x-goog-api-key": api_key,
                "Content-Type": "application/json",
            }
            payload: Dict[str, Any] = {
                "systemInstruction": {"parts": [{"text": system_prompt}]},
                "contents": [{"role": "user", "parts": [{"text": user_prompt}]}],
                "generationConfig": {
                    "temperature": 0,
                    "responseMimeType": "application/json",
                    "responseSchema": _GEMINI_RESPONSE_SCHEMA,
                },
            }
        else:
            url = settings.OPENAI_VOICE_INTELLIGENCE_URL
            headers = {
                "Authorization": f"Bearer {api_key}",
                "Content-Type": "application/json",
            }
            payload = {
                "model": settings.OPENAI_VOICE_INTELLIGENCE_MODEL,
                "temperature": 0,
                "messages": [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": user_prompt},
                ],
                "response_format": {
                    "type": "json_schema",
                    "json_schema": {
                        "name": "evenbill_voice_expense_extraction",
                        "strict": True,
                        "schema": _STRICT_JSON_SCHEMA,
                    },
                },
            }

        resp = await self._post_provider_request(
            provider=provider,
            url=url,
            headers=headers,
            payload=payload,
            secret_key=api_key,
        )

        try:
            body = resp.json()
            if provider == "gemini":
                raw_content = _extract_gemini_json_text(body)
            else:
                raw_content = body["choices"][0]["message"]["content"]
            parsed_json = json.loads(raw_content) if isinstance(raw_content, str) else raw_content
            return StructuredExtractionOutput.model_validate(parsed_json)
        except Exception as exc:
            logger.warning(f"Voice Intelligence returned non-conforming schema payload: {type(exc).__name__}")
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Received malformed structured draft from voice intelligence provider.",
            )
