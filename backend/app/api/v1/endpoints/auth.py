"""
EvenBill Auth REST Endpoints
"""

from fastapi import APIRouter, Depends, status
from sqlalchemy.ext.asyncio import AsyncSession
from app.db.session import get_db
from app.api.deps import get_current_user
from app.models.user import User
from app.schemas.user import (
    OAuthLoginRequest,
    RefreshTokenRequest,
    SetPasswordRequest,
    Token,
    UserCreate,
    UserLogin,
    UserResponse,
    UserUpdate,
    apply_user_profile_update,
    build_user_response,
)
from app.schemas.common import APIResponse
from app.services.auth_service import AuthService

from app.core.rate_limit import rate_limit

router = APIRouter(prefix="/auth", tags=["Authentication"])


@router.post(
    "/register",
    response_model=APIResponse[UserResponse],
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(rate_limit(max_requests=60, window_seconds=60, scope="auth_register"))]
)
async def register(
    data: UserCreate,
    db: AsyncSession = Depends(get_db)
):
    user = await AuthService.register_user(db, data)
    return APIResponse(data=build_user_response(user))


@router.post(
    "/login",
    response_model=APIResponse[Token],
    dependencies=[Depends(rate_limit(max_requests=60, window_seconds=60, scope="auth_login"))]
)
async def login(
    data: UserLogin,
    db: AsyncSession = Depends(get_db)
):
    _, token = await AuthService.authenticate_user(db, data)
    return APIResponse(data=token)


@router.post(
    "/oauth",
    response_model=APIResponse[Token],
    dependencies=[Depends(rate_limit(max_requests=60, window_seconds=60, scope="auth_oauth"))]
)
async def oauth_login(
    data: OAuthLoginRequest,
    db: AsyncSession = Depends(get_db)
):
    _, token = await AuthService.authenticate_oauth(db, data)
    return APIResponse(data=token)


@router.post("/refresh", response_model=APIResponse[Token])
async def refresh_token(
    data: RefreshTokenRequest,
    db: AsyncSession = Depends(get_db)
):
    token = await AuthService.refresh_access_token(db, data.refresh_token)
    return APIResponse(data=token)


@router.post("/logout", response_model=APIResponse[dict])
async def logout(
    data: RefreshTokenRequest,
    db: AsyncSession = Depends(get_db)
):
    revoked = await AuthService.revoke_refresh_token(db, data.refresh_token)
    return APIResponse(data={"logged_out": True, "token_revoked": revoked})


@router.get("/me", response_model=APIResponse[UserResponse])
async def get_me(
    current_user: User = Depends(get_current_user)
):
    return APIResponse(data=build_user_response(current_user))


@router.put("/me", response_model=APIResponse[UserResponse])
async def update_me(
    data: UserUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    apply_user_profile_update(current_user, data)

    await db.commit()
    await db.refresh(current_user)

    return APIResponse(data=build_user_response(current_user))


@router.post("/set-password", response_model=APIResponse[UserResponse])
async def set_password(
    data: SetPasswordRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    """
    Sets or updates direct login password and phone number for an authenticated user
    (e.g., users who registered/signed in via Google OAuth).
    """
    updated_user = await AuthService.set_user_password(
        db=db,
        user=current_user,
        password=data.password,
        phone_number=data.phone_number,
        full_name=data.full_name
    )
    return APIResponse(data=build_user_response(updated_user))

