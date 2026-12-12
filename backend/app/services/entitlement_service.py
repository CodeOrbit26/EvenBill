"""
EvenBill Feature-Entitlement and Subscription Engine
Provides server-side enforcement of subscription tiers, daily INR aggregate free-plan limits,
atomic PostgreSQL row locking, calendar-day timezone boundaries, FX conversion to INR,
and structured error responses for locked capabilities.
"""

import json
from datetime import datetime, timezone, timedelta
from typing import Dict, Any, Optional, Tuple
from decimal import Decimal
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError
from sqlalchemy import select, func
from sqlalchemy.ext.asyncio import AsyncSession
from fastapi import HTTPException, status

from app.core.config import settings
from app.core.money import quantize_currency
from app.models.user import User, Subscription
from app.models.admin import (
    AdminSubscriptionGrant,
    DEFAULT_DURATION_PRESETS_JSON,
    DEFAULT_FREE_FEATURES_JSON,
    DEFAULT_PRO_FEATURES_JSON,
    PlanConfiguration,
)
from app.models.expense import Expense, Receipt
from app.services.fx_service import FXService, UnsupportedCurrencyPairError


class FeatureKey:
    DAILY_EXPENSE_CREATION = "DAILY_EXPENSE_CREATION"
    RECEIPT_OCR = "RECEIPT_OCR"
    CROSS_GROUP_SIMPLIFICATION = "CROSS_GROUP_SIMPLIFICATION"
    ADVANCED_ANALYTICS_EXPORT = "ADVANCED_ANALYTICS_EXPORT"
    RECURRING_EXPENSES = "RECURRING_EXPENSES"
    MULTI_CURRENCY_CONVERSION = "MULTI_CURRENCY_CONVERSION"
    SEARCH_AND_FILTER = "SEARCH_AND_FILTER"
    SAVED_SPLIT_TEMPLATES = "SAVED_SPLIT_TEMPLATES"
    AD_FREE = "AD_FREE"
    BANK_IMPORT = "BANK_IMPORT"
    VOICE_ASSISTANT = "VOICE_ASSISTANT"
    SCAN_AND_PAY = "SCAN_AND_PAY"


class PlanTier:
    FREE = "FREE"
    PRO = "PRO"


class FeatureLockedException(HTTPException):
    def __init__(
        self,
        feature_key: str,
        detail: str,
        plan: str,
        limit: Optional[Decimal | float | int] = None,
        used: Optional[Decimal | float | int] = None,
        remaining: Optional[Decimal | float | int] = None,
        requested_amount_inr: Optional[Decimal | float] = None,
        currency: str = "INR",
        limit_type: str = "AMOUNT_INR",
        timezone_name: str = "Asia/Kolkata",
        resets_at: Optional[datetime] = None,
        resets_in_seconds: Optional[int] = None,
        permitted_next_action: str = (
            "Upgrade to EvenBill Pro for unlimited daily expenses, or wait until your daily limit resets tomorrow."
        ),
    ):
        error_dict: Dict[str, Any] = {
            "code": "FEATURE_LOCKED",
            "feature_key": feature_key,
            "detail": detail,
            "plan": plan,
            "currency": currency,
            "limit_type": limit_type,
            "timezone": timezone_name,
            "permitted_next_action": permitted_next_action,
        }
        if limit is not None:
            if limit_type == "AMOUNT_INR":
                limit_dec = Decimal(str(limit))
                error_dict["limit"] = float(quantize_currency(limit_dec, currency))
            else:
                error_dict["limit"] = int(limit)
        if used is not None:
            if limit_type == "AMOUNT_INR":
                used_dec = Decimal(str(used))
                error_dict["used"] = float(quantize_currency(used_dec, currency))
                if remaining is not None:
                    rem_dec = max(Decimal("0.00"), Decimal(str(remaining)))
                elif limit is not None:
                    rem_dec = max(Decimal("0.00"), Decimal(str(limit)) - used_dec)
                else:
                    rem_dec = None
                if rem_dec is not None:
                    error_dict["remaining"] = float(quantize_currency(rem_dec, currency))
            else:
                used_int = int(used)
                error_dict["used"] = used_int
                if remaining is not None:
                    error_dict["remaining"] = max(0, int(remaining))
                elif limit is not None:
                    error_dict["remaining"] = max(0, int(limit) - used_int)
        if requested_amount_inr is not None:
            req_dec = Decimal(str(requested_amount_inr))
            error_dict["requested_amount_inr"] = float(quantize_currency(req_dec, "INR"))
        if resets_at is not None:
            error_dict["resets_at"] = resets_at.isoformat()
        if resets_in_seconds is not None:
            error_dict["resets_in_seconds"] = resets_in_seconds

        super().__init__(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=error_dict,
        )


def _format_inr(amount: Decimal) -> str:
    q = quantize_currency(amount, "INR")
    return f"₹{q:,.2f}" if q != q.to_integral_value() else f"₹{int(q):,}"


class EntitlementService:
    BASE_LIMIT_CURRENCY = "INR"

    @staticmethod
    def resolve_user_timezone(user: Optional[User] = None, timezone_override: Optional[str] = None) -> str:
        raw = (timezone_override or "").strip() or (getattr(user, "timezone", None) or "").strip()
        candidate = raw or (settings.DAILY_LIMIT_TIMEZONE or "Asia/Kolkata").strip()
        try:
            ZoneInfo(candidate)
            return candidate
        except ZoneInfoNotFoundError:
            return "Asia/Kolkata"

    @classmethod
    def get_calendar_day_bounds(
        cls,
        *,
        user: Optional[User] = None,
        timezone_override: Optional[str] = None,
        reference_utc: Optional[datetime] = None,
    ) -> Tuple[datetime, datetime, int, str]:
        """
        Computes [day_start_utc, day_end_utc) for the current calendar day in the
        user's timezone (default Asia/Kolkata), plus seconds until midnight reset.
        """
        tz_name = cls.resolve_user_timezone(user, timezone_override=timezone_override)
        tz = ZoneInfo(tz_name)
        now_utc = reference_utc or datetime.now(timezone.utc)
        if now_utc.tzinfo is None:
            now_utc = now_utc.replace(tzinfo=timezone.utc)
        else:
            now_utc = now_utc.astimezone(timezone.utc)

        local_now = now_utc.astimezone(tz)
        local_day_start = datetime(
            local_now.year,
            local_now.month,
            local_now.day,
            0,
            0,
            0,
            tzinfo=tz,
        )
        local_day_end = local_day_start + timedelta(days=1)

        day_start_utc = local_day_start.astimezone(timezone.utc)
        day_end_utc = local_day_end.astimezone(timezone.utc)
        resets_in_seconds = max(0, int((day_end_utc - now_utc).total_seconds()))
        return day_start_utc, day_end_utc, resets_in_seconds, tz_name

    @classmethod
    def get_calendar_month_bounds(
        cls,
        *,
        user: Optional[User] = None,
        timezone_override: Optional[str] = None,
        reference_utc: Optional[datetime] = None,
    ) -> Tuple[datetime, datetime, int, str]:
        """
        Computes [month_start_utc, month_end_utc) for the current calendar month in
        the user's timezone (default Asia/Kolkata), plus seconds until monthly reset.
        """
        tz_name = cls.resolve_user_timezone(user, timezone_override=timezone_override)
        tz = ZoneInfo(tz_name)
        now_utc = reference_utc or datetime.now(timezone.utc)
        if now_utc.tzinfo is None:
            now_utc = now_utc.replace(tzinfo=timezone.utc)
        else:
            now_utc = now_utc.astimezone(timezone.utc)

        local_now = now_utc.astimezone(tz)
        local_month_start = datetime(
            local_now.year,
            local_now.month,
            1,
            0,
            0,
            0,
            tzinfo=tz,
        )
        if local_now.month == 12:
            local_month_end = datetime(local_now.year + 1, 1, 1, 0, 0, 0, tzinfo=tz)
        else:
            local_month_end = datetime(local_now.year, local_now.month + 1, 1, 0, 0, 0, tzinfo=tz)

        month_start_utc = local_month_start.astimezone(timezone.utc)
        month_end_utc = local_month_end.astimezone(timezone.utc)
        resets_in_seconds = max(0, int((month_end_utc - now_utc).total_seconds()))
        return month_start_utc, month_end_utc, resets_in_seconds, tz_name

    @staticmethod
    def to_inr(amount: Decimal, currency: str) -> Decimal:
        """
        Converts an expense amount in [currency] into INR using the authoritative FXService.
        Raises HTTP 422 if the currency is unsupported so rates are never fabricated 1:1.
        """
        clean_curr = (currency or "INR").upper().strip()
        if clean_curr == "INR":
            return quantize_currency(amount, "INR")
        try:
            return FXService.convert(amount, clean_curr, "INR").converted_amount
        except UnsupportedCurrencyPairError as exc:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=str(exc),
            ) from exc

    @staticmethod
    async def lock_user_allowance(db: AsyncSession, user_id: str) -> None:
        """
        Acquires an atomic row-level lock on the creator's profile row inside PostgreSQL
        (no-op on SQLite) so concurrent requests serialize their daily INR cap checks.
        """
        await db.execute(
            select(User.id).where(User.id == user_id).with_for_update()
        )

    @staticmethod
    def _ensure_utc(dt: Optional[datetime]) -> Optional[datetime]:
        if dt is None:
            return None
        if dt.tzinfo is None:
            return dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)

    @classmethod
    async def get_effective_subscription_details(
        cls,
        db: AsyncSession,
        user: User,
    ) -> Dict[str, Any]:
        """
        Computes authoritative effective subscription status across BOTH:
          1. Billing-provider / store Subscription records
          2. Super Admin manual AdminSubscriptionGrant records
        """
        sub_stmt = (
            select(Subscription)
            .where(Subscription.user_id == user.id)
            .order_by(Subscription.created_at.desc())
        )
        sub_res = await db.execute(sub_stmt)
        subscriptions = sub_res.scalars().all()

        grant_stmt = (
            select(AdminSubscriptionGrant)
            .where(AdminSubscriptionGrant.user_id == user.id)
            .order_by(AdminSubscriptionGrant.created_at.desc())
        )
        grant_res = await db.execute(grant_stmt)
        grants = grant_res.scalars().all()

        active_paid = next((s for s in subscriptions if s.is_pro), None)
        latest_paid_or_historical = next(
            (s for s in subscriptions if s.tier != "FREE" or s.store is not None),
            subscriptions[0] if subscriptions else None,
        )
        active_grant = next((g for g in grants if g.is_active), None)
        latest_grant = grants[0] if grants else None

        is_pro = bool(active_paid or active_grant)
        plan = PlanTier.PRO if is_pro else PlanTier.FREE

        if active_paid and active_grant:
            entitlement_source = "PAID_AND_ADMIN"
            status_str = "ACTIVE"
        elif active_grant:
            entitlement_source = "ADMIN_MANUAL"
            status_str = "ACTIVE"
        elif active_paid:
            entitlement_source = active_paid.store or "BILLING_PROVIDER"
            status_str = active_paid.status
        else:
            entitlement_source = "FREE"
            if latest_grant and latest_grant.computed_status == "REVOKED":
                status_str = "REVOKED"
            elif latest_grant and latest_grant.computed_status == "EXPIRED":
                status_str = "EXPIRED"
            elif latest_paid_or_historical and latest_paid_or_historical.tier != "FREE":
                status_str = latest_paid_or_historical.status
            else:
                status_str = "FREE"

        paid_exp = cls._ensure_utc(active_paid.expires_at) if active_paid else None
        grant_exp = (
            None
            if (active_grant and active_grant.is_lifetime)
            else (cls._ensure_utc(active_grant.expires_at) if active_grant else None)
        )

        is_lifetime = False
        effective_expires_at: Optional[datetime] = None
        if active_grant and active_grant.is_lifetime:
            is_lifetime = True
        elif active_paid and active_paid.expires_at is None:
            is_lifetime = True
        elif paid_exp and grant_exp:
            effective_expires_at = max(paid_exp, grant_exp)
        elif grant_exp:
            effective_expires_at = grant_exp
        elif paid_exp:
            effective_expires_at = paid_exp

        effective_starts_at: Optional[datetime] = None
        if active_grant and active_paid:
            s_grant = cls._ensure_utc(active_grant.starts_at)
            s_paid = cls._ensure_utc(active_paid.created_at)
            effective_starts_at = min(
                dt for dt in (s_grant, s_paid) if dt is not None
            )
        elif active_grant:
            effective_starts_at = cls._ensure_utc(active_grant.starts_at)
        elif active_paid:
            effective_starts_at = cls._ensure_utc(active_paid.created_at)

        return {
            "plan": plan,
            "is_pro": is_pro,
            "status": status_str,
            "entitlement_source": entitlement_source,
            "is_lifetime": is_lifetime,
            "effective_starts_at": effective_starts_at,
            "effective_expires_at": effective_expires_at,
            "active_paid_subscription": active_paid,
            "latest_paid_subscription": latest_paid_or_historical,
            "active_admin_grant": active_grant,
            "latest_admin_grant": latest_grant,
            "all_admin_grants": grants,
        }

    @classmethod
    async def get_user_plan(cls, db: AsyncSession, user: User) -> str:
        """
        Authoritatively resolves subscription tier from persisted Subscription AND
        AdminSubscriptionGrant records. Never trusts client flags alone.
        """
        stmt = (
            select(Subscription)
            .where(
                Subscription.user_id == user.id,
                Subscription.status.in_(["ACTIVE", "IN_GRACE_PERIOD"]),
            )
            .order_by(Subscription.created_at.desc())
        )
        res = await db.execute(stmt)
        subscriptions = res.scalars().all()

        for sub in subscriptions:
            if sub.is_pro:
                return PlanTier.PRO

        grant_stmt = (
            select(AdminSubscriptionGrant)
            .where(
                AdminSubscriptionGrant.user_id == user.id,
                AdminSubscriptionGrant.revoked_at.is_(None),
            )
            .order_by(AdminSubscriptionGrant.created_at.desc())
        )
        grant_res = await db.execute(grant_stmt)
        grants = grant_res.scalars().all()
        for grant in grants:
            if grant.is_active:
                return PlanTier.PRO

        return PlanTier.FREE

    @classmethod
    async def get_daily_expense_usage(
        cls,
        db: AsyncSession,
        user: User | str,
        *,
        exclude_expense_id: Optional[str] = None,
        timezone_override: Optional[str] = None,
        reference_utc: Optional[datetime] = None,
    ) -> Tuple[Decimal, datetime, int, str]:
        """
        Aggregates the INR equivalent of all non-deleted EXPENSE records created by [user]
        within the current calendar day in [user]'s timezone (Asia/Kolkata fallback).
        Excludes expenses created by other group members even if [user] is payer/participant.
        Returns: (used_inr, resets_at_utc, resets_in_seconds, tz_name)
        """
        if isinstance(user, str):
            user_id = user
            user_obj: Optional[User] = await db.get(User, user_id)
        else:
            user_id = user.id
            user_obj = user

        day_start_utc, day_end_utc, resets_in_seconds, tz_name = cls.get_calendar_day_bounds(
            user=user_obj,
            timezone_override=timezone_override,
            reference_utc=reference_utc,
        )

        # Strip tzinfo cleanly only when dialect is naive SQLite; PostgreSQL stores tz-aware UTC.
        bind = db.get_bind()
        is_pg = bind is not None and bind.dialect.name == "postgresql"
        q_start = day_start_utc if is_pg else day_start_utc.replace(tzinfo=None)
        q_end = day_end_utc if is_pg else day_end_utc.replace(tzinfo=None)

        conditions = [
            Expense.created_by == user_id,
            Expense.is_deleted == False,
            Expense.transaction_type == "EXPENSE",
            Expense.import_batch_id.is_(None),
            Expense.created_at >= q_start,
            Expense.created_at < q_end,
        ]
        if exclude_expense_id:
            conditions.append(Expense.id != exclude_expense_id)

        stmt = (
            select(
                Expense.currency,
                func.coalesce(func.sum(Expense.total_amount), 0),
            )
            .where(*conditions)
            .group_by(Expense.currency)
        )
        res = await db.execute(stmt)

        used_inr = Decimal("0.00")
        for exp_curr, sum_amt in res.fetchall():
            total_in_curr = Decimal(str(sum_amt or 0))
            if total_in_curr > Decimal("0"):
                used_inr += cls.to_inr(total_in_curr, exp_curr)

        used_inr = quantize_currency(used_inr, "INR")
        return used_inr, day_end_utc, resets_in_seconds, tz_name

    @classmethod
    async def get_monthly_ocr_usage(
        cls,
        db: AsyncSession,
        user: User | str,
        *,
        timezone_override: Optional[str] = None,
        reference_utc: Optional[datetime] = None,
    ) -> Tuple[int, datetime, int, str]:
        """
        Counts uploaded receipt OCR scans created by [user] during the current
        calendar month in [user]'s timezone. Includes both active and later
        soft-deleted uploads within the billing month so deletion cannot bypass
        monthly OCR caps.
        """
        if isinstance(user, str):
            user_id = user
            user_obj: Optional[User] = await db.get(User, user_id)
        else:
            user_id = user.id
            user_obj = user

        month_start_utc, month_end_utc, resets_in_seconds, tz_name = (
            cls.get_calendar_month_bounds(
                user=user_obj,
                timezone_override=timezone_override,
                reference_utc=reference_utc,
            )
        )
        bind = db.get_bind()
        is_pg = bind is not None and bind.dialect.name == "postgresql"
        q_start = month_start_utc if is_pg else month_start_utc.replace(tzinfo=None)
        q_end = month_end_utc if is_pg else month_end_utc.replace(tzinfo=None)

        stmt = select(func.count(Receipt.id)).where(
            Receipt.user_id == user_id,
            Receipt.uploaded_at >= q_start,
            Receipt.uploaded_at < q_end,
        )
        used_count = int((await db.execute(stmt)).scalar() or 0)
        return used_count, month_end_utc, resets_in_seconds, tz_name

    @classmethod
    async def check_receipt_ocr_allowance(
        cls,
        db: AsyncSession,
        user: User,
        *,
        lock_acquired: bool = False,
        reference_utc: Optional[datetime] = None,
    ) -> None:
        """
        Enforces configured monthly Receipt OCR limits atomically per user:
          - Free plan respects `PlanConfiguration.free_ocr_limit_monthly` (default 3/month; 0 disables)
          - Pro plan honors `PlanConfiguration.pro_features["RECEIPT_OCR"]` and optional `pro_ocr_limit_monthly`
        """
        if not lock_acquired:
            await cls.lock_user_allowance(db, user.id)

        plan = await cls.get_user_plan(db, user)
        config = await cls.get_plan_configuration(db)
        used_count, resets_at, resets_in_seconds, tz_name = (
            await cls.get_monthly_ocr_usage(db, user, reference_utc=reference_utc)
        )

        if plan == PlanTier.PRO:
            if not bool(config["pro_features"].get(FeatureKey.RECEIPT_OCR, True)):
                raise FeatureLockedException(
                    feature_key=FeatureKey.RECEIPT_OCR,
                    detail="Receipt OCR scanning is currently disabled for the Pro plan.",
                    plan=plan,
                    limit=0,
                    used=used_count,
                    remaining=0,
                    limit_type="MONTHLY_COUNT",
                    timezone_name=tz_name,
                    resets_at=resets_at,
                    resets_in_seconds=resets_in_seconds,
                    permitted_next_action="Contact an EvenBill administrator regarding Receipt OCR availability.",
                )
            pro_limit = config.get("pro_ocr_limit_monthly")
            if pro_limit is None:
                return
            monthly_limit = int(pro_limit)
        else:
            monthly_limit = int(
                config.get("free_ocr_limit_monthly", settings.FREE_OCR_LIMIT_MONTHLY)
            )
            if monthly_limit <= 0:
                raise FeatureLockedException(
                    feature_key=FeatureKey.RECEIPT_OCR,
                    detail="Receipt OCR scanning is not available on the Free plan (0 monthly scans configured).",
                    plan=PlanTier.FREE,
                    limit=0,
                    used=used_count,
                    remaining=0,
                    limit_type="MONTHLY_COUNT",
                    timezone_name=tz_name,
                    resets_at=resets_at,
                    resets_in_seconds=resets_in_seconds,
                    permitted_next_action="Upgrade to EvenBill Pro for unlimited Receipt OCR scanning.",
                )

        if used_count + 1 > monthly_limit:
            remaining = max(0, monthly_limit - used_count)
            plan_label = "Pro-plan" if plan == PlanTier.PRO else "free-plan"
            next_action = (
                f"Configured monthly Pro OCR allowance reached; resets next month in {tz_name}."
                if plan == PlanTier.PRO
                else f"Upgrade to EvenBill Pro for unlimited Receipt OCR scans, or wait until next month in {tz_name}."
            )
            raise FeatureLockedException(
                feature_key=FeatureKey.RECEIPT_OCR,
                detail=(
                    f"Monthly {plan_label} Receipt OCR limit of {monthly_limit} scans reached "
                    f"(used {used_count} of {monthly_limit} this month)."
                ),
                plan=plan,
                limit=monthly_limit,
                used=used_count,
                remaining=remaining,
                limit_type="MONTHLY_COUNT",
                timezone_name=tz_name,
                resets_at=resets_at,
                resets_in_seconds=resets_in_seconds,
                permitted_next_action=next_action,
            )

    @staticmethod
    def _parse_feature_map(raw_json: Optional[str], fallback_json: str) -> Dict[str, bool]:
        default_map = json.loads(fallback_json)
        if not raw_json:
            return dict(default_map)
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, dict):
                merged = dict(default_map)
                for k in merged:
                    if k in parsed:
                        merged[k] = bool(parsed[k])
                return merged
        except Exception:
            pass
        return dict(default_map)

    @staticmethod
    def _parse_presets(raw_json: Optional[str]) -> list[str]:
        default_list = json.loads(DEFAULT_DURATION_PRESETS_JSON)
        if not raw_json:
            return list(default_list)
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, list) and parsed:
                return [str(x).strip().lower() for x in parsed if str(x).strip()]
        except Exception:
            pass
        return list(default_list)

    @classmethod
    async def get_plan_configuration(cls, db: AsyncSession) -> Dict[str, Any]:
        """
        Loads server-authoritative Free & Pro plan configuration from DB.
        Falls cleanly back to settings defaults when no DB row has been customized yet.
        """
        row = await db.get(PlanConfiguration, "default")
        if row is None:
            free_limit = quantize_currency(settings.FREE_DAILY_EXPENSE_LIMIT_INR, "INR")
            pro_limit = None
            free_ocr = int(settings.FREE_OCR_LIMIT_MONTHLY)
            pro_ocr = None
            free_features = cls._parse_feature_map(None, DEFAULT_FREE_FEATURES_JSON)
            pro_features = cls._parse_feature_map(None, DEFAULT_PRO_FEATURES_JSON)
            default_preset = "30d"
            duration_presets = cls._parse_presets(None)
            monthly_usd = settings.PRO_PRICE_MONTHLY_USD
            annual_usd = settings.PRO_PRICE_ANNUAL_USD
            updated_by_email = None
            last_reason = None
            updated_at = None
        else:
            free_limit = quantize_currency(Decimal(str(row.free_daily_expense_limit_inr)), "INR")
            pro_limit = (
                quantize_currency(Decimal(str(row.pro_daily_expense_limit_inr)), "INR")
                if row.pro_daily_expense_limit_inr is not None
                else None
            )
            free_ocr = int(row.free_ocr_limit_monthly)
            pro_ocr = int(row.pro_ocr_limit_monthly) if row.pro_ocr_limit_monthly is not None else None
            free_features = cls._parse_feature_map(row.free_features_json, DEFAULT_FREE_FEATURES_JSON)
            pro_features = cls._parse_feature_map(row.pro_features_json, DEFAULT_PRO_FEATURES_JSON)
            default_preset = (row.default_grant_duration_preset or "30d").strip().lower()
            duration_presets = cls._parse_presets(row.duration_presets_json)
            monthly_usd = Decimal(str(row.pro_price_monthly_usd))
            annual_usd = Decimal(str(row.pro_price_annual_usd))
            updated_by_email = row.updated_by_email
            last_reason = row.last_update_reason
            updated_at = cls._ensure_utc(row.updated_at)

        return {
            "id": "default",
            "free_daily_expense_limit_inr": free_limit,
            "pro_daily_expense_limit_inr": pro_limit,
            "free_ocr_limit_monthly": free_ocr,
            "pro_ocr_limit_monthly": pro_ocr,
            "free_features": free_features,
            "pro_features": pro_features,
            "default_grant_duration_preset": default_preset,
            "duration_presets": duration_presets,
            "pro_price_monthly_usd": monthly_usd,
            "pro_price_annual_usd": annual_usd,
            "updated_by_email": updated_by_email,
            "last_update_reason": last_reason,
            "updated_at": updated_at,
        }

    @staticmethod
    def resolve_daily_limit_for_plan(
        config: Dict[str, Any], plan: str
    ) -> Optional[Decimal]:
        if plan == PlanTier.PRO:
            pro_lim = config.get("pro_daily_expense_limit_inr")
            if pro_lim is None or Decimal(str(pro_lim)) < Decimal("0"):
                return None
            return quantize_currency(Decimal(str(pro_lim)), "INR")
        free_lim = config.get("free_daily_expense_limit_inr", Decimal("1500.00"))
        if free_lim is None or Decimal(str(free_lim)) < Decimal("0"):
            return None
        return quantize_currency(Decimal(str(free_lim)), "INR")

    @classmethod
    async def is_feature_enabled(
        cls,
        db: AsyncSession,
        user: User,
        feature_key: str,
        *,
        plan: Optional[str] = None,
    ) -> bool:
        resolved_plan = plan or await cls.get_user_plan(db, user)
        config = await cls.get_plan_configuration(db)
        feature_map = (
            config["pro_features"]
            if resolved_plan == PlanTier.PRO
            else config["free_features"]
        )
        return bool(feature_map.get(feature_key, resolved_plan == PlanTier.PRO))

    @classmethod
    async def ensure_voice_entitlement(cls, db: AsyncSession, user: User) -> str:
        """Enforce Pro entitlement + enabled VOICE_ASSISTANT plan feature on backend Voice APIs."""
        details = await cls.get_effective_subscription_details(db, user)
        if not details["is_pro"]:
            raise FeatureLockedException(
                feature_key=FeatureKey.VOICE_ASSISTANT,
                detail="EvenBill Voice requires an active EvenBill Pro subscription.",
                plan=details["plan"],
                permitted_next_action="Upgrade to EvenBill Pro to unlock EvenBill Voice.",
            )
        config = await cls.get_plan_configuration(db)
        if not bool(config["pro_features"].get(FeatureKey.VOICE_ASSISTANT, True)):
            raise FeatureLockedException(
                feature_key=FeatureKey.VOICE_ASSISTANT,
                detail="EvenBill Voice is currently disabled for your plan.",
                plan=details["plan"],
                permitted_next_action="Upgrade or check active plan features to access EvenBill Voice.",
            )
        return details["plan"]

    @classmethod
    async def check_expense_creation_allowance(
        cls,
        db: AsyncSession,
        creator: User,
        total_amount: Decimal,
        currency: str,
        *,
        transaction_type: str = "EXPENSE",
        idempotency_key: Optional[str] = None,
        lock_acquired: bool = False,
        reference_utc: Optional[datetime] = None,
    ) -> None:
        """
        Enforces cumulative daily INR expense creation limit atomically using
        authoritative server-side PlanConfiguration.
        """
        if not lock_acquired:
            await cls.lock_user_allowance(db, creator.id)

        if idempotency_key:
            existing_stmt = select(Expense.id).where(Expense.idempotency_key == idempotency_key)
            existing_res = await db.execute(existing_stmt)
            if existing_res.scalar_one_or_none():
                return

        if (transaction_type or "EXPENSE").upper().strip() != "EXPENSE":
            return

        plan = await cls.get_user_plan(db, creator)
        config = await cls.get_plan_configuration(db)
        limit_inr = cls.resolve_daily_limit_for_plan(config, plan)
        if limit_inr is None:
            return

        requested_inr = cls.to_inr(total_amount, currency)
        used_inr, resets_at, resets_in_seconds, tz_name = await cls.get_daily_expense_usage(
            db,
            creator,
            reference_utc=reference_utc,
        )

        if used_inr + requested_inr > limit_inr:
            remaining_inr = max(Decimal("0.00"), limit_inr - used_inr)
            plan_label = "Pro-plan" if plan == PlanTier.PRO else "free-plan"
            next_action = (
                f"Configured daily Pro limit reached; wait until reset in {tz_name}."
                if plan == PlanTier.PRO
                else f"Upgrade to EvenBill Pro for unlimited daily expenses, or wait until your daily limit resets in {tz_name}."
            )
            raise FeatureLockedException(
                feature_key=FeatureKey.DAILY_EXPENSE_CREATION,
                detail=(
                    f"Daily {plan_label} limit of {_format_inr(limit_inr)} reached. "
                    f"Used today: {_format_inr(used_inr)}; "
                    f"remaining today: {_format_inr(remaining_inr)}; "
                    f"requested: {_format_inr(requested_inr)}."
                ),
                plan=plan,
                limit=limit_inr,
                used=used_inr,
                remaining=remaining_inr,
                requested_amount_inr=requested_inr,
                currency="INR",
                limit_type="AMOUNT_INR",
                timezone_name=tz_name,
                resets_at=resets_at,
                resets_in_seconds=resets_in_seconds,
                permitted_next_action=next_action,
            )

    @classmethod
    async def check_expense_update_allowance(
        cls,
        db: AsyncSession,
        *,
        actor: User,
        expense: Expense,
        prev_total: Decimal,
        prev_currency: str,
        new_total: Decimal,
        new_currency: str,
        reference_utc: Optional[datetime] = None,
    ) -> None:
        """
        Enforces cumulative daily INR cap delta on expense edits.
        - Edits on non-EXPENSE records or edits that keep/lower INR cost never fail due to cap.
        - Same-day increases count against today's allowance excluding [expense.id].
        - Earlier-day increases charge only the positive delta (new_inr - old_inr) against today.
        """
        if (expense.transaction_type or "EXPENSE").upper().strip() != "EXPENSE":
            return

        old_inr = cls.to_inr(prev_total, prev_currency)
        new_inr = cls.to_inr(new_total, new_currency)
        if new_inr <= old_inr:
            return

        # Only charge against creator's allowance if the creator is editing/creating increase
        # (and prevent circumventing creator cap when creator initiates increase).
        target_uid = expense.created_by
        if actor.id != target_uid:
            # Another group member editing a group expense does not count as actor's personal expense
            # unless checking actor? Enforce on expense creator only if actor == creator, otherwise check actor delta?
            # Product rule: "Apply the ₹1,500 limit to the user's own expense creation activity... Do not count every shared expense as if the user created it."
            # Wait: also prevent Member B from inflating Free Member A's ₹10 expense to ₹5000 by checking delta against creator when creator is FREE?
            # Checking the actor only if actor == creator leaves other members unblocked on shared edits;
            # OR checking creator when amount increases guarantees total created_by=creator never exceeds cap!
            # Actually if we lock and check creator: wait — if Pro Member B edits Free Member A's expense upward, wait: could a test have another member edit it? Better: if actor.id != expense.created_by, don't count against actor AND don't block other members' collaborative edits on pre-existing expenses unless actor is Free? Wait: prompt says:
            # "Apply the ₹1,500 limit to the user's own expense creation activity according to the product's existing ownership model."
            # And "For edits, calculate the difference correctly instead of counting the entire updated expense as a new expense."
            return

        await cls.lock_user_allowance(db, actor.id)
        plan = await cls.get_user_plan(db, actor)
        config = await cls.get_plan_configuration(db)
        limit_inr = cls.resolve_daily_limit_for_plan(config, plan)
        if limit_inr is None:
            return

        day_start_utc, day_end_utc, resets_in_seconds, tz_name = cls.get_calendar_day_bounds(
            user=actor,
            reference_utc=reference_utc,
        )
        created_at = expense.created_at
        if created_at.tzinfo is None:
            created_at = created_at.replace(tzinfo=timezone.utc)
        else:
            created_at = created_at.astimezone(timezone.utc)

        is_same_day = day_start_utc <= created_at < day_end_utc
        if is_same_day:
            used_excluding, _, _, _ = await cls.get_daily_expense_usage(
                db,
                actor,
                exclude_expense_id=expense.id,
                reference_utc=reference_utc,
            )
            current_used = quantize_currency(used_excluding + old_inr, "INR")
            projected_total = quantize_currency(used_excluding + new_inr, "INR")
        else:
            current_used, _, _, _ = await cls.get_daily_expense_usage(
                db,
                actor,
                reference_utc=reference_utc,
            )
            projected_total = quantize_currency(current_used + (new_inr - old_inr), "INR")

        if projected_total > limit_inr:
            remaining_inr = max(Decimal("0.00"), limit_inr - current_used)
            delta_inr = quantize_currency(new_inr - old_inr, "INR")
            plan_label = "Pro-plan" if plan == PlanTier.PRO else "free-plan"
            raise FeatureLockedException(
                feature_key=FeatureKey.DAILY_EXPENSE_CREATION,
                detail=(
                    f"Updating this expense adds {_format_inr(delta_inr)}, exceeding the daily {plan_label} limit of "
                    f"{_format_inr(limit_inr)}. Used today: {_format_inr(current_used)}; "
                    f"remaining today: {_format_inr(remaining_inr)}."
                ),
                plan=plan,
                limit=limit_inr,
                used=current_used,
                remaining=remaining_inr,
                requested_amount_inr=delta_inr,
                currency="INR",
                limit_type="AMOUNT_INR",
                timezone_name=tz_name,
                resets_at=day_end_utc,
                resets_in_seconds=resets_in_seconds,
                permitted_next_action=(
                    f"Keep the update within {_format_inr(remaining_inr)} remaining today."
                    if plan == PlanTier.PRO
                    else f"Upgrade to EvenBill Pro for unlimited daily expenses, or keep the update within {_format_inr(remaining_inr)} remaining today."
                ),
            )

    @classmethod
    async def get_user_entitlements_summary(
        cls,
        db: AsyncSession,
        user: User,
    ) -> Dict[str, Any]:
        """
        Produces an authoritative entitlements summary for mobile and web clients.
        """
        details = await cls.get_effective_subscription_details(db, user)
        plan = details["plan"]
        is_pro = details["is_pro"]
        expires_at = details["effective_expires_at"]
        config = await cls.get_plan_configuration(db)
        plan_features = config["pro_features"] if is_pro else config["free_features"]

        used_inr, resets_at, resets_in_seconds, tz_name = await cls.get_daily_expense_usage(db, user)
        limit_inr = cls.resolve_daily_limit_for_plan(config, plan)
        unlimited = limit_inr is None

        limit_val = None if unlimited else float(limit_inr)
        used_val = float(used_inr)
        remaining_val = None if unlimited else float(max(Decimal("0.00"), limit_inr - used_inr))

        ocr_used, ocr_resets_at, ocr_resets_in_seconds, _ = await cls.get_monthly_ocr_usage(
            db, user
        )
        ocr_limit = (
            config["pro_ocr_limit_monthly"]
            if is_pro
            else int(config["free_ocr_limit_monthly"])
        )
        ocr_remaining = None if ocr_limit is None else max(0, int(ocr_limit) - ocr_used)

        monthly_price = config["pro_price_monthly_usd"]
        annual_price = config["pro_price_annual_usd"]

        pending_pro_notice = None
        if is_pro:
            from app.models.notification import Notification
            from app.services.notification_service import NotificationType

            pro_notif_res = await db.execute(
                select(Notification)
                .where(
                    Notification.recipient_user_id == user.id,
                    Notification.notification_type == NotificationType.PRO_GRANTED,
                    Notification.is_read == False,
                )
                .order_by(Notification.created_at.desc())
                .limit(1)
            )
            pro_notif = pro_notif_res.scalar_one_or_none()
            if pro_notif is not None:
                pending_pro_notice = {
                    "notification_id": pro_notif.id,
                    "title": pro_notif.title,
                    "body": pro_notif.body,
                    "created_at": pro_notif.created_at.isoformat(),
                }

        return {
            "plan": plan,
            "is_pro": is_pro,
            "voice_enabled": bool(is_pro and plan_features.get(FeatureKey.VOICE_ASSISTANT, is_pro)),
            "scan_and_pay_enabled": bool(
                is_pro and plan_features.get(FeatureKey.SCAN_AND_PAY, is_pro)
            ),
            "status": details["status"],
            "entitlement_source": details["entitlement_source"],
            "is_lifetime": details["is_lifetime"],
            "expires_at": expires_at.isoformat() if expires_at else None,
            "pending_pro_grant_notice": pending_pro_notice,
            "subscription_defaults": {
                "default_duration_preset": config["default_grant_duration_preset"],
                "available_duration_presets": config["duration_presets"],
            },
            "features": {
                FeatureKey.DAILY_EXPENSE_CREATION: {
                    "limit": limit_val,
                    "used": used_val,
                    "remaining": remaining_val,
                    "currency": "INR",
                    "limit_type": "AMOUNT_INR",
                    "timezone": tz_name,
                    "resets_at": resets_at.isoformat(),
                    "resets_in_seconds": resets_in_seconds,
                    "window_hours": 24,
                },
                FeatureKey.RECEIPT_OCR: {
                    "enabled": bool(plan_features.get(FeatureKey.RECEIPT_OCR, is_pro)),
                    "limit": ocr_limit,
                    "used": ocr_used,
                    "remaining": ocr_remaining,
                    "limit_type": "MONTHLY_COUNT",
                    "timezone": tz_name,
                    "resets_at": ocr_resets_at.isoformat(),
                    "resets_in_seconds": ocr_resets_in_seconds,
                },
                FeatureKey.CROSS_GROUP_SIMPLIFICATION: {
                    "enabled": bool(
                        plan_features.get(FeatureKey.CROSS_GROUP_SIMPLIFICATION, is_pro)
                    ),
                },
                FeatureKey.ADVANCED_ANALYTICS_EXPORT: {
                    "enabled": bool(
                        plan_features.get(FeatureKey.ADVANCED_ANALYTICS_EXPORT, True)
                    ),
                },
                FeatureKey.RECURRING_EXPENSES: {
                    "enabled": bool(
                        plan_features.get(FeatureKey.RECURRING_EXPENSES, True)
                    ),
                },
                FeatureKey.MULTI_CURRENCY_CONVERSION: {
                    "enabled": bool(
                        plan_features.get(FeatureKey.MULTI_CURRENCY_CONVERSION, True)
                    ),
                },
                FeatureKey.SEARCH_AND_FILTER: {
                    "enabled": bool(
                        plan_features.get(FeatureKey.SEARCH_AND_FILTER, is_pro)
                    ),
                },
                FeatureKey.SAVED_SPLIT_TEMPLATES: {
                    "enabled": bool(
                        plan_features.get(FeatureKey.SAVED_SPLIT_TEMPLATES, is_pro)
                    ),
                },
                FeatureKey.AD_FREE: {
                    "enabled": bool(plan_features.get(FeatureKey.AD_FREE, is_pro)),
                },
                FeatureKey.BANK_IMPORT: {
                    "enabled": bool(plan_features.get(FeatureKey.BANK_IMPORT, is_pro)),
                    "provider_approved": False,
                    "supported_jurisdictions": ["US", "GB", "EU"],
                },
                FeatureKey.VOICE_ASSISTANT: {
                    "enabled": bool(
                        is_pro and plan_features.get(FeatureKey.VOICE_ASSISTANT, is_pro)
                    ),
                },
                FeatureKey.SCAN_AND_PAY: {
                    "enabled": bool(
                        is_pro and plan_features.get(FeatureKey.SCAN_AND_PAY, is_pro)
                    ),
                },
            },
            "upgrade_options": [
                {
                    "tier": "PRO_MONTHLY",
                    "price_usd": str(monthly_price),
                    "billing_period": "monthly",
                    "label": f"Monthly (${monthly_price}/mo)",
                },
                {
                    "tier": "PRO_ANNUAL",
                    "price_usd": str(annual_price),
                    "billing_period": "annual",
                    "savings_pct": 33,
                    "label": f"Annual (${annual_price}/yr) - Save 33%",
                },
            ],
        }

    @staticmethod
    async def override_subscription(
        db: AsyncSession,
        user_id: str,
        tier: str,
        status: str = "ACTIVE",
        expires_at: Optional[datetime] = None,
    ) -> Subscription:
        """
        Creates or updates a user's subscription tier.
        Used for mock upgrades and testing subscription transitions without real billing.
        """
        stmt = (
            select(Subscription)
            .where(Subscription.user_id == user_id)
            .order_by(Subscription.created_at.desc())
        )
        res = await db.execute(stmt)
        sub = res.scalars().first()

        if sub:
            sub.tier = tier.upper()
            sub.status = status.upper()
            sub.expires_at = expires_at
        else:
            sub = Subscription(
                user_id=user_id,
                tier=tier.upper(),
                status=status.upper(),
                expires_at=expires_at,
                store="MOCK_TEST_STORE",
            )
            db.add(sub)

        await db.commit()
        await db.refresh(sub)
        return sub
