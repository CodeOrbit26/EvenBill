"""
EvenBill Support Issue Reporting Service
Validates issue categories & screenshot attachments, sanitizes non-sensitive
diagnostics, stores private screenshot files securely, and serves owner-only
short-lived signed viewing URLs.
"""

from __future__ import annotations

import json
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Sequence, Tuple

from fastapi import HTTPException, UploadFile, status
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core.config import settings
from app.models.support import SupportReport, SupportReportAttachment
from app.models.user import User
from app.schemas.support import (
    ALLOWED_SUPPORT_CATEGORIES,
    SupportReportAttachmentResponse,
    SupportReportResponse,
)
from app.services.storage_service import PrivateObjectStorageService


class SupportService:
    MAX_ATTACHMENTS_PER_REPORT = 5
    SIGNED_URL_TTL_SECONDS = 300

    _SENSITIVE_DIAG_KEYWORDS = (
        "password",
        "token",
        "secret",
        "authorization",
        "cookie",
        "private_key",
        "api_key",
        "service_account",
        "card",
        "cvv",
        "pin",
        "otp",
        "upi_id",
        "vpa",
        "iban",
        "account_number",
        "balance",
    )
    _ALLOWED_DIAG_KEYS = {
        "environment",
        "push_status",
        "locale",
        "timezone",
        "theme_mode",
        "app_build",
        "device_model",
    }

    @classmethod
    def sanitize_diagnostics(cls, raw_json: Optional[str]) -> Dict[str, str]:
        if not raw_json or not raw_json.strip():
            return {}
        try:
            parsed = json.loads(raw_json)
        except Exception:
            return {}
        if not isinstance(parsed, dict):
            return {}

        cleaned: Dict[str, str] = {}
        for raw_k, raw_v in parsed.items():
            key = str(raw_k).strip().lower()
            if key not in cls._ALLOWED_DIAG_KEYS:
                continue
            if any(bad in key for bad in cls._SENSITIVE_DIAG_KEYWORDS):
                continue
            val = str(raw_v).strip()
            if not val:
                continue
            if "bearer " in val.lower() or "-----begin" in val.lower():
                continue
            cleaned[key] = val[:120]
        return cleaned

    @classmethod
    def _clean_text(cls, value: Optional[str], *, max_len: int) -> Optional[str]:
        if value is None:
            return None
        clean = value.strip()
        return clean[:max_len] if clean else None

    @classmethod
    async def create_report(
        cls,
        db: AsyncSession,
        *,
        user: User,
        category: str,
        title: str,
        description: str,
        reproduction_steps: Optional[str] = None,
        expected_behavior: Optional[str] = None,
        actual_behavior: Optional[str] = None,
        app_version: Optional[str] = None,
        platform: Optional[str] = None,
        device_os_version: Optional[str] = None,
        diagnostics_raw: Optional[str] = None,
        files: Sequence[UploadFile] = (),
        base_api_prefix: str = "/api/v1",
    ) -> SupportReportResponse:
        clean_cat = (category or "").strip().lower()
        if clean_cat not in ALLOWED_SUPPORT_CATEGORIES:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Unsupported issue category selected.",
            )

        clean_title = (title or "").strip()
        if len(clean_title) < 3 or len(clean_title) > 200:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Issue title must be between 3 and 200 characters.",
            )

        clean_desc = (description or "").strip()
        if len(clean_desc) < 10 or len(clean_desc) > 5000:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail="Detailed description must be between 10 and 5000 characters.",
            )

        if len(files) > cls.MAX_ATTACHMENTS_PER_REPORT:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=f"You can attach at most {cls.MAX_ATTACHMENTS_PER_REPORT} screenshots per report.",
            )

        report_id = str(uuid.uuid4())
        bucket = (settings.STORAGE_PRIVATE_BUCKET or "evenbill-private").strip()
        sanitized_diag = cls.sanitize_diagnostics(diagnostics_raw)

        # Read and validate all uploaded images before uploading or committing
        validated_uploads: List[Tuple[str, str, str, bytes, str, str]] = []
        for idx, upload in enumerate(files):
            orig_name = (upload.filename or f"screenshot_{idx + 1}.png").strip()
            safe_display_name = (
                "".join(c for c in orig_name if c.isalnum() or c in "._- ") or f"screenshot_{idx + 1}.png"
            )[:120]
            content = await upload.read()
            norm_mime, ext, sha_hex = PrivateObjectStorageService.validate_image_upload(
                file_name=safe_display_name,
                mime_type=upload.content_type,
                content=content,
                max_bytes=PrivateObjectStorageService.MAX_SUPPORT_IMAGE_BYTES,
            )
            storage_key = PrivateObjectStorageService.build_safe_object_key(
                f"support-reports/{report_id}",
                user.id,
                ext,
            )
            att_id = str(uuid.uuid4())
            validated_uploads.append(
                (att_id, safe_display_name, norm_mime, content, sha_hex, storage_key)
            )

        uploaded_keys: List[str] = []
        try:
            for _, _, norm_mime, content, _, storage_key in validated_uploads:
                await PrivateObjectStorageService.upload_bytes(
                    bucket=bucket,
                    storage_key=storage_key,
                    content=content,
                    mime_type=norm_mime,
                )
                uploaded_keys.append(storage_key)

            report = SupportReport(
                id=report_id,
                user_id=user.id,
                category=clean_cat,
                title=clean_title,
                description=clean_desc,
                reproduction_steps=cls._clean_text(reproduction_steps, max_len=3000),
                expected_behavior=cls._clean_text(expected_behavior, max_len=2000),
                actual_behavior=cls._clean_text(actual_behavior, max_len=2000),
                status="OPEN",
                app_version=cls._clean_text(app_version, max_len=64),
                platform=cls._clean_text(platform, max_len=32),
                device_os_version=cls._clean_text(device_os_version, max_len=64),
                diagnostics_json=json.dumps(sanitized_diag) if sanitized_diag else None,
            )
            db.add(report)
            await db.flush()

            for att_id, safe_name, norm_mime, content, sha_hex, storage_key in validated_uploads:
                db.add(
                    SupportReportAttachment(
                        id=att_id,
                        report_id=report.id,
                        user_id=user.id,
                        storage_bucket=bucket,
                        storage_key=storage_key,
                        file_name=safe_name,
                        mime_type=norm_mime,
                        file_size_bytes=len(content),
                        content_sha256=sha_hex,
                    )
                )

            await db.commit()
        except Exception:
            await db.rollback()
            if uploaded_keys:
                await PrivateObjectStorageService.delete_objects(
                    bucket=bucket, storage_keys=uploaded_keys
                )
            raise

        return await cls.get_user_report(
            db, user=user, report_id=report_id, base_api_prefix=base_api_prefix
        )

    @classmethod
    async def list_user_reports(
        cls,
        db: AsyncSession,
        *,
        user: User,
        limit: int = 20,
        offset: int = 0,
        base_api_prefix: str = "/api/v1",
    ) -> Tuple[List[SupportReportResponse], int, bool]:
        total = int(
            (
                await db.execute(
                    select(func.count())
                    .select_from(SupportReport)
                    .where(SupportReport.user_id == user.id)
                )
            ).scalar()
            or 0
        )
        rows = (
            (
                await db.execute(
                    select(SupportReport)
                    .where(SupportReport.user_id == user.id)
                    .options(selectinload(SupportReport.attachments))
                    .order_by(SupportReport.created_at.desc())
                    .offset(offset)
                    .limit(limit)
                )
            )
            .scalars()
            .unique()
            .all()
        )
        items = [
            await cls._serialize_report(r, base_api_prefix=base_api_prefix)
            for r in rows
        ]
        return items, total, (offset + len(items)) < total

    @classmethod
    async def get_user_report(
        cls,
        db: AsyncSession,
        *,
        user: User,
        report_id: str,
        base_api_prefix: str = "/api/v1",
    ) -> SupportReportResponse:
        row = (
            (
                await db.execute(
                    select(SupportReport)
                    .where(SupportReport.id == report_id)
                    .options(selectinload(SupportReport.attachments))
                )
            )
            .scalar_one_or_none()
        )
        if not row or row.user_id != user.id:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Support report not found.",
            )
        return await cls._serialize_report(row, base_api_prefix=base_api_prefix)

    @classmethod
    async def _serialize_report(
        cls,
        row: SupportReport,
        *,
        base_api_prefix: str = "/api/v1",
    ) -> SupportReportResponse:
        diag: Dict[str, str] = {}
        if row.diagnostics_json:
            try:
                parsed = json.loads(row.diagnostics_json)
                if isinstance(parsed, dict):
                    diag = {str(k): str(v) for k, v in parsed.items()}
            except Exception:
                diag = {}

        att_responses: List[SupportReportAttachmentResponse] = []
        for att in row.attachments or []:
            download_path = (
                f"{base_api_prefix}/support/reports/{row.id}/attachments/{att.id}"
            )
            signed_url = await PrivateObjectStorageService.create_signed_download_url(
                bucket=att.storage_bucket,
                storage_key=att.storage_key,
                local_download_path=download_path,
                expires_in=cls.SIGNED_URL_TTL_SECONDS,
            )
            att_responses.append(
                SupportReportAttachmentResponse(
                    id=att.id,
                    file_name=att.file_name,
                    mime_type=att.mime_type,
                    file_size_bytes=att.file_size_bytes,
                    signed_url=signed_url,
                    expires_in_seconds=cls.SIGNED_URL_TTL_SECONDS,
                    created_at=att.created_at,
                )
            )

        ref_code = f"EB-{row.id.replace('-', '').upper()[:8]}"
        return SupportReportResponse(
            id=row.id,
            reference_code=ref_code,
            user_id=row.user_id,
            category=row.category,
            title=row.title,
            description=row.description,
            reproduction_steps=row.reproduction_steps,
            expected_behavior=row.expected_behavior,
            actual_behavior=row.actual_behavior,
            status=row.status,
            support_response=row.support_response,
            app_version=row.app_version,
            platform=row.platform,
            device_os_version=row.device_os_version,
            diagnostics=diag,
            attachments=att_responses,
            created_at=row.created_at,
            updated_at=row.updated_at,
        )
