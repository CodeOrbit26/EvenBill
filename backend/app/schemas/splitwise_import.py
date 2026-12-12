"""
EvenBill Splitwise Historical CSV Import Pydantic Schemas
"""

from datetime import date, datetime
from decimal import Decimal
from typing import Dict, List, Optional
from pydantic import BaseModel, Field

from app.schemas.common import UUIDStr


class SplitwiseImportRequest(BaseModel):
    csv_content: str = Field(..., min_length=1, max_length=2_000_000)
    group_id: Optional[UUIDStr] = None
    group_name: Optional[str] = Field(None, max_length=150)
    file_name: Optional[str] = Field(None, max_length=255)
    create_group_if_missing: bool = False
    simplify_debts: bool = True
    manual_member_mappings: Dict[str, str] = Field(default_factory=dict)
    skip_duplicate_rows: bool = True


class MemberCandidateItem(BaseModel):
    user_id: str
    full_name: str
    masked_email: str
    is_authenticated_user: bool = False
    source: str  # GROUP_MEMBER | CONNECTED_PEER | AUTHENTICATED_USER | ADMIN_DIRECTORY


class ImportMemberMappingItem(BaseModel):
    csv_name: str
    normalized_name: str
    status: str  # MATCHED | AMBIGUOUS | MISSING | DUPLICATE_TARGET | SUSPENDED
    target_user_id: Optional[str] = None
    target_full_name: Optional[str] = None
    match_reason: str
    matched_via_different_email: bool = False
    candidates: List[MemberCandidateItem] = []


class ImportRowDiagnosticItem(BaseModel):
    line_number: int
    source_row_index: Optional[int] = None
    transaction_date: Optional[str] = None
    description: str
    category: str = ""
    cost: Optional[Decimal] = None
    currency: Optional[str] = None
    issue_type: str  # INVALID | DUPLICATE | AMBIGUOUS | ROUNDING_ADJUSTED
    reason: str
    contributions: Dict[str, Decimal] = Field(default_factory=dict)


class MemberBalanceReconciliationItem(BaseModel):
    csv_name: str
    user_id: Optional[str] = None
    full_name: str
    currency: str
    before_balance: Decimal
    csv_delta_balance: Decimal
    expected_after_balance: Decimal
    actual_after_balance: Optional[Decimal] = None
    summary_row_balance: Optional[Decimal] = None
    difference: Optional[Decimal] = None
    matches_summary_row: Optional[bool] = None


class MatchingGroupOption(BaseModel):
    id: str
    name: str
    base_currency: str
    member_count: int


class SplitwiseImportTargetGroupPreview(BaseModel):
    mode: str  # EXISTING_GROUP | CREATE_NEW_GROUP | AMBIGUOUS_GROUP | UNRESOLVED_GROUP
    group_id: Optional[str] = None
    group_name: str
    currency: str
    existing_member_count: int = 0
    matching_groups: List[MatchingGroupOption] = []
    message: str


class SplitwiseImportPreviewResponse(BaseModel):
    can_import: bool
    batch_key: str
    source_file_sha256: str
    target_group: SplitwiseImportTargetGroupPreview
    currency: str
    date_start: Optional[date] = None
    date_end: Optional[date] = None
    total_transaction_rows: int
    expense_rows_count: int
    payment_rows_count: int
    new_rows_to_import_count: int
    reconstructed_expense_count: int
    adjustment_expense_count: int
    already_imported_count: int
    total_expense_amount: Decimal
    total_payment_amount: Decimal
    summary_row_found: bool
    summary_row_excluded: bool = True
    summary_row_balances: Dict[str, Decimal] = Field(default_factory=dict)
    member_mappings: List[ImportMemberMappingItem]
    invalid_rows: List[ImportRowDiagnosticItem] = []
    duplicate_rows: List[ImportRowDiagnosticItem] = []
    ambiguous_transactions: List[ImportRowDiagnosticItem] = []
    rounding_adjustments: List[ImportRowDiagnosticItem] = []
    balance_reconciliation: List[MemberBalanceReconciliationItem] = []
    validation_errors: List[str] = []
    warnings: List[str] = []


class ReconciliationChecksSummary(BaseModel):
    all_passed: bool
    checks: Dict[str, bool]
    details: List[str]


class SplitwiseImportExecuteResponse(BaseModel):
    batch_id: str
    batch_key: str
    status: str
    idempotent_replay: bool = False
    group_id: str
    group_name: str
    currency: str
    created_new_group: bool = False
    imported_expense_count: int
    imported_adjustment_count: int
    imported_settlement_count: int
    skipped_duplicate_count: int
    total_expense_records_represented: int
    total_payment_records_represented: int
    total_expense_amount: Decimal
    total_payment_amount: Decimal
    reconciliation_passed: bool
    reconciliation_checks: ReconciliationChecksSummary
    balance_reconciliation: List[MemberBalanceReconciliationItem]
    ambiguous_transactions: List[ImportRowDiagnosticItem] = []


class HistoricalImportBatchSummary(BaseModel):
    id: str
    group_id: str
    created_by: str
    source_provider: str
    batch_key: str
    source_file_name: Optional[str] = None
    currency: str
    status: str
    total_rows_parsed: int
    expense_rows_count: int
    payment_rows_count: int
    reconstructed_expense_count: int
    adjustment_expense_count: int
    imported_expense_amount: Decimal
    imported_payment_amount: Decimal
    date_start: Optional[date] = None
    date_end: Optional[date] = None
    created_at: datetime
    completed_at: Optional[datetime] = None
