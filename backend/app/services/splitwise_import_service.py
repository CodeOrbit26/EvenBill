"""
EvenBill Splitwise Historical CSV Import Service

Authoritative backend parser, name-based identity resolver, preview builder,
idempotent atomic importer, and mandatory post-import ledger reconciliation engine.
"""

from __future__ import annotations

import csv
import hashlib
import io
import json
import re
import uuid
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
from typing import Any, Dict, List, Optional, Set, Tuple

from fastapi import HTTPException, status
from sqlalchemy import and_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core.config import settings
from app.core.money import CURRENCY_DECIMALS, quantize_currency
from app.core.redis_store import shared_store
from app.core.security import SecurityUtils
from app.models.audit import FinancialAuditLog
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.friendship import Friendship
from app.models.group import Group, GroupMember
from app.models.historical_import import (
    HistoricalBalanceAdjustment,
    HistoricalBalanceEntry,
    HistoricalImportBatch,
    HistoricalImportRow,
)
from app.models.settlement import Settlement
from app.models.user import User
from app.schemas.splitwise_import import (
    HistoricalImportBatchSummary,
    ImportMemberMappingItem,
    ImportRowDiagnosticItem,
    MatchingGroupOption,
    MemberBalanceReconciliationItem,
    MemberCandidateItem,
    ReconciliationChecksSummary,
    SplitwiseImportExecuteResponse,
    SplitwiseImportPreviewResponse,
    SplitwiseImportRequest,
    SplitwiseImportTargetGroupPreview,
)
from app.services.fx_service import FXService, UnsupportedCurrencyPairError
from app.services.ledger_service import LedgerService
from app.services.notification_service import NotificationService


_MAX_ROW_TOLERANCE = Decimal("0.01")
_EQUAL_SPLIT_TOLERANCE = Decimal("0.02")
_REQUIRED_PREFIX_COLS = ["date", "description", "category", "cost", "currency"]
_DEFAULT_GROUP_NAME = "Ghr Ka loan!!"


def normalize_person_name(raw: str) -> str:
    """Normalizes full names for primary matching (case-insensitive + whitespace collapse)."""
    return " ".join((raw or "").strip().split()).casefold()


def normalize_group_name(raw: str) -> str:
    return " ".join((raw or "").strip().split()).casefold()


def mask_email(email: Optional[str]) -> str:
    clean = (email or "").strip()
    if "@" not in clean:
        return ""
    local, domain = clean.split("@", 1)
    if len(local) <= 2:
        masked_local = local[:1] + "***"
    else:
        masked_local = local[:2] + "***"
    return f"{masked_local}@{domain}"


def _parse_decimal(raw: Any, *, field_name: str = "amount") -> Decimal:
    text = str(raw or "").strip()
    if not text:
        raise ValueError(f"Empty {field_name}")
    # Support comma-separated thousands (e.g. "1,132.33") safely
    cleaned = text.replace(",", "").strip()
    # Reject leading/trailing non-numeric symbols except +/-
    if not re.match(r"^[+-]?\d+(?:\.\d+)?$", cleaned):
        raise ValueError(f"Invalid numeric {field_name}: '{text}'")
    try:
        dec = Decimal(cleaned)
    except InvalidOperation as exc:
        raise ValueError(f"Invalid decimal {field_name}: '{text}'") from exc
    if not dec.is_finite():
        raise ValueError(f"Non-finite {field_name}: '{text}'")
    return dec


def _parse_iso_date(raw: str) -> date:
    cleaned = (raw or "").strip()
    if len(cleaned) >= 10:
        # Handle ISO date or YYYY-MM-DD HH:MM:SS cleanly
        try:
            return date.fromisoformat(cleaned[:10])
        except ValueError as exc:
            raise ValueError(f"Invalid date format '{cleaned}' (expected YYYY-MM-DD)") from exc
    raise ValueError(f"Invalid date format '{cleaned}' (expected YYYY-MM-DD)")


def _deterministic_source_row_key(
    *,
    tx_date: date,
    description: str,
    category: str,
    cost: Decimal,
    currency: str,
    contributions: Dict[str, Decimal],
    occurrence_index: int,
) -> str:
    contrib_parts = "|".join(
        f"{normalize_person_name(name)}:{contributions[name]:.2f}"
        for name in sorted(contributions.keys(), key=normalize_person_name)
    )
    payload = (
        f"{tx_date.isoformat()}|{description.strip()}|{category.strip().upper()}|"
        f"{cost:.2f}|{currency.upper().strip()}|{contrib_parts}|{occurrence_index}"
    )
    digest = hashlib.sha256(payload.encode("utf-8")).hexdigest()[:48]
    return f"sw1:{digest}"


def _deterministic_batch_key(
    *,
    group_key: str,
    row_keys: List[str],
    member_mapping: Dict[str, str],
) -> str:
    map_str = "|".join(
        f"{normalize_person_name(k)}={member_mapping.get(k, '')}"
        for k in sorted(member_mapping.keys(), key=normalize_person_name)
    )
    rows_str = ",".join(row_keys)
    payload = f"{group_key}::{map_str}::{rows_str}"
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()[:64]


def _is_eligible_profile(user: User) -> bool:
    email = (user.email or "").strip().lower()
    return (
        bool(user.is_active)
        and getattr(user, "suspended_at", None) is None
        and not email.endswith("@member.evenbill.local")
        and not email.endswith("@anonymized.evenbill.app")
    )


def _historical_timestamp(tx_date: date, row_index: int) -> datetime:
    # Noon UTC prevents local-timezone date drift across UTC-11..UTC+11 while preserving CSV row order
    return datetime(tx_date.year, tx_date.month, tx_date.day, 12, 0, 0, tzinfo=timezone.utc) + timedelta(
        seconds=row_index
    )


@dataclass
class ParsedTransactionRow:
    line_number: int
    source_row_index: int
    source_row_key: str
    tx_date: date
    description: str
    csv_category: str
    normalized_category: str
    cost: Decimal
    currency: str
    row_kind: str  # EXPENSE | PAYMENT
    contributions: Dict[str, Decimal]
    reconstruction_mode: str
    rounding_delta: Decimal = Decimal("0.00")
    payers_csv: List[Tuple[str, Decimal]] = field(default_factory=list)
    splits_csv: List[Tuple[str, Decimal]] = field(default_factory=list)
    payment_payer_csv: Optional[str] = None
    payment_recipient_csv: Optional[str] = None
    ambiguity_reason: Optional[str] = None


@dataclass
class ParsedCsvResult:
    member_columns: List[str]
    currency: str
    valid_rows: List[ParsedTransactionRow]
    invalid_rows: List[ImportRowDiagnosticItem]
    rounding_adjustments: List[ImportRowDiagnosticItem]
    ambiguous_transactions: List[ImportRowDiagnosticItem]
    summary_row_found: bool
    summary_row_balances: Dict[str, Decimal]
    date_start: Optional[date]
    date_end: Optional[date]
    expense_rows_count: int
    payment_rows_count: int
    reconstructed_expense_count: int
    adjustment_expense_count: int
    total_expense_amount: Decimal
    total_payment_amount: Decimal
    computed_csv_balances: Dict[str, Decimal]
    header_errors: List[str] = field(default_factory=list)


class SplitwiseImportService:
    """Parses, validates, resolves member identities, previews, and atomically imports Splitwise CSVs."""

    @staticmethod
    def parse_csv(csv_content: str) -> ParsedCsvResult:
        raw_text = (csv_content or "").lstrip("\ufeff")
        if not raw_text.strip():
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="CSV content is empty.",
            )

        reader = csv.reader(io.StringIO(raw_text))
        all_rows = list(reader)
        if not all_rows:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="CSV contains no header row.",
            )

        raw_header = [col.strip() for col in all_rows[0]]
        if len(raw_header) < 7:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=(
                    "CSV header must include Date, Description, Category, Cost, Currency, "
                    "and at least two member columns."
                ),
            )

        prefix_lower = [c.lower() for c in raw_header[:5]]
        if prefix_lower != _REQUIRED_PREFIX_COLS:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=(
                    "Invalid CSV header. Expected first five columns: "
                    "Date, Description, Category, Cost, Currency."
                ),
            )

        member_columns = [c for c in raw_header[5:]]
        header_errors: List[str] = []
        seen_norm_members: Set[str] = set()
        for col in member_columns:
            norm = normalize_person_name(col)
            if not norm:
                header_errors.append("CSV header contains an empty member column name.")
            elif norm in seen_norm_members:
                header_errors.append(f"CSV header contains duplicate member column '{col}'.")
            else:
                seen_norm_members.add(norm)

        expected_col_count = len(raw_header)
        valid_rows: List[ParsedTransactionRow] = []
        invalid_rows: List[ImportRowDiagnosticItem] = []
        rounding_adjustments: List[ImportRowDiagnosticItem] = []
        ambiguous_transactions: List[ImportRowDiagnosticItem] = []

        summary_row_found = False
        summary_row_balances: Dict[str, Decimal] = {}
        currencies_seen: Set[str] = set()
        occurrence_counts: Dict[str, int] = {}
        computed_balances: Dict[str, Decimal] = {m: Decimal("0.00") for m in member_columns}

        expense_rows_count = 0
        payment_rows_count = 0
        reconstructed_expense_count = 0
        adjustment_expense_count = 0
        total_expense_amount = Decimal("0.00")
        total_payment_amount = Decimal("0.00")
        min_date: Optional[date] = None
        max_date: Optional[date] = None
        tx_seq = 0

        for line_number, raw_row in enumerate(all_rows[1:], start=2):
            if not raw_row or all(not str(cell).strip() for cell in raw_row):
                continue

            if len(raw_row) != expected_col_count:
                invalid_rows.append(
                    ImportRowDiagnosticItem(
                        line_number=line_number,
                        description=(raw_row[1].strip() if len(raw_row) > 1 else ""),
                        issue_type="INVALID",
                        reason=f"Expected {expected_col_count} columns, found {len(raw_row)}.",
                    )
                )
                continue

            date_raw, desc_raw, cat_raw, cost_raw, curr_raw = raw_row[:5]
            desc_clean = desc_raw.strip()
            cat_clean = cat_raw.strip()
            curr_clean = curr_raw.strip().upper()

            # Explicitly exclude summary row (`Total balance`), parsing its figures only for comparison
            if desc_clean.lower() == "total balance":
                summary_row_found = True
                if curr_clean:
                    currencies_seen.add(curr_clean)
                for m_name, cell_val in zip(member_columns, raw_row[5:]):
                    try:
                        summary_row_balances[m_name] = quantize_currency(
                            _parse_decimal(cell_val, field_name=f"summary balance ({m_name})"),
                            curr_clean or "INR",
                        )
                    except ValueError as exc:
                        invalid_rows.append(
                            ImportRowDiagnosticItem(
                                line_number=line_number,
                                description=desc_clean,
                                issue_type="INVALID",
                                reason=str(exc),
                            )
                        )
                continue

            tx_seq += 1
            row_errors: List[str] = []

            parsed_date: Optional[date] = None
            try:
                parsed_date = _parse_iso_date(date_raw)
            except ValueError as exc:
                row_errors.append(str(exc))

            if not desc_clean:
                row_errors.append("Description cannot be empty.")
            elif len(desc_clean) > 255:
                row_errors.append("Description exceeds 255 characters.")

            if not curr_clean or len(curr_clean) != 3 or not curr_clean.isalpha():
                row_errors.append(f"Invalid currency code '{curr_raw}'.")
            elif curr_clean not in CURRENCY_DECIMALS and curr_clean not in FXService._ECB_BENCHMARKS:
                row_errors.append(f"Unsupported currency code '{curr_clean}'.")

            parsed_cost: Optional[Decimal] = None
            try:
                parsed_cost = _parse_decimal(cost_raw, field_name="cost")
                if parsed_cost <= Decimal("0"):
                    row_errors.append(f"Cost must be strictly positive (got {parsed_cost}).")
            except ValueError as exc:
                row_errors.append(str(exc))

            parsed_contribs: Dict[str, Decimal] = {}
            for m_name, cell_raw in zip(member_columns, raw_row[5:]):
                try:
                    val = _parse_decimal(cell_raw, field_name=f"member contribution ({m_name})")
                    parsed_contribs[m_name] = val
                except ValueError as exc:
                    row_errors.append(str(exc))

            if row_errors or parsed_date is None or parsed_cost is None:
                invalid_rows.append(
                    ImportRowDiagnosticItem(
                        line_number=line_number,
                        source_row_index=tx_seq,
                        transaction_date=date_raw.strip(),
                        description=desc_clean or "(empty)",
                        category=cat_clean,
                        cost=parsed_cost,
                        currency=curr_clean or None,
                        issue_type="INVALID",
                        reason="; ".join(row_errors) or "Invalid row data.",
                    )
                )
                continue

            currencies_seen.add(curr_clean)
            quant_cost = quantize_currency(parsed_cost, curr_clean)
            quant_contribs = {
                m: quantize_currency(v, curr_clean) for m, v in parsed_contribs.items()
            }
            if any(quant_contribs[m] != parsed_contribs[m] for m in member_columns):
                invalid_rows.append(
                    ImportRowDiagnosticItem(
                        line_number=line_number,
                        source_row_index=tx_seq,
                        transaction_date=parsed_date.isoformat(),
                        description=desc_clean,
                        category=cat_clean,
                        cost=quant_cost,
                        currency=curr_clean,
                        issue_type="INVALID",
                        reason=f"Precision exceeds allowed minor units for {curr_clean}.",
                        contributions=quant_contribs,
                    )
                )
                continue

            row_sum = sum(quant_contribs.values(), Decimal("0.00"))
            if abs(row_sum) > _MAX_ROW_TOLERANCE:
                invalid_rows.append(
                    ImportRowDiagnosticItem(
                        line_number=line_number,
                        source_row_index=tx_seq,
                        transaction_date=parsed_date.isoformat(),
                        description=desc_clean,
                        category=cat_clean,
                        cost=quant_cost,
                        currency=curr_clean,
                        issue_type="INVALID",
                        reason=(
                            f"Participant contributions sum to {row_sum:.2f} {curr_clean}, "
                            f"exceeding the ±{_MAX_ROW_TOLERANCE:.2f} rounding tolerance."
                        ),
                        contributions=quant_contribs,
                    )
                )
                continue

            rounding_delta = Decimal("0.00")
            if row_sum != Decimal("0.00"):
                # Absorb <= 0.01 rounding residual deterministically so ledger stays strictly zero-sum
                rounding_delta = -row_sum
                non_zero_names = [m for m in member_columns if quant_contribs[m] != Decimal("0.00")]
                if non_zero_names:
                    adjust_member = max(
                        non_zero_names,
                        key=lambda m: (abs(quant_contribs[m]), 1 if quant_contribs[m] > 0 else 0),
                    )
                    quant_contribs[adjust_member] = quantize_currency(
                        quant_contribs[adjust_member] + rounding_delta,
                        curr_clean,
                    )
                    rounding_adjustments.append(
                        ImportRowDiagnosticItem(
                            line_number=line_number,
                            source_row_index=tx_seq,
                            transaction_date=parsed_date.isoformat(),
                            description=desc_clean,
                            category=cat_clean or "General",
                            cost=quant_cost,
                            currency=curr_clean,
                            issue_type="ROUNDING_ADJUSTED",
                            reason=(
                                f"Normalized {row_sum:+.2f} {curr_clean} rounding residual "
                                f"on '{adjust_member}' to enforce zero-sum invariant."
                            ),
                            contributions=quant_contribs,
                        )
                    )

            # Classify row into Payment (Settlement) vs Expense / Historical Balance Adjustment
            pos = [(m, quant_contribs[m]) for m in member_columns if quant_contribs[m] > Decimal("0.00")]
            neg = [(m, quant_contribs[m]) for m in member_columns if quant_contribs[m] < Decimal("0.00")]

            is_payment = cat_clean.lower() == "payment"
            if is_payment:
                if len(pos) != 1 or len(neg) != 1 or pos[0][1] != quant_cost or (-neg[0][1]) != quant_cost:
                    invalid_rows.append(
                        ImportRowDiagnosticItem(
                            line_number=line_number,
                            source_row_index=tx_seq,
                            transaction_date=parsed_date.isoformat(),
                            description=desc_clean,
                            category=cat_clean,
                            cost=quant_cost,
                            currency=curr_clean,
                            issue_type="INVALID",
                            reason=(
                                "Payment row must involve exactly one payer (+cost) and "
                                "one recipient (-cost) matching the payment amount."
                            ),
                            contributions=quant_contribs,
                        )
                    )
                    continue

                base_sig = _deterministic_source_row_key(
                    tx_date=parsed_date,
                    description=desc_clean,
                    category="PAYMENT",
                    cost=quant_cost,
                    currency=curr_clean,
                    contributions=quant_contribs,
                    occurrence_index=0,
                )
                occ = occurrence_counts.get(base_sig, 0) + 1
                occurrence_counts[base_sig] = occ
                row_key = _deterministic_source_row_key(
                    tx_date=parsed_date,
                    description=desc_clean,
                    category="PAYMENT",
                    cost=quant_cost,
                    currency=curr_clean,
                    contributions=quant_contribs,
                    occurrence_index=occ,
                )
                valid_rows.append(
                    ParsedTransactionRow(
                        line_number=line_number,
                        source_row_index=tx_seq,
                        source_row_key=row_key,
                        tx_date=parsed_date,
                        description=desc_clean,
                        csv_category=cat_clean or "Payment",
                        normalized_category="PAYMENT",
                        cost=quant_cost,
                        currency=curr_clean,
                        row_kind="PAYMENT",
                        contributions=quant_contribs,
                        reconstruction_mode="SETTLEMENT_DIRECT",
                        rounding_delta=rounding_delta,
                        payment_payer_csv=pos[0][0],
                        payment_recipient_csv=neg[0][0],
                    )
                )
                payment_rows_count += 1
                total_payment_amount += quant_cost
            else:
                norm_cat = (cat_clean or "GENERAL").upper().strip()
                base_sig = _deterministic_source_row_key(
                    tx_date=parsed_date,
                    description=desc_clean,
                    category=norm_cat,
                    cost=quant_cost,
                    currency=curr_clean,
                    contributions=quant_contribs,
                    occurrence_index=0,
                )
                occ = occurrence_counts.get(base_sig, 0) + 1
                occurrence_counts[base_sig] = occ
                row_key = _deterministic_source_row_key(
                    tx_date=parsed_date,
                    description=desc_clean,
                    category=norm_cat,
                    cost=quant_cost,
                    currency=curr_clean,
                    contributions=quant_contribs,
                    occurrence_index=occ,
                )

                # Determine whether payer and splits are uniquely reconstructible
                reconstructed_mode: Optional[str] = None
                payers_csv: List[Tuple[str, Decimal]] = []
                splits_csv: List[Tuple[str, Decimal]] = []
                ambiguity_reason: Optional[str] = None

                if len(pos) == 1 and len(neg) >= 1:
                    payer_name, payer_net = pos[0]
                    if payer_net == quant_cost:
                        # Single payer paid 100% on behalf of the negative split beneficiaries (owed_payer = 0)
                        beneficiaries = [(m, -amt) for m, amt in neg]
                        if sum((amt for _, amt in beneficiaries), Decimal("0.00")) == quant_cost:
                            neg_vals = [amt for _, amt in beneficiaries]
                            # Beneficiary shares equal or single debtor: strictly uniquely determined
                            if len(neg_vals) == 1 or (max(neg_vals) - min(neg_vals) <= _EQUAL_SPLIT_TOLERANCE):
                                reconstructed_mode = "EXPENSE_SINGLE_PAYER_FOR_OTHERS"
                                payers_csv = [(payer_name, quant_cost)]
                                splits_csv = beneficiaries
                            else:
                                ambiguity_reason = (
                                    "Beneficiary split shares are unequal and exact split rule is not stored in CSV."
                                )
                    elif Decimal("0.00") < payer_net < quant_cost:
                        implied_payer_share = quantize_currency(quant_cost - payer_net, curr_clean)
                        candidate_splits = [(payer_name, implied_payer_share)] + [
                            (m, -amt) for m, amt in neg
                        ]
                        share_vals = [amt for _, amt in candidate_splits]
                        if (
                            implied_payer_share > Decimal("0.00")
                            and sum(share_vals, Decimal("0.00")) == quant_cost
                            and (max(share_vals) - min(share_vals) <= _EQUAL_SPLIT_TOLERANCE)
                        ):
                            reconstructed_mode = "EXPENSE_SINGLE_PAYER_EQUAL"
                            payers_csv = [(payer_name, quant_cost)]
                            splits_csv = candidate_splits
                        else:
                            ambiguity_reason = (
                                f"Payer/split structure cannot be uniquely reconstructed from CSV net values "
                                f"(cost {quant_cost:.2f}, positive net {payer_net:+.2f}, negative shares "
                                f"{', '.join(f'{m}: {v:+.2f}' for m, v in neg)} — could reflect multi-payer or unequal split)."
                            )
                    else:
                        ambiguity_reason = (
                            f"Positive net contribution {payer_net:+.2f} exceeds expense cost {quant_cost:.2f}; "
                            "cannot map to a single expense payer."
                        )
                else:
                    ambiguity_reason = (
                        f"Transaction has {len(pos)} net creditors and {len(neg)} net debtors; "
                        "individual payer amounts cannot be uniquely derived from CSV."
                    )

                if reconstructed_mode is not None:
                    valid_rows.append(
                        ParsedTransactionRow(
                            line_number=line_number,
                            source_row_index=tx_seq,
                            source_row_key=row_key,
                            tx_date=parsed_date,
                            description=desc_clean,
                            csv_category=cat_clean or "General",
                            normalized_category=norm_cat,
                            cost=quant_cost,
                            currency=curr_clean,
                            row_kind="EXPENSE",
                            contributions=quant_contribs,
                            reconstruction_mode=reconstructed_mode,
                            rounding_delta=rounding_delta,
                            payers_csv=payers_csv,
                            splits_csv=splits_csv,
                        )
                    )
                    reconstructed_expense_count += 1
                else:
                    amb_reason = ambiguity_reason or "Ambiguous multi-payer or custom split."
                    valid_rows.append(
                        ParsedTransactionRow(
                            line_number=line_number,
                            source_row_index=tx_seq,
                            source_row_key=row_key,
                            tx_date=parsed_date,
                            description=desc_clean,
                            csv_category=cat_clean or "General",
                            normalized_category=norm_cat,
                            cost=quant_cost,
                            currency=curr_clean,
                            row_kind="EXPENSE",
                            contributions=quant_contribs,
                            reconstruction_mode="HISTORICAL_BALANCE_ADJUSTMENT",
                            rounding_delta=rounding_delta,
                            ambiguity_reason=amb_reason,
                        )
                    )
                    adjustment_expense_count += 1
                    ambiguous_transactions.append(
                        ImportRowDiagnosticItem(
                            line_number=line_number,
                            source_row_index=tx_seq,
                            transaction_date=parsed_date.isoformat(),
                            description=desc_clean,
                            category=cat_clean or "General",
                            cost=quant_cost,
                            currency=curr_clean,
                            issue_type="AMBIGUOUS",
                            reason=amb_reason,
                            contributions=quant_contribs,
                        )
                    )

                expense_rows_count += 1
                total_expense_amount += quant_cost

            for m_name, contrib_val in quant_contribs.items():
                computed_balances[m_name] += contrib_val
            if min_date is None or parsed_date < min_date:
                min_date = parsed_date
            if max_date is None or parsed_date > max_date:
                max_date = parsed_date

        if len(currencies_seen) > 1:
            header_errors.append(
                f"CSV mixes multiple currencies ({', '.join(sorted(currencies_seen))}); single-currency group export expected."
            )
        resolved_currency = next(iter(currencies_seen), "INR")

        return ParsedCsvResult(
            member_columns=member_columns,
            currency=resolved_currency,
            valid_rows=valid_rows,
            invalid_rows=invalid_rows,
            rounding_adjustments=rounding_adjustments,
            ambiguous_transactions=ambiguous_transactions,
            summary_row_found=summary_row_found,
            summary_row_balances=summary_row_balances,
            date_start=min_date,
            date_end=max_date,
            expense_rows_count=expense_rows_count,
            payment_rows_count=payment_rows_count,
            reconstructed_expense_count=reconstructed_expense_count,
            adjustment_expense_count=adjustment_expense_count,
            total_expense_amount=quantize_currency(total_expense_amount, resolved_currency),
            total_payment_amount=quantize_currency(total_payment_amount, resolved_currency),
            computed_csv_balances={
                m: quantize_currency(v, resolved_currency) for m, v in computed_balances.items()
            },
            header_errors=header_errors,
        )

    @staticmethod
    async def _resolve_target_group(
        db: AsyncSession,
        current_user: User,
        req: SplitwiseImportRequest,
        csv_currency: str,
    ) -> Tuple[Optional[Group], List[GroupMember], SplitwiseImportTargetGroupPreview, List[str]]:
        errors: List[str] = []
        requested_group_name = (req.group_name or "").strip() or _DEFAULT_GROUP_NAME

        if req.group_id:
            grp_res = await db.execute(
                select(Group)
                .where(Group.id == req.group_id, Group.is_archived == False)
                .options(selectinload(Group.members).selectinload(GroupMember.user))
                .execution_options(populate_existing=True)
            )
            group = grp_res.scalar_one_or_none()
            if not group:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Target group not found or archived.",
                )
            active_members = [m for m in group.members if m.is_active and m.user]
            caller_mem = next((m for m in active_members if m.user_id == current_user.id), None)
            if not caller_mem:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Access denied: you are not an active member of this group.",
                )
            if (caller_mem.role or "").upper() not in ("OWNER", "ADMIN"):
                errors.append("Only group owners or admins can import historical group data.")
            if group.base_currency.upper().strip() != csv_currency.upper().strip():
                errors.append(
                    f"Group currency ({group.base_currency}) does not match CSV currency ({csv_currency})."
                )
            preview = SplitwiseImportTargetGroupPreview(
                mode="EXISTING_GROUP",
                group_id=group.id,
                group_name=group.name,
                currency=group.base_currency,
                existing_member_count=len(active_members),
                message=f"Matched existing group '{group.name}' ({len(active_members)} active members).",
            )
            return group, active_members, preview, errors

        # Look up active non-archived groups where current_user is an active member matching group name
        my_groups_stmt = (
            select(Group)
            .join(
                GroupMember,
                and_(
                    GroupMember.group_id == Group.id,
                    GroupMember.user_id == current_user.id,
                    GroupMember.is_active == True,
                ),
            )
            .where(Group.is_archived == False)
            .options(selectinload(Group.members).selectinload(GroupMember.user))
            .execution_options(populate_existing=True)
            .order_by(Group.created_at.desc())
        )
        candidate_groups = list((await db.execute(my_groups_stmt)).scalars().unique().all())
        target_norm = normalize_group_name(requested_group_name)
        matched_groups = [
            g for g in candidate_groups if normalize_group_name(g.name) == target_norm
        ]

        if len(matched_groups) > 1:
            options = [
                MatchingGroupOption(
                    id=g.id,
                    name=g.name,
                    base_currency=g.base_currency,
                    member_count=sum(1 for m in g.members if m.is_active),
                )
                for g in matched_groups
            ]
            errors.append(
                f"Multiple existing groups match '{requested_group_name}'. Select the exact target group."
            )
            preview = SplitwiseImportTargetGroupPreview(
                mode="AMBIGUOUS_GROUP",
                group_id=None,
                group_name=requested_group_name,
                currency=csv_currency,
                matching_groups=options,
                message=f"Multiple groups named '{requested_group_name}' found; explicit group_id is required.",
            )
            return None, [], preview, errors

        if len(matched_groups) == 1:
            group = matched_groups[0]
            active_members = [m for m in group.members if m.is_active and m.user]
            caller_mem = next((m for m in active_members if m.user_id == current_user.id), None)
            if not caller_mem or (caller_mem.role or "").upper() not in ("OWNER", "ADMIN"):
                errors.append("Only group owners or admins can import historical group data.")
            if group.base_currency.upper().strip() != csv_currency.upper().strip():
                errors.append(
                    f"Group currency ({group.base_currency}) does not match CSV currency ({csv_currency})."
                )
            preview = SplitwiseImportTargetGroupPreview(
                mode="EXISTING_GROUP",
                group_id=group.id,
                group_name=group.name,
                currency=group.base_currency,
                existing_member_count=len(active_members),
                message=f"Matched existing group '{group.name}' ({len(active_members)} active members).",
            )
            return group, active_members, preview, errors

        # No existing matching group
        if req.create_group_if_missing:
            preview = SplitwiseImportTargetGroupPreview(
                mode="CREATE_NEW_GROUP",
                group_id=None,
                group_name=requested_group_name,
                currency=csv_currency,
                existing_member_count=0,
                message=(
                    f"Previewing new group '{requested_group_name}' ({csv_currency}). "
                    "All members must map to existing verified accounts."
                ),
            )
            return None, [], preview, errors

        errors.append(
            f"Target group '{requested_group_name}' was not found among your groups. "
            "Enable group creation from preview or select an existing group."
        )
        preview = SplitwiseImportTargetGroupPreview(
            mode="UNRESOLVED_GROUP",
            group_id=None,
            group_name=requested_group_name,
            currency=csv_currency,
            existing_member_count=0,
            message=f"Group '{requested_group_name}' does not exist yet.",
        )
        return None, [], preview, errors

    @staticmethod
    async def _collect_candidate_users(
        db: AsyncSession,
        current_user: User,
        target_group: Optional[Group],
        group_members: List[GroupMember],
        manual_ids: Set[str],
    ) -> Tuple[Dict[str, Tuple[User, str]], List[User]]:
        """
        Collects candidate EvenBill accounts without cross-tenant user enumeration:
        - When targeting an existing group: primarily its active GroupMember records.
        - Also includes caller's shared-group peers and accepted friends (used when creating
          a new group or offering candidate alternatives).
        - For Super Admin users: may also inspect active verified directory profiles when
          resolving new groups.
        """
        candidates_by_id: Dict[str, Tuple[User, str]] = {}
        group_member_users: List[User] = []

        for gm in group_members:
            if gm.is_active and gm.user:
                group_member_users.append(gm.user)
                if _is_eligible_profile(gm.user):
                    src = "AUTHENTICATED_USER" if gm.user.id == current_user.id else "GROUP_MEMBER"
                    candidates_by_id[gm.user.id] = (gm.user, src)

        if _is_eligible_profile(current_user) and current_user.id not in candidates_by_id:
            candidates_by_id[current_user.id] = (current_user, "AUTHENTICATED_USER")

        # Shared group peers + accepted friends (needed for new group creation or peer manual mapping)
        my_group_ids = [
            row[0]
            for row in (
                await db.execute(
                    select(GroupMember.group_id).where(
                        GroupMember.user_id == current_user.id,
                        GroupMember.is_active == True,
                    )
                )
            ).fetchall()
        ]
        peer_ids: Set[str] = set()
        if my_group_ids:
            gm_rows = (
                await db.execute(
                    select(GroupMember.user_id).where(
                        GroupMember.group_id.in_(my_group_ids),
                        GroupMember.is_active == True,
                    )
                )
            ).fetchall()
            peer_ids.update(r[0] for r in gm_rows if r[0])

        fr_rows = (
            await db.execute(
                select(Friendship.user_id, Friendship.friend_id).where(
                    Friendship.status == "ACCEPTED",
                    (Friendship.user_id == current_user.id) | (Friendship.friend_id == current_user.id),
                )
            )
        ).fetchall()
        for u1, u2 in fr_rows:
            peer_ids.add(u2 if u1 == current_user.id else u1)

        if manual_ids:
            peer_ids.update(manual_ids)

        missing_peer_ids = [uid for uid in peer_ids if uid and uid not in candidates_by_id]
        if missing_peer_ids:
            peer_users = (
                await db.execute(select(User).where(User.id.in_(missing_peer_ids)))
            ).scalars().all()
            for u in peer_users:
                if _is_eligible_profile(u):
                    candidates_by_id[u.id] = (u, "CONNECTED_PEER")

        # Super Admin creating a brand-new group can resolve among existing verified users
        caller_email = (current_user.email or "").strip().lower()
        if target_group is None and caller_email in settings.super_admin_emails:
            dir_users = (
                await db.execute(
                    select(User).where(
                        User.is_active == True,
                        User.suspended_at.is_(None),
                        ~User.email.like("%@member.evenbill.local"),
                        ~User.email.like("%@anonymized.evenbill.app"),
                    )
                )
            ).scalars().all()
            for u in dir_users:
                if _is_eligible_profile(u) and u.id not in candidates_by_id:
                    candidates_by_id[u.id] = (u, "ADMIN_DIRECTORY")

        return candidates_by_id, group_member_users

    @staticmethod
    def _resolve_member_mappings(
        *,
        member_columns: List[str],
        current_user: User,
        target_group: Optional[Group],
        group_member_users: List[User],
        candidates_by_id: Dict[str, Tuple[User, str]],
        manual_member_mappings: Dict[str, str],
    ) -> Tuple[List[ImportMemberMappingItem], Dict[str, str], List[str]]:
        mappings: List[ImportMemberMappingItem] = []
        resolved_uid_by_csv: Dict[str, str] = {}
        errors: List[str] = []

        # Normalize manual mappings keys so caller can pass exact or differently cased CSV header
        normalized_manual: Dict[str, str] = {
            normalize_person_name(k): str(v).strip()
            for k, v in (manual_member_mappings or {}).items()
            if str(v or "").strip()
        }

        primary_pool = group_member_users if target_group is not None else [
            u for u, _ in candidates_by_id.values()
        ]
        # Track normalized full_name collisions in primary pool
        by_norm_name: Dict[str, List[User]] = {}
        for u in primary_pool:
            if not _is_eligible_profile(u):
                continue
            by_norm_name.setdefault(normalize_person_name(u.full_name), []).append(u)

        suspended_by_norm: Dict[str, List[User]] = {}
        for u in primary_pool:
            if not _is_eligible_profile(u):
                suspended_by_norm.setdefault(normalize_person_name(u.full_name), []).append(u)

        # Also check peers when missing from target_group so we can explain cleanly
        peer_by_norm: Dict[str, List[User]] = {}
        for u, _ in candidates_by_id.values():
            if _is_eligible_profile(u):
                peer_by_norm.setdefault(normalize_person_name(u.full_name), []).append(u)

        def _make_cand_item(u: User, src_override: Optional[str] = None) -> MemberCandidateItem:
            src = src_override or candidates_by_id.get(u.id, (u, "GROUP_MEMBER"))[1]
            return MemberCandidateItem(
                user_id=u.id,
                full_name=u.full_name,
                masked_email=mask_email(u.email),
                is_authenticated_user=(u.id == current_user.id),
                source=src,
            )

        for csv_name in member_columns:
            norm = normalize_person_name(csv_name)
            manual_uid = normalized_manual.get(norm)
            if manual_uid:
                cand_entry = candidates_by_id.get(manual_uid)
                if cand_entry is None:
                    mappings.append(
                        ImportMemberMappingItem(
                            csv_name=csv_name,
                            normalized_name=norm,
                            status="MISSING",
                            target_user_id=None,
                            target_full_name=None,
                            match_reason="Manually selected user is inactive, suspended, or unavailable.",
                            candidates=[],
                        )
                    )
                    errors.append(f"Invalid manual mapping selected for '{csv_name}'.")
                    continue
                target_u, _ = cand_entry
                if target_group is not None and not any(gm.id == target_u.id for gm in group_member_users):
                    mappings.append(
                        ImportMemberMappingItem(
                            csv_name=csv_name,
                            normalized_name=norm,
                            status="MISSING",
                            target_user_id=None,
                            target_full_name=None,
                            match_reason=f"'{target_u.full_name}' is not an active member of group '{target_group.name}'. Add them to the group first.",
                            candidates=[_make_cand_item(target_u)],
                        )
                    )
                    errors.append(
                        f"Selected user '{target_u.full_name}' for '{csv_name}' is not a member of '{target_group.name}'."
                    )
                    continue
                resolved_uid_by_csv[csv_name] = target_u.id
                mappings.append(
                    ImportMemberMappingItem(
                        csv_name=csv_name,
                        normalized_name=norm,
                        status="MATCHED",
                        target_user_id=target_u.id,
                        target_full_name=target_u.full_name,
                        match_reason="Manually mapped to verified member account.",
                        matched_via_different_email=True,
                        candidates=[_make_cand_item(target_u)],
                    )
                )
                continue

            exact_matches = by_norm_name.get(norm, [])
            if len(exact_matches) == 1:
                target_u = exact_matches[0]
                resolved_uid_by_csv[csv_name] = target_u.id
                is_auth = target_u.id == current_user.id
                mappings.append(
                    ImportMemberMappingItem(
                        csv_name=csv_name,
                        normalized_name=norm,
                        status="MATCHED",
                        target_user_id=target_u.id,
                        target_full_name=target_u.full_name,
                        match_reason=(
                            "Matched authenticated user by normalized full name."
                            if is_auth
                            else "Matched existing member by normalized full name (email-independent)."
                        ),
                        matched_via_different_email=True,
                        candidates=[_make_cand_item(target_u)],
                    )
                )
            elif len(exact_matches) > 1:
                cand_items = [_make_cand_item(u) for u in exact_matches]
                mappings.append(
                    ImportMemberMappingItem(
                        csv_name=csv_name,
                        normalized_name=norm,
                        status="AMBIGUOUS",
                        target_user_id=None,
                        target_full_name=None,
                        match_reason=(
                            f"Multiple active accounts match normalized name '{csv_name}'. "
                            "Manual selection is required before importing."
                        ),
                        candidates=cand_items,
                    )
                )
                errors.append(
                    f"Ambiguous member '{csv_name}' matches {len(exact_matches)} accounts; choose manually."
                )
            elif suspended_by_norm.get(norm):
                mappings.append(
                    ImportMemberMappingItem(
                        csv_name=csv_name,
                        normalized_name=norm,
                        status="SUSPENDED",
                        target_user_id=None,
                        target_full_name=None,
                        match_reason=(
                            f"Matching member '{csv_name}' is suspended or inactive and cannot receive ledger entries."
                        ),
                        candidates=[],
                    )
                )
                errors.append(f"Member '{csv_name}' is suspended or inactive.")
            else:
                # 0 matches: NEVER fuzzy merge similar names and NEVER silently create synthetic users!
                peer_matches = peer_by_norm.get(norm, [])
                if target_group is not None and peer_matches:
                    reason = (
                        f"Missing from group '{target_group.name}' (found existing EvenBill account "
                        "not yet in this group). Add the member to the group first; EvenBill will not "
                        "silently create duplicate users."
                    )
                    cand_items = [_make_cand_item(u, "CONNECTED_PEER") for u in peer_matches]
                else:
                    reason = (
                        f"No matching member '{csv_name}' found in group membership records. "
                        "Add the existing user to the group before importing."
                    )
                    # Expose eligible group members as manual mapping dropdown options only when unambiguous
                    cand_items = [
                        _make_cand_item(u) for u in primary_pool if _is_eligible_profile(u)
                    ]
                mappings.append(
                    ImportMemberMappingItem(
                        csv_name=csv_name,
                        normalized_name=norm,
                        status="MISSING",
                        target_user_id=None,
                        target_full_name=None,
                        match_reason=reason,
                        candidates=cand_items,
                    )
                )
                errors.append(f"Missing target member for CSV column '{csv_name}'.")

        # Enforce 1-to-1 injective mapping (never duplicate authenticated user or any other member)
        seen_uid_owner: Dict[str, str] = {}
        for item in mappings:
            if item.target_user_id:
                if item.target_user_id in seen_uid_owner:
                    prev_col = seen_uid_owner[item.target_user_id]
                    item.status = "DUPLICATE_TARGET"
                    item.match_reason = (
                        f"Duplicate target account already mapped from '{prev_col}'. "
                        "Each CSV column must map to a distinct member."
                    )
                    errors.append(
                        f"Member mapping conflict: '{prev_col}' and '{item.csv_name}' both map to '{item.target_full_name}'."
                    )
                else:
                    seen_uid_owner[item.target_user_id] = item.csv_name

        return mappings, resolved_uid_by_csv, errors

    @classmethod
    async def preview_import(
        cls,
        db: AsyncSession,
        current_user: User,
        req: SplitwiseImportRequest,
    ) -> Tuple[
        SplitwiseImportPreviewResponse,
        ParsedCsvResult,
        Optional[Group],
        Dict[str, str],
        Set[str],
    ]:
        await LedgerService.validate_user_not_suspended_for_mutation(db, current_user.id)

        parsed = cls.parse_csv(req.csv_content)
        file_sha = hashlib.sha256((req.csv_content or "").encode("utf-8")).hexdigest()

        target_group, group_members, group_preview, group_errors = await cls._resolve_target_group(
            db=db,
            current_user=current_user,
            req=req,
            csv_currency=parsed.currency,
        )

        manual_ids = {
            str(v).strip()
            for v in (req.manual_member_mappings or {}).values()
            if str(v or "").strip()
        }
        candidates_by_id, group_member_users = await cls._collect_candidate_users(
            db=db,
            current_user=current_user,
            target_group=target_group,
            group_members=group_members,
            manual_ids=manual_ids,
        )

        member_mappings, resolved_uid_by_csv, mapping_errors = cls._resolve_member_mappings(
            member_columns=parsed.member_columns,
            current_user=current_user,
            target_group=target_group,
            group_member_users=group_member_users,
            candidates_by_id=candidates_by_id,
            manual_member_mappings=req.manual_member_mappings,
        )

        # Duplicate detection against previously imported source rows & idempotency keys
        existing_row_keys: Set[str] = set()
        duplicate_rows: List[ImportRowDiagnosticItem] = []
        pre_balances: Dict[str, Decimal] = {}

        if target_group is not None and parsed.valid_rows:
            row_keys = [r.source_row_key for r in parsed.valid_rows]
            existing_ir_rows = (
                await db.execute(
                    select(HistoricalImportRow.source_row_key).where(
                        HistoricalImportRow.group_id == target_group.id,
                        HistoricalImportRow.source_row_key.in_(row_keys),
                    )
                )
            ).scalars().all()
            existing_row_keys.update(existing_ir_rows)

            existing_exp_keys = (
                await db.execute(
                    select(Expense.idempotency_key).where(
                        Expense.group_id == target_group.id,
                        Expense.idempotency_key.in_(row_keys),
                        Expense.is_deleted == False,
                    )
                )
            ).scalars().all()
            existing_row_keys.update(k for k in existing_exp_keys if k)

            existing_stl_keys = (
                await db.execute(
                    select(Settlement.idempotency_key).where(
                        Settlement.group_id == target_group.id,
                        Settlement.idempotency_key.in_(row_keys),
                        Settlement.is_deleted == False,
                    )
                )
            ).scalars().all()
            existing_row_keys.update(k for k in existing_stl_keys if k)

            net_bals, _, _, _ = await LedgerService.get_group_balances(
                db, target_group.id, preloaded_group=target_group
            )
            pre_balances = dict(net_bals)

        delta_for_new_rows: Dict[str, Decimal] = {m: Decimal("0.00") for m in parsed.member_columns}
        new_rows_to_import_count = 0
        for row in parsed.valid_rows:
            if row.source_row_key in existing_row_keys:
                duplicate_rows.append(
                    ImportRowDiagnosticItem(
                        line_number=row.line_number,
                        source_row_index=row.source_row_index,
                        transaction_date=row.tx_date.isoformat(),
                        description=row.description,
                        category=row.csv_category,
                        cost=row.cost,
                        currency=row.currency,
                        issue_type="DUPLICATE",
                        reason="Source transaction already imported in this group and will be skipped safely.",
                        contributions=row.contributions,
                    )
                )
                continue
            new_rows_to_import_count += 1
            for m_name, val in row.contributions.items():
                delta_for_new_rows[m_name] += val

        reconciliation_rows: List[MemberBalanceReconciliationItem] = []
        for item in member_mappings:
            uid = item.target_user_id
            before = quantize_currency(pre_balances.get(uid, Decimal("0.00")), parsed.currency) if uid else Decimal("0.00")
            csv_full_delta = quantize_currency(parsed.computed_csv_balances.get(item.csv_name, Decimal("0.00")), parsed.currency)
            new_delta = quantize_currency(delta_for_new_rows.get(item.csv_name, Decimal("0.00")), parsed.currency)
            summary_val = parsed.summary_row_balances.get(item.csv_name)
            matches_summary: Optional[bool] = None
            if summary_val is not None:
                matches_summary = abs(csv_full_delta - summary_val) <= _MAX_ROW_TOLERANCE
            reconciliation_rows.append(
                MemberBalanceReconciliationItem(
                    csv_name=item.csv_name,
                    user_id=uid,
                    full_name=item.target_full_name or item.csv_name,
                    currency=parsed.currency,
                    before_balance=before,
                    csv_delta_balance=new_delta,
                    expected_after_balance=quantize_currency(before + new_delta, parsed.currency),
                    summary_row_balance=summary_val,
                    matches_summary_row=matches_summary,
                )
            )

        validation_errors: List[str] = []
        validation_errors.extend(parsed.header_errors)
        validation_errors.extend(group_errors)
        validation_errors.extend(mapping_errors)
        if not req.skip_duplicate_rows and duplicate_rows:
            validation_errors.append(
                f"{len(duplicate_rows)} duplicate source transaction(s) already exist in this group."
            )
        if parsed.invalid_rows:
            validation_errors.append(
                f"{len(parsed.invalid_rows)} invalid CSV row(s) failed financial validation."
            )
        if not parsed.valid_rows:
            validation_errors.append("No valid transaction rows found in CSV.")

        if parsed.summary_row_found:
            for m_name, sum_val in parsed.summary_row_balances.items():
                comp_val = parsed.computed_csv_balances.get(m_name, Decimal("0.00"))
                if abs(comp_val - sum_val) > _MAX_ROW_TOLERANCE:
                    validation_errors.append(
                        f"CSV summary balance mismatch for '{m_name}': transactions sum to {comp_val:+.2f}, summary row says {sum_val:+.2f}."
                    )

        warnings: List[str] = []
        if parsed.ambiguous_transactions:
            warnings.append(
                f"{len(parsed.ambiguous_transactions)} transaction(s) cannot uniquely determine multi-payer/split breakdown "
                "and will be preserved via audited Historical Balance Adjustment entries without fabricating payer data."
            )
        if duplicate_rows:
            warnings.append(
                f"{len(duplicate_rows)} transaction(s) were already imported into this group and will be skipped safely."
            )
        if parsed.rounding_adjustments:
            warnings.append(
                f"{len(parsed.rounding_adjustments)} transaction(s) had a ±0.01 rounding residual normalized to keep sums strictly zero."
            )

        group_identity_key = target_group.id if target_group else f"new:{normalize_group_name(group_preview.group_name)}"
        batch_key = _deterministic_batch_key(
            group_key=group_identity_key,
            row_keys=[r.source_row_key for r in parsed.valid_rows],
            member_mapping=resolved_uid_by_csv,
        )

        can_import = len(validation_errors) == 0
        preview = SplitwiseImportPreviewResponse(
            can_import=can_import,
            batch_key=batch_key,
            source_file_sha256=file_sha,
            target_group=group_preview,
            currency=parsed.currency,
            date_start=parsed.date_start,
            date_end=parsed.date_end,
            total_transaction_rows=len(parsed.valid_rows),
            expense_rows_count=parsed.expense_rows_count,
            payment_rows_count=parsed.payment_rows_count,
            new_rows_to_import_count=new_rows_to_import_count,
            reconstructed_expense_count=parsed.reconstructed_expense_count,
            adjustment_expense_count=parsed.adjustment_expense_count,
            already_imported_count=len(duplicate_rows),
            total_expense_amount=parsed.total_expense_amount,
            total_payment_amount=parsed.total_payment_amount,
            summary_row_found=parsed.summary_row_found,
            summary_row_excluded=True,
            summary_row_balances=parsed.summary_row_balances,
            member_mappings=member_mappings,
            invalid_rows=parsed.invalid_rows,
            duplicate_rows=duplicate_rows,
            ambiguous_transactions=parsed.ambiguous_transactions,
            rounding_adjustments=parsed.rounding_adjustments,
            balance_reconciliation=reconciliation_rows,
            validation_errors=validation_errors,
            warnings=warnings,
        )
        return preview, parsed, target_group, resolved_uid_by_csv, existing_row_keys

    @staticmethod
    def _normalize_category_for_evenbill(csv_category: str, row_kind: str) -> str:
        if row_kind == "PAYMENT":
            return "PAYMENT"
        clean = (csv_category or "GENERAL").strip().upper()
        return clean[:64] if clean else "GENERAL"

    @classmethod
    async def execute_import(
        cls,
        db: AsyncSession,
        current_user: User,
        req: SplitwiseImportRequest,
    ) -> SplitwiseImportExecuteResponse:
        preview, parsed, existing_group, resolved_uid_by_csv, _ = await cls.preview_import(
            db=db,
            current_user=current_user,
            req=req,
        )

        if not preview.can_import:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail={
                    "code": "IMPORT_PREVIEW_VALIDATION_FAILED",
                    "message": preview.validation_errors[0] if preview.validation_errors else "Import preview validation failed.",
                    "validation_errors": preview.validation_errors,
                    "member_mappings": [m.model_dump() for m in preview.member_mappings],
                    "invalid_rows": [r.model_dump(mode="json") for r in preview.invalid_rows],
                },
            )

        created_new_group = False
        target_group = existing_group
        if target_group is None:
            if not req.create_group_if_missing:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Target group does not exist and create_group_if_missing is false.",
                )
            invite_code = SecurityUtils.generate_invite_code(8)
            target_group = Group(
                name=preview.target_group.group_name.strip(),
                group_type="HOME",
                base_currency=parsed.currency,
                simplify_debts=req.simplify_debts,
                invite_code=invite_code,
                created_by=current_user.id,
            )
            db.add(target_group)
            await db.flush()
            created_new_group = True

            # Creator is OWNER; other mapped existing users join as MEMBER
            db.add(GroupMember(group_id=target_group.id, user_id=current_user.id, role="OWNER", is_active=True))
            for csv_name in parsed.member_columns:
                uid = resolved_uid_by_csv[csv_name]
                if uid != current_user.id:
                    db.add(GroupMember(group_id=target_group.id, user_id=uid, role="MEMBER", is_active=True))
            await db.flush()
        else:
            # Lock parent group row in PostgreSQL so concurrent imports serialize safely
            bind = db.get_bind()
            if bind is not None and bind.dialect.name == "postgresql":
                await db.execute(select(Group.id).where(Group.id == target_group.id).with_for_update())

        group_id = target_group.id
        batch_key = _deterministic_batch_key(
            group_key=group_id,
            row_keys=[r.source_row_key for r in parsed.valid_rows],
            member_mapping=resolved_uid_by_csv,
        )

        # Idempotent replay check: return prior completed batch safely without duplicate writes
        existing_batch = (
            await db.execute(
                select(HistoricalImportBatch).where(
                    HistoricalImportBatch.group_id == group_id,
                    HistoricalImportBatch.batch_key == batch_key,
                    HistoricalImportBatch.status == "COMPLETED",
                )
            )
        ).scalar_one_or_none()
        if existing_batch:
            recon_data = json.loads(existing_batch.reconciliation_json or "{}")
            return SplitwiseImportExecuteResponse(
                batch_id=existing_batch.id,
                batch_key=existing_batch.batch_key,
                status=existing_batch.status,
                idempotent_replay=True,
                group_id=group_id,
                group_name=target_group.name,
                currency=target_group.base_currency,
                created_new_group=False,
                imported_expense_count=0,
                imported_adjustment_count=0,
                imported_settlement_count=0,
                skipped_duplicate_count=existing_batch.total_rows_parsed,
                total_expense_records_represented=existing_batch.expense_rows_count,
                total_payment_records_represented=existing_batch.payment_rows_count,
                total_expense_amount=existing_batch.imported_expense_amount,
                total_payment_amount=existing_batch.imported_payment_amount,
                reconciliation_passed=bool(recon_data.get("all_passed", True)),
                reconciliation_checks=ReconciliationChecksSummary(
                    all_passed=bool(recon_data.get("all_passed", True)),
                    checks=dict(recon_data.get("checks", {})),
                    details=list(recon_data.get("details", [])),
                ),
                balance_reconciliation=[
                    MemberBalanceReconciliationItem.model_validate(item)
                    for item in recon_data.get("member_balances", [])
                ],
                ambiguous_transactions=parsed.ambiguous_transactions,
            )

        # Re-read existing row keys inside the locked transaction to support safe resume & prevent duplicates
        existing_keys_in_tx: Set[str] = set()
        if not created_new_group and parsed.valid_rows:
            row_keys = [r.source_row_key for r in parsed.valid_rows]
            existing_ir = (
                await db.execute(
                    select(HistoricalImportRow.source_row_key).where(
                        HistoricalImportRow.group_id == group_id,
                        HistoricalImportRow.source_row_key.in_(row_keys),
                    )
                )
            ).scalars().all()
            existing_keys_in_tx.update(existing_ir)
            existing_exp = (
                await db.execute(
                    select(Expense.idempotency_key).where(
                        Expense.group_id == group_id,
                        Expense.idempotency_key.in_(row_keys),
                        Expense.is_deleted == False,
                    )
                )
            ).scalars().all()
            existing_keys_in_tx.update(k for k in existing_exp if k)
            existing_stl = (
                await db.execute(
                    select(Settlement.idempotency_key).where(
                        Settlement.group_id == group_id,
                        Settlement.idempotency_key.in_(row_keys),
                        Settlement.is_deleted == False,
                    )
                )
            ).scalars().all()
            existing_keys_in_tx.update(k for k in existing_stl if k)

        # Pre-import balances loaded inside same transaction
        pre_balances, _, _, _ = await LedgerService.get_group_balances(db, group_id)

        batch_id = str(uuid.uuid4())
        batch = HistoricalImportBatch(
            id=batch_id,
            group_id=group_id,
            created_by=current_user.id,
            source_provider="SPLITWISE_CSV",
            batch_key=batch_key,
            source_file_name=(req.file_name or "splitwise_export.csv")[:255],
            source_file_sha256=preview.source_file_sha256,
            currency=parsed.currency,
            status="PENDING",
            total_rows_parsed=len(parsed.valid_rows),
            expense_rows_count=parsed.expense_rows_count,
            payment_rows_count=parsed.payment_rows_count,
            reconstructed_expense_count=parsed.reconstructed_expense_count,
            adjustment_expense_count=parsed.adjustment_expense_count,
            imported_expense_amount=parsed.total_expense_amount,
            imported_payment_amount=parsed.total_payment_amount,
            date_start=parsed.date_start,
            date_end=parsed.date_end,
            member_mapping_json=json.dumps(
                [
                    {
                        "csv_name": m.csv_name,
                        "user_id": m.target_user_id,
                        "full_name": m.target_full_name,
                    }
                    for m in preview.member_mappings
                ]
            ),
            reconciliation_json="{}",
        )
        db.add(batch)
        await db.flush()

        imported_expense_count = 0
        imported_adjustment_count = 0
        imported_settlement_count = 0
        skipped_duplicate_count = 0
        expected_delta_by_uid: Dict[str, Decimal] = {
            resolved_uid_by_csv[m]: Decimal("0.00") for m in parsed.member_columns
        }
        inserted_row_audit: List[Dict[str, Any]] = []

        try:
            for row in parsed.valid_rows:
                if row.source_row_key in existing_keys_in_tx:
                    skipped_duplicate_count += 1
                    continue

                tx_dt = _historical_timestamp(row.tx_date, row.source_row_index)
                uid_contribs = {
                    resolved_uid_by_csv[m]: amt for m, amt in row.contributions.items()
                }
                for uid, amt in uid_contribs.items():
                    expected_delta_by_uid[uid] = expected_delta_by_uid.get(uid, Decimal("0.00")) + amt

                entity_type: str
                entity_id: str

                if row.row_kind == "PAYMENT":
                    assert row.payment_payer_csv and row.payment_recipient_csv
                    payer_uid = resolved_uid_by_csv[row.payment_payer_csv]
                    recip_uid = resolved_uid_by_csv[row.payment_recipient_csv]
                    stl = Settlement(
                        idempotency_key=row.source_row_key,
                        group_id=group_id,
                        payer_id=payer_uid,
                        recipient_id=recip_uid,
                        amount=row.cost,
                        currency=row.currency,
                        payment_method="SPLITWISE_IMPORT",
                        transaction_reference=f"splitwise:{row.source_row_key[:24]}",
                        notes=f"Imported historical payment from Splitwise CSV: {row.description}",
                        import_batch_id=batch_id,
                        reconstruction_mode=row.reconstruction_mode,
                        created_by=current_user.id,
                        settled_at=tx_dt,
                    )
                    db.add(stl)
                    await db.flush()
                    entity_type = "SETTLEMENT"
                    entity_id = stl.id
                    imported_settlement_count += 1

                elif row.reconstruction_mode in (
                    "EXPENSE_SINGLE_PAYER_EQUAL",
                    "EXPENSE_SINGLE_PAYER_FOR_OTHERS",
                ):
                    norm_cat = cls._normalize_category_for_evenbill(row.csv_category, row.row_kind)
                    exp_notes = "Imported historical expense from Splitwise CSV."
                    if row.rounding_delta != Decimal("0.00"):
                        exp_notes += f" (Rounding normalized by {row.rounding_delta:+.2f} {row.currency}.)"
                    exp = Expense(
                        idempotency_key=row.source_row_key,
                        transaction_type="EXPENSE",
                        group_id=group_id,
                        created_by=current_user.id,
                        description=row.description,
                        total_amount=row.cost,
                        currency=row.currency,
                        base_currency_amount=row.cost,
                        exchange_rate=Decimal("1.0"),
                        exchange_rate_source="IDENTITY",
                        exchange_rate_timestamp=tx_dt,
                        split_type="EQUAL",
                        category=norm_cat,
                        expense_date=row.tx_date,
                        notes=exp_notes,
                        import_batch_id=batch_id,
                        reconstruction_mode=row.reconstruction_mode,
                        version=1,
                        created_at=tx_dt,
                        updated_at=tx_dt,
                    )
                    db.add(exp)
                    await db.flush()

                    for p_csv, p_amt in row.payers_csv:
                        db.add(
                            ExpensePayer(
                                expense_id=exp.id,
                                user_id=resolved_uid_by_csv[p_csv],
                                amount_paid=p_amt,
                            )
                        )
                    for s_csv, s_amt in row.splits_csv:
                        db.add(
                            ExpenseSplit(
                                expense_id=exp.id,
                                user_id=resolved_uid_by_csv[s_csv],
                                owed_amount=s_amt,
                                share_quantity=Decimal("1"),
                            )
                        )
                    await db.flush()
                    entity_type = "EXPENSE"
                    entity_id = exp.id
                    imported_expense_count += 1

                else:
                    # Audited Historical Balance Adjustment: zero fabricated payers or split guesses
                    norm_cat = cls._normalize_category_for_evenbill(row.csv_category, row.row_kind)
                    adj = HistoricalBalanceAdjustment(
                        idempotency_key=row.source_row_key,
                        batch_id=batch_id,
                        group_id=group_id,
                        created_by=current_user.id,
                        description=row.description,
                        category=norm_cat,
                        original_amount=row.cost,
                        currency=row.currency,
                        base_currency_amount=row.cost,
                        exchange_rate=Decimal("1.0"),
                        adjustment_date=row.tx_date,
                        source_provider="SPLITWISE_CSV",
                        notes=(
                            "Imported historical transaction whose exact payer/split breakdown cannot be "
                            f"uniquely reconstructed from CSV signed nets ({row.ambiguity_reason or 'ambiguous'}). "
                            "Preserves exact per-member balance contributions."
                        ),
                        created_at=tx_dt,
                    )
                    db.add(adj)
                    await db.flush()
                    for uid, net_amt in uid_contribs.items():
                        if net_amt != Decimal("0.00"):
                            db.add(
                                HistoricalBalanceEntry(
                                    adjustment_id=adj.id,
                                    user_id=uid,
                                    net_amount=net_amt,
                                )
                            )
                    await db.flush()
                    entity_type = "HISTORICAL_ADJUSTMENT"
                    entity_id = adj.id
                    imported_adjustment_count += 1

                db.add(
                    HistoricalImportRow(
                        batch_id=batch_id,
                        group_id=group_id,
                        source_row_index=row.source_row_index,
                        source_row_key=row.source_row_key,
                        row_kind=row.row_kind,
                        reconstruction_mode=row.reconstruction_mode,
                        target_entity_type=entity_type,
                        target_entity_id=entity_id,
                        transaction_date=row.tx_date,
                        description=row.description,
                        category=cls._normalize_category_for_evenbill(row.csv_category, row.row_kind),
                        amount=row.cost,
                        currency=row.currency,
                        contributions_json=json.dumps(
                            {uid: str(amt) for uid, amt in uid_contribs.items()}
                        ),
                    )
                )
                inserted_row_audit.append(
                    {
                        "source_row_index": row.source_row_index,
                        "entity_type": entity_type,
                        "entity_id": entity_id,
                    }
                )

            await db.flush()

            # MANDATORY POST-IMPORT LEDGER RECONCILIATION (inside transaction before commit)
            post_balances, _, _, _ = await LedgerService.get_group_balances(db, group_id)

            summary_excluded_in_expenses = (
                await db.execute(
                    select(Expense.id).where(
                        Expense.group_id == group_id,
                        Expense.is_deleted == False,
                        Expense.description == "Total balance",
                    )
                )
            ).scalar_one_or_none() is None

            all_group_member_rows = (
                await db.execute(
                    select(GroupMember.user_id).where(
                        GroupMember.group_id == group_id,
                        GroupMember.is_active == True,
                    )
                )
            ).scalars().all()
            unique_member_uids = set(all_group_member_rows)
            mapped_uids = set(resolved_uid_by_csv.values())

            total_import_rows_db = len(
                (
                    await db.execute(
                        select(HistoricalImportRow.id).where(
                            HistoricalImportRow.group_id == group_id,
                            HistoricalImportRow.source_row_key.in_([r.source_row_key for r in parsed.valid_rows]),
                        )
                    )
                ).scalars().all()
            )
            total_exp_rows_db = (
                await db.execute(
                    select(HistoricalImportRow.id).where(
                        HistoricalImportRow.group_id == group_id,
                        HistoricalImportRow.source_row_key.in_([r.source_row_key for r in parsed.valid_rows]),
                        HistoricalImportRow.row_kind == "EXPENSE",
                    )
                )
            ).scalars().all()
            total_pay_rows_db = (
                await db.execute(
                    select(HistoricalImportRow.id).where(
                        HistoricalImportRow.group_id == group_id,
                        HistoricalImportRow.source_row_key.in_([r.source_row_key for r in parsed.valid_rows]),
                        HistoricalImportRow.row_kind == "PAYMENT",
                    )
                )
            ).scalars().all()

            reconciliation_items: List[MemberBalanceReconciliationItem] = []
            balances_match = True
            for item in preview.member_mappings:
                uid = item.target_user_id
                assert uid is not None
                before = quantize_currency(pre_balances.get(uid, Decimal("0.00")), parsed.currency)
                delta = quantize_currency(expected_delta_by_uid.get(uid, Decimal("0.00")), parsed.currency)
                expected_after = quantize_currency(before + delta, parsed.currency)
                actual_after = quantize_currency(post_balances.get(uid, Decimal("0.00")), parsed.currency)
                diff = quantize_currency(actual_after - expected_after, parsed.currency)
                summary_val = parsed.summary_row_balances.get(item.csv_name)
                if abs(diff) > _MAX_ROW_TOLERANCE:
                    balances_match = False
                matches_summary = (
                    abs(actual_after - summary_val) <= _MAX_ROW_TOLERANCE
                    if (summary_val is not None and before == Decimal("0.00"))
                    else None
                )
                if matches_summary is False:
                    balances_match = False
                reconciliation_items.append(
                    MemberBalanceReconciliationItem(
                        csv_name=item.csv_name,
                        user_id=uid,
                        full_name=item.target_full_name or item.csv_name,
                        currency=parsed.currency,
                        before_balance=before,
                        csv_delta_balance=delta,
                        expected_after_balance=expected_after,
                        actual_after_balance=actual_after,
                        summary_row_balance=summary_val,
                        difference=diff,
                        matches_summary_row=matches_summary,
                    )
                )

            net_sum = sum((quantize_currency(v, parsed.currency) for v in post_balances.values()), Decimal("0.00"))
            checks = {
                "all_source_rows_accounted_for": total_import_rows_db == len(parsed.valid_rows),
                "expense_and_payment_counts_exact": (
                    len(total_exp_rows_db) == parsed.expense_rows_count
                    and len(total_pay_rows_db) == parsed.payment_rows_count
                ),
                "summary_row_excluded": summary_excluded_in_expenses,
                "zero_sum_ledger_invariant": abs(net_sum) == Decimal("0.00"),
                "all_member_balances_reconciled": balances_match,
                "no_duplicate_users": mapped_uids.issubset(unique_member_uids) and len(mapped_uids) == len(parsed.member_columns),
                "zero_unhandled_invalid_rows": len(parsed.invalid_rows) == 0,
            }
            all_passed = all(checks.values())
            details = [
                f"{k}: {'PASS' if v else 'FAIL'}" for k, v in checks.items()
            ]
            if not all_passed:
                await db.rollback()
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail={
                        "code": "IMPORT_RECONCILIATION_FAILED",
                        "message": "Post-import ledger reconciliation failed; transaction rolled back with zero partial writes.",
                        "checks": checks,
                        "balance_reconciliation": [r.model_dump(mode="json") for r in reconciliation_items],
                    },
                )

            batch.status = "COMPLETED"
            batch.completed_at = datetime.now(timezone.utc)
            batch.reconciliation_json = json.dumps(
                {
                    "all_passed": all_passed,
                    "checks": checks,
                    "details": details,
                    "member_balances": [r.model_dump(mode="json") for r in reconciliation_items],
                }
            )

            db.add(
                FinancialAuditLog(
                    entity_type="HISTORICAL_IMPORT",
                    entity_id=batch_id,
                    action="CREATE",
                    performed_by=current_user.id,
                    new_state=json.dumps(
                        {
                            "group_id": group_id,
                            "batch_key": batch_key,
                            "imported_expenses": imported_expense_count,
                            "imported_adjustments": imported_adjustment_count,
                            "imported_settlements": imported_settlement_count,
                            "skipped_duplicates": skipped_duplicate_count,
                            "reconciliation_passed": all_passed,
                        }
                    ),
                )
            )

            await NotificationService.notify_historical_import_completed(
                db,
                batch_id=batch_id,
                group_id=group_id,
                group_name=target_group.name,
                actor=current_user,
                recipient_user_ids=list(mapped_uids),
                expense_count=imported_expense_count + imported_adjustment_count,
                payment_count=imported_settlement_count,
                currency=parsed.currency,
            )

            await db.commit()
        except HTTPException:
            raise
        except Exception as exc:
            await db.rollback()
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Historical import aborted and rolled back cleanly: {exc}",
            ) from exc

        await shared_store.bump_cache_version("sync", mapped_uids | {current_user.id})
        await shared_store.bump_cache_version("notif", mapped_uids | {current_user.id})

        return SplitwiseImportExecuteResponse(
            batch_id=batch_id,
            batch_key=batch_key,
            status="COMPLETED",
            idempotent_replay=False,
            group_id=group_id,
            group_name=target_group.name,
            currency=target_group.base_currency,
            created_new_group=created_new_group,
            imported_expense_count=imported_expense_count,
            imported_adjustment_count=imported_adjustment_count,
            imported_settlement_count=imported_settlement_count,
            skipped_duplicate_count=skipped_duplicate_count,
            total_expense_records_represented=len(total_exp_rows_db),
            total_payment_records_represented=len(total_pay_rows_db),
            total_expense_amount=parsed.total_expense_amount,
            total_payment_amount=parsed.total_payment_amount,
            reconciliation_passed=all_passed,
            reconciliation_checks=ReconciliationChecksSummary(
                all_passed=all_passed,
                checks=checks,
                details=details,
            ),
            balance_reconciliation=reconciliation_items,
            ambiguous_transactions=parsed.ambiguous_transactions,
        )

    @staticmethod
    async def list_group_import_batches(
        db: AsyncSession,
        group_id: str,
        current_user: User,
    ) -> List[HistoricalImportBatchSummary]:
        mem = (
            await db.execute(
                select(GroupMember).where(
                    GroupMember.group_id == group_id,
                    GroupMember.user_id == current_user.id,
                    GroupMember.is_active == True,
                )
            )
        ).scalar_one_or_none()
        if not mem:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Access denied: Not an active member of this group.",
            )
        batches = (
            await db.execute(
                select(HistoricalImportBatch)
                .where(HistoricalImportBatch.group_id == group_id)
                .order_by(HistoricalImportBatch.created_at.desc())
            )
        ).scalars().all()
        return [
            HistoricalImportBatchSummary(
                id=b.id,
                group_id=b.group_id,
                created_by=b.created_by,
                source_provider=b.source_provider,
                batch_key=b.batch_key,
                source_file_name=b.source_file_name,
                currency=b.currency,
                status=b.status,
                total_rows_parsed=b.total_rows_parsed,
                expense_rows_count=b.expense_rows_count,
                payment_rows_count=b.payment_rows_count,
                reconstructed_expense_count=b.reconstructed_expense_count,
                adjustment_expense_count=b.adjustment_expense_count,
                imported_expense_amount=b.imported_expense_amount,
                imported_payment_amount=b.imported_payment_amount,
                date_start=b.date_start,
                date_end=b.date_end,
                created_at=b.created_at,
                completed_at=b.completed_at,
            )
            for b in batches
        ]
