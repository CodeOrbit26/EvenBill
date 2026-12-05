"""
EvenBill Group Management REST Endpoints
"""

from datetime import datetime, timezone
from decimal import Decimal
from typing import Dict, List, Optional, Set
from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import func, select, text
from sqlalchemy.exc import IntegrityError, DBAPIError
from sqlalchemy.orm import joinedload, selectinload
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.api.v1.endpoints.expenses import serialize_expense
from app.core.rate_limit import rate_limit
from app.core.security import SecurityUtils
from app.db.session import get_db
from app.models.expense import Expense, Receipt
from app.models.group import Group, GroupInvitation, GroupMember
from app.models.notification import Notification
from app.models.user import User
from app.schemas.common import APIResponse
from app.schemas.group import (
    BilateralDebtItem,
    GroupCreate,
    GroupDashboardResponse,
    GroupDetailResponse,
    GroupInvitationCreate,
    GroupInvitationResponse,
    GroupMemberAdd,
    GroupMemberResolveRequest,
    GroupMemberResolveResponse,
    GroupMemberResponse,
    GroupOwnershipTransferRequest,
    GroupResponse,
    GroupUpdate,
    NetBalanceItem,
    SimplifiedDebtItem,
)
from app.services.ledger_service import LedgerService
from app.services.notification_service import NotificationService

router = APIRouter(prefix="/groups", tags=["Groups"])


def _build_group_response(
    group: Group,
    *,
    member_count: int,
    net_balance: Decimal = Decimal("0"),
) -> GroupResponse:
    return GroupResponse(
        id=group.id,
        name=group.name,
        group_type=group.group_type,
        base_currency=group.base_currency,
        simplify_debts=group.simplify_debts,
        invite_code=group.invite_code,
        avatar_url=group.avatar_url,
        icon_key=group.icon_key,
        accent_color=group.accent_color,
        created_by=group.created_by,
        is_archived=group.is_archived,
        created_at=group.created_at,
        member_count=member_count,
        net_balance=net_balance,
    )


async def _require_group_admin(
    db: AsyncSession,
    *,
    group_id: str,
    current_user: User,
    action_label: str,
) -> Group:
    grp_res = await db.execute(select(Group).where(Group.id == group_id, Group.is_archived == False))
    group = grp_res.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")

    caller_res = await db.execute(
        select(GroupMember).where(
            GroupMember.group_id == group_id,
            GroupMember.user_id == current_user.id,
            GroupMember.is_active == True,
        )
    )
    caller_membership = caller_res.scalar_one_or_none()
    if not caller_membership or caller_membership.role not in ("OWNER", "ADMIN"):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Only group owners or admins can {action_label}",
        )
    return group


async def _find_verified_user_by_email(db: AsyncSession, clean_email: str) -> Optional[User]:
    u_res = await db.execute(
        select(User).where(
            func.lower(User.email) == clean_email,
            User.is_active == True,
            User.is_verified == True,
            ~User.email.like("%@member.evenbill.local"),
        )
    )
    return u_res.scalar_one_or_none()


def _serialize_invitation(
    inv: GroupInvitation,
    *,
    status_override: Optional[str] = None,
    inviter_name: Optional[str] = None,
    group_name: Optional[str] = None,
    group_type: Optional[str] = None,
    base_currency: Optional[str] = None,
) -> GroupInvitationResponse:
    return GroupInvitationResponse(
        id=inv.id,
        group_id=inv.group_id,
        email=inv.email,
        invited_by=inv.invited_by,
        inviter_name=inviter_name or (inv.inviter.full_name if getattr(inv, "inviter", None) else None),
        group_name=group_name or (inv.group.name if getattr(inv, "group", None) else None),
        group_type=group_type or (inv.group.group_type if getattr(inv, "group", None) else None),
        base_currency=base_currency or (inv.group.base_currency if getattr(inv, "group", None) else None),
        status=status_override or inv.status,
        created_at=inv.created_at,
        expires_at=inv.expires_at,
    )


def _is_invitation_expired(inv: GroupInvitation, now: datetime) -> bool:
    exp_at = inv.expires_at
    if exp_at and exp_at.tzinfo is None:
        exp_at = exp_at.replace(tzinfo=timezone.utc)
    return bool(exp_at and exp_at < now)


@router.post("/", response_model=APIResponse[GroupResponse], status_code=status.HTTP_201_CREATED)
async def create_group(
    data: GroupCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    invite_code = SecurityUtils.generate_invite_code(8)
    group = Group(
        name=data.name.strip(),
        group_type=data.group_type.upper(),
        base_currency=data.base_currency.upper(),
        simplify_debts=data.simplify_debts,
        invite_code=invite_code,
        icon_key=data.icon_key,
        accent_color=data.accent_color,
        created_by=current_user.id,
    )
    db.add(group)
    await db.flush()

    member = GroupMember(
        group_id=group.id,
        user_id=current_user.id,
        role="OWNER",
    )
    db.add(member)
    await db.commit()
    await db.refresh(group)

    return APIResponse(data=_build_group_response(group, member_count=1))


@router.get("/", response_model=APIResponse[List[GroupResponse]])
async def list_groups(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Fetch all non-archived groups where the authenticated user is an active member."""
    stmt = (
        select(Group)
        .join(GroupMember, GroupMember.group_id == Group.id)
        .where(
            GroupMember.user_id == current_user.id,
            GroupMember.is_active == True,
            Group.is_archived == False,
        )
        .options(selectinload(Group.members))
        .order_by(Group.created_at.desc())
    )
    result = await db.execute(stmt)
    groups = result.scalars().all()

    batch_balances = await LedgerService.get_groups_net_balances_batch(db, list(groups))

    resp_list: List[GroupResponse] = []
    for g in groups:
        net_bals, _ = batch_balances.get(g.id, ({}, g.base_currency))
        my_net = net_bals.get(current_user.id, Decimal("0"))
        active_member_count = sum(1 for m in g.members if m.is_active)
        resp_list.append(
            _build_group_response(
                g,
                member_count=active_member_count,
                net_balance=my_net,
            )
        )
    return APIResponse(data=resp_list)


@router.get("/invitations/pending", response_model=APIResponse[List[GroupInvitationResponse]])
async def list_my_pending_invitations(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Lists active pending group invitations addressed to the authenticated verified user's email."""
    if not current_user.is_verified or current_user.email.endswith("@member.evenbill.local"):
        return APIResponse(data=[])

    if await NotificationService.materialize_pending_invitation_notifications(db, current_user):
        await db.commit()

    now = datetime.now(timezone.utc)
    stmt = (
        select(GroupInvitation)
        .join(Group, Group.id == GroupInvitation.group_id)
        .where(
            func.lower(GroupInvitation.email) == current_user.email.lower().strip(),
            GroupInvitation.status == "PENDING",
            Group.is_archived == False,
        )
        .options(selectinload(GroupInvitation.inviter), selectinload(GroupInvitation.group))
        .order_by(GroupInvitation.created_at.desc())
    )
    res = await db.execute(stmt)
    invitations = res.scalars().all()

    pending_list: List[GroupInvitationResponse] = []
    dirty = False
    for inv in invitations:
        if _is_invitation_expired(inv, now):
            inv.status = "EXPIRED"
            dirty = True
            continue
        pending_list.append(_serialize_invitation(inv))
    if dirty:
        await db.commit()

    return APIResponse(data=pending_list)


async def _load_authorized_group(
    db: AsyncSession,
    group_id: str,
    current_user: User,
) -> Group:
    """Loads [group_id] with member profiles in one query and verifies active membership."""
    stmt = (
        select(Group)
        .where(Group.id == group_id)
        .options(joinedload(Group.members).joinedload(GroupMember.user))
    )
    result = await db.execute(stmt)
    group = result.unique().scalar_one_or_none()

    is_active_member = bool(
        group
        and any(m.user_id == current_user.id and m.is_active for m in group.members)
    )
    if not is_active_member:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access denied: Not an active member of this group",
        )
    return group


async def _resolve_missing_user_names(
    db: AsyncSession,
    user_names: Dict[str, str],
    required_uids: Set[str],
) -> None:
    """Populates display names for non-member historical UIDs only when missing."""
    missing = [uid for uid in required_uids if uid and uid not in user_names]
    if not missing:
        return
    u_res = await db.execute(
        select(User.id, User.full_name).where(User.id.in_(missing))
    )
    for uid, full_name in u_res.fetchall():
        user_names[uid] = full_name


def _build_group_detail_response(
    group: Group,
    *,
    current_user_id: str,
    user_names: Dict[str, str],
    net_balances: Dict[str, Decimal],
    simplified_debts,
    bilateral_debts,
    currency: str,
    total_expenses_amount: Decimal,
    expense_count: int,
) -> GroupDetailResponse:
    active_members = [m for m in group.members if m.is_active and m.user]

    member_responses = [
        GroupMemberResponse(
            id=m.id,
            user_id=m.user.id,
            full_name=m.user.full_name,
            email=m.user.email,
            avatar_url=m.user.avatar_url,
            role=m.role,
            joined_at=m.joined_at,
            membership_status="ADDED",
        )
        for m in active_members
    ]

    net_balance_items = [
        NetBalanceItem(
            user_id=uid,
            full_name=user_names.get(uid, "Unknown User"),
            net_balance=amt,
            currency=currency,
        )
        for uid, amt in net_balances.items()
    ]

    simplified_items = [
        SimplifiedDebtItem(
            debtor_id=d.debtor_id,
            debtor_name=user_names.get(d.debtor_id, "Unknown User"),
            creditor_id=d.creditor_id,
            creditor_name=user_names.get(d.creditor_id, "Unknown User"),
            amount=d.amount,
            currency=d.currency,
        )
        for d in simplified_debts
    ]

    bilateral_items = [
        BilateralDebtItem(
            debtor_id=b.debtor_id,
            debtor_name=user_names.get(b.debtor_id, "Unknown User"),
            creditor_id=b.creditor_id,
            creditor_name=user_names.get(b.creditor_id, "Unknown User"),
            amount=b.amount,
            currency=b.currency,
        )
        for b in bilateral_debts
    ]

    group_resp = _build_group_response(
        group,
        member_count=len(active_members),
        net_balance=net_balances.get(current_user_id, Decimal("0")),
    )

    return GroupDetailResponse(
        group=group_resp,
        members=member_responses,
        net_balances=net_balance_items,
        simplified_debts=simplified_items,
        bilateral_debts=bilateral_items,
        total_expenses_amount=total_expenses_amount,
        expense_count=expense_count,
    )


@router.get("/{group_id}/dashboard", response_model=APIResponse[GroupDashboardResponse])
async def get_group_dashboard(
    group_id: str,
    expense_limit: int = Query(20, ge=1, le=200),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Composite Group Details bootstrap returning authoritative group balances,
    first-page expenses, pagination flag, and active pending invitations in one request.
    """
    group = await _load_authorized_group(db, group_id, current_user)
    (
        net_balances,
        simplified_debts,
        bilateral_debts,
        currency,
        total_expenses_amount,
        expense_count,
        page_expenses,
        has_more_expenses,
    ) = await LedgerService.get_group_dashboard_bundle(
        db,
        group_id,
        preloaded_group=group,
        expense_limit=expense_limit,
    )

    receipt_expense_ids: Set[str] = set()
    if page_expenses:
        page_ids = [e.id for e in page_expenses]
        rcpt_res = await db.execute(
            select(Receipt.expense_id)
            .where(Receipt.expense_id.in_(page_ids), Receipt.is_deleted == False)
            .distinct()
        )
        receipt_expense_ids = {row[0] for row in rcpt_res.fetchall()}

    now = datetime.now(timezone.utc)
    inv_res = await db.execute(
        select(GroupInvitation)
        .where(
            GroupInvitation.group_id == group_id,
            GroupInvitation.status == "PENDING",
        )
        .order_by(GroupInvitation.created_at.desc())
    )
    pending_invitations = [
        inv
        for inv in inv_res.scalars().all()
        if not _is_invitation_expired(inv, now)
    ]

    user_names: Dict[str, str] = {
        m.user.id: m.user.full_name for m in group.members if m.user
    }
    required_uids: Set[str] = set()
    for exp in page_expenses:
        required_uids.add(exp.created_by)
        for p in exp.payers or []:
            required_uids.add(p.user_id)
        for s in exp.splits or []:
            required_uids.add(s.user_id)
    for inv in pending_invitations:
        required_uids.add(inv.invited_by)
    await _resolve_missing_user_names(db, user_names, required_uids)

    detail = _build_group_detail_response(
        group,
        current_user_id=current_user.id,
        user_names=user_names,
        net_balances=net_balances,
        simplified_debts=simplified_debts,
        bilateral_debts=bilateral_debts,
        currency=currency,
        total_expenses_amount=total_expenses_amount,
        expense_count=expense_count,
    )

    expense_items = [
        serialize_expense(
            exp,
            user_names=user_names,
            has_receipt_override=exp.id in receipt_expense_ids,
        )
        for exp in page_expenses
    ]

    invitation_items = [
        _serialize_invitation(
            inv,
            inviter_name=user_names.get(inv.invited_by),
            group_name=group.name,
            group_type=group.group_type,
            base_currency=group.base_currency,
        )
        for inv in pending_invitations
    ]

    return APIResponse(
        data=GroupDashboardResponse(
            detail=detail,
            expenses=expense_items,
            has_more_expenses=has_more_expenses,
            pending_invitations=invitation_items,
        )
    )


@router.get("/{group_id}", response_model=APIResponse[GroupDetailResponse])
async def get_group_details(
    group_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Fetch group details, members, and computed balances for an active member."""
    group = await _load_authorized_group(db, group_id, current_user)

    (
        net_balances,
        simplified_debts,
        bilateral_debts,
        currency,
        total_expenses_amount,
        expense_count,
    ) = await LedgerService.get_group_dashboard_summary(
        db,
        group_id,
        preloaded_group=group,
    )

    user_names = {m.user.id: m.user.full_name for m in group.members if m.user}
    return APIResponse(
        data=_build_group_detail_response(
            group,
            current_user_id=current_user.id,
            user_names=user_names,
            net_balances=net_balances,
            simplified_debts=simplified_debts,
            bilateral_debts=bilateral_debts,
            currency=currency,
            total_expenses_amount=total_expenses_amount,
            expense_count=expense_count,
        )
    )


@router.post("/join/{invite_code}", response_model=APIResponse[GroupResponse])
async def join_group_by_code(
    invite_code: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    stmt = select(Group).where(Group.invite_code == invite_code.upper().strip(), Group.is_archived == False)
    result = await db.execute(stmt)
    group = result.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invalid invite code")

    mem_stmt = select(GroupMember).where(
        GroupMember.group_id == group.id,
        GroupMember.user_id == current_user.id,
    )
    mem_res = await db.execute(mem_stmt)
    existing_member = mem_res.scalar_one_or_none()
    if existing_member:
        if existing_member.is_active:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="You are already a member of this group")
        existing_member.is_active = True
    else:
        db.add(
            GroupMember(
                group_id=group.id,
                user_id=current_user.id,
                role="MEMBER",
            )
        )

    # Mark matching pending email invitation accepted when verified user joins
    matched_inv: Optional[GroupInvitation] = None
    if current_user.is_verified and current_user.email:
        inv_res = await db.execute(
            select(GroupInvitation).where(
                GroupInvitation.group_id == group.id,
                func.lower(GroupInvitation.email) == current_user.email.lower().strip(),
                GroupInvitation.status == "PENDING",
            )
        )
        matched_inv = inv_res.scalar_one_or_none()
        if matched_inv:
            matched_inv.status = "ACCEPTED"

    try:
        await db.flush()
        await NotificationService.notify_invitation_accepted(
            db,
            group=group,
            invitation=matched_inv,
            accepted_user=current_user,
        )
        await db.commit()
    except (IntegrityError, DBAPIError):
        await db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Conflict joining group: membership or claim already exists.",
        )

    net_bals, _, _, _ = await LedgerService.get_group_balances(db, group.id)
    members_res = await db.execute(
        select(GroupMember).where(
            GroupMember.group_id == group.id,
            GroupMember.is_active == True,
        )
    )
    return APIResponse(
        data=_build_group_response(
            group,
            member_count=len(members_res.scalars().all()),
            net_balance=net_bals.get(current_user.id, Decimal("0")),
        )
    )


async def _find_or_create_pending_invitation(
    db: AsyncSession,
    *,
    group: Group,
    email: str,
    inviter: User,
) -> tuple[GroupInvitation, bool]:
    now = datetime.now(timezone.utc)
    existing_res = await db.execute(
        select(GroupInvitation).where(
            GroupInvitation.group_id == group.id,
            func.lower(GroupInvitation.email) == email,
            GroupInvitation.status == "PENDING",
        )
    )
    for inv in existing_res.scalars().all():
        if _is_invitation_expired(inv, now):
            inv.status = "EXPIRED"
        else:
            return inv, False

    invitation = GroupInvitation(
        group_id=group.id,
        email=email,
        invited_by=inviter.id,
        status="PENDING",
    )
    db.add(invitation)
    await db.flush()
    return invitation, True


@router.post(
    "/{group_id}/members/resolve",
    response_model=APIResponse[GroupMemberResolveResponse],
    dependencies=[Depends(rate_limit(max_requests=30, window_seconds=3600, scope="group_member_resolve"))],
)
async def resolve_group_member(
    group_id: str,
    data: GroupMemberResolveRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Step 1 of secure email-only member lookup (restricted to group OWNER/ADMIN + rate limited).
    Resolves verified registered account holder profile name before add/invite confirmation.
    """
    await _require_group_admin(
        db,
        group_id=group_id,
        current_user=current_user,
        action_label="look up members to add",
    )
    clean_email = str(data.email).strip().lower()
    if clean_email.endswith("@member.evenbill.local"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Synthetic placeholder emails cannot be invited or added",
        )

    target_user = await _find_verified_user_by_email(db, clean_email)
    if target_user:
        existing_mem = (
            await db.execute(
                select(GroupMember).where(
                    GroupMember.group_id == group_id,
                    GroupMember.user_id == target_user.id,
                    GroupMember.is_active == True,
                )
            )
        ).scalar_one_or_none()
        if existing_mem:
            return APIResponse(
                data=GroupMemberResolveResponse(
                    status="ALREADY_MEMBER",
                    email=target_user.email,
                    full_name=target_user.full_name,
                    message=f"{target_user.full_name} is already an active member of this group.",
                )
            )
        return APIResponse(
            data=GroupMemberResolveResponse(
                status="REGISTERED",
                email=target_user.email,
                full_name=target_user.full_name,
                message=f"Verified EvenBill account: {target_user.full_name}",
            )
        )

    return APIResponse(
        data=GroupMemberResolveResponse(
            status="UNREGISTERED",
            email=clean_email,
            full_name=None,
            message="No verified EvenBill account matches this email yet. Confirming will send a pending group invitation.",
        )
    )


@router.post("/{group_id}/members", response_model=APIResponse[GroupMemberResponse], status_code=status.HTTP_201_CREATED)
async def add_group_member(
    group_id: str,
    data: GroupMemberAdd,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """
    Email-based member identification & group invitation:
    - Verified registered account matching normalized email -> adds real user_id + profile full_name.
    - Unregistered (or unverified) email -> creates pending GroupInvitation (never creates fake users).
    """
    group = await _require_group_admin(
        db,
        group_id=group_id,
        current_user=current_user,
        action_label="add members",
    )

    clean_email = str(data.email).strip().lower()
    if clean_email.endswith("@member.evenbill.local"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Synthetic placeholder emails cannot be invited or added",
        )

    target_user = await _find_verified_user_by_email(db, clean_email)

    if target_user:
        existing_mem = (
            await db.execute(
                select(GroupMember).where(
                    GroupMember.group_id == group_id,
                    GroupMember.user_id == target_user.id,
                )
            )
        ).scalar_one_or_none()

        if existing_mem and existing_mem.is_active:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="User is already a member of this group",
            )

        was_existing_group = True
        if existing_mem:
            existing_mem.is_active = True
            existing_mem.joined_at = datetime.now(timezone.utc)
            member_row = existing_mem
        else:
            member_row = GroupMember(
                group_id=group.id,
                user_id=target_user.id,
                role="MEMBER",
            )
            db.add(member_row)

        # Mark any open pending invitations for this email & group as ACCEPTED
        open_invs = await db.execute(
            select(GroupInvitation).where(
                GroupInvitation.group_id == group_id,
                func.lower(GroupInvitation.email) == clean_email,
                GroupInvitation.status == "PENDING",
            )
        )
        for inv in open_invs.scalars().all():
            inv.status = "ACCEPTED"

        try:
            await db.flush()
            await NotificationService.notify_member_added(
                db,
                group=group,
                added_user=target_user,
                actor=current_user,
                was_existing_group=was_existing_group,
                version_token=member_row.joined_at.isoformat() if member_row.joined_at else None,
            )
            await db.commit()
            await db.refresh(member_row)
        except (IntegrityError, DBAPIError):
            await db.rollback()
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Conflict adding member: user may already be a member or concurrently added.",
            )

        return APIResponse(
            data=GroupMemberResponse(
                id=member_row.id,
                user_id=target_user.id,
                full_name=target_user.full_name,
                email=target_user.email,
                avatar_url=target_user.avatar_url,
                role=member_row.role,
                joined_at=member_row.joined_at,
                membership_status="ADDED",
                message=f"Added {target_user.full_name} to {group.name}.",
            )
        )

    # Unregistered or unverified email: create/reuse pending invitation without creating fake accounts
    invitation, is_new_invitation = await _find_or_create_pending_invitation(
        db,
        group=group,
        email=clean_email,
        inviter=current_user,
    )
    if is_new_invitation:
        await NotificationService.notify_invitation_sent(
            db,
            group=group,
            invitation=invitation,
            inviter=current_user,
        )
    await db.commit()
    await db.refresh(invitation)

    inv_resp = _serialize_invitation(
        invitation,
        inviter_name=current_user.full_name,
        group_name=group.name,
        group_type=group.group_type,
        base_currency=group.base_currency,
    )
    return APIResponse(
        data=GroupMemberResponse(
            id=None,
            user_id=None,
            full_name=clean_email,
            email=clean_email,
            avatar_url=None,
            role="PENDING",
            joined_at=None,
            membership_status="INVITATION_PENDING",
            invitation=inv_resp,
            message="Invitation sent. They can accept and join after verifying or registering this email.",
        )
    )


@router.post("/{group_id}/transfer-ownership", response_model=APIResponse[dict])
async def transfer_group_ownership(
    group_id: str,
    data: GroupOwnershipTransferRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Transfers group OWNER role cleanly from an active OWNER to another active member."""
    grp_res = await db.execute(select(Group).where(Group.id == group_id, Group.is_archived == False))
    group = grp_res.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")

    caller_mem = (
        await db.execute(
            select(GroupMember).where(
                GroupMember.group_id == group_id,
                GroupMember.user_id == current_user.id,
                GroupMember.is_active == True,
            )
        )
    ).scalar_one_or_none()
    if not caller_mem or (caller_mem.role or "").upper() != "OWNER":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only an active group OWNER can transfer group ownership.",
        )

    if data.new_owner_user_id == current_user.id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Select another active group member to transfer ownership to.",
        )

    target_mem = (
        await db.execute(
            select(GroupMember).where(
                GroupMember.group_id == group_id,
                GroupMember.user_id == data.new_owner_user_id,
                GroupMember.is_active == True,
            )
        )
    ).scalar_one_or_none()
    if not target_mem:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Selected new owner must be an active member of this group.",
        )

    # Promote new OWNER FIRST and flush so active OWNER invariant holds continuously.
    target_mem.role = "OWNER"
    await db.flush()

    if group.created_by == current_user.id:
        bind = db.get_bind()
        if bind is not None and bind.dialect.name == "postgresql":
            await db.execute(
                text("SELECT set_config('app.evenbill_system_mutation', 'true', true)")
            )
        group.created_by = data.new_owner_user_id
        await db.flush()

    caller_mem.role = data.demote_current_owner_to
    await db.commit()
    return APIResponse(
        data={
            "transferred": True,
            "group_id": group_id,
            "new_owner_user_id": data.new_owner_user_id,
            "previous_owner_role": caller_mem.role,
        }
    )


@router.delete("/{group_id}/members/{member_user_id}", response_model=APIResponse[dict])
async def remove_group_member(
    group_id: str,
    member_user_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Deactivates a group membership only once settled and not the last active OWNER."""
    grp_res = await db.execute(select(Group).where(Group.id == group_id, Group.is_archived == False))
    group = grp_res.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")

    caller_mem = (
        await db.execute(
            select(GroupMember).where(
                GroupMember.group_id == group_id,
                GroupMember.user_id == current_user.id,
                GroupMember.is_active == True,
            )
        )
    ).scalar_one_or_none()
    if not caller_mem:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied")

    if member_user_id != current_user.id and caller_mem.role not in ("OWNER", "ADMIN"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only owners or admins can remove other members")

    target_mem = (
        await db.execute(
            select(GroupMember)
            .where(
                GroupMember.group_id == group_id,
                GroupMember.user_id == member_user_id,
                GroupMember.is_active == True,
            )
            .options(selectinload(GroupMember.user))
        )
    ).scalar_one_or_none()
    if not target_mem:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Active group member not found")

    # Enforce zero unsettled balance in this group before leaving or removal
    net_balances, _, _, group_curr = await LedgerService.get_group_balances(
        db, group_id, preloaded_group=group
    )
    member_net = net_balances.get(member_user_id, Decimal("0"))
    if abs(member_net) > Decimal("0.01"):
        direction = (
            f"owes {group_curr} {abs(member_net):.2f}"
            if member_net < Decimal("0")
            else f"is owed {group_curr} {member_net:.2f}"
        )
        action_msg = (
            f"You cannot leave \"{group.name}\" while your group balance is unsettled ({direction}). Settle all group balances to 0 first."
            if member_user_id == current_user.id
            else f"Cannot remove member from \"{group.name}\" while their balance is unsettled ({direction}). Settle balances first."
        )
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={
                "code": "UNSETTLED_GROUP_BALANCE",
                "message": action_msg,
                "group_id": group_id,
                "group_name": group.name,
                "net_balance": float(member_net),
                "currency": group_curr,
            },
        )

    if target_mem.role == "OWNER":
        owners_res = await db.execute(
            select(GroupMember).where(
                GroupMember.group_id == group_id,
                GroupMember.role == "OWNER",
                GroupMember.is_active == True,
            )
        )
        if len(owners_res.scalars().all()) <= 1:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Cannot remove the last active group owner. Transfer group ownership to another member first.",
            )

    target_mem.is_active = False
    if target_mem.user:
        await NotificationService.notify_membership_removed(
            db,
            group=group,
            removed_user=target_mem.user,
            actor=current_user,
        )
    await db.commit()
    return APIResponse(data={"removed": True, "group_id": group_id, "user_id": member_user_id})


@router.put("/{group_id}", response_model=APIResponse[GroupResponse])
async def update_group(
    group_id: str,
    data: GroupUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    await _require_group_admin(
        db,
        group_id=group_id,
        current_user=current_user,
        action_label="update group settings",
    )

    group_stmt = select(Group).where(Group.id == group_id, Group.is_archived == False).options(selectinload(Group.members))
    group_res = await db.execute(group_stmt)
    group = group_res.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")

    changed = False
    if data.name is not None and data.name.strip() != group.name:
        group.name = data.name.strip()
        changed = True
    if data.group_type is not None and data.group_type.upper().strip() != group.group_type:
        group.group_type = data.group_type.upper().strip()
        changed = True
    if data.simplify_debts is not None and data.simplify_debts != group.simplify_debts:
        group.simplify_debts = data.simplify_debts
        changed = True
    if "avatar_url" in data.model_fields_set:
        cleaned_avatar = data.avatar_url.strip() if data.avatar_url else None
        cleaned_avatar = cleaned_avatar or None
        if cleaned_avatar != group.avatar_url:
            group.avatar_url = cleaned_avatar
            changed = True
    if data.clear_customization and (group.icon_key is not None or group.accent_color is not None):
        group.icon_key = None
        group.accent_color = None
        changed = True
    if "icon_key" in data.model_fields_set and data.icon_key is not None and data.icon_key != group.icon_key:
        group.icon_key = data.icon_key
        changed = True
    if "accent_color" in data.model_fields_set and data.accent_color is not None and data.accent_color != group.accent_color:
        group.accent_color = data.accent_color
        changed = True

    if changed:
        await NotificationService.notify_group_updated(db, group=group, actor=current_user)

    await db.commit()
    await db.refresh(group)

    net_bals, _, _, _ = await LedgerService.get_group_balances(db, group.id, preloaded_group=group)
    return APIResponse(
        data=_build_group_response(
            group,
            member_count=sum(1 for m in group.members if m.is_active),
            net_balance=net_bals.get(current_user.id, Decimal("0")),
        )
    )


@router.delete("/{group_id}", response_model=APIResponse[dict])
async def delete_group(
    group_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    mem_stmt = select(GroupMember).where(
        GroupMember.group_id == group_id,
        GroupMember.user_id == current_user.id,
        GroupMember.role.in_(["OWNER", "ADMIN"]),
        GroupMember.is_active == True,
    )
    mem_res = await db.execute(mem_stmt)
    if not mem_res.scalar_one_or_none():
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only owners or admins can delete this group")

    group_stmt = select(Group).where(Group.id == group_id)
    group_res = await db.execute(group_stmt)
    group = group_res.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")

    group.is_archived = True
    await db.commit()
    return APIResponse(data={"deleted": True, "group_id": group_id})


@router.post(
    "/{group_id}/invitations",
    response_model=APIResponse[GroupInvitationResponse],
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(rate_limit(max_requests=25, window_seconds=3600, scope="create_invitation"))],
)
async def create_invitation(
    group_id: str,
    data: GroupInvitationCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    group_res = await db.execute(select(Group).where(Group.id == group_id, Group.is_archived == False))
    group = group_res.scalar_one_or_none()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")

    mem_stmt = select(GroupMember).where(
        GroupMember.group_id == group_id,
        GroupMember.user_id == current_user.id,
        GroupMember.is_active == True,
    )
    caller_mem = (await db.execute(mem_stmt)).scalar_one_or_none()
    if not caller_mem or caller_mem.role not in ("OWNER", "ADMIN"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only group owners or admins can send invitations")

    clean_email = str(data.email).lower().strip()
    if clean_email.endswith("@member.evenbill.local"):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid invitation email")

    # Prevent duplicate invite if verified email is already an active group member
    existing_active = (
        await db.execute(
            select(GroupMember)
            .join(User, User.id == GroupMember.user_id)
            .where(
                GroupMember.group_id == group_id,
                GroupMember.is_active == True,
                func.lower(User.email) == clean_email,
                User.is_verified == True,
            )
        )
    ).scalar_one_or_none()
    if existing_active:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="User is already a member of this group")

    invitation, is_new = await _find_or_create_pending_invitation(
        db,
        group=group,
        email=clean_email,
        inviter=current_user,
    )
    if is_new:
        await NotificationService.notify_invitation_sent(
            db,
            group=group,
            invitation=invitation,
            inviter=current_user,
        )
    await db.commit()
    await db.refresh(invitation)

    return APIResponse(
        data=_serialize_invitation(
            invitation,
            inviter_name=current_user.full_name,
            group_name=group.name,
            group_type=group.group_type,
            base_currency=group.base_currency,
        )
    )


@router.get("/{group_id}/invitations", response_model=APIResponse[List[GroupInvitationResponse]])
async def list_invitations(
    group_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    mem_stmt = select(GroupMember).where(
        GroupMember.group_id == group_id,
        GroupMember.user_id == current_user.id,
        GroupMember.is_active == True,
    )
    mem_res = await db.execute(mem_stmt)
    if not mem_res.scalar_one_or_none():
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied")

    now = datetime.now(timezone.utc)
    inv_stmt = (
        select(GroupInvitation)
        .where(GroupInvitation.group_id == group_id)
        .options(joinedload(GroupInvitation.inviter), joinedload(GroupInvitation.group))
        .order_by(GroupInvitation.created_at.desc())
    )
    inv_res = await db.execute(inv_stmt)
    invitations = inv_res.scalars().all()

    resp_list = []
    for inv in invitations:
        st = inv.status
        if st == "PENDING" and _is_invitation_expired(inv, now):
            st = "EXPIRED"
        resp_list.append(_serialize_invitation(inv, status_override=st))
    return APIResponse(data=resp_list)


@router.post("/invitations/{invitation_id}/revoke", response_model=APIResponse[dict])
async def revoke_invitation(
    invitation_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    stmt = select(GroupInvitation).where(GroupInvitation.id == invitation_id)
    res = await db.execute(stmt)
    inv = res.scalar_one_or_none()
    if not inv:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invitation not found")

    is_inviter = inv.invited_by == current_user.id
    if not is_inviter:
        mem_stmt = select(GroupMember).where(
            GroupMember.group_id == inv.group_id,
            GroupMember.user_id == current_user.id,
            GroupMember.role.in_(["OWNER", "ADMIN"]),
            GroupMember.is_active == True,
        )
        mem_res = await db.execute(mem_stmt)
        if not mem_res.scalar_one_or_none():
            raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Not authorized to revoke this invitation")

    inv.status = "REVOKED"
    await db.commit()
    return APIResponse(data={"revoked": True, "invitation_id": invitation_id})


@router.post("/invitations/{invitation_id}/decline", response_model=APIResponse[dict])
async def decline_invitation(
    invitation_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    stmt = select(GroupInvitation).where(GroupInvitation.id == invitation_id)
    inv = (await db.execute(stmt)).scalar_one_or_none()
    if not inv:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invitation not found")

    if not current_user.is_verified:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Please verify your email address before managing invitations",
        )
    if current_user.email.lower().strip() != inv.email.lower().strip():
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="This invitation was issued to a different email address",
        )
    if inv.status == "PENDING":
        inv.status = "REVOKED"
        notif_res = await db.execute(
            select(Notification).where(
                Notification.recipient_user_id == current_user.id,
                Notification.invitation_id == inv.id,
                Notification.is_read == False,
            )
        )
        for n in notif_res.scalars().all():
            n.is_read = True
            n.read_at = datetime.now(timezone.utc)
        await db.commit()
    return APIResponse(data={"declined": True, "invitation_id": invitation_id})


@router.post("/invitations/{invitation_id}/accept", response_model=APIResponse[dict])
async def accept_invitation(
    invitation_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    stmt = select(GroupInvitation).where(GroupInvitation.id == invitation_id).options(selectinload(GroupInvitation.group))
    res = await db.execute(stmt)
    inv = res.scalar_one_or_none()
    if not inv:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invitation not found")

    if inv.status == "ACCEPTED":
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="This invitation has already been accepted")

    if inv.status == "REVOKED":
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="This invitation has been revoked")

    now = datetime.now(timezone.utc)
    if _is_invitation_expired(inv, now):
        inv.status = "EXPIRED"
        await db.commit()
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="This invitation has expired")

    # Security: prevent claiming email invitations unless current user's email matches AND is verified
    if current_user.email.lower().strip() != inv.email.lower().strip():
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="This invitation was issued to a different email address",
        )
    if not current_user.is_verified:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Please verify your email address before accepting group invitations",
        )

    mem_stmt = select(GroupMember).where(
        GroupMember.group_id == inv.group_id,
        GroupMember.user_id == current_user.id,
    )
    mem_res = await db.execute(mem_stmt)
    existing_mem = mem_res.scalar_one_or_none()
    if not existing_mem:
        db.add(GroupMember(group_id=inv.group_id, user_id=current_user.id, role="MEMBER"))
    elif not existing_mem.is_active:
        existing_mem.is_active = True

    inv.status = "ACCEPTED"

    # Auto-mark recipient's invitation notification as read
    notif_res = await db.execute(
        select(Notification).where(
            Notification.recipient_user_id == current_user.id,
            Notification.invitation_id == inv.id,
            Notification.is_read == False,
        )
    )
    for n in notif_res.scalars().all():
        n.is_read = True
        n.read_at = now

    try:
        await db.flush()
        if inv.group and not inv.group.is_archived:
            await NotificationService.notify_invitation_accepted(
                db,
                group=inv.group,
                invitation=inv,
                accepted_user=current_user,
            )
        await db.commit()
    except (IntegrityError, DBAPIError):
        await db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Conflict accepting invitation: already accepted or member already in group.",
        )
    return APIResponse(data={"accepted": True, "group_id": inv.group_id})
