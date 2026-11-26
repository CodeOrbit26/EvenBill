"""
Read-only Participant, Payer, and Group Resolver for EvenBill Voice Phase 2.
Resolves entities strictly from the authenticated user's own active groups,
co-members, accepted friendships, and bilateral history — never invents data
and flags ambiguous multi-candidate matches explicitly.
"""

from dataclasses import dataclass
import re
from typing import Dict, List, Optional, Sequence, Set, Tuple
from sqlalchemy import or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.models.expense import Expense, ExpensePayer, ExpenseSplit
from app.models.friendship import Friendship
from app.models.group import Group, GroupMember
from app.models.settlement import Settlement
from app.models.user import User
from app.schemas.voice_draft import (
    AmbiguousEntityCandidate,
    AmbiguousEntityMatch,
    DraftEntityRef,
    DraftGroupRef,
)


_SELF_ALIASES: Set[str] = {
    "me",
    "i",
    "myself",
    "self",
    "mine",
    "my",
    "you",
    "current_user",
    "main",
    "maine",
    "mai",
    "mera",
    "mere",
    "meri",
    "mujhko",
    "mujhe",
    "mujhse",
    "khud",
    "apna",
    "apne",
    "मैं",
    "मैंने",
    "मेरा",
    "मेरे",
    "मेरी",
    "मुझे",
    "मुझको",
    "खुद",
}

_EVERYONE_ALIASES: Set[str] = {
    "everyone",
    "everybody",
    "all",
    "all members",
    "whole group",
    "entire group",
    "sab",
    "sabko",
    "sabke",
    "sabhi",
    "sab log",
    "sabke beech",
    "sub",
    "subke",
    "all of us",
    "सब",
    "सबको",
    "सबके",
    "सभी",
}


@dataclass(frozen=True)
class ContactRecord:
    user_id: str
    full_name: str
    email: str
    group_ids: Tuple[str, ...] = ()
    is_current_user: bool = False


@dataclass(frozen=True)
class GroupRecord:
    group_id: str
    name: str
    base_currency: str
    member_ids: Tuple[str, ...]


@dataclass
class UserVoiceCatalog:
    current_user: ContactRecord
    contacts_by_id: Dict[str, ContactRecord]
    groups: List[GroupRecord]


def normalize_phrase(text: str) -> str:
    cleaned = re.sub(r"\s+", " ", (text or "").strip().lower())
    return cleaned


def is_self_alias(mention: str) -> bool:
    return normalize_phrase(mention) in _SELF_ALIASES


def is_everyone_alias(mention: str) -> bool:
    return normalize_phrase(mention) in _EVERYONE_ALIASES


async def load_user_voice_catalog(db: AsyncSession, current_user: User) -> UserVoiceCatalog:
    """Loads read-only group, co-member, and friend metadata scoped strictly to current_user."""
    groups_stmt = (
        select(Group)
        .join(GroupMember, GroupMember.group_id == Group.id)
        .where(
            GroupMember.user_id == current_user.id,
            GroupMember.is_active == True,
            Group.is_archived == False,
        )
        .options(selectinload(Group.members).selectinload(GroupMember.user))
    )
    groups_res = await db.execute(groups_stmt)
    db_groups = list(groups_res.scalars().all())

    user_groups_map: Dict[str, Set[str]] = {}
    group_records: List[GroupRecord] = []
    known_users: Dict[str, User] = {current_user.id: current_user}

    for g in db_groups:
        active_member_ids: List[str] = []
        for m in g.members:
            if not m.is_active or not m.user:
                continue
            active_member_ids.append(m.user.id)
            known_users[m.user.id] = m.user
            user_groups_map.setdefault(m.user.id, set()).add(g.id)
        group_records.append(
            GroupRecord(
                group_id=g.id,
                name=g.name,
                base_currency=(g.base_currency or "USD").upper(),
                member_ids=tuple(active_member_ids),
            )
        )

    extra_friend_ids: Set[str] = set()

    # Accepted bilateral friendships
    fr_stmt = select(Friendship).where(
        Friendship.status == "ACCEPTED",
        or_(
            Friendship.user_id == current_user.id,
            Friendship.friend_id == current_user.id,
        ),
    )
    fr_res = await db.execute(fr_stmt)
    for row in fr_res.scalars().all():
        other_id = row.friend_id if row.user_id == current_user.id else row.user_id
        if other_id != current_user.id:
            extra_friend_ids.add(other_id)

    # Bilateral direct expenses
    direct_exp_stmt = (
        select(Expense)
        .where(
            Expense.group_id.is_(None),
            Expense.is_deleted == False,
            or_(
                Expense.created_by == current_user.id,
                Expense.payers.any(ExpensePayer.user_id == current_user.id),
                Expense.splits.any(ExpenseSplit.user_id == current_user.id),
            ),
        )
        .options(selectinload(Expense.payers), selectinload(Expense.splits))
    )
    direct_res = await db.execute(direct_exp_stmt)
    for exp in direct_res.scalars().all():
        uids = {p.user_id for p in exp.payers} | {s.user_id for s in exp.splits}
        if current_user.id in uids:
            for u in uids:
                if u != current_user.id:
                    extra_friend_ids.add(u)

    # Bilateral direct settlements
    direct_set_stmt = select(Settlement).where(
        Settlement.group_id.is_(None),
        Settlement.is_deleted == False,
        or_(Settlement.payer_id == current_user.id, Settlement.recipient_id == current_user.id),
    )
    set_res = await db.execute(direct_set_stmt)
    for s in set_res.scalars().all():
        if s.payer_id != current_user.id:
            extra_friend_ids.add(s.payer_id)
        if s.recipient_id != current_user.id:
            extra_friend_ids.add(s.recipient_id)

    missing_ids = [uid for uid in extra_friend_ids if uid not in known_users]
    if missing_ids:
        u_stmt = select(User).where(User.id.in_(missing_ids), User.is_active == True)
        u_res = await db.execute(u_stmt)
        for u in u_res.scalars().all():
            known_users[u.id] = u

    contacts_by_id: Dict[str, ContactRecord] = {}
    for uid, u_obj in known_users.items():
        contacts_by_id[uid] = ContactRecord(
            user_id=uid,
            full_name=u_obj.full_name,
            email=u_obj.email,
            group_ids=tuple(sorted(user_groups_map.get(uid, set()))),
            is_current_user=(uid == current_user.id),
        )

    return UserVoiceCatalog(
        current_user=contacts_by_id[current_user.id],
        contacts_by_id=contacts_by_id,
        groups=sorted(group_records, key=lambda item: item.name.lower()),
    )


def contact_to_entity_ref(contact: ContactRecord) -> DraftEntityRef:
    return DraftEntityRef(
        user_id=contact.user_id,
        name="You" if contact.is_current_user else contact.full_name,
        email=contact.email,
        is_current_user=contact.is_current_user,
    )


def match_group(
    mention: Optional[str],
    catalog: UserVoiceCatalog,
) -> Tuple[Optional[DraftGroupRef], Optional[AmbiguousEntityMatch], Optional[str]]:
    """
    Resolves a spoken group name strictly against user's active groups.
    Returns (resolved_group, ambiguity, unresolved_mention).
    """
    if not mention or not mention.strip():
        return None, None, None

    query = normalize_phrase(mention)
    if not catalog.groups:
        return None, None, mention.strip()

    # Tier 1: exact name match
    exact = [g for g in catalog.groups if normalize_phrase(g.name) == query]
    if len(exact) == 1:
        g = exact[0]
        return DraftGroupRef(group_id=g.group_id, name=g.name, base_currency=g.base_currency), None, None

    # Tier 2: word-prefix / substring match
    token_matches: List[GroupRecord] = []
    for g in catalog.groups:
        norm_name = normalize_phrase(g.name)
        tokens = norm_name.split()
        if query in norm_name or any(t.startswith(query) for t in tokens):
            token_matches.append(g)

    if len(token_matches) == 1:
        g = token_matches[0]
        return DraftGroupRef(group_id=g.group_id, name=g.name, base_currency=g.base_currency), None, None

    if len(token_matches) > 1:
        return (
            None,
            AmbiguousEntityMatch(
                role="group",
                mention=mention.strip(),
                candidates=[
                    AmbiguousEntityCandidate(
                        id=g.group_id,
                        display_name=g.name,
                        hint=f"{len(g.member_ids)} members · {g.base_currency}",
                    )
                    for g in token_matches[:5]
                ],
            ),
            None,
        )

    return None, None, mention.strip()


def match_person(
    mention: str,
    catalog: UserVoiceCatalog,
    *,
    role: str,
    preferred_group_id: Optional[str] = None,
) -> Tuple[Optional[ContactRecord], Optional[AmbiguousEntityMatch], Optional[str]]:
    """
    Resolves a person reference strictly against current_user and known co-members/friends.
    Never guesses when 2+ contacts share the spoken name.
    """
    cleaned = (mention or "").strip()
    if not cleaned:
        return None, None, None

    if is_self_alias(cleaned):
        return catalog.current_user, None, None

    query = normalize_phrase(cleaned)
    pool: Sequence[ContactRecord] = list(catalog.contacts_by_id.values())

    # Prefer active group members first if a concrete group is already selected
    if preferred_group_id:
        group_pool = [c for c in pool if preferred_group_id in c.group_ids]
        resolved, amb, unres = _match_person_in_pool(cleaned, query, group_pool, role=role)
        if resolved is not None or amb is not None:
            return resolved, amb, unres

    return _match_person_in_pool(cleaned, query, pool, role=role)


def _match_person_in_pool(
    raw_mention: str,
    query: str,
    pool: Sequence[ContactRecord],
    *,
    role: str,
) -> Tuple[Optional[ContactRecord], Optional[AmbiguousEntityMatch], Optional[str]]:
    # Tier 1: exact email or exact full name match
    exact = [
        c
        for c in pool
        if normalize_phrase(c.full_name) == query or normalize_phrase(c.email) == query
    ]
    if len(exact) == 1:
        return exact[0], None, None
    if len(exact) > 1:
        return None, _build_person_ambiguity(role, raw_mention, exact), None

    # Tier 2: exact token match (e.g., first name "rahul" matches "Rahul Sharma" and "Rahul Verma")
    token_exact = [c for c in pool if query in normalize_phrase(c.full_name).split()]
    if len(token_exact) == 1:
        return token_exact[0], None, None
    if len(token_exact) > 1:
        return None, _build_person_ambiguity(role, raw_mention, token_exact), None

    # Tier 3: prefix match across tokens or full name substring (min 2 chars)
    if len(query) >= 2:
        prefix_matches = [
            c
            for c in pool
            if any(tok.startswith(query) for tok in normalize_phrase(c.full_name).split())
            or query in normalize_phrase(c.full_name)
        ]
        if len(prefix_matches) == 1:
            return prefix_matches[0], None, None
        if len(prefix_matches) > 1:
            return None, _build_person_ambiguity(role, raw_mention, prefix_matches), None

    return None, None, raw_mention


def _build_person_ambiguity(
    role: str,
    mention: str,
    candidates: Sequence[ContactRecord],
) -> AmbiguousEntityMatch:
    role_val = "payer" if role == "payer" else "participant"
    return AmbiguousEntityMatch(
        role=role_val,
        mention=mention,
        candidates=[
            AmbiguousEntityCandidate(
                id=c.user_id,
                display_name="You" if c.is_current_user else c.full_name,
                hint=c.email,
            )
            for c in sorted(candidates, key=lambda x: x.full_name.lower())[:5]
        ],
    )
