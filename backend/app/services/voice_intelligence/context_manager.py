"""
Ephemeral Multi-Turn Context Management for EvenBill Voice Phase 2.
Persists active session draft context only in shared Redis (never SQL/logs)
so all 4 Uvicorn workers share coherent conversation state and clean up cleanly.
"""

from datetime import datetime, timezone
from typing import List, Optional, Tuple
import uuid

from app.core.config import settings
from app.core.redis_store import RedisSharedStore, SharedStoreUnavailableError, shared_store
from app.schemas.voice_draft import (
    AmbiguousEntityMatch,
    ExtractedPayerMention,
    ExtractedSplitAllocation,
    StructuredExtractionOutput,
    VoiceDraftTurnRecord,
    VoiceSessionDraftContext,
    parse_decimal_string,
)
from app.services.voice_intelligence.date_resolver import local_today_for_user, resolve_expense_date
from app.services.voice_intelligence.entity_resolver import (
    UserVoiceCatalog,
    is_everyone_alias,
    is_self_alias,
    match_group,
    normalize_phrase,
)
from app.services.voice_intelligence.split_calculator import normalize_currency_code


class VoiceDraftContextManager:
    """Manages temporary Redis-backed expense draft context per active voice session."""

    def __init__(self, store: Optional[RedisSharedStore] = None) -> None:
        self._store = store or shared_store

    async def load_or_init_context(
        self,
        *,
        session_id: str,
        user_id: str,
        preferred_language: str,
        default_currency: str,
    ) -> VoiceSessionDraftContext:
        raw = await self._store.get_voice_draft(session_id)
        if raw:
            ctx = VoiceSessionDraftContext.model_validate_json(raw)
            if ctx.user_id == str(user_id):
                return ctx
        now = datetime.now(timezone.utc)
        return VoiceSessionDraftContext(
            draft_id=str(uuid.uuid4()),
            session_id=session_id,
            user_id=str(user_id),
            preferred_language=preferred_language,
            currency=(default_currency or "INR").upper(),
            updated_at=now,
        )

    async def load_existing_context(
        self,
        *,
        session_id: str,
        user_id: str,
    ) -> Optional[VoiceSessionDraftContext]:
        raw = await self._store.get_voice_draft(session_id)
        if not raw:
            return None
        ctx = VoiceSessionDraftContext.model_validate_json(raw)
        if ctx.user_id != str(user_id):
            return None
        return ctx

    async def save_context(
        self,
        *,
        context: VoiceSessionDraftContext,
        expires_at_epoch: Optional[float],
    ) -> None:
        now_epoch = datetime.now(timezone.utc).timestamp()
        remaining = int(expires_at_epoch - now_epoch) if expires_at_epoch else settings.VOICE_SESSION_TTL_SECONDS
        ttl_seconds = max(60, remaining + 300)
        await self._store.save_voice_draft(
            context.session_id,
            context.model_dump_json(),
            ttl_seconds=ttl_seconds,
        )

    async def delete_context(self, session_id: str) -> None:
        await self._store.delete_voice_draft(session_id)

    def apply_extraction(
        self,
        *,
        ctx: VoiceSessionDraftContext,
        extracted: StructuredExtractionOutput,
        catalog: UserVoiceCatalog,
        reference_time: Optional[datetime],
        timezone_name: Optional[str],
        utc_offset_minutes: Optional[int],
        prior_ambiguities: Optional[List[AmbiguousEntityMatch]] = None,
    ) -> List[str]:
        """
        Merges new structured entities/corrections into the temporary session context.
        Returns any immediate extraction/parse validation errors.
        """
        errors: List[str] = []
        prior_ambiguities = prior_ambiguities or []
        now = reference_time or datetime.now(timezone.utc)
        ctx.updated_at = now

        if extracted.intent == "CANCEL_DRAFT":
            ctx.status = "CANCELLED"
            return errors

        if extracted.intent in ("CHITCHAT_OR_QUESTION", "UNSUPPORTED_FINANCIAL_WRITE"):
            return errors

        # Reset previously cancelled draft if user begins a new expense cleanly
        if ctx.status == "CANCELLED" and extracted.intent == "CREATE_OR_UPDATE_EXPENSE":
            fresh_id = str(uuid.uuid4())
            ctx.draft_id = fresh_id
            ctx.status = "EMPTY"
            ctx.raw_amount = None
            ctx.currency = catalog.current_user and ctx.currency or "INR"
            ctx.currency_explicit = False
            ctx.description = None
            ctx.category = "GENERAL"
            ctx.expense_date = None
            ctx.date_explicit = False
            ctx.notes = None
            ctx.resolved_group = None
            ctx.group_mention = None
            ctx.participants_mode = "UNSPECIFIED"
            ctx.payer_specs = []
            ctx.participant_mentions = []
            ctx.split_method = "EQUAL"
            ctx.split_method_explicit = False
            ctx.split_allocations = []

        # 1. Explicit field clears requested on correction
        for field in extracted.clear_fields:
            f = field.strip().lower()
            if f == "group":
                ctx.resolved_group = None
                ctx.group_mention = None
            elif f == "notes":
                ctx.notes = None
            elif f == "description":
                ctx.description = None
            elif f == "payers":
                ctx.payer_specs = []
            elif f == "participants":
                ctx.participant_mentions = []
                ctx.participants_mode = "UNSPECIFIED"
            elif f == "split_allocations":
                ctx.split_allocations = []
            elif f == "date":
                ctx.expense_date = None
                ctx.date_explicit = False

        # 2. Monetary amount
        if extracted.amount is not None and extracted.amount.strip():
            try:
                parsed_amt = parse_decimal_string(extracted.amount)
                if parsed_amt is not None:
                    ctx.raw_amount = parsed_amt
            except ValueError as exc:
                errors.append(str(exc))

        # 3. Currency
        if extracted.currency is not None and extracted.currency.strip():
            norm_curr, is_exp, curr_err = normalize_currency_code(
                extracted.currency,
                ctx.currency,
            )
            if curr_err:
                errors.append(curr_err)
            else:
                ctx.currency = norm_curr
                ctx.currency_explicit = is_exp

        # 4. Description, category, notes
        if extracted.description and extracted.description.strip():
            ctx.description = extracted.description.strip()
        if extracted.category and extracted.category.strip():
            ctx.category = extracted.category.strip().upper()[:64]
        if extracted.notes and extracted.notes.strip():
            ctx.notes = extracted.notes.strip()

        # 5. Date resolution in user timezone
        resolved_dt, dt_explicit, dt_err = resolve_expense_date(
            reference_time=now,
            timezone_name=timezone_name,
            utc_offset_minutes=utc_offset_minutes,
            expense_date_iso=extracted.expense_date_iso,
            relative_date_hint=extracted.relative_date_hint,
        )
        if dt_err:
            errors.append(dt_err)
        elif resolved_dt is not None:
            ctx.expense_date = resolved_dt
            ctx.date_explicit = dt_explicit
        elif ctx.expense_date is None and ctx.raw_amount is not None:
            ctx.expense_date = local_today_for_user(
                reference_time=now,
                timezone_name=timezone_name,
                utc_offset_minutes=utc_offset_minutes,
            )

        # 6. Group mention
        if extracted.group_mention and extracted.group_mention.strip():
            mention_text = extracted.group_mention.strip()
            ctx.group_mention = mention_text
            res_grp, grp_amb, _ = match_group(mention_text, catalog)
            ctx.resolved_group = res_grp
            if grp_amb is not None:
                # Preserve group_mention so draft builder reports exact ambiguity
                ctx.resolved_group = None

        # 7. Check whether turn disambiguates prior ambiguities cleanly
        _disambiguate_from_prior(
            ctx=ctx,
            extracted=extracted,
            prior_ambiguities=prior_ambiguities,
        )

        # 8. Payers
        if extracted.payer_mentions:
            if extracted.replace_payers or extracted.intent == "CORRECTION":
                ctx.payer_specs = list(extracted.payer_mentions)
            else:
                existing_keys = {normalize_phrase(p.mention): idx for idx, p in enumerate(ctx.payer_specs)}
                for p in extracted.payer_mentions:
                    pk = normalize_phrase(p.mention)
                    if pk in existing_keys:
                        ctx.payer_specs[existing_keys[pk]] = p
                    else:
                        ctx.payer_specs.append(p)

        # 9. Participants & "everyone" mode
        if extracted.participants_mode == "EVERYONE":
            ctx.participants_mode = "EVERYONE"
            if extracted.replace_participants:
                ctx.participant_mentions = []
        elif extracted.participant_mentions:
            ctx.participants_mode = "EXPLICIT"
            if extracted.replace_participants:
                ctx.participant_mentions = _dedupe_mentions(extracted.participant_mentions)
            else:
                ctx.participant_mentions = _dedupe_mentions(
                    [*ctx.participant_mentions, *extracted.participant_mentions]
                )

        # Auto-include payer(s) in participants when user clearly said "between Rahul and Aman"
        # and payer was "me", ONLY if explicit "me" isn't skipped? Wait: don't assume payer
        # participated unless user included them or said "with Rahul" / "between me and Rahul"!

        # 10. Split method & allocations
        if extracted.split_method is not None:
            ctx.split_method = extracted.split_method
            ctx.split_method_explicit = True
        if extracted.split_allocations:
            if extracted.replace_split_allocations or extracted.intent == "CORRECTION":
                ctx.split_allocations = list(extracted.split_allocations)
            else:
                by_key = {normalize_phrase(a.mention): idx for idx, a in enumerate(ctx.split_allocations)}
                for a in extracted.split_allocations:
                    ak = normalize_phrase(a.mention)
                    if ak in by_key:
                        ctx.split_allocations[by_key[ak]] = a
                    else:
                        ctx.split_allocations.append(a)
            # Ensure mentioned split targets also participate when EXPLICIT
            if ctx.participants_mode == "UNSPECIFIED":
                ctx.participants_mode = "EXPLICIT"
            if ctx.participants_mode == "EXPLICIT":
                ctx.participant_mentions = _dedupe_mentions(
                    [*ctx.participant_mentions, *(a.mention for a in ctx.split_allocations)]
                )

        return errors


def _dedupe_mentions(mentions: List[str]) -> List[str]:
    seen = set()
    ordered: List[str] = []
    for raw in mentions:
        cleaned = (raw or "").strip()
        if not cleaned or is_everyone_alias(cleaned):
            continue
        key = "me" if is_self_alias(cleaned) else normalize_phrase(cleaned)
        if key not in seen:
            seen.add(key)
            ordered.append(cleaned)
    return ordered


def _disambiguate_from_prior(
    *,
    ctx: VoiceSessionDraftContext,
    extracted: StructuredExtractionOutput,
    prior_ambiguities: List[AmbiguousEntityMatch],
) -> None:
    """
    If user previously had an ambiguous match (e.g. 'Rahul') and now supplies one
    of the candidates (e.g. 'Rahul Sharma'), replace the ambiguous token cleanly.
    """
    if not prior_ambiguities:
        return

    incoming_texts = [
        *(p.mention for p in extracted.payer_mentions),
        *extracted.participant_mentions,
        *(a.mention for a in extracted.split_allocations),
    ]
    for amb in prior_ambiguities:
        if amb.role == "group":
            continue
        amb_norm = normalize_phrase(amb.mention)
        matched_candidate: Optional[str] = None
        for cand in amb.candidates:
            cand_norm = normalize_phrase(cand.display_name)
            for inc in incoming_texts:
                inc_norm = normalize_phrase(inc)
                if inc_norm == cand_norm or (
                    len(inc_norm) >= 2 and inc_norm != amb_norm and inc_norm in cand_norm
                ):
                    matched_candidate = cand.display_name
                    break
            if matched_candidate:
                break

        if not matched_candidate:
            continue

        if amb.role == "payer":
            ctx.payer_specs = [
                ExtractedPayerMention(
                    mention=(matched_candidate if normalize_phrase(p.mention) == amb_norm else p.mention),
                    amount=p.amount,
                )
                for p in ctx.payer_specs
            ]
        elif amb.role == "participant":
            ctx.participant_mentions = _dedupe_mentions(
                [
                    matched_candidate if normalize_phrase(m) == amb_norm else m
                    for m in ctx.participant_mentions
                ]
            )
            ctx.split_allocations = [
                ExtractedSplitAllocation(
                    mention=(matched_candidate if normalize_phrase(a.mention) == amb_norm else a.mention),
                    value=a.value,
                )
                for a in ctx.split_allocations
            ]
