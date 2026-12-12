"""
EvenBill Super Admin REST API Endpoints
Strictly gated behind server-side verified Super Admin dependency (`require_super_admin`).
"""

from typing import Optional
from fastapi import APIRouter, Depends, Header, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import require_super_admin
from app.core.rate_limit import rate_limit
from app.db.session import get_db
from app.models.user import User
from app.schemas.admin import (
    AdminForceRemovePreviewResponse,
    AdminForceRemoveUserRequest,
    AdminForceRemoveUserResponse,
    AdminOverviewResponse,
    AdminReactivateUserRequest,
    AdminSubscriptionActionResponse,
    AdminSubscriptionDetail,
    AdminSuspendUserRequest,
    AdminUserAccountActionResponse,
    AdminUserDetail,
    ExtendProRequest,
    GrantProRequest,
    PaginatedAdminAuditLogsResponse,
    PaginatedAdminUsersResponse,
    PlanConfigurationActionResponse,
    PlanConfigurationResponse,
    PlanConfigurationUpdateRequest,
    RevokeProRequest,
)
from app.schemas.common import APIResponse
from app.services.admin_service import AdminService
from app.services.push_service import PushService
from app.services.voice_diagnostics import run_gemini_network_diagnostics

router = APIRouter(
    prefix="/admin",
    tags=["Super Admin"],
    dependencies=[Depends(require_super_admin)],
)


@router.get("/overview", response_model=APIResponse[AdminOverviewResponse])
async def get_admin_overview(
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    data = await AdminService.get_overview(db)
    return APIResponse(data=data)


@router.get("/users", response_model=APIResponse[PaginatedAdminUsersResponse])
async def list_admin_users(
    search: Optional[str] = Query(default=None, max_length=120),
    plan: str = Query(default="ALL", max_length=32),
    limit: int = Query(default=25, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    data = await AdminService.list_users(
        db,
        search=search,
        plan_filter=plan,
        limit=limit,
        offset=offset,
    )
    return APIResponse(data=data)


@router.get("/users/{user_id}", response_model=APIResponse[AdminUserDetail])
async def get_admin_user_detail(
    user_id: str,
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    data = await AdminService.get_user_detail(db, user_id)
    return APIResponse(data=data)


@router.get(
    "/users/{user_id}/subscription",
    response_model=APIResponse[AdminSubscriptionDetail],
)
async def get_admin_user_subscription(
    user_id: str,
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    data = await AdminService.get_user_subscription_detail(db, user_id)
    return APIResponse(data=data)


@router.post(
    "/users/{user_id}/subscription/grant",
    response_model=APIResponse[AdminSubscriptionActionResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=30,
                window_seconds=60,
                scope="admin_subscription_mutation",
            )
        )
    ],
)
async def grant_user_pro(
    user_id: str,
    data: GrantProRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.grant_pro(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.post(
    "/users/{user_id}/subscription/extend",
    response_model=APIResponse[AdminSubscriptionActionResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=30,
                window_seconds=60,
                scope="admin_subscription_mutation",
            )
        )
    ],
)
async def extend_user_pro(
    user_id: str,
    data: ExtendProRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.extend_pro(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.post(
    "/users/{user_id}/subscription/revoke",
    response_model=APIResponse[AdminSubscriptionActionResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=30,
                window_seconds=60,
                scope="admin_subscription_mutation",
            )
        )
    ],
)
async def revoke_user_pro(
    user_id: str,
    data: RevokeProRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.revoke_pro(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.post(
    "/users/{user_id}/suspend",
    response_model=APIResponse[AdminUserAccountActionResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=20,
                window_seconds=60,
                scope="admin_account_lifecycle_mutation",
            )
        )
    ],
)
async def suspend_user_account(
    user_id: str,
    data: AdminSuspendUserRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.suspend_user(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.post(
    "/users/{user_id}/reactivate",
    response_model=APIResponse[AdminUserAccountActionResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=20,
                window_seconds=60,
                scope="admin_account_lifecycle_mutation",
            )
        )
    ],
)
async def reactivate_user_account(
    user_id: str,
    data: AdminReactivateUserRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.reactivate_user(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.get(
    "/users/{user_id}/removal-preview",
    response_model=APIResponse[AdminForceRemovePreviewResponse],
)
async def preview_force_remove_user(
    user_id: str,
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.get_force_remove_preview(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
    )
    return APIResponse(data=result)


@router.post(
    "/users/{user_id}/force-remove",
    response_model=APIResponse[AdminForceRemoveUserResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=10,
                window_seconds=60,
                scope="admin_force_remove_mutation",
            )
        )
    ],
)
async def force_remove_user_account(
    user_id: str,
    data: AdminForceRemoveUserRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.force_remove_user(
        db,
        admin_user=admin_user,
        target_user_id=user_id,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.get("/audit-logs", response_model=APIResponse[PaginatedAdminAuditLogsResponse])
async def list_admin_audit_logs(
    target_user_id: Optional[str] = Query(default=None, max_length=64),
    action_type: Optional[str] = Query(default=None, max_length=64),
    limit: int = Query(default=25, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    data = await AdminService.list_audit_logs(
        db,
        target_user_id=target_user_id,
        action_type=action_type,
        limit=limit,
        offset=offset,
    )
    return APIResponse(data=data)


@router.get("/config", response_model=APIResponse[PlanConfigurationResponse])
async def get_admin_plan_configuration(
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    data = await AdminService.get_plan_configuration(db)
    return APIResponse(data=data)


@router.put(
    "/config",
    response_model=APIResponse[PlanConfigurationActionResponse],
    dependencies=[
        Depends(
            rate_limit(
                max_requests=20,
                window_seconds=60,
                scope="admin_plan_config_mutation",
            )
        )
    ],
)
async def update_admin_plan_configuration(
    data: PlanConfigurationUpdateRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    result = await AdminService.update_plan_configuration(
        db,
        admin_user=admin_user,
        data=data,
        header_idempotency_key=idempotency_key,
    )
    return APIResponse(data=result)


@router.get(
    "/voice/diagnostics",
    dependencies=[
        Depends(
            rate_limit(
                max_requests=6,
                window_seconds=60,
                scope="admin_voice_diagnostics",
            )
        )
    ],
)
async def get_admin_voice_diagnostics(
    admin_user: User = Depends(require_super_admin),
):
    """Super-Admin read-only Render network, IPv4/IPv6 geolocation, and Gemini Live/REST probe."""
    _ = admin_user
    data = await run_gemini_network_diagnostics()
    return APIResponse(data=data)


@router.get(
    "/notifications/push-diagnostics",
    dependencies=[
        Depends(
            rate_limit(
                max_requests=15,
                window_seconds=60,
                scope="admin_push_diagnostics",
            )
        )
    ],
)
async def get_admin_push_diagnostics(
    admin_user: User = Depends(require_super_admin),
    db: AsyncSession = Depends(get_db),
):
    """Super-Admin-only zero-secret Firebase Admin SDK & FCM diagnostics."""
    _ = admin_user
    data = await PushService.get_admin_push_diagnostics(db)
    return APIResponse(data=data)
