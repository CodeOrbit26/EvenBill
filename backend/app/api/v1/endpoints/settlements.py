"""
EvenBill Settlement REST Endpoints
"""

from decimal import Decimal
from typing import List, Optional
from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import and_, func, or_, select
from sqlalchemy.orm import selectinload
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.money import quantize_currency
from app.db.session import get_db
from app.api.deps import get_current_user
from app.models.friendship import Friendship
from app.models.user import User
from app.models.settlement import Settlement
from app.models.group import Group, GroupMember
from app.schemas.settlement import SettlementCreate, SettlementResponse
from app.schemas.common import APIResponse, UUIDStr
from app.services.ledger_service import LedgerService
from app.api.v1.endpoints.friends import (
    FriendItem,
    SharedGroupSummary,
    _fetch_shared_groups_by_user,
    _sanitize_friend_email,
)

router = APIRouter(prefix="/settlements", tags=["Settlements"])


def _build_partner_item(
    partner: User,
    net_balance: Decimal,
    currency: str,
    shared_groups: List[SharedGroupSummary],
) -> FriendItem:
    quantized = quantize_currency(net_balance, currency)
    if quantized > Decimal("0"):
        bal_status = "YOU_ARE_OWED"
    elif quantized < Decimal("0"):
        bal_status = "YOU_OWE"
    else:
        bal_status = "SETTLED"

    public_email = _sanitize_friend_email(partner.email)
    display_name = (partner.full_name or "").strip() or (
        public_email.split("@")[0] if public_email else "Group Member"
    )
    return FriendItem(
        id=partner.id,
        name=display_name,
        email=public_email,
        avatar_url=partner.avatar_url,
        net_balance=quantized,
        currency=currency,
        status=bal_status,
        shared_groups_count=len(shared_groups),
        shared_groups=shared_groups,
    )


@router.get("/partners", response_model=APIResponse[List[FriendItem]])
async def list_settlement_partners(
    group_id: Optional[UUIDStr] = Query(None, description="Optional group UUID to scope partners"),
    limit: int = Query(100, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Returns deduplicated, active, non-synthetic settlement partners in a constant
    number of indexed queries (eliminating client N+1 group detail fetches).
    """
    if group_id is not None:
        grp_stmt = (
            select(Group)
            .join(GroupMember, GroupMember.group_id == Group.id)
            .where(
                Group.id == group_id,
                GroupMember.user_id == current_user.id,
                GroupMember.is_active == True,
            )
            .limit(1)
        )
        group = (await db.execute(grp_stmt)).scalar_one_or_none()
        if not group:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Access denied: you are not an active member of this group",
            )

        members_stmt = (
            select(User)
            .join(GroupMember, GroupMember.user_id == User.id)
            .where(
                GroupMember.group_id == group_id,
                GroupMember.is_active == True,
                GroupMember.user_id != current_user.id,
                User.is_active == True,
                ~func.lower(User.email).like("%@member.evenbill.local"),
                ~func.lower(User.email).like("%@anonymized.evenbill.app"),
            )
            .order_by(func.lower(User.full_name))
            .offset(offset)
            .limit(limit)
        )
        users = (await db.execute(members_stmt)).scalars().all()
        summary = SharedGroupSummary(
            id=group.id,
            name=group.name,
            group_type=group.group_type or "OTHER",
            icon_key=group.icon_key,
            accent_color=group.accent_color,
        )
        seen_ids: set[str] = set()
        items: List[FriendItem] = []
        for u in users:
            if u.id in seen_ids or LedgerService.is_ineligible_settlement_user(u):
                continue
            seen_ids.add(u.id)
            items.append(_build_partner_item(u, Decimal("0"), group.base_currency or "USD", [summary]))
        return APIResponse(data=items)

    currency = (current_user.default_currency or "USD").upper()
    per_counterparty, _, _, direct_counterparties = await LedgerService.get_direct_bilateral_overview(
        db=db,
        user_id=current_user.id,
        target_currency=currency,
    )

    friendship_res = await db.execute(
        select(Friendship.user_id, Friendship.friend_id).where(
            Friendship.status == "ACCEPTED",
            or_(
                Friendship.user_id == current_user.id,
                Friendship.friend_id == current_user.id,
            ),
        )
    )
    accepted_friend_ids = {
        (fid if uid == current_user.id else uid)
        for uid, fid in friendship_res.fetchall()
    }

    shared_groups_by_user = await _fetch_shared_groups_by_user(
        db=db,
        current_user_id=current_user.id,
    )

    candidate_ids = set(direct_counterparties) | accepted_friend_ids | set(shared_groups_by_user.keys())
    candidate_ids.discard(current_user.id)
    if not candidate_ids:
        return APIResponse(data=[])

    users_stmt = (
        select(User)
        .where(
            User.id.in_(list(candidate_ids)),
            User.is_active == True,
            ~func.lower(User.email).like("%@member.evenbill.local"),
            ~func.lower(User.email).like("%@anonymized.evenbill.app"),
        )
        .order_by(func.lower(User.full_name))
        .offset(offset)
        .limit(limit)
    )
    eligible_users = (await db.execute(users_stmt)).scalars().all()
    seen_ids = set()
    items = []
    for u in eligible_users:
        if u.id in seen_ids or LedgerService.is_ineligible_settlement_user(u):
            continue
        seen_ids.add(u.id)
        items.append(
            _build_partner_item(
                u,
                per_counterparty.get(u.id, Decimal("0")),
                currency,
                shared_groups_by_user.get(u.id, []),
            )
        )
    return APIResponse(data=items)


@router.post("/", response_model=APIResponse[SettlementResponse], status_code=status.HTTP_201_CREATED)
async def create_settlement(
    data: SettlementCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    settlement = await LedgerService.record_settlement(db, current_user, data)

    # Re-fetch with loaded payer and recipient
    stmt = (
        select(Settlement)
        .where(Settlement.id == settlement.id)
        .options(
            selectinload(Settlement.payer),
            selectinload(Settlement.recipient)
        )
    )
    res = await db.execute(stmt)
    loaded = res.scalar_one()

    resp = SettlementResponse(
        id=loaded.id,
        group_id=loaded.group_id,
        payer_id=loaded.payer_id,
        payer_name=loaded.payer.full_name if loaded.payer else None,
        recipient_id=loaded.recipient_id,
        recipient_name=loaded.recipient.full_name if loaded.recipient else None,
        amount=loaded.amount,
        currency=loaded.currency,
        payment_method=loaded.payment_method,
        transaction_reference=loaded.transaction_reference,
        notes=loaded.notes,
        settled_at=loaded.settled_at
    )
    return APIResponse(data=resp)


@router.get("/group/{group_id}", response_model=APIResponse[List[SettlementResponse]])
async def list_group_settlements(
    group_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db)
):
    mem_stmt = select(GroupMember).where(
        GroupMember.group_id == group_id,
        GroupMember.user_id == current_user.id,
        GroupMember.is_active == True,
    )
    mem_res = await db.execute(mem_stmt)
    if not mem_res.scalar_one_or_none():
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied")

    stmt = (
        select(Settlement)
        .where(Settlement.group_id == group_id, Settlement.is_deleted == False)
        .options(
            selectinload(Settlement.payer),
            selectinload(Settlement.recipient)
        )
        .order_by(Settlement.settled_at.desc())
    )
    res = await db.execute(stmt)
    settlements = res.scalars().all()

    resp_list = [
        SettlementResponse(
            id=s.id,
            group_id=s.group_id,
            payer_id=s.payer_id,
            payer_name=s.payer.full_name if s.payer else None,
            recipient_id=s.recipient_id,
            recipient_name=s.recipient.full_name if s.recipient else None,
            amount=s.amount,
            currency=s.currency,
            payment_method=s.payment_method,
            transaction_reference=s.transaction_reference,
            notes=s.notes,
            settled_at=s.settled_at
        )
        for s in settlements
    ]
    return APIResponse(data=resp_list)
