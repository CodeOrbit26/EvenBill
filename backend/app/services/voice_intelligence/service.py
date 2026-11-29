"""
EvenBill Voice Phase 2 — Expense Intelligence Orchestrator Service.
Strictly draft-only: extracts structured expense drafts, validates entities and
Decimal splits via MoneyEngine, manages Redis session context across workers,
and generates natural multilingual clarifications without mutating the ledger.
"""

from datetime import datetime, timezone
from decimal import Decimal
from typing import Callable, List, Optional, Set, Tuple

from fastapi import HTTPException, status
import httpx
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.rate_limit import SlidingWindowRateLimiter, limiter as default_limiter
from app.core.redis_store import RedisSharedStore, SharedStoreUnavailableError, shared_store
from app.models.user import User
from app.schemas.voice_draft import (
    AmbiguousEntityMatch,
    DraftEntityRef,
    DraftGroupRef,
    DraftPayerShare,
    DraftSplitShare,
    VoiceDraftTurnRecord,
    VoiceExpenseDraft,
    VoiceQueryResult,
    VoiceSessionDraftContext,
    VoiceSettlementProposal,
    VoiceTurnRequest,
    VoiceTurnResponse,
)
from app.services.voice_intelligence.assistant_queries import (
    answer_financial_query,
    build_settlement_proposal,
)
from app.services.voice_intelligence.clarification_generator import (
    build_clarification_or_summary,
)
from app.services.voice_intelligence.context_manager import VoiceDraftContextManager
from app.services.voice_intelligence.date_resolver import local_today_for_user
from app.services.voice_intelligence.entity_resolver import (
    UserVoiceCatalog,
    contact_to_entity_ref,
    load_user_voice_catalog,
    match_group,
    match_person,
)
from app.services.voice_intelligence.intent_extractor import VoiceIntentExtractor
from app.services.voice_intelligence.split_calculator import (
    calculate_draft_splits,
    compute_payer_shares,
    validate_and_quantize_amount,
)


class VoiceExpenseIntelligenceService:
    """Draft-only expense intelligence pipeline backed by shared Redis state."""

    def __init__(
        self,
        *,
        http_client_factory: Optional[Callable[[], httpx.AsyncClient]] = None,
        store: Optional[RedisSharedStore] = None,
        rate_limiter: Optional[SlidingWindowRateLimiter] = None,
    ) -> None:
        self._store = store or shared_store
        self._context_manager = VoiceDraftContextManager(store=self._store)
        self._extractor = VoiceIntentExtractor(http_client_factory=http_client_factory)
        self._rate_limiter = rate_limiter or (
            SlidingWindowRateLimiter(store=self._store) if store is not None else default_limiter
        )

    def set_http_client_factory(
        self, factory: Optional[Callable[[], httpx.AsyncClient]]
    ) -> None:
        self._extractor._http_client_factory = factory

    @staticmethod
    def _unavailable_exc() -> HTTPException:
        return HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Voice coordination store is temporarily unavailable. Please retry shortly.",
        )

    async def _require_active_owned_session(
        self,
        session_id: str,
        user_id: str,
    ) -> dict:
        try:
            sess = await self._store.get_voice_session(session_id)
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        if not sess or sess.get("user_id") != str(user_id):
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Voice session not found or already purged.",
            )

        now_epoch = datetime.now(timezone.utc).timestamp()
        exp_epoch = float(sess.get("expires_at_epoch") or 0)
        if sess.get("status") == "ENDED":
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Voice session has already ended. Start a new voice session to continue.",
            )
        if sess.get("status") == "EXPIRED" or now_epoch >= exp_epoch:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Temporary voice session expired. Start a new voice session.",
            )
        return sess

    async def _enforce_turn_rate_limit(self, user_id: str) -> None:
        if not getattr(settings, "RATE_LIMIT_ENABLED", True):
            return
        strict_shared = self._store.is_production_like() and bool(
            getattr(settings, "VOICE_REQUIRE_SHARED_REDIS", True)
        )
        allowed, retry_after = await self._rate_limiter.is_allowed_async(
            key=str(user_id),
            max_requests=max(10, settings.VOICE_RATE_LIMIT_MAX_REQUESTS * 4),
            window_seconds=max(1, settings.VOICE_RATE_LIMIT_WINDOW_SECONDS),
            scope="voice_turns_user",
            strict=strict_shared,
        )
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Too many voice turns sent too quickly. Retry in {retry_after} seconds.",
                headers={"Retry-After": str(retry_after)},
            )

    async def interpret_turn(
        self,
        *,
        db: AsyncSession,
        user: User,
        session_id: str,
        request: VoiceTurnRequest,
    ) -> VoiceTurnResponse:
        if not settings.VOICE_ASSISTANT_ENABLED:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Voice assistant is temporarily disabled.",
            )
        if not user.is_active:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Account is not eligible for EvenBill Voice.",
            )

        sess = await self._require_active_owned_session(session_id, str(user.id))
        await self._enforce_turn_rate_limit(str(user.id))

        catalog = await load_user_voice_catalog(db, user)
        default_currency = (user.default_currency or "INR").upper()
        preferred_language = str(sess.get("preferred_language") or "auto")
        ref_time = request.reference_time or datetime.now(timezone.utc)
        local_today = local_today_for_user(
            reference_time=ref_time,
            timezone_name=request.timezone_name,
            utc_offset_minutes=request.utc_offset_minutes,
        )

        try:
            ctx = await self._context_manager.load_or_init_context(
                session_id=session_id,
                user_id=str(user.id),
                preferred_language=preferred_language,
                default_currency=default_currency,
            )
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        prior_draft, _ = self._build_draft_from_context(ctx=ctx, catalog=catalog)
        extracted = await self._extractor.extract(
            utterance=request.utterance.strip(),
            context=ctx,
            catalog=catalog,
            local_today=local_today,
        )

        if extracted.intent == "PREPARE_SETTLEMENT":
            draft, _ = self._build_draft_from_context(ctx=ctx, catalog=catalog)
            proposal, clarif, speech = await build_settlement_proposal(
                db=db,
                current_user=user,
                catalog=catalog,
                extracted=extracted,
                default_currency=default_currency,
            )
            self._append_turn(ctx, request.utterance, extracted.intent, speech, ref_time)
            await self._persist_context(ctx, sess)
            return VoiceTurnResponse(
                session_id=session_id,
                intent=extracted.intent,
                draft_only=True,
                ready_for_confirmation=bool(proposal and proposal.ready_for_confirmation),
                clarification_question=clarif,
                assistant_speech=speech,
                draft=draft,
                settlement_proposal=proposal,
            )

        if extracted.intent == "FINANCIAL_QUERY":
            draft, _ = self._build_draft_from_context(ctx=ctx, catalog=catalog)
            query_res: VoiceQueryResult = await answer_financial_query(
                db=db,
                current_user=user,
                catalog=catalog,
                extracted=extracted,
                default_currency=default_currency,
            )
            speech = query_res.summary
            self._append_turn(ctx, request.utterance, extracted.intent, speech, ref_time)
            await self._persist_context(ctx, sess)
            return VoiceTurnResponse(
                session_id=session_id,
                intent=extracted.intent,
                draft_only=True,
                ready_for_confirmation=False,
                clarification_question=None,
                assistant_speech=speech,
                draft=draft,
                query_result=query_res,
            )

        if extracted.intent == "CHITCHAT_OR_QUESTION":
            draft, _ = self._build_draft_from_context(ctx=ctx, catalog=catalog)
            reply = extracted.direct_reply or (
                "I'm ready whenever you want to describe an expense, such as splitting lunch or dinner."
            )
            self._append_turn(ctx, request.utterance, extracted.intent, reply, ref_time)
            await self._persist_context(ctx, sess)
            return VoiceTurnResponse(
                session_id=session_id,
                intent=extracted.intent,
                draft_only=True,
                ready_for_confirmation=draft.status == "READY_FOR_REVIEW",
                clarification_question=draft.clarification_question,
                assistant_speech=reply,
                draft=draft,
            )

        if extracted.intent == "UNSUPPORTED_FINANCIAL_WRITE":
            draft, _ = self._build_draft_from_context(ctx=ctx, catalog=catalog)
            reply = (
                "Phase 2 voice can only prepare and review expense drafts — "
                "saving to the ledger, settling balances, or editing groups is disabled here."
            )
            self._append_turn(ctx, request.utterance, extracted.intent, reply, ref_time)
            await self._persist_context(ctx, sess)
            return VoiceTurnResponse(
                session_id=session_id,
                intent=extracted.intent,
                draft_only=True,
                ready_for_confirmation=False,
                clarification_question=draft.clarification_question,
                assistant_speech=reply,
                draft=draft,
            )

        parse_errors = self._context_manager.apply_extraction(
            ctx=ctx,
            extracted=extracted,
            catalog=catalog,
            reference_time=ref_time,
            timezone_name=request.timezone_name,
            utc_offset_minutes=request.utc_offset_minutes,
            prior_ambiguities=prior_draft.ambiguities,
        )

        draft, everyone_needs_group = self._build_draft_from_context(
            ctx=ctx,
            catalog=catalog,
            extra_errors=parse_errors,
        )

        clarification, assistant_speech = build_clarification_or_summary(
            draft=draft,
            preferred_language=preferred_language,
            everyone_needs_group=everyone_needs_group,
        )
        draft = draft.model_copy(
            update={
                "clarification_question": clarification,
                "turn_count": len(ctx.turns) + 1,
            }
        )
        ctx.status = draft.status
        ctx.last_clarification = clarification
        self._append_turn(ctx, request.utterance, extracted.intent, assistant_speech, ref_time)
        await self._persist_context(ctx, sess)

        return VoiceTurnResponse(
            session_id=session_id,
            intent=extracted.intent,
            draft_only=True,
            ready_for_confirmation=draft.status == "READY_FOR_REVIEW",
            clarification_question=clarification,
            assistant_speech=assistant_speech,
            draft=draft,
        )

    async def get_draft(
        self,
        *,
        db: AsyncSession,
        user: User,
        session_id: str,
    ) -> Optional[VoiceExpenseDraft]:
        await self._require_active_owned_session(session_id, str(user.id))
        try:
            ctx = await self._context_manager.load_existing_context(
                session_id=session_id,
                user_id=str(user.id),
            )
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()
        if ctx is None:
            return None

        catalog = await load_user_voice_catalog(db, user)
        draft, everyone_needs_group = self._build_draft_from_context(ctx=ctx, catalog=catalog)
        clarification, _ = build_clarification_or_summary(
            draft=draft,
            preferred_language=ctx.preferred_language,
            everyone_needs_group=everyone_needs_group,
        )
        return draft.model_copy(update={"clarification_question": clarification})

    async def cancel_draft(
        self,
        *,
        user: User,
        session_id: str,
    ) -> VoiceExpenseDraft:
        sess = await self._require_active_owned_session(session_id, str(user.id))
        try:
            ctx = await self._context_manager.load_existing_context(
                session_id=session_id,
                user_id=str(user.id),
            )
            await self._context_manager.delete_context(session_id)
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

        now = datetime.now(timezone.utc)
        currency = (user.default_currency or "INR").upper()
        return VoiceExpenseDraft(
            draft_id=ctx.draft_id if ctx else session_id,
            session_id=session_id,
            status="CANCELLED",
            draft_only=True,
            currency=ctx.currency if ctx else currency,
            clarification_question=None,
            turn_count=len(ctx.turns) if ctx else 0,
            updated_at=now,
        )

    async def _persist_context(
        self,
        ctx: VoiceSessionDraftContext,
        sess: dict,
    ) -> None:
        exp_epoch = float(sess.get("expires_at_epoch") or 0) or None
        try:
            await self._context_manager.save_context(
                context=ctx,
                expires_at_epoch=exp_epoch,
            )
        except SharedStoreUnavailableError:
            raise self._unavailable_exc()

    @staticmethod
    def _append_turn(
        ctx: VoiceSessionDraftContext,
        utterance: str,
        intent: str,
        speech: str,
        ts: datetime,
    ) -> None:
        max_turns = max(4, settings.VOICE_DRAFT_MAX_TURNS)
        ctx.turns.append(
            VoiceDraftTurnRecord(
                utterance=utterance.strip()[:500],
                intent=intent,  # type: ignore[arg-type]
                assistant_speech=speech[:500],
                timestamp=ts,
            )
        )
        if len(ctx.turns) > max_turns:
            ctx.turns = ctx.turns[-max_turns:]

    @staticmethod
    def _build_draft_from_context(
        *,
        ctx: VoiceSessionDraftContext,
        catalog: UserVoiceCatalog,
        extra_errors: Optional[List[str]] = None,
    ) -> Tuple[VoiceExpenseDraft, bool]:
        validation_errors: List[str] = list(extra_errors or [])
        ambiguities: List[AmbiguousEntityMatch] = []
        unresolved_mentions: List[str] = []
        everyone_needs_group = False

        if ctx.status == "CANCELLED":
            return (
                VoiceExpenseDraft(
                    draft_id=ctx.draft_id,
                    session_id=ctx.session_id,
                    status="CANCELLED",
                    draft_only=True,
                    currency=ctx.currency,
                    turn_count=len(ctx.turns),
                    updated_at=ctx.updated_at,
                ),
                False,
            )

        # 1. Validate group reference strictly against user's active groups
        resolved_group: Optional[DraftGroupRef] = ctx.resolved_group
        if resolved_group is None and ctx.group_mention:
            grp, grp_amb, grp_unres = match_group(ctx.group_mention, catalog)
            if grp is not None:
                resolved_group = grp
                ctx.resolved_group = grp
            elif grp_amb is not None:
                ambiguities.append(grp_amb)
            elif grp_unres is not None:
                unresolved_mentions.append(grp_unres)

        effective_currency = ctx.currency
        currency_explicit = ctx.currency_explicit
        if not currency_explicit and resolved_group is not None:
            effective_currency = resolved_group.base_currency

        # 2. Validate amount & currency minor precision
        quantized_amount, amt_err = validate_and_quantize_amount(
            ctx.raw_amount,
            effective_currency,
        )
        if amt_err:
            validation_errors.append(amt_err)

        # 3. Resolve participants (explicit vs everyone in resolved group)
        resolved_participants: List[DraftEntityRef] = []
        seen_uids: Set[str] = set()
        preferred_gid = resolved_group.group_id if resolved_group else None

        if ctx.participants_mode == "EVERYONE":
            if resolved_group is not None:
                group_rec = next(
                    (g for g in catalog.groups if g.group_id == resolved_group.group_id),
                    None,
                )
                if group_rec:
                    for uid in group_rec.member_ids:
                        c = catalog.contacts_by_id.get(uid)
                        if c and uid not in seen_uids:
                            seen_uids.add(uid)
                            resolved_participants.append(contact_to_entity_ref(c))
            elif not any(a.role == "group" for a in ambiguities) and not ctx.group_mention:
                everyone_needs_group = True

        for mention in ctx.participant_mentions:
            contact, amb, unres = match_person(
                mention,
                catalog,
                role="participant",
                preferred_group_id=preferred_gid,
            )
            if amb is not None:
                ambiguities.append(amb)
            elif unres is not None or contact is None:
                unresolved_mentions.append(mention)
            elif contact.user_id not in seen_uids:
                seen_uids.add(contact.user_id)
                resolved_participants.append(contact_to_entity_ref(contact))

        # 4. Resolve and validate payer(s)
        payers, payer_unres, payer_ambs, payer_errs = compute_payer_shares(
            payer_specs=ctx.payer_specs,
            total_amount=quantized_amount,
            currency=effective_currency,
            catalog=catalog,
            preferred_group_id=preferred_gid,
        )
        unresolved_mentions.extend(u for u in payer_unres if u not in unresolved_mentions)
        ambiguities.extend(payer_ambs)
        validation_errors.extend(payer_errs)

        # 5. Compute & validate splits via MoneyEngine
        splits, split_unres, split_ambs, split_errs = calculate_draft_splits(
            total_amount=quantized_amount,
            currency=effective_currency,
            split_method=ctx.split_method,
            participants=resolved_participants,
            split_allocations=ctx.split_allocations,
            catalog=catalog,
            preferred_group_id=preferred_gid,
        )
        unresolved_mentions.extend(u for u in split_unres if u not in unresolved_mentions)
        ambiguities.extend(split_ambs)
        validation_errors.extend(split_errs)

        # 6. Identify missing core fields without overlapping ambiguity/errors
        missing_fields: List[str] = []
        if quantized_amount is None:
            missing_fields.append("amount")
        if not ctx.description or not ctx.description.strip():
            missing_fields.append("description")
        has_payer_issue = any(a.role == "payer" for a in ambiguities) or bool(payer_unres) or bool(payer_errs)
        if not payers and not has_payer_issue:
            missing_fields.append("payer")
        has_participant_issue = (
            everyone_needs_group
            or any(a.role == "participant" for a in ambiguities)
            or bool(unresolved_mentions)
        )
        if not resolved_participants and not has_participant_issue:
            missing_fields.append("participants")
        if (
            ctx.split_method in ("EXACT", "PERCENTAGE", "SHARES")
            and quantized_amount is not None
            and resolved_participants
            and not splits
            and not split_errs
            and not split_ambs
            and not split_unres
        ):
            missing_fields.append("split_allocations")

        # 7. Compute draft status
        has_any_expense_signal = any(
            [
                ctx.raw_amount is not None,
                bool(ctx.description),
                bool(ctx.payer_specs),
                bool(ctx.participant_mentions),
                ctx.participants_mode != "UNSPECIFIED",
                bool(ctx.group_mention),
                bool(validation_errors),
            ]
        )
        if not has_any_expense_signal:
            status_val = "EMPTY"
        elif (
            validation_errors
            or ambiguities
            or unresolved_mentions
            or everyone_needs_group
            or missing_fields
        ):
            status_val = "NEEDS_CLARIFICATION"
        else:
            status_val = "READY_FOR_REVIEW"

        draft = VoiceExpenseDraft(
            draft_id=ctx.draft_id,
            session_id=ctx.session_id,
            status=status_val,  # type: ignore[arg-type]
            draft_only=True,
            amount=quantized_amount,
            currency=effective_currency,
            currency_explicit=currency_explicit,
            description=ctx.description,
            category=ctx.category,
            expense_date=ctx.expense_date,
            date_explicit=ctx.date_explicit,
            notes=ctx.notes,
            group=resolved_group,
            split_method=ctx.split_method,
            split_method_explicit=ctx.split_method_explicit,
            payers=payers,
            participants=resolved_participants,
            splits=splits,
            missing_fields=missing_fields,
            validation_errors=validation_errors,
            ambiguities=ambiguities,
            unresolved_mentions=unresolved_mentions,
            clarification_question=ctx.last_clarification,
            turn_count=len(ctx.turns),
            updated_at=ctx.updated_at,
        )
        return draft, everyone_needs_group


voice_expense_intelligence_service = VoiceExpenseIntelligenceService()
