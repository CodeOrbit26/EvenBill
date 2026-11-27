"""
EvenBill User Profile & Privacy Endpoints
Handles profile retrieval, updates, GDPR/CCPA data export, and right-to-be-forgotten deletion.
"""

from typing import Dict, Any
from fastapi import APIRouter, Depends, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.session import get_db
from app.api.deps import get_current_user
from app.models.user import User
from app.schemas.user import UserUpdate, UserResponse, apply_user_profile_update, build_user_response
from app.schemas.common import APIResponse
from app.services.privacy_service import PrivacyService
from app.core.rate_limit import rate_limit

router = APIRouter(prefix="/users", tags=["Users & Privacy"])


@router.get("/me", response_model=APIResponse[UserResponse])
async def get_user_profile(
    current_user: User = Depends(get_current_user)
):
    return APIResponse(data=build_user_response(current_user))


@router.put("/me", response_model=APIResponse[UserResponse])
async def update_user_profile(
    data: UserUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    apply_user_profile_update(current_user, data)

    await db.commit()
    await db.refresh(current_user)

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


@router.delete(
    "/me",
    response_model=APIResponse[Dict[str, Any]],
    dependencies=[Depends(rate_limit(max_requests=2, window_seconds=86400, scope="account_deletion"))]
)
async def delete_my_account(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    """
    Permanently anonymizes user profile (GDPR Article 17) while safeguarding
    the ledger integrity invariant for group members.
    """
    result = await PrivacyService.delete_and_anonymize_user(db, current_user)
    return APIResponse(data=result)
