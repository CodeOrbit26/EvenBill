"""
EvenBill Voice Phase 2 — Structured Expense Draft & Intelligence Schemas.
Strict schema validation for spoken expense extraction, entity resolution,
split breakdown (Decimal only), clarification prompts, and draft-only responses.
"""

from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from typing import Any, Dict, List, Literal, Optional
from pydantic import BaseModel, ConfigDict, Field, field_validator


VoiceIntent = Literal[
    "CREATE_OR_UPDATE_EXPENSE",
    "CORRECTION",
    "CANCEL_DRAFT",
    "PREPARE_SETTLEMENT",
    "FINANCIAL_QUERY",
    "CHITCHAT_OR_QUESTION",
    "UNSUPPORTED_FINANCIAL_WRITE",
]

VoiceSplitMethod = Literal["EQUAL", "EXACT", "PERCENTAGE", "SHARES"]

VoiceDraftStatus = Literal[
    "EMPTY",
    "NEEDS_CLARIFICATION",
    "READY_FOR_REVIEW",
    "CANCELLED",
]

VoiceRelativeDateHint = Literal[
    "NONE",
    "TODAY",
    "YESTERDAY",
    "DAY_BEFORE_YESTERDAY",
    "TOMORROW",
]


def parse_decimal_string(value: Any) -> Optional[Decimal]:
    """Safely converts numeric string/int/Decimal values without binary float loss."""
    if value is None:
        return None
    if isinstance(value, bool):
        raise ValueError("Boolean is not a valid decimal value.")
    if isinstance(value, float):
        # Convert float representation strictly via string rather than binary approximation
        text = repr(value)
    else:
        text = str(value).strip()
    if not text:
        return None
    # Normalize Devanagari digits (०-९) and strip commas
    devanagari_map = str.maketrans("०१२३४५६७८९", "0123456789")
    cleaned = text.translate(devanagari_map).replace(",", "").strip()
    try:
        dec = Decimal(cleaned)
    except (InvalidOperation, ValueError) as exc:
        raise ValueError(f"Invalid decimal amount '{value}'") from exc
    if not dec.is_finite():
        raise ValueError("Monetary values must be finite.")
    return dec


class VoiceTurnRequest(BaseModel):
    """Client payload submitting a transcribed spoken utterance during an active voice session."""

    model_config = ConfigDict(extra="forbid")

    utterance: str = Field(..., min_length=1, max_length=2000)
    timezone_name: Optional[str] = Field(default=None, max_length=64)
    utc_offset_minutes: Optional[int] = Field(default=None, ge=-720, le=840)
    reference_time: Optional[datetime] = Field(default=None)


class ExtractedPayerMention(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mention: str = Field(..., min_length=1, max_length=120)
    amount: Optional[str] = Field(default=None, max_length=40)


class ExtractedSplitAllocation(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mention: str = Field(..., min_length=1, max_length=120)
    value: Optional[str] = Field(default=None, max_length=40)


class StructuredExtractionOutput(BaseModel):
    """Strict schema expected back from OpenAI structured JSON output."""

    model_config = ConfigDict(extra="forbid")

    intent: VoiceIntent
    amount: Optional[str] = Field(default=None, max_length=40)
    currency: Optional[str] = Field(default=None, max_length=12)
    description: Optional[str] = Field(default=None, max_length=255)
    category: Optional[str] = Field(default=None, max_length=64)
    notes: Optional[str] = Field(default=None, max_length=500)
    expense_date_iso: Optional[str] = Field(default=None, max_length=32)
    relative_date_hint: VoiceRelativeDateHint = Field(default="NONE")
    group_mention: Optional[str] = Field(default=None, max_length=150)
    payer_mentions: List[ExtractedPayerMention] = Field(default_factory=list)
    participant_mentions: List[str] = Field(default_factory=list)
    participants_mode: Literal["UNSPECIFIED", "EXPLICIT", "EVERYONE"] = Field(
        default="UNSPECIFIED"
    )
    split_method: Optional[VoiceSplitMethod] = Field(default=None)
    split_allocations: List[ExtractedSplitAllocation] = Field(default_factory=list)
    replace_payers: bool = Field(default=False)
    replace_participants: bool = Field(default=False)
    replace_split_allocations: bool = Field(default=False)
    clear_fields: List[str] = Field(default_factory=list)
    direct_reply: Optional[str] = Field(default=None, max_length=400)
    recipient_mention: Optional[str] = Field(default=None, max_length=120)
    query_topic: Optional[str] = Field(default=None, max_length=64)


class DraftEntityRef(BaseModel):
    model_config = ConfigDict(extra="forbid")

    user_id: Optional[str] = None
    name: str
    email: Optional[str] = None
    is_current_user: bool = False


class AmbiguousEntityCandidate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: str
    display_name: str
    hint: Optional[str] = None


class AmbiguousEntityMatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    role: Literal["payer", "participant", "group"]
    mention: str
    candidates: List[AmbiguousEntityCandidate] = Field(default_factory=list)


class DraftPayerShare(BaseModel):
    model_config = ConfigDict(extra="forbid")

    user_id: str
    name: str
    amount_paid: Decimal
    is_current_user: bool = False


class DraftSplitShare(BaseModel):
    model_config = ConfigDict(extra="forbid")

    user_id: str
    name: str
    owed_amount: Decimal
    percentage: Optional[Decimal] = None
    share_quantity: Optional[Decimal] = None


class DraftGroupRef(BaseModel):
    model_config = ConfigDict(extra="forbid")

    group_id: str
    name: str
    base_currency: str


class VoiceExpenseDraft(BaseModel):
    """Server-validated, strictly read-only Phase 2 expense draft."""

    model_config = ConfigDict(extra="forbid")

    draft_id: str
    session_id: str
    status: VoiceDraftStatus = "EMPTY"
    draft_only: bool = True
    amount: Optional[Decimal] = None
    currency: str
    currency_explicit: bool = False
    description: Optional[str] = None
    category: str = "GENERAL"
    expense_date: Optional[date] = None
    date_explicit: bool = False
    notes: Optional[str] = None
    group: Optional[DraftGroupRef] = None
    split_method: VoiceSplitMethod = "EQUAL"
    split_method_explicit: bool = False
    payers: List[DraftPayerShare] = Field(default_factory=list)
    participants: List[DraftEntityRef] = Field(default_factory=list)
    splits: List[DraftSplitShare] = Field(default_factory=list)
    missing_fields: List[str] = Field(default_factory=list)
    validation_errors: List[str] = Field(default_factory=list)
    ambiguities: List[AmbiguousEntityMatch] = Field(default_factory=list)
    unresolved_mentions: List[str] = Field(default_factory=list)
    clarification_question: Optional[str] = None
    turn_count: int = 0
    updated_at: datetime

    @field_validator("currency")
    @classmethod
    def _upper_currency(cls, value: str) -> str:
        return value.strip().upper()


class VoiceDraftTurnRecord(BaseModel):
    """Temporary turn trace stored inside Redis context only during an active voice session."""

    model_config = ConfigDict(extra="forbid")

    utterance: str
    intent: VoiceIntent
    assistant_speech: str
    timestamp: datetime


class VoiceSessionDraftContext(BaseModel):
    """Internal ephemeral Redis context capturing raw extracted slots + validated draft state."""

    model_config = ConfigDict(extra="forbid")

    draft_id: str
    session_id: str
    user_id: str
    preferred_language: str = "auto"
    status: VoiceDraftStatus = "EMPTY"
    raw_amount: Optional[Decimal] = None
    currency: str = "USD"
    currency_explicit: bool = False
    description: Optional[str] = None
    category: str = "GENERAL"
    expense_date: Optional[date] = None
    date_explicit: bool = False
    notes: Optional[str] = None
    resolved_group: Optional[DraftGroupRef] = None
    group_mention: Optional[str] = None
    participants_mode: Literal["UNSPECIFIED", "EXPLICIT", "EVERYONE"] = "UNSPECIFIED"
    payer_specs: List[ExtractedPayerMention] = Field(default_factory=list)
    participant_mentions: List[str] = Field(default_factory=list)
    split_method: VoiceSplitMethod = "EQUAL"
    split_method_explicit: bool = False
    split_allocations: List[ExtractedSplitAllocation] = Field(default_factory=list)
    resolved_payers_override: Dict[str, str] = Field(default_factory=dict)
    turns: List[VoiceDraftTurnRecord] = Field(default_factory=list)
    last_clarification: Optional[str] = None
    updated_at: datetime


class VoiceSettlementProposal(BaseModel):
    """Server-verified read-only settlement proposal requiring explicit confirmation."""

    model_config = ConfigDict(extra="forbid")

    recipient_id: str
    recipient_name: str
    amount: Decimal
    currency: str
    verified_owed_amount: Optional[Decimal] = None
    group: Optional[DraftGroupRef] = None
    payment_method: str = "UPI"
    draft_only: bool = True
    ready_for_confirmation: bool = True
    note: Optional[str] = None

    @field_validator("currency")
    @classmethod
    def _upper_settlement_currency(cls, value: str) -> str:
        return value.strip().upper()


class VoiceQueryResult(BaseModel):
    """Read-only authenticated answer to a balance, group, spending, or help question."""

    model_config = ConfigDict(extra="forbid")

    topic: str
    headline: str
    summary: str
    suggested_route: Optional[str] = None
    highlights: List[str] = Field(default_factory=list)


class VoiceTurnResponse(BaseModel):
    """API response after interpreting a spoken expense utterance or clarification reply."""

    model_config = ConfigDict(extra="forbid")

    session_id: str
    intent: VoiceIntent
    draft_only: bool = True
    ready_for_confirmation: bool = False
    clarification_question: Optional[str] = None
    assistant_speech: str
    draft: VoiceExpenseDraft
    settlement_proposal: Optional[VoiceSettlementProposal] = None
    query_result: Optional[VoiceQueryResult] = None
