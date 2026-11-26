"""
Split Calculation & Monetary Validation for EvenBill Voice Phase 2.
Reuses EvenBill's MoneyEngine and Decimal/ISO-4217 rules without
duplicating rounding or remainder distribution arithmetic.
"""

from decimal import Decimal
import re
from typing import Dict, List, Optional, Tuple

from app.core.money import MoneyEngine, get_currency_decimals, quantize_currency
from app.schemas.voice_draft import (
    DraftEntityRef,
    DraftPayerShare,
    DraftSplitShare,
    ExtractedPayerMention,
    ExtractedSplitAllocation,
    VoiceSplitMethod,
    parse_decimal_string,
)
from app.services.voice_intelligence.entity_resolver import (
    ContactRecord,
    UserVoiceCatalog,
    match_person,
)


_CURRENCY_ALIASES: Dict[str, str] = {
    "INR": "INR",
    "RS": "INR",
    "RS.": "INR",
    "RUPEE": "INR",
    "RUPEES": "INR",
    "RUPAY": "INR",
    "RUPAIYE": "INR",
    "₹": "INR",
    "रुपये": "INR",
    "रुपए": "INR",
    "USD": "USD",
    "DOLLAR": "USD",
    "DOLLARS": "USD",
    "$": "USD",
    "US$": "USD",
    "EUR": "EUR",
    "EURO": "EUR",
    "EUROS": "EUR",
    "€": "EUR",
    "GBP": "GBP",
    "POUND": "GBP",
    "POUNDS": "GBP",
    "£": "GBP",
    "JPY": "JPY",
    "YEN": "JPY",
    "¥": "JPY",
    "AED": "AED",
    "DIRHAM": "AED",
    "DIRHAMS": "AED",
    "CAD": "CAD",
    "AUD": "AUD",
    "SGD": "SGD",
    "CHF": "CHF",
    "CNY": "CNY",
    "YUAN": "CNY",
}


def normalize_currency_code(raw: Optional[str], fallback: str) -> Tuple[str, bool, Optional[str]]:
    """
    Normalizes spoken or ISO currency strings.
    Returns (currency_code, is_explicit, error_msg).
    """
    fb = (fallback or "INR").strip().upper()
    if not raw or not raw.strip():
        return fb, False, None

    cleaned = raw.strip().upper()
    if cleaned in _CURRENCY_ALIASES:
        return _CURRENCY_ALIASES[cleaned], True, None
    if re.fullmatch(r"[A-Z]{3}", cleaned):
        return cleaned, True, None
    return fb, False, f"Unrecognized currency '{raw.strip()}'. Please specify a 3-letter currency like INR or USD."


def validate_and_quantize_amount(
    raw_amount: Optional[Decimal],
    currency: str,
) -> Tuple[Optional[Decimal], Optional[str]]:
    """Validates positive finite Decimal total and currency minor-unit precision."""
    if raw_amount is None:
        return None, None
    if raw_amount <= Decimal("0"):
        return None, "Expense amount must be greater than zero."

    decimals = get_currency_decimals(currency)
    quantized = quantize_currency(raw_amount, currency)
    if decimals == 0 and raw_amount != quantized:
        return None, f"{currency} does not support decimal fractions ({raw_amount})."
    return quantized, None


def compute_payer_shares(
    *,
    payer_specs: List[ExtractedPayerMention],
    total_amount: Optional[Decimal],
    currency: str,
    catalog: UserVoiceCatalog,
    preferred_group_id: Optional[str],
) -> Tuple[List[DraftPayerShare], List[str], List, List[str]]:
    """
    Resolves payers and validates payment amounts against expense total.
    Returns (payer_shares, unresolved_mentions, ambiguities, validation_errors).
    """
    resolved_rows: List[Tuple[ContactRecord, Optional[Decimal]]] = []
    unresolved: List[str] = []
    ambiguities = []
    errors: List[str] = []
    seen_uids = set()

    for spec in payer_specs:
        contact, amb, unres = match_person(
            spec.mention,
            catalog,
            role="payer",
            preferred_group_id=preferred_group_id,
        )
        if amb is not None:
            ambiguities.append(amb)
            continue
        if unres is not None or contact is None:
            unresolved.append(spec.mention)
            continue

        parsed_amt: Optional[Decimal] = None
        if spec.amount is not None and spec.amount.strip():
            try:
                parsed_amt = parse_decimal_string(spec.amount)
            except ValueError as exc:
                errors.append(str(exc))
                continue
            if parsed_amt is not None and parsed_amt <= Decimal("0"):
                errors.append(f"Payer amount for {contact.full_name} must be positive.")
                continue

        if contact.user_id in seen_uids:
            # Merge duplicate explicit payer entry cleanly if same user appeared twice
            for idx, (existing_c, existing_amt) in enumerate(resolved_rows):
                if existing_c.user_id == contact.user_id:
                    merged_amt = (
                        (existing_amt or Decimal("0")) + (parsed_amt or Decimal("0"))
                        if (existing_amt is not None or parsed_amt is not None)
                        else None
                    )
                    resolved_rows[idx] = (existing_c, merged_amt)
            continue

        seen_uids.add(contact.user_id)
        resolved_rows.append((contact, parsed_amt))

    if not resolved_rows or ambiguities or unresolved:
        return [], unresolved, ambiguities, errors

    if total_amount is None:
        shares = [
            DraftPayerShare(
                user_id=c.user_id,
                name="You" if c.is_current_user else c.full_name,
                amount_paid=quantize_currency(amt, currency) if amt is not None else Decimal("0"),
                is_current_user=c.is_current_user,
            )
            for c, amt in resolved_rows
        ]
        return shares, unresolved, ambiguities, errors

    if len(resolved_rows) == 1:
        c, amt = resolved_rows[0]
        if amt is not None:
            q_paid = quantize_currency(amt, currency)
            if q_paid != total_amount:
                errors.append(
                    f"{'You' if c.is_current_user else c.full_name} paid {q_paid} {currency}, "
                    f"which conflicts with the {total_amount} {currency} expense total."
                )
        shares = [
            DraftPayerShare(
                user_id=c.user_id,
                name="You" if c.is_current_user else c.full_name,
                amount_paid=total_amount,
                is_current_user=c.is_current_user,
            )
        ]
        return shares, unresolved, ambiguities, errors

    # Multi-payer case requires explicit positive amounts summing to total
    if any(amt is None for _, amt in resolved_rows):
        errors.append(
            "Multiple payers were mentioned without exact paid amounts. Please share how much each person paid."
        )
        return [], unresolved, ambiguities, errors

    q_total_paid = Decimal("0")
    shares = []
    for c, amt in resolved_rows:
        q_amt = quantize_currency(amt, currency)
        q_total_paid += q_amt
        shares.append(
            DraftPayerShare(
                user_id=c.user_id,
                name="You" if c.is_current_user else c.full_name,
                amount_paid=q_amt,
                is_current_user=c.is_current_user,
            )
        )

    if q_total_paid != total_amount:
        diff = total_amount - q_total_paid
        errors.append(
            f"Payer amounts sum to {q_total_paid} {currency}, which does not match "
            f"the total {total_amount} {currency} (difference: {diff} {currency})."
        )

    return shares, unresolved, ambiguities, errors


def calculate_draft_splits(
    *,
    total_amount: Optional[Decimal],
    currency: str,
    split_method: VoiceSplitMethod,
    participants: List[DraftEntityRef],
    split_allocations: List[ExtractedSplitAllocation],
    catalog: UserVoiceCatalog,
    preferred_group_id: Optional[str],
) -> Tuple[List[DraftSplitShare], List[str], List, List[str]]:
    """
    Delegates split arithmetic directly to MoneyEngine using Decimal precision.
    Returns (split_shares, unresolved_mentions, ambiguities, validation_errors).
    """
    if total_amount is None or not participants:
        return [], [], [], []

    name_by_uid: Dict[str, str] = {
        p.user_id: p.name for p in participants if p.user_id is not None
    }
    participant_ids = [p.user_id for p in participants if p.user_id is not None]
    unresolved: List[str] = []
    ambiguities = []
    errors: List[str] = []

    if split_method == "EQUAL":
        try:
            results = MoneyEngine.split_equally(
                total_amount=total_amount,
                currency=currency,
                participant_ids=participant_ids,
                sort_by_id=True,
            )
        except ValueError as exc:
            return [], [], [], [str(exc)]
        return (
            [
                DraftSplitShare(
                    user_id=r.user_id,
                    name=name_by_uid.get(r.user_id, "User"),
                    owed_amount=r.amount,
                )
                for r in results
            ],
            [],
            [],
            [],
        )

    if not split_allocations:
        return [], [], [], []

    # Resolve allocation mentions
    alloc_values: Dict[str, Decimal] = {}
    for alloc in split_allocations:
        contact, amb, unres = match_person(
            alloc.mention,
            catalog,
            role="participant",
            preferred_group_id=preferred_group_id,
        )
        if amb is not None:
            ambiguities.append(amb)
            continue
        if unres is not None or contact is None:
            unresolved.append(alloc.mention)
            continue
        if contact.user_id not in name_by_uid:
            name_by_uid[contact.user_id] = (
                "You" if contact.is_current_user else contact.full_name
            )
        if alloc.value is None or not alloc.value.strip():
            errors.append(
                f"Missing {split_method.lower()} split value for {name_by_uid[contact.user_id]}."
            )
            continue
        try:
            dec_val = parse_decimal_string(alloc.value)
        except ValueError as exc:
            errors.append(str(exc))
            continue
        if dec_val is None:
            errors.append(
                f"Invalid split value for {name_by_uid[contact.user_id]}."
            )
            continue
        alloc_values[contact.user_id] = dec_val

    if ambiguities or unresolved or errors:
        return [], unresolved, ambiguities, errors

    # Require every participant in non-equal draft to have an allocation value (or warn clearly)
    missing_alloc_names = [
        name_by_uid[uid] for uid in participant_ids if uid not in alloc_values
    ]
    if missing_alloc_names and len(alloc_values) < len(participant_ids):
        errors.append(
            f"Please provide {split_method.lower()} split values for {', '.join(missing_alloc_names)} as well."
        )
        return [], [], [], errors

    try:
        if split_method == "EXACT":
            results = MoneyEngine.validate_exact_splits(
                total_amount=total_amount,
                currency=currency,
                exact_amounts=alloc_values,
            )
            return (
                [
                    DraftSplitShare(
                        user_id=r.user_id,
                        name=name_by_uid.get(r.user_id, "User"),
                        owed_amount=r.amount,
                    )
                    for r in results
                ],
                [],
                [],
                [],
            )

        if split_method == "PERCENTAGE":
            results = MoneyEngine.split_by_percentages(
                total_amount=total_amount,
                currency=currency,
                percentages=alloc_values,
            )
            return (
                [
                    DraftSplitShare(
                        user_id=r.user_id,
                        name=name_by_uid.get(r.user_id, "User"),
                        owed_amount=r.amount,
                        percentage=r.share_value,
                    )
                    for r in results
                ],
                [],
                [],
                [],
            )

        if split_method == "SHARES":
            results = MoneyEngine.split_by_shares(
                total_amount=total_amount,
                currency=currency,
                shares=alloc_values,
            )
            return (
                [
                    DraftSplitShare(
                        user_id=r.user_id,
                        name=name_by_uid.get(r.user_id, "User"),
                        owed_amount=r.amount,
                        share_quantity=r.share_value,
                    )
                    for r in results
                ],
                [],
                [],
                [],
            )
    except ValueError as exc:
        return [], [], [], [str(exc)]

    return [], [], [], [f"Unsupported split method '{split_method}'."]
