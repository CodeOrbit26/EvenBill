"""
EvenBill Friends & Bilateral Relationships REST Endpoints
"""

from typing import Dict, List, Optional
from decimal import Decimal
from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import func, select, or_, and_
from sqlalchemy.orm import selectinload
from sqlalchemy.ext.asyncio import AsyncSession
from app.db.session import get_db
from app.api.deps import get_current_user
from app.models.user import User
from app.models.group import Group, GroupMember
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.settlement import Settlement
from app.core.money import quantize_currency
from app.schemas.common import APIResponse
from app.services.ledger_service import LedgerService

router = APIRouter(prefix="/friends", tags=["Friends"])


class SharedGroupSummary(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    name: str
    group_type: str = "OTHER"
    icon_key: Optional[str] = None
    accent_color: Optional[str] = None


class FriendItem(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    name: str
    email: str
    avatar_url: Optional[str] = None
    net_balance: Decimal
    currency: str
    status: str  # YOU_ARE_OWED, YOU_OWE, SETTLED
    shared_groups_count: int = 0
    shared_groups: List[SharedGroupSummary] = Field(default_factory=list)


class AddFriendRequest(BaseModel):
    email: str


def _sanitize_friend_email(raw_email: Optional[str]) -> str:
    email = (raw_email or "").strip()
    if email.lower().endswith("@member.evenbill.local"):
        return ""
    return email


async def _fetch_shared_groups_by_user(
    db: AsyncSession,
    current_user_id: str,
    target_user_ids: Optional[List[str]] = None,
) -> Dict[str, List[SharedGroupSummary]]:
    my_active_groups_sq = (
        select(GroupMember.group_id)
        .join(Group, Group.id == GroupMember.group_id)
        .where(
            GroupMember.user_id == current_user_id,
            GroupMember.is_active == True,
            Group.is_archived == False,
        )
    )
    filters = [
        GroupMember.group_id.in_(my_active_groups_sq),
        GroupMember.user_id != current_user_id,
        GroupMember.is_active == True,
        Group.is_archived == False,
    ]
    if target_user_ids is not None:
        if not target_user_ids:
            return {}
        filters.append(GroupMember.user_id.in_(target_user_ids))

    co_members_stmt = (
        select(
            GroupMember.user_id,
            Group.id,
            Group.name,
            Group.group_type,
            Group.icon_key,
            Group.accent_color,
        )
        .join(Group, Group.id == GroupMember.group_id)
        .where(*filters)
        .order_by(func.lower(Group.name))
    )
    co_res = await db.execute(co_members_stmt)
    shared_map: Dict[str, List[SharedGroupSummary]] = {}
    seen_pairs: set[tuple[str, str]] = set()
    for uid, grp_id, grp_name, grp_type, icon_key, accent_color in co_res.fetchall():
        pair = (uid, grp_id)
        if pair in seen_pairs:
            continue
        seen_pairs.add(pair)
        shared_map.setdefault(uid, []).append(
            SharedGroupSummary(
                id=grp_id,
                name=grp_name,
                group_type=grp_type or "OTHER",
                icon_key=icon_key,
                accent_color=accent_color,
            )
        )
    return shared_map


@router.get("/", response_model=APIResponse[List[FriendItem]])
async def list_friends(
    limit: int = Query(100, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    currency = current_user.default_currency or "USD"

    # 1. Compute direct bilateral overview once and reuse discovered counterparties (eliminates duplicate scan)
    per_counterparty, _, _, direct_counterparties = await LedgerService.get_direct_bilateral_overview(
        db=db,
        user_id=current_user.id,
        target_currency=currency,
    )
    friend_user_ids = set(direct_counterparties)

    # 2. Discover active co-members AND their shared non-archived groups in one single query
    shared_groups_by_user = await _fetch_shared_groups_by_user(
        db=db,
        current_user_id=current_user.id,
    )
    friend_user_ids.update(shared_groups_by_user.keys())
    friend_user_ids.discard(current_user.id)

    if not friend_user_ids:
        return APIResponse(data=[])

    users_stmt = (
        select(User)
        .where(User.id.in_(list(friend_user_ids)), User.is_active == True)
        .order_by(func.lower(User.full_name))
        .offset(offset)
        .limit(limit)
    )
    users_res = await db.execute(users_stmt)
    friends = users_res.scalars().all()

    items: List[FriendItem] = []
    for f in friends:
        net_bal = quantize_currency(per_counterparty.get(f.id, Decimal("0")), currency)
        if net_bal > Decimal("0"):
            bal_status = "YOU_ARE_OWED"
        elif net_bal < Decimal("0"):
            bal_status = "YOU_OWE"
        else:
            bal_status = "SETTLED"

        public_email = _sanitize_friend_email(f.email)
        display_name = (f.full_name or "").strip() or (
            public_email.split("@")[0] if public_email else "Group Member"
        )
        shared_groups = shared_groups_by_user.get(f.id, [])

        items.append(
            FriendItem(
                id=f.id,
                name=display_name,
                email=public_email,
                avatar_url=f.avatar_url,
                net_balance=net_bal,
                currency=currency,
                status=bal_status,
                shared_groups_count=len(shared_groups),
                shared_groups=shared_groups,
            )
        )

    return APIResponse(data=items)


@router.post("/", response_model=APIResponse[FriendItem], status_code=status.HTTP_201_CREATED)
async def add_friend(
    data: AddFriendRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    target_email = data.email.lower().strip()
    if target_email == current_user.email.lower():
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="You cannot add yourself as a friend")

    stmt = select(User).where(
        func.lower(User.email) == target_email,
        User.is_active == True,
        User.is_verified == True,
        ~User.email.like("%@member.evenbill.local"),
    )
    res = await db.execute(stmt)
    friend = res.scalar_one_or_none()

    if not friend:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"No EvenBill user found with email '{target_email}'. Send them an invitation to join!"
        )

    currency = current_user.default_currency or "USD"
    net_bal = await LedgerService.get_1on1_friend_balances(
        db=db,
        user_id_1=current_user.id,
        user_id_2=friend.id,
        currency=currency
    )

    if net_bal > Decimal("0"):
        bal_status = "YOU_ARE_OWED"
    elif net_bal < Decimal("0"):
        bal_status = "YOU_OWE"
    else:
        bal_status = "SETTLED"

    shared_map = await _fetch_shared_groups_by_user(
        db=db,
        current_user_id=current_user.id,
        target_user_ids=[friend.id],
    )
    shared_groups = shared_map.get(friend.id, [])
    public_email = _sanitize_friend_email(friend.email)
    display_name = (friend.full_name or "").strip() or (
        public_email.split("@")[0] if public_email else "Group Member"
    )

    return APIResponse(data=FriendItem(
        id=friend.id,
        name=display_name,
        email=public_email,
        avatar_url=friend.avatar_url,
        net_balance=net_bal,
        currency=currency,
        status=bal_status,
        shared_groups_count=len(shared_groups),
        shared_groups=shared_groups,
    ))
