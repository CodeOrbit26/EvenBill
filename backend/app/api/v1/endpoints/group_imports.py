"""
EvenBill Splitwise Historical CSV Import REST Endpoints
"""

from typing import List
from fastapi import APIRouter, Depends, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.rate_limit import rate_limit
from app.db.session import get_db
from app.models.user import User
from app.schemas.common import APIResponse, UUIDStr
from app.schemas.splitwise_import import (
    HistoricalImportBatchSummary,
    SplitwiseImportExecuteResponse,
    SplitwiseImportPreviewResponse,
    SplitwiseImportRequest,
)
from app.services.splitwise_import_service import SplitwiseImportService

router = APIRouter(prefix="/groups/imports", tags=["Group Historical Imports"])


@router.post(
    "/splitwise/preview",
    response_model=APIResponse[SplitwiseImportPreviewResponse],
    dependencies=[Depends(rate_limit(max_requests=30, window_seconds=300, scope="splitwise_preview"))],
)
async def preview_splitwise_csv_import(
    data: SplitwiseImportRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Parses Splitwise CSV, resolves member identities by name, and previews pre/post balances."""
    preview, _, _, _, _ = await SplitwiseImportService.preview_import(
        db=db,
        current_user=current_user,
        req=data,
    )
    return APIResponse(data=preview)


@router.post(
    "/splitwise/execute",
    response_model=APIResponse[SplitwiseImportExecuteResponse],
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(rate_limit(max_requests=15, window_seconds=300, scope="splitwise_execute"))],
)
async def execute_splitwise_csv_import(
    data: SplitwiseImportRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Atomically imports validated historical transactions and enforces ledger reconciliation."""
    result = await SplitwiseImportService.execute_import(
        db=db,
        current_user=current_user,
        req=data,
    )
    return APIResponse(data=result)


@router.get(
    "/group/{group_id}",
    response_model=APIResponse[List[HistoricalImportBatchSummary]],
)
async def list_group_import_history(
    group_id: UUIDStr,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Lists historical CSV import audit batches for an authorized active group member."""
    batches = await SplitwiseImportService.list_group_import_batches(
        db=db,
        group_id=group_id,
        current_user=current_user,
    )
    return APIResponse(data=batches)
