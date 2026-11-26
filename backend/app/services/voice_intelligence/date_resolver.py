"""
Timezone-aware Date Resolution for EvenBill Voice Phase 2.
Converts user-relative terms (aaj, kal, parso, today, yesterday) strictly
using the authenticated client's timezone before computing calendar dates.
"""

from datetime import date, datetime, timedelta, timezone, tzinfo
from typing import Optional, Tuple
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from app.schemas.voice_draft import VoiceRelativeDateHint


def resolve_user_timezone(
    timezone_name: Optional[str] = None,
    utc_offset_minutes: Optional[int] = None,
) -> tzinfo:
    """Resolves IANA timezone first, falling back to fixed UTC offset, then UTC."""
    if timezone_name and timezone_name.strip():
        try:
            return ZoneInfo(timezone_name.strip())
        except (ZoneInfoNotFoundError, ValueError):
            pass

    if utc_offset_minutes is not None:
        return timezone(timedelta(minutes=utc_offset_minutes))

    return timezone.utc


def local_today_for_user(
    reference_time: Optional[datetime] = None,
    timezone_name: Optional[str] = None,
    utc_offset_minutes: Optional[int] = None,
) -> date:
    """Computes current local calendar date in the user's resolved timezone."""
    ref = reference_time or datetime.now(timezone.utc)
    if ref.tzinfo is None:
        ref = ref.replace(tzinfo=timezone.utc)
    user_tz = resolve_user_timezone(timezone_name, utc_offset_minutes)
    return ref.astimezone(user_tz).date()


def resolve_expense_date(
    *,
    reference_time: Optional[datetime],
    timezone_name: Optional[str],
    utc_offset_minutes: Optional[int],
    expense_date_iso: Optional[str],
    relative_date_hint: VoiceRelativeDateHint,
) -> Tuple[Optional[date], bool, Optional[str]]:
    """
    Resolves spoken/extracted expense dates cleanly in the user's local timezone.
    Returns (resolved_date, is_explicit, validation_error).
    """
    today_local = local_today_for_user(
        reference_time=reference_time,
        timezone_name=timezone_name,
        utc_offset_minutes=utc_offset_minutes,
    )

    if expense_date_iso and expense_date_iso.strip():
        raw_iso = expense_date_iso.strip()[:10]
        try:
            parsed = date.fromisoformat(raw_iso)
            return parsed, True, None
        except ValueError:
            return None, False, f"Unrecognized expense date '{expense_date_iso}'. Please share a valid date."

    if relative_date_hint == "TODAY":
        return today_local, True, None
    if relative_date_hint == "YESTERDAY":
        return today_local - timedelta(days=1), True, None
    if relative_date_hint == "DAY_BEFORE_YESTERDAY":
        return today_local - timedelta(days=2), True, None
    if relative_date_hint == "TOMORROW":
        return today_local + timedelta(days=1), True, None

    return None, False, None
