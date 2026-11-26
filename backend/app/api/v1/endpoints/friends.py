"""
EvenBill Friends & Bilateral Relationships REST Endpoints
"""

from typing import List, Optional
from decimal import Decimal
from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, ConfigDict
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


class FriendItem(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: str
    name: str
    email: str
    avatar_url: Optional[str] = None
    net_balance: Decimal
    currency: str
    status: str  # YOU_ARE_OWED, YOU_OWE, SETTLED


class AddFriendRequest(BaseModel):
    email: str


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

    # 2. Discover active co-members across shared non-archived groups in a single query
    my_active_groups_sq = (
        select(GroupMember.group_id)
        .join(Group, Group.id == GroupMember.group_id)
        .where(
            GroupMember.user_id == current_user.id,
            GroupMember.is_active == True,
            Group.is_archived == False,
        )
    )
    co_members_stmt = (
        select(GroupMember.user_id)
        .distinct()
        .where(
            GroupMember.group_id.in_(my_active_groups_sq),
            GroupMember.user_id != current_user.id,
            GroupMember.is_active == True,
        )
    )
    co_res = await db.execute(co_members_stmt)
    for (uid,) in co_res.fetchall():
        friend_user_ids.add(uid)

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

        items.append(
            FriendItem(
                id=f.id,
                name=f.full_name,
                email=f.email,
                avatar_url=f.avatar_url,
                net_balance=net_bal,
                currency=currency,
                status=bal_status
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

    return APIResponse(data=FriendItem(
        id=friend.id,
        name=friend.full_name,
        email=friend.email,
        avatar_url=friend.avatar_url,
        net_balance=net_bal,
        currency=currency,
        status=bal_status
    ))
