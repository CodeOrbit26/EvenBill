"""
EvenBill Friends & Bilateral Relationships REST Endpoints
"""

from datetime import datetime
from typing import Dict, List, Optional
from decimal import Decimal
import uuid
from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import func, select, or_, and_
from sqlalchemy.orm import selectinload
from sqlalchemy.ext.asyncio import AsyncSession
from app.db.session import get_db
from app.api.deps import get_current_user
from app.core.redis_store import shared_store
from app.models.friendship import Friendship
from app.models.user import User
from app.models.group import Group, GroupMember
from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.settlement import Settlement
from app.core.money import quantize_currency
from app.schemas.common import APIResponse
from app.services.ledger_service import LedgerService
from app.services.notification_service import NotificationService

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
    friendship_status: str = "ACCEPTED"  # ACCEPTED, PENDING
    shared_groups_count: int = 0
    shared_groups: List[SharedGroupSummary] = Field(default_factory=list)


class FriendRequestItem(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    friendship_id: str
    user_id: str
    name: str
    email: str
    avatar_url: Optional[str] = None
    direction: str  # INCOMING, OUTGOING
    status: str
    created_at: datetime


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

    # 3. Discover explicitly accepted Friendship records (1 lightweight indexed query)
    accepted_res = await db.execute(
        select(Friendship.user_id, Friendship.friend_id).where(
            Friendship.status == "ACCEPTED",
            or_(
                Friendship.user_id == current_user.id,
                Friendship.friend_id == current_user.id,
            ),
        )
    )
    for uid, fid in accepted_res.fetchall():
        friend_user_ids.add(fid if uid == current_user.id else uid)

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


async def _build_friend_item(
    db: AsyncSession,
    *,
    current_user: User,
    friend: User,
    friendship_status: str = "ACCEPTED",
) -> FriendItem:
    currency = current_user.default_currency or "USD"
    net_bal = await LedgerService.get_1on1_friend_balances(
        db=db,
        user_id_1=current_user.id,
        user_id_2=friend.id,
        currency=currency,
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
    return FriendItem(
        id=friend.id,
        name=display_name,
        email=public_email,
        avatar_url=friend.avatar_url,
        net_balance=net_bal,
        currency=currency,
        status=bal_status,
        friendship_status=friendship_status,
        shared_groups_count=len(shared_groups),
        shared_groups=shared_groups,
    )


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

    existing_stmt = select(Friendship).where(
        or_(
            and_(Friendship.user_id == current_user.id, Friendship.friend_id == friend.id),
            and_(Friendship.user_id == friend.id, Friendship.friend_id == current_user.id),
        )
    )
    existing = (await db.execute(existing_stmt)).scalar_one_or_none()
    effective_status = "ACCEPTED"

    if existing is not None:
        if existing.status == "BLOCKED":
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Unable to send friend request to this user.",
            )
        if existing.status == "PENDING" and existing.friend_id == current_user.id:
            # Target already sent a request to current_user: accept automatically and notify them cleanly.
            existing.status = "ACCEPTED"
            await NotificationService.notify_friend_request_accepted(
                db,
                friendship_id=existing.id,
                accepter=current_user,
                requester_id=friend.id,
            )
            await db.commit()
            await shared_store.bump_cache_version("sync", [current_user.id, friend.id])
            await shared_store.bump_cache_version("notif", [current_user.id, friend.id])
            effective_status = "ACCEPTED"
        else:
            effective_status = existing.status
    else:
        friendship = Friendship(
            id=str(uuid.uuid4()),
            user_id=current_user.id,
            friend_id=friend.id,
            status="PENDING",
        )
        db.add(friendship)
        await db.flush()
        await NotificationService.notify_friend_request_sent(
            db,
            friendship_id=friendship.id,
            sender=current_user,
            recipient=friend,
        )
        await db.commit()
        await shared_store.bump_cache_version("notif", [friend.id])
        effective_status = "PENDING"

    item = await _build_friend_item(
        db,
        current_user=current_user,
        friend=friend,
        friendship_status=effective_status,
    )
    return APIResponse(data=item)


@router.get("/requests", response_model=APIResponse[List[FriendRequestItem]])
async def list_friend_requests(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    stmt = (
        select(Friendship)
        .where(
            Friendship.status == "PENDING",
            or_(
                Friendship.friend_id == current_user.id,
                Friendship.user_id == current_user.id,
            ),
        )
        .options(selectinload(Friendship.user), selectinload(Friendship.friend))
        .order_by(Friendship.created_at.desc())
    )
    rows = (await db.execute(stmt)).scalars().all()
    items: List[FriendRequestItem] = []
    for row in rows:
        is_incoming = row.friend_id == current_user.id
        other = row.user if is_incoming else row.friend
        if not other or not other.is_active:
            continue
        clean_email = _sanitize_friend_email(other.email)
        name = (other.full_name or "").strip() or (clean_email.split("@")[0] if clean_email else "User")
        items.append(
            FriendRequestItem(
                friendship_id=row.id,
                user_id=other.id,
                name=name,
                email=clean_email,
                avatar_url=other.avatar_url,
                direction="INCOMING" if is_incoming else "OUTGOING",
                status=row.status,
                created_at=row.created_at,
            )
        )
    return APIResponse(data=items)


@router.post("/requests/{request_id}/accept", response_model=APIResponse[FriendItem])
async def accept_friend_request(
    request_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    row = (
        await db.execute(
            select(Friendship).where(Friendship.id == request_id)
        )
    ).scalar_one_or_none()
    if not row or row.friend_id != current_user.id:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Friend request not found.",
        )

    requester = (await db.execute(select(User).where(User.id == row.user_id))).scalar_one_or_none()
    if not requester or not requester.is_active:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Requesting user is no longer active.",
        )

    if row.status == "PENDING":
        row.status = "ACCEPTED"
        await NotificationService.notify_friend_request_accepted(
            db,
            friendship_id=row.id,
            accepter=current_user,
            requester_id=requester.id,
        )
        await db.commit()
        await shared_store.bump_cache_version("sync", [current_user.id, requester.id])
        await shared_store.bump_cache_version("notif", [current_user.id, requester.id])

    item = await _build_friend_item(
        db,
        current_user=current_user,
        friend=requester,
        friendship_status="ACCEPTED",
    )
    return APIResponse(data=item)


@router.post("/requests/{request_id}/decline", response_model=APIResponse[dict])
async def decline_friend_request(
    request_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    row = (
        await db.execute(
            select(Friendship).where(Friendship.id == request_id)
        )
    ).scalar_one_or_none()
    if not row or (row.friend_id != current_user.id and row.user_id != current_user.id):
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Friend request not found.",
        )
    if row.status == "PENDING":
        other_uid = row.user_id if row.friend_id == current_user.id else row.friend_id
        await db.delete(row)
        await db.commit()
        await shared_store.bump_cache_version("notif", [current_user.id, other_uid])
    return APIResponse(data={"declined": True})
