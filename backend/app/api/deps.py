"""
EvenBill FastAPI Route Dependencies
Handles token extraction, Supabase JWKS cryptographic verification, and user resolution.
"""

from datetime import datetime, timezone
import hashlib
import time
from typing import AsyncGenerator, List, Optional
import logging
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from sqlalchemy import select, func, inspect as sa_inspect, text
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import joinedload
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.config import settings
from app.core.logging import get_request_timing, record_timing_auth
from app.core.supabase_jwt import SupabaseJWTVerifier
from app.db.session import get_db
from app.models.notification_preference import NotificationPreference
from app.models.user import User, Subscription, RevokedToken
from app.models.admin import AdminSubscriptionGrant

logger = logging.getLogger(__name__)
security_scheme = HTTPBearer(auto_error=True)


async def _load_user_with_claims(
    db: AsyncSession,
    user_id: str,
    *,
    token_has_password: Optional[bool] = None,
    token_email: Optional[str] = None,
    token_email_verified: Optional[bool] = None,
    token_iat: Optional[float] = None,
    token_auth_time: Optional[float] = None,
    token_providers: Optional[List[str]] = None,
    token_revocation_id: Optional[str] = None,
    token_exp: Optional[float] = None,
) -> Optional[User]:
    """Load User with required relationships eagerly and optionally stamp transient token claims."""
    stmt = (
        select(User)
        .where(User.id == user_id)
        .options(
            joinedload(User.subscriptions),
            joinedload(User.admin_subscription_grants),
            joinedload(User.notification_preferences),
        )
    )
    res = await db.execute(stmt)
    loaded = res.unique().scalar_one_or_none()
    if loaded is not None and token_has_password is not None:
        setattr(loaded, "_token_has_password", token_has_password)
        setattr(loaded, "_token_email", token_email)
        setattr(loaded, "_token_email_verified", token_email_verified)
        setattr(loaded, "_token_iat", token_iat)
        setattr(loaded, "_token_auth_time", token_auth_time)
        setattr(loaded, "_token_providers", token_providers or [])
        setattr(loaded, "_token_revocation_id", token_revocation_id)
        setattr(loaded, "_token_exp", token_exp)
    return loaded


async def _lookup_supabase_auth_user_verified(
    db: AsyncSession,
    *,
    user_id: str,
    expected_email: str,
) -> Optional[bool]:
    """
    Checks Supabase's authoritative `auth.users` table on PostgreSQL inside an
    isolated savepoint so standard Supabase Email+Password JWTs (which omit
    top-level `email_confirmed_at`) still verify server-side without trusting
    user-editable `user_metadata`.

    Returns:
      - True: `auth.users` row exists, matches email, is confirmed, and is not banned
      - False: `auth.users` exists and row is missing, unconfirmed, mismatched, or banned
      - None: `auth.users` schema/table does not exist (non-Supabase local test DB)
    """
    bind = db.get_bind()
    if bind is None or bind.dialect.name != "postgresql":
        return None
    try:
        async with db.begin_nested():
            row = (
                await db.execute(
                    text(
                        "SELECT lower(btrim(email)), email_confirmed_at, banned_until "
                        "FROM auth.users WHERE id = CAST(:uid AS uuid)"
                    ),
                    {"uid": user_id},
                )
            ).first()
    except Exception:
        return None

    if not row:
        return False
    auth_email, confirmed_at, banned_until = row[0], row[1], row[2]
    if not auth_email or auth_email != expected_email:
        return False
    if confirmed_at is None:
        return False
    if banned_until is not None:
        now_utc = datetime.now(timezone.utc)
        bu = (
            banned_until.replace(tzinfo=timezone.utc)
            if banned_until.tzinfo is None
            else banned_until.astimezone(timezone.utc)
        )
        if bu > now_utc:
            return False
    return True


async def _ensure_notification_preferences_exist(
    db: AsyncSession,
    user: User,
    *,
    token_has_password: bool,
    token_email: Optional[str],
    token_email_verified: bool,
    token_iat: Optional[float] = None,
    token_auth_time: Optional[float] = None,
    token_providers: Optional[List[str]] = None,
    token_revocation_id: Optional[str] = None,
    token_exp: Optional[float] = None,
) -> User:
    """
    Idempotently initializes default notification preferences and returns a fresh
    non-expired User instance with transient token attributes preserved.
    """
    if (
        "notification_preferences" not in sa_inspect(user).unloaded
        and user.notification_preferences is not None
    ):
        return user
    pref_stmt = select(NotificationPreference.id).where(
        NotificationPreference.user_id == user.id
    )
    pref_res = await db.execute(pref_stmt)
    if pref_res.scalar_one_or_none() is not None:
        return user
    user_id = user.id
    try:
        async with db.begin_nested():
            db.add(
                NotificationPreference(
                    user_id=user_id,
                    email_enabled=True,
                    push_enabled=True,
                    expense_added=True,
                    settlement_recorded=True,
                    group_invitations=True,
                    friend_requests=True,
                    weekly_digest=True,
                )
            )
            await db.flush()
        await db.commit()
    except IntegrityError:
        await db.rollback()

    reloaded = await _load_user_with_claims(
        db,
        user_id,
        token_has_password=token_has_password,
        token_email=token_email,
        token_email_verified=token_email_verified,
        token_iat=token_iat,
        token_auth_time=token_auth_time,
        token_providers=token_providers,
        token_revocation_id=token_revocation_id,
        token_exp=token_exp,
    )
    return reloaded or user


async def authenticate_user_from_token(
    token: str,
    db: AsyncSession,
) -> User:
    """
    Validates a raw JWT Bearer token and resolves the active authenticated User.
    Shared across both HTTP REST endpoints and authenticated WebSocket streams.
    """
    auth_start_ns = time.perf_counter_ns()
    timing_ctx = get_request_timing()
    sql_ms_before = timing_ctx.sql_ms if timing_ctx else 0.0

    payload = await SupabaseJWTVerifier.verify_token_async(token)
    jwt_verify_ms = (time.perf_counter_ns() - auth_start_ns) / 1_000_000

    # Reject refresh tokens presented as access tokens
    if payload.get("type") == "refresh":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Refresh token cannot be used as an access token",
            headers={"WWW-Authenticate": "Bearer"}
        )

    user_id: str = payload.get("sub")
    if not user_id:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token payload missing subject identifier",
            headers={"WWW-Authenticate": "Bearer"}
        )

    user_meta = payload.get("user_metadata")
    if not isinstance(user_meta, dict):
        user_meta = {}
    app_meta = payload.get("app_metadata") or {}
    if not isinstance(app_meta, dict):
        app_meta = {}
    raw_primary_email = payload.get("email")
    clean_primary_token_email = (
        str(raw_primary_email).lower().strip()
        if isinstance(raw_primary_email, str) and raw_primary_email.strip()
        else None
    )
    raw_meta_email = user_meta.get("email")
    clean_meta_email = (
        str(raw_meta_email).lower().strip()
        if isinstance(raw_meta_email, str) and raw_meta_email.strip()
        else None
    )
    identity_email = None
    identities = payload.get("identities")
    if isinstance(identities, list):
        for item in identities:
            if isinstance(item, dict):
                id_data = item.get("identity_data")
                if isinstance(id_data, dict):
                    cand = id_data.get("email")
                    if isinstance(cand, str) and cand.strip():
                        identity_email = cand.lower().strip()
                        break

    token_provider = app_meta.get("provider")
    raw_providers = app_meta.get("providers") or []
    if isinstance(raw_providers, str):
        raw_providers = [raw_providers]
    providers_list: List[str] = [
        str(p).strip().lower()
        for p in raw_providers
        if isinstance(p, str) and p.strip()
    ]
    if isinstance(token_provider, str) and token_provider.strip():
        tp_norm = token_provider.strip().lower()
        if tp_norm not in providers_list:
            providers_list = [tp_norm, *providers_list]

    token_email = clean_primary_token_email or clean_meta_email or identity_email
    raw_meta_name = (
        user_meta.get("full_name")
        or user_meta.get("name")
        or payload.get("name")
    )
    clean_meta_name = (
        str(raw_meta_name).strip()[:120]
        if isinstance(raw_meta_name, str) and raw_meta_name.strip()
        else None
    )
    raw_meta_avatar = user_meta.get("avatar_url") or user_meta.get("picture")
    clean_meta_avatar = (
        str(raw_meta_avatar).strip()[:512]
        if isinstance(raw_meta_avatar, str)
        and raw_meta_avatar.strip().lower().startswith("https://")
        else None
    )
    google_identity_avatar = None
    if isinstance(identities, list):
        for item in identities:
            if isinstance(item, dict) and str(item.get("provider") or "").lower() == "google":
                id_data = item.get("identity_data")
                if isinstance(id_data, dict):
                    cand = id_data.get("picture") or id_data.get("avatar_url")
                    if isinstance(cand, str) and cand.strip().lower().startswith("https://"):
                        google_identity_avatar = cand.strip()[:512]
                        break
    clean_google_avatar = google_identity_avatar or (
        clean_meta_avatar
        if ("google" in providers_list or str(token_provider or "").lower() == "google")
        else None
    )

    raw_iat = payload.get("iat")
    token_iat: Optional[float] = None
    if isinstance(raw_iat, (int, float)):
        token_iat = float(raw_iat)
    elif isinstance(raw_iat, str) and raw_iat.strip().isdigit():
        token_iat = float(int(raw_iat.strip()))

    raw_auth_time = payload.get("auth_time")
    token_auth_time: Optional[float] = None
    if isinstance(raw_auth_time, (int, float)):
        token_auth_time = float(raw_auth_time)

    raw_exp = payload.get("exp")
    token_exp: Optional[float] = float(raw_exp) if isinstance(raw_exp, (int, float)) else None
    raw_rev_id = payload.get("jti") or payload.get("session_id")
    token_revocation_id = (
        str(raw_rev_id).strip()[:64]
        if isinstance(raw_rev_id, str) and raw_rev_id.strip()
        else hashlib.sha256(token.encode("utf-8")).hexdigest()[:64]
    )
    is_admin_candidate = bool(
        clean_primary_token_email
        and clean_primary_token_email in settings.super_admin_emails
    )
    is_email_verified = bool(
        payload.get("email_confirmed_at")
        or payload.get("email_verified") is True
        or (not is_admin_candidate and user_meta.get("email_verified") is True)
        or token_provider in {"google", "apple"}
    )
    # Fail-closed email verification specifically for elevated Super Admin checks:
    # never allow user-editable user_metadata alone to satisfy admin verification.
    admin_token_email_verified = (
        payload.get("email_verified") is not False
        and bool(
            payload.get("email_confirmed_at")
            or payload.get("email_verified") is True
            or token_provider in {"google", "apple"}
        )
    )
    if is_admin_candidate and payload.get("email_verified") is not False:
        auth_users_verified = await _lookup_supabase_auth_user_verified(
            db,
            user_id=user_id,
            expected_email=clean_primary_token_email,
        )
        if auth_users_verified is not None:
            admin_token_email_verified = bool(auth_users_verified)
            if auth_users_verified:
                is_email_verified = True

    user = await _load_user_with_claims(db, user_id)

    # Auto-synchronize profile from verified Supabase token if not yet present
    if not user:
        email = token_email
        if email:
            clean_email = email.lower().strip()
            # Security check: verify if an account already exists under this email with a different UUID
            stmt_email = (
                select(User)
                .where(func.lower(User.email) == clean_email)
                .options(
                    joinedload(User.subscriptions),
                    joinedload(User.admin_subscription_grants),
                    joinedload(User.notification_preferences),
                )
            )
            result_email = await db.execute(stmt_email)
            user_by_email = result_email.unique().scalar_one_or_none()

            if user_by_email and user_by_email.id != user_id:
                # NEVER link an existing financial account solely because email strings match!
                # Doing so creates an account takeover (ATO) vulnerability and breaks UUID integrity.
                logger.warning(
                    f"Identity conflict: token sub '{user_id}' presented email '{clean_email}' "
                    f"which belongs to existing user '{user_by_email.id}'"
                )
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="An account with this email address already exists. Please sign in with your original authentication provider."
                )

            full_name = clean_meta_name or clean_email.split("@")[0]
            default_currency = user_meta.get("default_currency") or "USD"
            default_timezone = user_meta.get("timezone") or "Asia/Kolkata"
            new_user = User(
                id=user_id,
                email=clean_email,
                full_name=full_name,
                avatar_url=clean_meta_avatar,
                google_avatar_url=clean_google_avatar,
                default_currency=default_currency,
                timezone=default_timezone,
                is_active=True,
                is_verified=admin_token_email_verified if is_admin_candidate else is_email_verified,
            )
            try:
                async with db.begin_nested():
                    db.add(new_user)
                    await db.flush()
                    if new_user.is_verified:
                        from app.services.notification_service import NotificationService
                        await NotificationService.materialize_pending_invitation_notifications(db, new_user)
                await db.commit()
                if new_user.is_verified:
                    from app.core.redis_store import shared_store
                    await shared_store.bump_cache_version("notif", [new_user.id])
            except IntegrityError:
                await db.rollback()
                # Check if a concurrent request created the colliding email under a different UUID
                stmt_coll = select(User).where(func.lower(User.email) == clean_email)
                res_coll = await db.execute(stmt_coll)
                colliding = res_coll.scalar_one_or_none()
                if colliding and colliding.id != user_id:
                    raise HTTPException(
                        status_code=status.HTTP_409_CONFLICT,
                        detail="An account with this email address already exists. Please sign in with your original authentication provider."
                    )
            user = await _load_user_with_claims(db, user_id)

    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Authenticated user account does not exist"
        )
    if not user.is_active:
        if getattr(user, "suspended_at", None) is not None:
            reason_txt = (getattr(user, "suspension_reason", None) or "").strip()
            msg = (
                f"Your EvenBill account has been suspended ({reason_txt}). Contact support@evenbill.app if you believe this is an error."
                if reason_txt
                else "Your EvenBill account has been suspended. Contact support@evenbill.app if you believe this is an error."
            )
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail={
                    "code": "ACCOUNT_SUSPENDED",
                    "message": msg,
                    "suspended_at": user.suspended_at.isoformat(),
                    "reason": reason_txt or None,
                },
            )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="User account is deactivated"
        )

    # Reject explicitly revoked tokens and sessions predating session_valid_after.
    # Only query revoked_tokens when session_valid_after is set so normal requests add zero queries.
    if user.session_valid_after is not None:
        sva = user.session_valid_after
        if sva.tzinfo is None:
            sva = sva.replace(tzinfo=timezone.utc)
        if token_iat is None or int(token_iat) < int(sva.timestamp()):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Session has been invalidated. Please sign in again.",
                headers={"WWW-Authenticate": "Bearer"},
            )
        if token_revocation_id:
            rev_check = await db.execute(
                select(RevokedToken.id).where(RevokedToken.jti == token_revocation_id)
            )
            if rev_check.scalar_one_or_none() is not None:
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED,
                    detail="Session has been revoked. Please sign in again.",
                    headers={"WWW-Authenticate": "Bearer"},
                )

    # Synchronize verification flag, name, avatar & normalized email if Supabase trigger pre-created profile row
    if token_email:
        clean_token_email = token_email.lower().strip()
        needs_sync = False
        if user.email != clean_token_email and user.email.lower().strip() == clean_token_email:
            user.email = clean_token_email
            needs_sync = True
        verified_for_sync = (
            admin_token_email_verified if is_admin_candidate else is_email_verified
        )
        if verified_for_sync and not user.is_verified and user.email.lower().strip() == clean_token_email:
            user.is_verified = True
            needs_sync = True
            from app.services.notification_service import NotificationService
            await NotificationService.materialize_pending_invitation_notifications(db, user)
        if clean_google_avatar and user.google_avatar_url != clean_google_avatar:
            user.google_avatar_url = clean_google_avatar
            needs_sync = True
        if clean_meta_avatar and not user.avatar_url and not user.avatar_storage_key:
            user.avatar_url = clean_meta_avatar
            needs_sync = True
        if clean_meta_name and (not user.full_name or user.full_name == clean_token_email.split("@")[0]):
            user.full_name = clean_meta_name
            needs_sync = True
        if needs_sync:
            await db.commit()
            from app.core.redis_store import shared_store
            await shared_store.bump_cache_version("notif", [user.id])
            await shared_store.bump_cache_version("sync", [user.id])
            reloaded = await _load_user_with_claims(db, user_id)
            if reloaded is not None:
                user = reloaded

    # Derive password-auth capability from verified JWT metadata without modifying DB schema
    token_has_email_auth = (
        "email" in providers_list
        or str(app_meta.get("provider") or "").lower() == "email"
    )
    setattr(user, "_token_has_password", token_has_email_auth)
    setattr(user, "_token_email", clean_primary_token_email)
    setattr(user, "_token_email_verified", admin_token_email_verified)
    setattr(user, "_token_iat", token_iat)
    setattr(user, "_token_auth_time", token_auth_time)
    setattr(user, "_token_providers", providers_list)
    setattr(user, "_token_revocation_id", token_revocation_id)
    setattr(user, "_token_exp", token_exp)

    # Ensure Free tier subscription exists for authenticated user
    if not user.subscriptions:
        sub_stmt = select(Subscription).where(Subscription.user_id == user.id)
        sub_res = await db.execute(sub_stmt)
        if not sub_res.scalar_one_or_none():
            try:
                async with db.begin_nested():
                    db.add(Subscription(user_id=user.id, tier="FREE", status="ACTIVE"))
                    await db.flush()
                await db.commit()
            except IntegrityError:
                await db.rollback()
            reloaded_user = await _load_user_with_claims(
                db,
                user_id,
                token_has_password=token_has_email_auth,
                token_email=clean_primary_token_email,
                token_email_verified=admin_token_email_verified,
                token_iat=token_iat,
                token_auth_time=token_auth_time,
                token_providers=providers_list,
                token_revocation_id=token_revocation_id,
                token_exp=token_exp,
            )
            if reloaded_user is not None:
                user = reloaded_user

    user = await _ensure_notification_preferences_exist(
        db,
        user,
        token_has_password=token_has_email_auth,
        token_email=clean_primary_token_email,
        token_email_verified=admin_token_email_verified,
        token_iat=token_iat,
        token_auth_time=token_auth_time,
        token_providers=providers_list,
        token_revocation_id=token_revocation_id,
        token_exp=token_exp,
    )
    setattr(user, "_is_super_admin", is_user_super_admin(user))
    auth_total_ms = (time.perf_counter_ns() - auth_start_ns) / 1_000_000
    auth_db_ms = max(0.0, (timing_ctx.sql_ms - sql_ms_before) if timing_ctx else 0.0)
    record_timing_auth(auth_total_ms, jwt_verify_ms=jwt_verify_ms, auth_db_ms=auth_db_ms)
    return user


async def get_current_user(
    credentials: HTTPAuthorizationCredentials = Depends(security_scheme),
    db: AsyncSession = Depends(get_db),
) -> User:
    """
    Extracts, validates, and resolves the authenticated user:
    1. Receives Bearer token from Authorization header
    2. Cryptographically verifies signature against Supabase JWKS or symmetric secret
    3. Validates issuer, audience, and expiration claims
    4. Resolves authenticated user UUID strictly from token subject (never trusts client user ID)
    5. Syncs profile and default subscription if missing, and verifies account active status
    """
    return await authenticate_user_from_token(credentials.credentials, db)


def is_user_super_admin(user: Optional[User]) -> bool:
    """
    Fail-closed server-side Super Admin authorization check.
    Requires:
      1. Active, verified account in PostgreSQL
      2. Verified profile email inside settings.super_admin_emails allowlist
      3. Cryptographically signed JWT carrying matching top-level email & verified state
    """
    if user is None:
        return False
    if not bool(getattr(user, "is_active", False)):
        return False
    if not bool(getattr(user, "is_verified", False)):
        return False

    profile_email = (getattr(user, "email", None) or "").strip().lower()
    if not profile_email or profile_email not in settings.super_admin_emails:
        return False

    token_email = getattr(user, "_token_email", None)
    token_email_verified = getattr(user, "_token_email_verified", None)
    if not token_email or token_email != profile_email:
        return False
    if token_email_verified is not True:
        return False

    return True


async def require_super_admin(
    current_user: User = Depends(get_current_user),
) -> User:
    """Strictly restricts endpoint access to verified designated Super Admin(s)."""
    if not is_user_super_admin(current_user):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Super Admin privileges are required to access this resource.",
        )
    return current_user


async def require_pro_user(
    current_user: User = Depends(get_current_user)
) -> User:
    """Enforces server-side Pro subscription entitlement across paid & manual grants."""
    has_active_paid = any(sub.is_pro for sub in getattr(current_user, "subscriptions", []))
    has_active_grant = any(
        grant.is_active for grant in getattr(current_user, "admin_subscription_grants", [])
    )
    if not (has_active_paid or has_active_grant):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="This feature requires an active EvenBill Pro subscription"
        )
    return current_user
