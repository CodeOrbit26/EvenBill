"""
EvenBill User Profile & Privacy Endpoints
Handles profile retrieval, updates, GDPR/CCPA data export, and right-to-be-forgotten deletion.
"""

import json
import time
from datetime import datetime, timezone
from typing import Dict, Any, Optional
import httpx
from fastapi import APIRouter, Body, Depends, File, HTTPException, Query, Response, UploadFile, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.security import SecurityUtils
from app.db.session import get_db
from app.api.deps import get_current_user, is_user_super_admin
from app.models.user import User
from app.schemas.user import (
    AccountDeleteRequest,
    AccountDeletionEligibilityResponse,
    UserUpdate,
    UserResponse,
    apply_user_profile_update,
    build_user_response,
)
from app.schemas.common import APIResponse
from app.services.privacy_service import PrivacyService
from app.services.storage_service import PrivateObjectStorageService
from app.core.rate_limit import rate_limit

router = APIRouter(prefix="/users", tags=["Users & Privacy"])


async def _verify_reauthentication_for_deletion(
    current_user: User,
    password: Optional[str],
) -> None:
    """
    Requires either a verified password check (when password provided) or recent
    authentication timestamp within ACCOUNT_DELETION_REAUTH_MAX_AGE_SECONDS.
    """
    clean_password = password.strip() if isinstance(password, str) else ""
    if clean_password:
        if current_user.hashed_password:
            if SecurityUtils.verify_password(clean_password, current_user.hashed_password):
                return
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail={
                    "code": "INVALID_PASSWORD",
                    "message": "Incorrect password. Please check your password and try again.",
                },
            )
        if (settings.SUPABASE_URL or "").strip() and (settings.SUPABASE_ANON_KEY or "").strip():
            try:
                async with httpx.AsyncClient(timeout=10.0) as client:
                    res = await client.post(
                        f"{settings.SUPABASE_URL.rstrip('/')}/auth/v1/token?grant_type=password",
                        headers={
                            "apikey": settings.SUPABASE_ANON_KEY,
                            "Content-Type": "application/json",
                        },
                        json={"email": current_user.email, "password": clean_password},
                    )
                    if res.status_code == 200:
                        return
            except Exception:
                pass
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "INVALID_PASSWORD",
                "message": "Password verification failed. Please re-authenticate and retry.",
            },
        )

    token_auth_time = getattr(current_user, "_token_auth_time", None)
    token_iat = getattr(current_user, "_token_iat", None)
    auth_ts = token_auth_time if token_auth_time is not None else token_iat
    max_age = max(60, int(settings.ACCOUNT_DELETION_REAUTH_MAX_AGE_SECONDS))
    if auth_ts is None or (time.time() - float(auth_ts)) > max_age:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "REAUTHENTICATION_REQUIRED",
                "message": (
                    "For your security, please enter your password or re-authenticate "
                    "your session before deleting your account."
                ),
            },
        )


@router.get("/me", response_model=APIResponse[UserResponse])
async def get_user_profile(
    current_user: User = Depends(get_current_user)
):
    return APIResponse(data=build_user_response(current_user))


@router.get(
    "/me/deletion-eligibility",
    response_model=APIResponse[AccountDeletionEligibilityResponse],
)
async def get_account_deletion_eligibility(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Pre-checks Super Admin protection, unsettled balances, and sole-owner group obligations."""
    eligibility = await PrivacyService.check_account_deletion_eligibility(db, current_user)
    return APIResponse(data=AccountDeletionEligibilityResponse(**eligibility))


@router.put("/me", response_model=APIResponse[UserResponse])
async def update_user_profile(
    data: UserUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    apply_user_profile_update(current_user, data)

    await db.commit()
    await db.refresh(current_user)
    from app.core.redis_store import shared_store
    await shared_store.bump_cache_version("sync", [current_user.id])

    return APIResponse(data=build_user_response(current_user))


@router.post(
    "/me/export",
    response_model=APIResponse[Dict[str, Any]],
    dependencies=[Depends(rate_limit(max_requests=5, window_seconds=3600, scope="user_export"))]
)
async def export_my_data(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    """
    Exports complete personal data, transactions, groups, and subscriptions
    under GDPR Article 20 / CCPA data portability requirements.
    """
    export_bundle = await PrivacyService.export_user_data(db, current_user)
    return APIResponse(data=export_bundle)


@router.get(
    "/me/export/download",
    dependencies=[Depends(rate_limit(max_requests=10, window_seconds=3600, scope="user_export_download"))],
)
async def download_my_data_export(
    format: str = Query("json", pattern="^(json|csv)$"),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Downloads the user's GDPR/CCPA data export as a file attachment in JSON or CSV format.
    """
    export_bundle = await PrivacyService.export_user_data(db, current_user)
    if format == "csv":
        csv_body = PrivacyService.export_to_csv(export_bundle)
        return Response(
            content=csv_body.encode("utf-8"),
            media_type="text/csv; charset=utf-8",
            headers={
                "Content-Disposition": 'attachment; filename="evenbill-data-export.csv"',
            },
        )
    json_body = json.dumps(export_bundle, indent=2, default=str)
    return Response(
        content=json_body.encode("utf-8"),
        media_type="application/json; charset=utf-8",
        headers={
            "Content-Disposition": 'attachment; filename="evenbill-data-export.json"',
        },
    )


@router.post(
    "/me/avatar",
    response_model=APIResponse[UserResponse],
    dependencies=[Depends(rate_limit(max_requests=20, window_seconds=3600, scope="avatar_upload"))],
)
async def upload_profile_avatar(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Uploads an EvenBill profile image to private object storage after validation."""
    content = await file.read()
    norm_mime, ext, _ = PrivateObjectStorageService.validate_image_upload(
        file_name=file.filename or "avatar.png",
        content=content,
        mime_type=file.content_type,
        max_bytes=PrivateObjectStorageService.MAX_AVATAR_IMAGE_BYTES,
    )
    old_key = getattr(current_user, "avatar_storage_key", None)
    new_key = PrivateObjectStorageService.build_safe_object_key(
        "avatars", str(current_user.id), ext
    )
    await PrivateObjectStorageService.upload_bytes(
        bucket=settings.STORAGE_PRIVATE_BUCKET,
        storage_key=new_key,
        content=content,
        mime_type=norm_mime,
    )
    current_user.avatar_storage_key = new_key
    await db.commit()
    await db.refresh(current_user)
    if old_key and old_key != new_key:
        await PrivateObjectStorageService.delete_objects(
            bucket=settings.STORAGE_PRIVATE_BUCKET,
            storage_keys=[old_key],
        )
    return APIResponse(data=build_user_response(current_user))


@router.delete("/me/avatar", response_model=APIResponse[UserResponse])
async def delete_profile_avatar(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Removes uploaded custom EvenBill profile image while preserving Google photo priority if linked."""
    old_key = getattr(current_user, "avatar_storage_key", None)
    current_user.avatar_storage_key = None
    if current_user.avatar_url and current_user.avatar_url != current_user.google_avatar_url:
        current_user.avatar_url = None
    await db.commit()
    await db.refresh(current_user)
    if old_key:
        await PrivateObjectStorageService.delete_objects(
            bucket=settings.STORAGE_PRIVATE_BUCKET,
            storage_keys=[old_key],
        )
    return APIResponse(data=build_user_response(current_user))


@router.get("/avatar/{user_id}/{file_name}")
async def fetch_signed_avatar(
    user_id: str,
    file_name: str,
    expires: Optional[int] = Query(default=None),
    sig: Optional[str] = Query(default=None),
    db: AsyncSession = Depends(get_db),
):
    """Serves a user's private uploaded profile photo only via a valid short-lived HMAC signature."""
    storage_key = f"avatars/{user_id}/{file_name}"
    if not PrivateObjectStorageService.verify_local_access(
        bucket=settings.STORAGE_PRIVATE_BUCKET,
        storage_key=storage_key,
        expires=expires,
        sig=sig,
    ):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Invalid or expired avatar signature.")
    user = await db.get(User, user_id)
    if user is None or not user.is_active or user.avatar_storage_key != storage_key:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Avatar not found.")
    data = await PrivateObjectStorageService.fetch_bytes(
        bucket=settings.STORAGE_PRIVATE_BUCKET,
        storage_key=storage_key,
    )
    if data is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Avatar media unavailable.")
    ext = file_name.rsplit(".", 1)[-1].lower() if "." in file_name else "png"
    media_type = {
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "png": "image/png",
        "webp": "image/webp",
    }.get(ext, "application/octet-stream")
    return Response(
        content=data,
        media_type=media_type,
        headers={"Cache-Control": "private, max-age=300"},
    )


@router.get("/me/sessions", response_model=APIResponse[Dict[str, Any]])
async def get_my_session_status(
    current_user: User = Depends(get_current_user),
):
    """Returns active authentication session summary and recent re-auth validity."""
    iat = getattr(current_user, "_token_iat", None)
    auth_time = getattr(current_user, "_token_auth_time", None)
    exp = getattr(current_user, "_token_exp", None)
    ref_ts = auth_time if auth_time is not None else iat
    max_age = max(60, int(settings.ACCOUNT_DELETION_REAUTH_MAX_AGE_SECONDS))
    reauth_valid = ref_ts is not None and (time.time() - float(ref_ts)) <= max_age
    sva = getattr(current_user, "session_valid_after", None)
    return APIResponse(
        data={
            "auth_providers": list(getattr(current_user, "_token_providers", None) or []),
            "has_password": bool(current_user.hashed_password or getattr(current_user, "_token_has_password", False)),
            "issued_at": datetime.fromtimestamp(float(iat), tz=timezone.utc).isoformat() if iat else None,
            "expires_at": datetime.fromtimestamp(float(exp), tz=timezone.utc).isoformat() if exp else None,
            "recent_reauth_valid": reauth_valid,
            "reauth_window_seconds": max_age,
            "session_valid_after": sva.isoformat() if sva else None,
        }
    )


@router.post(
    "/me/sessions/revoke-all",
    response_model=APIResponse[Dict[str, Any]],
    dependencies=[Depends(rate_limit(max_requests=10, window_seconds=3600, scope="session_revoke"))],
)
async def revoke_all_my_sessions(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Invalidates all existing access tokens and active sessions across devices."""
    result = await PrivacyService.revoke_all_user_sessions(
        db,
        current_user,
        revocation_jti=getattr(current_user, "_token_revocation_id", None),
        token_exp=getattr(current_user, "_token_exp", None),
    )
    return APIResponse(data=result)


@router.post(
    "/me/delete",
    response_model=APIResponse[Dict[str, Any]],
    dependencies=[Depends(rate_limit(max_requests=10, window_seconds=3600, scope="account_deletion"))]
)
async def confirm_and_delete_my_account(
    payload: AccountDeleteRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Re-authenticated permanent account deletion endpoint enforcing Super Admin protection,
    zero unsettled balances / sole-owner checks, explicit 'DELETE' confirmation, and ledger preservation.
    """
    if is_user_super_admin(current_user) or (
        (current_user.email or "").strip().lower() in settings.super_admin_emails
    ):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "SUPER_ADMIN_SELF_DELETE_FORBIDDEN",
                "message": "Super Admin accounts cannot self-delete.",
            },
        )
    await _verify_reauthentication_for_deletion(current_user, payload.password)
    result = await PrivacyService.delete_and_anonymize_user(
        db,
        current_user,
        revocation_jti=getattr(current_user, "_token_revocation_id", None),
        token_exp=getattr(current_user, "_token_exp", None),
    )
    return APIResponse(data=result)


@router.delete(
    "/me",
    response_model=APIResponse[Dict[str, Any]],
    dependencies=[Depends(rate_limit(max_requests=10, window_seconds=3600, scope="account_deletion"))]
)
async def delete_my_account(
    payload: Optional[AccountDeleteRequest] = Body(default=None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    """
    Permanently deletes personal data & anonymizes ledger actor ("Former Member")
    within recent-auth window or after password reauthentication.
    """
    if is_user_super_admin(current_user) or (
        (current_user.email or "").strip().lower() in settings.super_admin_emails
    ):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={
                "code": "SUPER_ADMIN_SELF_DELETE_FORBIDDEN",
                "message": "Super Admin accounts cannot self-delete.",
            },
        )
    await _verify_reauthentication_for_deletion(
        current_user,
        payload.password if payload is not None else None,
    )
    result = await PrivacyService.delete_and_anonymize_user(
        db,
        current_user,
        revocation_jti=getattr(current_user, "_token_revocation_id", None),
        token_exp=getattr(current_user, "_token_exp", None),
    )
    return APIResponse(data=result)
