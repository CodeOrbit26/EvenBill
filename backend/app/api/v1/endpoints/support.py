"""
EvenBill Support Issue Reporting & Private Screenshot Attachment Endpoints
"""

from typing import List, Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, Response, UploadFile, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.config import settings
from app.core.rate_limit import rate_limit
from app.db.session import get_db
from app.models.support import SupportReport, SupportReportAttachment
from app.models.user import User
from app.schemas.common import APIResponse, validate_uuid_str
from app.schemas.support import SupportReportListResponse, SupportReportResponse
from app.services.storage_service import PrivateObjectStorageService
from app.services.support_service import SupportService

router = APIRouter(prefix="/support", tags=["Support & Diagnostics"])


@router.post(
    "/reports",
    response_model=APIResponse[SupportReportResponse],
    status_code=status.HTTP_201_CREATED,
    dependencies=[
        Depends(
            rate_limit(max_requests=10, window_seconds=3600, scope="support_reports_create")
        )
    ],
)
async def create_support_report(
    category: str = Form(...),
    title: str = Form(...),
    description: str = Form(...),
    reproduction_steps: Optional[str] = Form(None),
    expected_behavior: Optional[str] = Form(None),
    actual_behavior: Optional[str] = Form(None),
    app_version: Optional[str] = Form(None),
    platform: Optional[str] = Form(None),
    device_os_version: Optional[str] = Form(None),
    diagnostics_json: Optional[str] = Form(None),
    screenshots: List[UploadFile] = File(default=[]),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Creates a user-owned problem report with optional validated screenshot attachments."""
    created = await SupportService.create_report(
        db,
        user=current_user,
        category=category,
        title=title,
        description=description,
        reproduction_steps=reproduction_steps,
        expected_behavior=expected_behavior,
        actual_behavior=actual_behavior,
        app_version=app_version,
        platform=platform,
        device_os_version=device_os_version,
        diagnostics_raw=diagnostics_json,
        files=screenshots,
        base_api_prefix=settings.API_V1_STR,
    )
    return APIResponse(data=created)


@router.get("/reports", response_model=APIResponse[SupportReportListResponse])
async def list_my_support_reports(
    limit: int = Query(20, ge=1, le=50),
    offset: int = Query(0, ge=0),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Lists support reports owned strictly by the authenticated user."""
    items, total, has_more = await SupportService.list_user_reports(
        db,
        user=current_user,
        limit=limit,
        offset=offset,
        base_api_prefix=settings.API_V1_STR,
    )
    return APIResponse(
        data=SupportReportListResponse(
            items=items,
            total_count=total,
            has_more=has_more,
        )
    )


@router.get("/reports/{report_id}", response_model=APIResponse[SupportReportResponse])
async def get_my_support_report(
    report_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Returns a single owned support report with fresh short-lived signed attachment URLs."""
    try:
        normalized_id = validate_uuid_str(report_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid support report identifier.",
        )
    report = await SupportService.get_user_report(
        db,
        user=current_user,
        report_id=normalized_id,
        base_api_prefix=settings.API_V1_STR,
    )
    return APIResponse(data=report)


@router.get("/reports/{report_id}/attachments/{attachment_id}")
async def download_support_attachment(
    report_id: str,
    attachment_id: str,
    expires: Optional[int] = Query(None),
    sig: Optional[str] = Query(None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Serves a private support screenshot only to the authenticated owner AND
    when short-lived signed parameters (if supplied) are cryptographically valid.
    """
    try:
        norm_rep = validate_uuid_str(report_id)
        norm_att = validate_uuid_str(attachment_id)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Invalid attachment identifier.",
        )

    att = (
        await db.execute(
            select(SupportReportAttachment).where(
                SupportReportAttachment.id == norm_att,
                SupportReportAttachment.report_id == norm_rep,
            )
        )
    ).scalar_one_or_none()
    if not att or att.user_id != current_user.id:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Attachment not found.",
        )

    if expires is not None or sig is not None:
        valid_sig = PrivateObjectStorageService.verify_local_access(
            bucket=att.storage_bucket,
            storage_key=att.storage_key,
            expires=expires,
            sig=sig,
        )
        if not valid_sig:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Signed attachment URL expired or invalid.",
            )

    data = await PrivateObjectStorageService.fetch_bytes(
        bucket=att.storage_bucket,
        storage_key=att.storage_key,
    )
    if data is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Attachment binary not found.",
        )

    return Response(
        content=data,
        media_type=att.mime_type,
        headers={
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "private, max-age=300",
            "Content-Disposition": f'inline; filename="{att.file_name}"',
        },
    )
