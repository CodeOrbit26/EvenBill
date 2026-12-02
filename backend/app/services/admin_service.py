"""
EvenBill Super Admin Service
Handles authoritative Admin metrics, user search/inspection, manual Pro entitlement
lifecycle (Grant, Extend, Revoke), transaction locking, idempotency, and audit logging.
"""

import json
import uuid
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Dict, List, Optional, Tuple

from fastapi import HTTPException, status
from sqlalchemy import String, and_, cast, exists, func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core.config import settings
from app.core.money import quantize_currency
from app.models.admin import AdminAuditLog, AdminSubscriptionGrant, PlanConfiguration
from app.models.user import Subscription, User
from app.schemas.admin import (
    PRESET_DAYS_MAP,
    AdminAuditLogItem,
    AdminOverviewResponse,
    AdminPaidSubscriptionSummary,
    AdminSubscriptionActionResponse,
    AdminSubscriptionDetail,
    AdminSubscriptionGrantItem,
    AdminUserDetail,
    AdminUserListItem,
    ExtendProRequest,
    GrantProRequest,
    PaginatedAdminAuditLogsResponse,
    PaginatedAdminUsersResponse,
    PlanConfigurationActionResponse,
    PlanConfigurationResponse,
    PlanConfigurationUpdateRequest,
    RevokeProRequest,
)
from app.services.entitlement_service import EntitlementService, PlanTier


def _ensure_utc(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _db_now(db: AsyncSession, dt: datetime) -> datetime:
    bind = db.get_bind()
    is_pg = bind is not None and bind.dialect.name == "postgresql"
    return dt if is_pg else dt.replace(tzinfo=None)


def _paid_active_sql(q_now: datetime):
    return exists(
        select(Subscription.id).where(
            Subscription.user_id == User.id,
            Subscription.tier.in_(["PRO", "PRO_MONTHLY", "PRO_ANNUAL"]),
            or_(
                and_(
                    Subscription.status == "ACTIVE",
                    or_(
                        Subscription.expires_at.is_(None),
                        Subscription.expires_at > q_now,
                    ),
                ),
                and_(
                    Subscription.status == "IN_GRACE_PERIOD",
                    Subscription.grace_period_until.is_not(None),
                    Subscription.grace_period_until > q_now,
                ),
            ),
        )
    )


def _manual_active_sql(q_now: datetime):
    return exists(
        select(AdminSubscriptionGrant.id).where(
            AdminSubscriptionGrant.user_id == User.id,
            AdminSubscriptionGrant.revoked_at.is_(None),
            AdminSubscriptionGrant.starts_at <= q_now,
            or_(
                AdminSubscriptionGrant.is_lifetime == True,
                and_(
                    AdminSubscriptionGrant.expires_at.is_not(None),
                    AdminSubscriptionGrant.expires_at > q_now,
                ),
            ),
        )
    )


def _serialize_grant(grant: AdminSubscriptionGrant) -> AdminSubscriptionGrantItem:
    return AdminSubscriptionGrantItem(
        id=grant.id,
        user_id=grant.user_id,
        entitlement_source=grant.entitlement_source,
        tier=grant.tier,
        status=grant.computed_status,
        is_lifetime=grant.is_lifetime,
        starts_at=_ensure_utc(grant.starts_at) or datetime.now(timezone.utc),
        expires_at=_ensure_utc(grant.expires_at),
        granted_by=grant.granted_by,
        granted_by_email=grant.granted_by_email,
        grant_reason=grant.grant_reason,
        revoked_at=_ensure_utc(grant.revoked_at),
        revoked_by=grant.revoked_by,
        revoked_by_email=grant.revoked_by_email,
        revoke_reason=grant.revoke_reason,
        created_at=_ensure_utc(grant.created_at) or datetime.now(timezone.utc),
        updated_at=_ensure_utc(grant.updated_at) or datetime.now(timezone.utc),
    )


def _serialize_paid_sub(sub: Subscription) -> AdminPaidSubscriptionSummary:
    return AdminPaidSubscriptionSummary(
        id=sub.id,
        tier=sub.tier,
        status=sub.status,
        store=sub.store,
        expires_at=_ensure_utc(sub.expires_at),
        grace_period_until=_ensure_utc(sub.grace_period_until),
        cancel_at_period_end=bool(sub.cancel_at_period_end),
        is_sandbox=bool(sub.is_sandbox),
        is_active=bool(sub.is_pro),
        created_at=_ensure_utc(sub.created_at) or datetime.now(timezone.utc),
    )


def _safe_json_loads(raw: Optional[str]) -> Optional[Dict[str, Any]]:
    if not raw:
        return None
    try:
        parsed = json.loads(raw)
        return parsed if isinstance(parsed, dict) else {"value": parsed}
    except Exception:
        return {"raw": raw}


def _serialize_audit(log: AdminAuditLog) -> AdminAuditLogItem:
    return AdminAuditLogItem(
        id=log.id,
        acting_admin_id=log.acting_admin_id,
        acting_admin_email=log.acting_admin_email,
        target_user_id=log.target_user_id,
        target_email_snapshot=log.target_email_snapshot,
        action_type=log.action_type,
        previous_state=_safe_json_loads(log.previous_state_json),
        new_state=_safe_json_loads(log.new_state_json),
        reason=log.reason,
        idempotency_key=log.idempotency_key,
        created_at=_ensure_utc(log.created_at) or datetime.now(timezone.utc),
    )


def _summarize_user_from_loaded(user: User) -> AdminUserListItem:
    subs = sorted(
        getattr(user, "subscriptions", []) or [],
        key=lambda s: _ensure_utc(s.created_at) or datetime.min.replace(tzinfo=timezone.utc),
        reverse=True,
    )
    grants = sorted(
        getattr(user, "admin_subscription_grants", []) or [],
        key=lambda g: _ensure_utc(g.created_at) or datetime.min.replace(tzinfo=timezone.utc),
        reverse=True,
    )

    active_paid = next((s for s in subs if s.is_pro), None)
    latest_paid = next(
        (s for s in subs if s.tier != "FREE" or s.store is not None),
        subs[0] if subs else None,
    )
    active_grant = next((g for g in grants if g.is_active), None)
    latest_grant = grants[0] if grants else None

    is_pro = bool(active_paid or active_grant)
    plan = PlanTier.PRO if is_pro else PlanTier.FREE

    if active_paid and active_grant:
        source = "PAID_AND_ADMIN"
        sub_status = "ACTIVE"
    elif active_grant:
        source = "ADMIN_MANUAL"
        sub_status = "ACTIVE"
    elif active_paid:
        source = active_paid.store or "BILLING_PROVIDER"
        sub_status = active_paid.status
    else:
        source = "FREE"
        if latest_grant and latest_grant.computed_status == "REVOKED":
            sub_status = "REVOKED"
        elif latest_grant and latest_grant.computed_status == "EXPIRED":
            sub_status = "EXPIRED"
        elif latest_paid and latest_paid.tier != "FREE":
            sub_status = latest_paid.status
        else:
            sub_status = "FREE"

    is_lifetime = False
    expires_at: Optional[datetime] = None
    if active_grant and active_grant.is_lifetime:
        is_lifetime = True
    elif active_paid and active_paid.expires_at is None:
        is_lifetime = True
    else:
        candidates = [
            dt
            for dt in (
                _ensure_utc(active_grant.expires_at) if active_grant else None,
                _ensure_utc(active_paid.expires_at) if active_paid else None,
            )
            if dt is not None
        ]
        if candidates:
            expires_at = max(candidates)
        elif latest_grant and latest_grant.expires_at is not None:
            expires_at = _ensure_utc(latest_grant.expires_at)

    ref_grant = active_grant or latest_grant
    mod_candidates = [
        dt
        for dt in (
            _ensure_utc(ref_grant.updated_at) if ref_grant else None,
            _ensure_utc(latest_paid.updated_at) if latest_paid else None,
            _ensure_utc(user.updated_at),
        )
        if dt is not None
    ]
    last_modified_at = max(mod_candidates) if mod_candidates else _ensure_utc(user.created_at)

    clean_email = (user.email or "").strip().lower()
    is_super_admin = bool(
        user.is_active
        and user.is_verified
        and clean_email in settings.super_admin_emails
    )

    return AdminUserListItem(
        id=user.id,
        email=user.email,
        full_name=user.full_name,
        default_currency=user.default_currency,
        timezone=user.timezone or "Asia/Kolkata",
        is_active=bool(user.is_active),
        is_verified=bool(user.is_verified),
        is_super_admin=is_super_admin,
        plan=plan,
        is_pro=is_pro,
        subscription_status=sub_status,
        entitlement_source=source,
        is_lifetime=is_lifetime,
        expires_at=expires_at,
        granted_by_email=ref_grant.granted_by_email if ref_grant else None,
        last_grant_reason=(
            ref_grant.revoke_reason
            if (ref_grant and ref_grant.revoked_at is not None and ref_grant.revoke_reason)
            else (ref_grant.grant_reason if ref_grant else None)
        ),
        created_at=_ensure_utc(user.created_at) or datetime.now(timezone.utc),
        last_modified_at=last_modified_at,
    )


def _state_snapshot(details: Dict[str, Any]) -> Dict[str, Any]:
    active_grant = details.get("active_admin_grant")
    active_paid = details.get("active_paid_subscription")
    exp = details.get("effective_expires_at")
    return {
        "plan": details["plan"],
        "is_pro": details["is_pro"],
        "status": details["status"],
        "entitlement_source": details["entitlement_source"],
        "is_lifetime": details["is_lifetime"],
        "effective_expires_at": exp.isoformat() if exp else None,
        "active_grant_id": active_grant.id if active_grant else None,
        "active_grant_expires_at": (
            _ensure_utc(active_grant.expires_at).isoformat()
            if (active_grant and active_grant.expires_at)
            else None
        ),
        "active_paid_subscription_id": active_paid.id if active_paid else None,
        "active_paid_store": active_paid.store if active_paid else None,
    }


def _resolve_target_expiration(
    now_utc: datetime,
    *,
    is_lifetime: bool,
    preset: Optional[str],
    days: Optional[int],
    custom_expires_at: Optional[datetime],
) -> Tuple[bool, Optional[datetime]]:
    if is_lifetime or preset == "lifetime":
        return True, None
    if custom_expires_at is not None:
        return False, _ensure_utc(custom_expires_at)
    resolved_days = days if days is not None else PRESET_DAYS_MAP.get(preset or "")
    if not resolved_days:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="A valid duration preset, duration_days, expires_at, or lifetime flag is required.",
        )
    return False, now_utc + timedelta(days=int(resolved_days))


class AdminService:
    @classmethod
    async def get_overview(cls, db: AsyncSession) -> AdminOverviewResponse:
        now_utc = datetime.now(timezone.utc)
        q_now = _db_now(db, now_utc)
        paid_cond = _paid_active_sql(q_now)
        manual_cond = _manual_active_sql(q_now)

        total_users = int((await db.execute(select(func.count(User.id)))).scalar() or 0)
        active_pro_users = int(
            (
                await db.execute(
                    select(func.count(User.id)).where(or_(paid_cond, manual_cond))
                )
            ).scalar()
            or 0
        )
        paid_pro_users = int(
            (await db.execute(select(func.count(User.id)).where(paid_cond))).scalar()
            or 0
        )
        manual_pro_grants = int(
            (
                await db.execute(
                    select(func.count(func.distinct(AdminSubscriptionGrant.user_id))).where(
                        AdminSubscriptionGrant.revoked_at.is_(None),
                        AdminSubscriptionGrant.starts_at <= q_now,
                        or_(
                            AdminSubscriptionGrant.is_lifetime == True,
                            and_(
                                AdminSubscriptionGrant.expires_at.is_not(None),
                                AdminSubscriptionGrant.expires_at > q_now,
                            ),
                        ),
                    )
                )
            ).scalar()
            or 0
        )
        revoked_or_expired_grants = int(
            (
                await db.execute(
                    select(func.count(AdminSubscriptionGrant.id)).where(
                        or_(
                            AdminSubscriptionGrant.revoked_at.is_not(None),
                            and_(
                                AdminSubscriptionGrant.is_lifetime == False,
                                or_(
                                    AdminSubscriptionGrant.expires_at.is_(None),
                                    AdminSubscriptionGrant.expires_at <= q_now,
                                ),
                            ),
                        )
                    )
                )
            ).scalar()
            or 0
        )

        # Users with expired/ended Pro entitlements (neither paid nor manual currently active)
        expired_manual_exists = exists(
            select(AdminSubscriptionGrant.id).where(
                AdminSubscriptionGrant.user_id == User.id,
                AdminSubscriptionGrant.revoked_at.is_(None),
                AdminSubscriptionGrant.is_lifetime == False,
                AdminSubscriptionGrant.expires_at.is_not(None),
                AdminSubscriptionGrant.expires_at <= q_now,
            )
        )
        expired_paid_exists = exists(
            select(Subscription.id).where(
                Subscription.user_id == User.id,
                Subscription.tier.in_(["PRO", "PRO_MONTHLY", "PRO_ANNUAL"]),
                or_(
                    Subscription.status.in_(["EXPIRED", "CANCELED", "REFUNDED"]),
                    and_(
                        Subscription.expires_at.is_not(None),
                        Subscription.expires_at <= q_now,
                    ),
                ),
            )
        )
        expired_subscriptions = int(
            (
                await db.execute(
                    select(func.count(User.id)).where(
                        and_(
                            ~or_(paid_cond, manual_cond),
                            or_(expired_manual_exists, expired_paid_exists),
                        )
                    )
                )
            ).scalar()
            or 0
        )

        # Recently created user accounts (bounded top 6)
        recent_created_stmt = (
            select(User)
            .options(
                selectinload(User.subscriptions),
                selectinload(User.admin_subscription_grants),
            )
            .order_by(User.created_at.desc())
            .limit(6)
        )
        recent_created_res = await db.execute(recent_created_stmt)
        recent_created_users = [
            _summarize_user_from_loaded(u)
            for u in recent_created_res.scalars().all()
        ]

        # Recent upgraded Pro users (bounded top 6)
        recent_users_stmt = (
            select(User)
            .where(or_(paid_cond, manual_cond))
            .options(
                selectinload(User.subscriptions),
                selectinload(User.admin_subscription_grants),
            )
            .order_by(User.updated_at.desc(), User.created_at.desc())
            .limit(6)
        )
        recent_users_res = await db.execute(recent_users_stmt)
        recent_users = [
            _summarize_user_from_loaded(u)
            for u in recent_users_res.scalars().all()
        ]

        # Recent immutable admin actions (bounded top 10)
        audit_stmt = (
            select(AdminAuditLog)
            .order_by(AdminAuditLog.created_at.desc())
            .limit(10)
        )
        audit_res = await db.execute(audit_stmt)
        recent_audits = [_serialize_audit(row) for row in audit_res.scalars().all()]

        return AdminOverviewResponse(
            total_users=total_users,
            active_pro_users=active_pro_users,
            free_users=max(0, total_users - active_pro_users),
            expired_subscriptions=expired_subscriptions,
            manual_pro_grants=manual_pro_grants,
            paid_pro_users=paid_pro_users,
            revoked_or_expired_manual_grants=revoked_or_expired_grants,
            recent_created_users=recent_created_users,
            recent_upgraded_users=recent_users,
            recent_audit_logs=recent_audits,
        )

    @classmethod
    async def list_users(
        cls,
        db: AsyncSession,
        *,
        search: Optional[str] = None,
        plan_filter: str = "ALL",
        limit: int = 25,
        offset: int = 0,
    ) -> PaginatedAdminUsersResponse:
        now_utc = datetime.now(timezone.utc)
        q_now = _db_now(db, now_utc)
        paid_cond = _paid_active_sql(q_now)
        manual_cond = _manual_active_sql(q_now)

        conditions = []
        clean_search = (search or "").strip()
        if clean_search:
            like_pattern = f"%{clean_search.lower()}%"
            conditions.append(
                or_(
                    func.lower(User.email).like(like_pattern),
                    func.lower(User.full_name).like(like_pattern),
                    func.lower(cast(User.id, String)).like(like_pattern),
                )
            )

        clean_filter = (plan_filter or "ALL").strip().upper()
        if clean_filter == "PRO":
            conditions.append(or_(paid_cond, manual_cond))
        elif clean_filter == "FREE":
            conditions.append(~or_(paid_cond, manual_cond))
        elif clean_filter == "ADMIN_GRANT":
            conditions.append(manual_cond)
        elif clean_filter == "PAID":
            conditions.append(paid_cond)
        elif clean_filter == "REVOKED":
            conditions.append(
                exists(
                    select(AdminSubscriptionGrant.id).where(
                        AdminSubscriptionGrant.user_id == User.id,
                        AdminSubscriptionGrant.revoked_at.is_not(None),
                    )
                )
            )
        elif clean_filter == "EXPIRED":
            conditions.append(
                and_(
                    ~or_(paid_cond, manual_cond),
                    exists(
                        select(AdminSubscriptionGrant.id).where(
                            AdminSubscriptionGrant.user_id == User.id,
                            AdminSubscriptionGrant.revoked_at.is_(None),
                            AdminSubscriptionGrant.is_lifetime == False,
                            AdminSubscriptionGrant.expires_at.is_not(None),
                            AdminSubscriptionGrant.expires_at <= q_now,
                        )
                    ),
                )
            )

        count_stmt = select(func.count(User.id)).where(*conditions)
        total = int((await db.execute(count_stmt)).scalar() or 0)

        users_stmt = (
            select(User)
            .where(*conditions)
            .options(
                selectinload(User.subscriptions),
                selectinload(User.admin_subscription_grants),
            )
            .order_by(User.created_at.desc())
            .offset(offset)
            .limit(limit)
        )
        users_res = await db.execute(users_stmt)
        items = [_summarize_user_from_loaded(u) for u in users_res.scalars().all()]

        return PaginatedAdminUsersResponse(
            items=items,
            total=total,
            limit=limit,
            offset=offset,
            has_more=(offset + len(items)) < total,
        )

    @staticmethod
    def _ensure_valid_pg_uuid(db: AsyncSession, value: str, *, detail: str) -> None:
        bind = db.get_bind()
        if bind is not None and bind.dialect.name == "postgresql":
            try:
                uuid.UUID(str(value))
            except Exception as exc:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail=detail,
                ) from exc

    @classmethod
    async def get_user_subscription_detail(
        cls, db: AsyncSession, user_id: str
    ) -> AdminSubscriptionDetail:
        cls._ensure_valid_pg_uuid(
            db, user_id, detail="Target user account not found."
        )
        stmt = (
            select(User)
            .where(User.id == user_id)
            .options(
                selectinload(User.subscriptions),
                selectinload(User.admin_subscription_grants),
            )
        )
        res = await db.execute(stmt)
        user = res.scalar_one_or_none()
        if not user:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Target user account not found.",
            )

        details = await EntitlementService.get_effective_subscription_details(db, user)
        subs = sorted(
            user.subscriptions or [],
            key=lambda s: _ensure_utc(s.created_at) or datetime.min.replace(tzinfo=timezone.utc),
            reverse=True,
        )
        grants = sorted(
            details["all_admin_grants"],
            key=lambda g: _ensure_utc(g.created_at) or datetime.min.replace(tzinfo=timezone.utc),
            reverse=True,
        )

        active_grant = details["active_admin_grant"]
        latest_grant = details["latest_admin_grant"]
        active_paid = details["active_paid_subscription"]

        return AdminSubscriptionDetail(
            user_id=user.id,
            email=user.email,
            full_name=user.full_name,
            plan=details["plan"],
            is_pro=details["is_pro"],
            status=details["status"],
            entitlement_source=details["entitlement_source"],
            is_lifetime=details["is_lifetime"],
            effective_starts_at=details["effective_starts_at"],
            effective_expires_at=details["effective_expires_at"],
            active_admin_grant=_serialize_grant(active_grant) if active_grant else None,
            latest_admin_grant=_serialize_grant(latest_grant) if latest_grant else None,
            active_paid_subscription=_serialize_paid_sub(active_paid) if active_paid else None,
            paid_subscriptions=[_serialize_paid_sub(s) for s in subs],
            grant_history=[_serialize_grant(g) for g in grants],
        )

    @classmethod
    async def get_user_detail(cls, db: AsyncSession, user_id: str) -> AdminUserDetail:
        cls._ensure_valid_pg_uuid(
            db, user_id, detail="Target user account not found."
        )
        stmt = (
            select(User)
            .where(User.id == user_id)
            .options(
                selectinload(User.subscriptions),
                selectinload(User.admin_subscription_grants),
            )
        )
        res = await db.execute(stmt)
        user = res.scalar_one_or_none()
        if not user:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Target user account not found.",
            )

        summary = _summarize_user_from_loaded(user)
        sub_detail = await cls.get_user_subscription_detail(db, user_id)
        used_inr, resets_at, _, _ = await EntitlementService.get_daily_expense_usage(
            db, user
        )
        plan_cfg = await EntitlementService.get_plan_configuration(db)
        limit_inr = EntitlementService.resolve_daily_limit_for_plan(
            plan_cfg, sub_detail.plan
        )
        unlimited = limit_inr is None

        audit_stmt = (
            select(AdminAuditLog)
            .where(AdminAuditLog.target_user_id == user.id)
            .order_by(AdminAuditLog.created_at.desc())
            .limit(10)
        )
        audit_res = await db.execute(audit_stmt)
        audits = [_serialize_audit(a) for a in audit_res.scalars().all()]

        return AdminUserDetail(
            id=user.id,
            email=user.email,
            full_name=user.full_name,
            phone_number=user.phone_number,
            avatar_url=user.avatar_url,
            default_currency=user.default_currency,
            timezone=user.timezone or "Asia/Kolkata",
            is_active=summary.is_active,
            is_verified=summary.is_verified,
            is_super_admin=summary.is_super_admin,
            plan=sub_detail.plan,
            is_pro=sub_detail.is_pro,
            subscription_status=sub_detail.status,
            entitlement_source=sub_detail.entitlement_source,
            is_lifetime=sub_detail.is_lifetime,
            effective_starts_at=sub_detail.effective_starts_at,
            effective_expires_at=sub_detail.effective_expires_at,
            daily_limit_inr=None if unlimited else float(limit_inr),
            daily_used_inr=float(used_inr),
            daily_remaining_inr=(
                None if unlimited else float(max(Decimal("0.00"), limit_inr - used_inr))
            ),
            daily_resets_at=resets_at,
            active_admin_grant=sub_detail.active_admin_grant,
            latest_admin_grant=sub_detail.latest_admin_grant,
            active_paid_subscription=sub_detail.active_paid_subscription,
            grant_history=sub_detail.grant_history,
            recent_audit_logs=audits,
            created_at=summary.created_at,
            last_modified_at=summary.last_modified_at,
        )

    @classmethod
    async def _check_idempotency(
        cls,
        db: AsyncSession,
        *,
        idempotency_key: Optional[str],
        target_user_id: str,
        expected_actions: Tuple[str, ...],
    ) -> Optional[AdminAuditLog]:
        if not idempotency_key or not idempotency_key.strip():
            return None
        clean_key = idempotency_key.strip()
        stmt = select(AdminAuditLog).where(AdminAuditLog.idempotency_key == clean_key)
        res = await db.execute(stmt)
        existing = res.scalar_one_or_none()
        if not existing:
            return None
        if (
            existing.target_user_id != target_user_id
            or existing.action_type not in expected_actions
        ):
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Idempotency-Key was already used for a different admin operation.",
            )
        return existing

    @classmethod
    async def _lock_target_user(cls, db: AsyncSession, user_id: str) -> User:
        cls._ensure_valid_pg_uuid(
            db, user_id, detail="Target user account not found."
        )
        stmt = (
            select(User)
            .where(User.id == user_id)
            .with_for_update()
        )
        res = await db.execute(stmt)
        user = res.scalar_one_or_none()
        if not user:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Target user account not found.",
            )
        return user

    @classmethod
    async def grant_pro(
        cls,
        db: AsyncSession,
        *,
        admin_user: User,
        target_user_id: str,
        data: GrantProRequest,
        header_idempotency_key: Optional[str] = None,
    ) -> AdminSubscriptionActionResponse:
        if target_user_id == admin_user.id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Administrators cannot grant or modify their own entitlements through user management.",
            )
        idem_key = (header_idempotency_key or data.idempotency_key or "").strip() or None
        existing_audit = await cls._check_idempotency(
            db,
            idempotency_key=idem_key,
            target_user_id=target_user_id,
            expected_actions=("PRO_GRANTED",),
        )
        if existing_audit is not None:
            sub_detail = await cls.get_user_subscription_detail(db, target_user_id)
            return AdminSubscriptionActionResponse(
                message="Manual Pro grant already applied (idempotent replay).",
                idempotent_replay=True,
                subscription=sub_detail,
                audit_log=_serialize_audit(existing_audit),
            )

        target_user = await cls._lock_target_user(db, target_user_id)
        now_utc = datetime.now(timezone.utc)
        prev_details = await EntitlementService.get_effective_subscription_details(
            db, target_user
        )
        prev_snapshot = _state_snapshot(prev_details)

        is_lifetime, new_expires_at = _resolve_target_expiration(
            now_utc,
            is_lifetime=data.is_lifetime,
            preset=data.duration_preset,
            days=data.duration_days,
            custom_expires_at=data.expires_at,
        )

        # Supersede any prior non-revoked manual grants cleanly without touching paid subscriptions
        for prior_grant in prev_details["all_admin_grants"]:
            if prior_grant.revoked_at is None:
                prior_grant.revoked_at = now_utc
                prior_grant.revoked_by = admin_user.id
                prior_grant.revoked_by_email = admin_user.email
                prior_grant.revoke_reason = f"Superseded by manual Pro grant: {data.reason}"

        new_grant = AdminSubscriptionGrant(
            id=str(uuid.uuid4()),
            user_id=target_user.id,
            entitlement_source="ADMIN_MANUAL",
            tier="PRO_ADMIN",
            is_lifetime=is_lifetime,
            starts_at=now_utc,
            expires_at=new_expires_at,
            granted_by=admin_user.id,
            granted_by_email=admin_user.email,
            grant_reason=data.reason,
            idempotency_key=idem_key,
            created_at=now_utc,
            updated_at=now_utc,
        )
        db.add(new_grant)
        target_user.is_pro = True
        target_user.updated_at = now_utc
        await db.flush()

        new_details = await EntitlementService.get_effective_subscription_details(
            db, target_user
        )
        new_snapshot = _state_snapshot(new_details)

        audit_log = AdminAuditLog(
            id=str(uuid.uuid4()),
            acting_admin_id=admin_user.id,
            acting_admin_email=admin_user.email,
            target_user_id=target_user.id,
            target_email_snapshot=target_user.email,
            action_type="PRO_GRANTED",
            previous_state_json=json.dumps(prev_snapshot),
            new_state_json=json.dumps(new_snapshot),
            reason=data.reason,
            idempotency_key=idem_key,
            created_at=now_utc,
        )
        db.add(audit_log)
        await db.commit()

        sub_detail = await cls.get_user_subscription_detail(db, target_user.id)
        horizon = "Lifetime" if is_lifetime else new_expires_at.strftime("%Y-%m-%d %H:%M UTC")
        return AdminSubscriptionActionResponse(
            message=f"Pro entitlement granted ({horizon}).",
            idempotent_replay=False,
            subscription=sub_detail,
            audit_log=_serialize_audit(audit_log),
        )

    @classmethod
    async def extend_pro(
        cls,
        db: AsyncSession,
        *,
        admin_user: User,
        target_user_id: str,
        data: ExtendProRequest,
        header_idempotency_key: Optional[str] = None,
    ) -> AdminSubscriptionActionResponse:
        if target_user_id == admin_user.id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Administrators cannot extend or modify their own entitlements through user management.",
            )
        idem_key = (header_idempotency_key or data.idempotency_key or "").strip() or None
        existing_audit = await cls._check_idempotency(
            db,
            idempotency_key=idem_key,
            target_user_id=target_user_id,
            expected_actions=("PRO_EXTENDED", "SUBSCRIPTION_EXPIRATION_CHANGED"),
        )
        if existing_audit is not None:
            sub_detail = await cls.get_user_subscription_detail(db, target_user_id)
            return AdminSubscriptionActionResponse(
                message="Pro extension already applied (idempotent replay).",
                idempotent_replay=True,
                subscription=sub_detail,
                audit_log=_serialize_audit(existing_audit),
            )

        target_user = await cls._lock_target_user(db, target_user_id)
        now_utc = datetime.now(timezone.utc)
        prev_details = await EntitlementService.get_effective_subscription_details(
            db, target_user
        )
        if not prev_details["is_pro"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="User does not have an active Pro entitlement to extend. Use Grant Pro instead.",
            )

        prev_snapshot = _state_snapshot(prev_details)
        active_grant: Optional[AdminSubscriptionGrant] = prev_details["active_admin_grant"]
        active_paid: Optional[Subscription] = prev_details["active_paid_subscription"]

        action_type = "PRO_EXTENDED"
        if data.is_lifetime or data.duration_preset == "lifetime":
            target_lifetime = True
            target_expires_at = None
        elif data.expires_at is not None:
            target_lifetime = False
            target_expires_at = _ensure_utc(data.expires_at)
            action_type = "SUBSCRIPTION_EXPIRATION_CHANGED"
        else:
            delta_days = (
                data.extend_days
                if data.extend_days is not None
                else PRESET_DAYS_MAP.get(data.duration_preset or "")
            )
            if not delta_days:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail="Valid extend_days, preset, custom expires_at, or lifetime flag is required.",
                )
            if active_grant and active_grant.is_lifetime:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="User already has a Lifetime manual Pro grant. Set an explicit custom expiration if converting.",
                )
            if active_paid and active_paid.expires_at is None and not active_grant:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="User already has an active non-expiring paid Pro subscription.",
                )

            baseline_candidates = [now_utc]
            if active_grant and active_grant.expires_at is not None:
                baseline_candidates.append(_ensure_utc(active_grant.expires_at))
            if active_paid and active_paid.expires_at is not None:
                baseline_candidates.append(_ensure_utc(active_paid.expires_at))
            baseline = max(baseline_candidates)
            target_lifetime = False
            target_expires_at = baseline + timedelta(days=int(delta_days))

        if active_grant is not None:
            active_grant.is_lifetime = target_lifetime
            active_grant.expires_at = target_expires_at
            active_grant.updated_at = now_utc
            # Keep idempotency key recorded on grant if none yet
            if idem_key and not active_grant.idempotency_key:
                active_grant.idempotency_key = idem_key
        else:
            # User had active paid subscription without manual grant: issue additive manual grant
            # leaving paid subscription record completely intact.
            grant = AdminSubscriptionGrant(
                id=str(uuid.uuid4()),
                user_id=target_user.id,
                entitlement_source="ADMIN_MANUAL",
                tier="PRO_ADMIN",
                is_lifetime=target_lifetime,
                starts_at=now_utc,
                expires_at=target_expires_at,
                granted_by=admin_user.id,
                granted_by_email=admin_user.email,
                grant_reason=data.reason,
                idempotency_key=idem_key,
                created_at=now_utc,
                updated_at=now_utc,
            )
            db.add(grant)

        target_user.is_pro = True
        target_user.updated_at = now_utc
        await db.flush()

        new_details = await EntitlementService.get_effective_subscription_details(
            db, target_user
        )
        new_snapshot = _state_snapshot(new_details)

        audit_log = AdminAuditLog(
            id=str(uuid.uuid4()),
            acting_admin_id=admin_user.id,
            acting_admin_email=admin_user.email,
            target_user_id=target_user.id,
            target_email_snapshot=target_user.email,
            action_type=action_type,
            previous_state_json=json.dumps(prev_snapshot),
            new_state_json=json.dumps(new_snapshot),
            reason=data.reason,
            idempotency_key=idem_key,
            created_at=now_utc,
        )
        db.add(audit_log)
        await db.commit()

        sub_detail = await cls.get_user_subscription_detail(db, target_user.id)
        horizon = "Lifetime" if target_lifetime else target_expires_at.strftime("%Y-%m-%d %H:%M UTC")
        return AdminSubscriptionActionResponse(
            message=f"Pro entitlement updated (expires: {horizon}).",
            idempotent_replay=False,
            subscription=sub_detail,
            audit_log=_serialize_audit(audit_log),
        )

    @classmethod
    async def revoke_pro(
        cls,
        db: AsyncSession,
        *,
        admin_user: User,
        target_user_id: str,
        data: RevokeProRequest,
        header_idempotency_key: Optional[str] = None,
    ) -> AdminSubscriptionActionResponse:
        if target_user_id == admin_user.id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Administrators cannot revoke or modify their own entitlements through user management.",
            )
        idem_key = (header_idempotency_key or data.idempotency_key or "").strip() or None
        existing_audit = await cls._check_idempotency(
            db,
            idempotency_key=idem_key,
            target_user_id=target_user_id,
            expected_actions=("PRO_REVOKED",),
        )
        if existing_audit is not None:
            sub_detail = await cls.get_user_subscription_detail(db, target_user_id)
            return AdminSubscriptionActionResponse(
                message="Manual Pro grant revocation already applied (idempotent replay).",
                idempotent_replay=True,
                subscription=sub_detail,
                audit_log=_serialize_audit(existing_audit),
            )

        target_user = await cls._lock_target_user(db, target_user_id)
        now_utc = datetime.now(timezone.utc)
        prev_details = await EntitlementService.get_effective_subscription_details(
            db, target_user
        )
        prev_snapshot = _state_snapshot(prev_details)

        revokable_grants = [
            g for g in prev_details["all_admin_grants"] if g.revoked_at is None
        ]
        if not revokable_grants:
            if prev_details["active_paid_subscription"] is not None:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="User holds a payment-provider Pro subscription with no manual admin grant to revoke.",
                )
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="No active manual admin Pro grant exists for this user.",
            )

        for g in revokable_grants:
            g.revoked_at = now_utc
            g.revoked_by = admin_user.id
            g.revoked_by_email = admin_user.email
            g.revoke_reason = data.reason
            g.updated_at = now_utc

        await db.flush()

        # Recompute effective Pro across paid subscriptions AFTER revoking manual grants.
        # Paid billing-provider subscriptions are NEVER cancelled/overwritten here!
        new_details = await EntitlementService.get_effective_subscription_details(
            db, target_user
        )
        target_user.is_pro = bool(new_details["is_pro"])
        target_user.updated_at = now_utc
        new_snapshot = _state_snapshot(new_details)

        audit_log = AdminAuditLog(
            id=str(uuid.uuid4()),
            acting_admin_id=admin_user.id,
            acting_admin_email=admin_user.email,
            target_user_id=target_user.id,
            target_email_snapshot=target_user.email,
            action_type="PRO_REVOKED",
            previous_state_json=json.dumps(prev_snapshot),
            new_state_json=json.dumps(new_snapshot),
            reason=data.reason,
            idempotency_key=idem_key,
            created_at=now_utc,
        )
        db.add(audit_log)
        await db.commit()

        sub_detail = await cls.get_user_subscription_detail(db, target_user.id)
        if sub_detail.is_pro:
            msg = "Manual admin Pro grant revoked. Active paid billing subscription remains in effect."
        else:
            plan_cfg = await EntitlementService.get_plan_configuration(db)
            free_cap = EntitlementService.resolve_daily_limit_for_plan(
                plan_cfg, PlanTier.FREE
            )
            if free_cap is None:
                msg = "Manual Pro access revoked."
            else:
                msg = (
                    f"Manual Pro access revoked. Free-plan ₹{free_cap:,.0f} daily expense limit now applies."
                )

        return AdminSubscriptionActionResponse(
            message=msg,
            idempotent_replay=False,
            subscription=sub_detail,
            audit_log=_serialize_audit(audit_log),
        )

    @classmethod
    async def list_audit_logs(
        cls,
        db: AsyncSession,
        *,
        target_user_id: Optional[str] = None,
        action_type: Optional[str] = None,
        limit: int = 25,
        offset: int = 0,
    ) -> PaginatedAdminAuditLogsResponse:
        conditions = []
        if target_user_id and target_user_id.strip():
            clean_target_id = target_user_id.strip()
            bind = db.get_bind()
            if bind is not None and bind.dialect.name == "postgresql":
                try:
                    uuid.UUID(clean_target_id)
                except Exception:
                    return PaginatedAdminAuditLogsResponse(
                        items=[],
                        total=0,
                        limit=limit,
                        offset=offset,
                        has_more=False,
                    )
            conditions.append(AdminAuditLog.target_user_id == clean_target_id)
        if action_type and action_type.strip() and action_type.upper() != "ALL":
            conditions.append(AdminAuditLog.action_type == action_type.strip().upper())

        total = int(
            (
                await db.execute(
                    select(func.count(AdminAuditLog.id)).where(*conditions)
                )
            ).scalar()
            or 0
        )

        stmt = (
            select(AdminAuditLog)
            .where(*conditions)
            .order_by(AdminAuditLog.created_at.desc())
            .offset(offset)
            .limit(limit)
        )
        res = await db.execute(stmt)
        items = [_serialize_audit(row) for row in res.scalars().all()]

        return PaginatedAdminAuditLogsResponse(
            items=items,
            total=total,
            limit=limit,
            offset=offset,
            has_more=(offset + len(items)) < total,
        )

    @staticmethod
    def _serialize_plan_config(cfg: Dict[str, Any]) -> PlanConfigurationResponse:
        pro_lim = cfg.get("pro_daily_expense_limit_inr")
        return PlanConfigurationResponse(
            id=cfg.get("id", "default"),
            free_daily_expense_limit_inr=float(cfg["free_daily_expense_limit_inr"]),
            pro_daily_expense_limit_inr=float(pro_lim) if pro_lim is not None else None,
            free_ocr_limit_monthly=int(cfg["free_ocr_limit_monthly"]),
            pro_ocr_limit_monthly=cfg.get("pro_ocr_limit_monthly"),
            free_features=dict(cfg["free_features"]),
            pro_features=dict(cfg["pro_features"]),
            default_grant_duration_preset=cfg["default_grant_duration_preset"],
            duration_presets=list(cfg["duration_presets"]),
            pro_price_monthly_usd=float(cfg["pro_price_monthly_usd"]),
            pro_price_annual_usd=float(cfg["pro_price_annual_usd"]),
            updated_by_email=cfg.get("updated_by_email"),
            last_update_reason=cfg.get("last_update_reason"),
            updated_at=cfg.get("updated_at"),
        )

    @classmethod
    async def get_plan_configuration(
        cls, db: AsyncSession
    ) -> PlanConfigurationResponse:
        cfg = await EntitlementService.get_plan_configuration(db)
        return cls._serialize_plan_config(cfg)

    @classmethod
    async def update_plan_configuration(
        cls,
        db: AsyncSession,
        *,
        admin_user: User,
        data: PlanConfigurationUpdateRequest,
        header_idempotency_key: Optional[str] = None,
    ) -> PlanConfigurationActionResponse:
        idem_key = (header_idempotency_key or data.idempotency_key or "").strip() or None
        if idem_key:
            stmt_idem = select(AdminAuditLog).where(
                AdminAuditLog.idempotency_key == idem_key
            )
            existing_audit = (await db.execute(stmt_idem)).scalar_one_or_none()
            if existing_audit is not None:
                if existing_audit.action_type != "PLAN_CONFIG_UPDATED":
                    raise HTTPException(
                        status_code=status.HTTP_409_CONFLICT,
                        detail="Idempotency-Key was already used for a different admin operation.",
                    )
                current_cfg = await cls.get_plan_configuration(db)
                return PlanConfigurationActionResponse(
                    message="Plan configuration already updated (idempotent replay).",
                    idempotent_replay=True,
                    configuration=current_cfg,
                    audit_log=_serialize_audit(existing_audit),
                )

        now_utc = datetime.now(timezone.utc)
        prev_cfg = await EntitlementService.get_plan_configuration(db)
        prev_snapshot = cls._serialize_plan_config(prev_cfg).model_dump(mode="json")

        # Merge incoming maps onto normalized baseline keys
        next_free_features = dict(prev_cfg["free_features"])
        next_free_features.update(data.free_features)
        next_pro_features = dict(prev_cfg["pro_features"])
        next_pro_features.update(data.pro_features)

        row_stmt = (
            select(PlanConfiguration)
            .where(PlanConfiguration.id == "default")
            .with_for_update()
        )
        row = (await db.execute(row_stmt)).scalar_one_or_none()

        free_limit_dec = quantize_currency(
            Decimal(str(data.free_daily_expense_limit_inr)), "INR"
        )
        pro_limit_dec = (
            quantize_currency(Decimal(str(data.pro_daily_expense_limit_inr)), "INR")
            if data.pro_daily_expense_limit_inr is not None
            else None
        )
        monthly_dec = Decimal(str(round(data.pro_price_monthly_usd, 2)))
        annual_dec = Decimal(str(round(data.pro_price_annual_usd, 2)))

        if row is None:
            row = PlanConfiguration(
                id="default",
                free_daily_expense_limit_inr=free_limit_dec,
                pro_daily_expense_limit_inr=pro_limit_dec,
                free_ocr_limit_monthly=data.free_ocr_limit_monthly,
                pro_ocr_limit_monthly=data.pro_ocr_limit_monthly,
                free_features_json=json.dumps(next_free_features),
                pro_features_json=json.dumps(next_pro_features),
                default_grant_duration_preset=data.default_grant_duration_preset,
                duration_presets_json=json.dumps(data.duration_presets),
                pro_price_monthly_usd=monthly_dec,
                pro_price_annual_usd=annual_dec,
                updated_by=admin_user.id,
                updated_by_email=admin_user.email,
                last_update_reason=data.reason,
                created_at=now_utc,
                updated_at=now_utc,
            )
            db.add(row)
        else:
            row.free_daily_expense_limit_inr = free_limit_dec
            row.pro_daily_expense_limit_inr = pro_limit_dec
            row.free_ocr_limit_monthly = data.free_ocr_limit_monthly
            row.pro_ocr_limit_monthly = data.pro_ocr_limit_monthly
            row.free_features_json = json.dumps(next_free_features)
            row.pro_features_json = json.dumps(next_pro_features)
            row.default_grant_duration_preset = data.default_grant_duration_preset
            row.duration_presets_json = json.dumps(data.duration_presets)
            row.pro_price_monthly_usd = monthly_dec
            row.pro_price_annual_usd = annual_dec
            row.updated_by = admin_user.id
            row.updated_by_email = admin_user.email
            row.last_update_reason = data.reason
            row.updated_at = now_utc

        await db.flush()
        next_cfg = await cls.get_plan_configuration(db)
        new_snapshot = next_cfg.model_dump(mode="json")

        audit_log = AdminAuditLog(
            id=str(uuid.uuid4()),
            acting_admin_id=admin_user.id,
            acting_admin_email=admin_user.email,
            target_user_id=None,
            target_email_snapshot="SYSTEM_PLAN_CONFIG",
            action_type="PLAN_CONFIG_UPDATED",
            previous_state_json=json.dumps(prev_snapshot),
            new_state_json=json.dumps(new_snapshot),
            reason=data.reason,
            idempotency_key=idem_key,
            created_at=now_utc,
        )
        db.add(audit_log)
        await db.commit()

        return PlanConfigurationActionResponse(
            message="Plan configuration updated server-side.",
            idempotent_replay=False,
            configuration=next_cfg,
            audit_log=_serialize_audit(audit_log),
        )
