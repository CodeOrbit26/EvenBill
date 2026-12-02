import 'package:flutter/material.dart';

import '../../../core/constants/currency_constants.dart';
import '../../../core/models/friend_model.dart';
import '../../../core/models/group_invitation_model.dart';
import '../../../core/models/group_model.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/avatars/group_avatar.dart';
import '../../../core/widgets/avatars/user_avatar.dart';
import '../../../core/widgets/feedback/loading_skeleton.dart';

/// Shared surface card container with restrained border and subtle elevation.
class PeopleGroupsSurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;

  const PeopleGroupsSurfaceCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: AppRadius.roundedLg,
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
        boxShadow: [
          if (!isDark)
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.035),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
        ],
      ),
      child: padding != null ? Padding(padding: padding!, child: child) : child,
    );
  }
}

/// Editorial section heading with inline count badge and an optional trailing action.
class PeopleGroupsSectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final String? actionLabel;
  final IconData? actionIcon;
  final String? actionTooltip;
  final VoidCallback? onActionPressed;

  const PeopleGroupsSectionHeader({
    super.key,
    required this.title,
    required this.count,
    this.actionLabel,
    this.actionIcon,
    this.actionTooltip,
    this.onActionPressed,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final headingColor = isDark
        ? AppColors.darkTextPrimary
        : AppColors.forestGreen;

    Widget? trailingAction;
    if (actionLabel != null && onActionPressed != null) {
      final button = actionIcon != null
          ? TextButton.icon(
              onPressed: onActionPressed,
              style: TextButton.styleFrom(
                foregroundColor: accent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: AppRadius.roundedMd,
                ),
              ),
              icon: Icon(actionIcon, size: 18),
              label: Text(
                actionLabel!,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            )
          : TextButton(
              onPressed: onActionPressed,
              style: TextButton.styleFrom(
                foregroundColor: accent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                actionLabel!,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            );
      trailingAction = actionTooltip != null
          ? Tooltip(message: actionTooltip!, child: button)
          : button;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleMedium(isDark).copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: headingColor,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkElevated
                      : AppColors.lightCardSubtle,
                  borderRadius: isDark
                      ? BorderRadius.circular(6)
                      : AppRadius.roundedPill,
                  border: Border.all(
                    color: isDark
                        ? AppColors.darkBorder
                        : AppColors.lightBorder,
                  ),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: isDark ? AppColors.darkTextSecondary : accent,
                  ),
                ),
              ),
            ],
          ),
        ),
        ?trailingAction,
      ],
    );
  }
}

/// Compact horizontal friend list row displaying identity and optional shared balance.
class CompactFriendRow extends StatelessWidget {
  final FriendModel friend;
  final VoidCallback onTap;

  const CompactFriendRow({
    super.key,
    required this.friend,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final secondaryColor = isDark
        ? AppColors.darkTextSecondary
        : AppColors.lightTextSecondary;
    final mutedColor = isDark
        ? AppColors.darkTextMuted
        : AppColors.lightTextMuted;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('friend_row_${friend.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              UserAvatar(
                name: friend.name,
                imageUrl: friend.avatarUrl,
                size: 38,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      friend.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleSmall(
                        isDark,
                      ).copyWith(fontSize: 14.5, fontWeight: FontWeight.w700),
                    ),
                    if (friend.safeEmail.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        friend.safeEmail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySmall(isDark)
                            .copyWith(fontSize: 12, color: secondaryColor),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _FriendBalanceSummary(friend: friend, isDark: isDark),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 18, color: mutedColor),
            ],
          ),
        ),
      ),
    );
  }
}

class _FriendBalanceSummary extends StatelessWidget {
  final FriendModel friend;
  final bool isDark;

  const _FriendBalanceSummary({required this.friend, required this.isDark});

  @override
  Widget build(BuildContext context) {
    if (friend.isSettled) {
      return Text(
        'Settled up',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
        ),
      );
    }

    final isOwed = friend.youAreOwed;
    final color = isOwed
        ? (isDark ? AppColors.positiveGreenDark : AppColors.positiveGreen)
        : (isDark ? AppColors.negativeRedDark : AppColors.negativeRed);
    final formatted = CurrencyConstants.formatAmount(
      friend.netBalance.abs(),
      friend.currency,
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 118),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            isOwed ? 'Owes you' : 'You owe',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          const SizedBox(height: 1),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              formatted,
              maxLines: 1,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Unified Friends / Connections block: compact grouped rows, section shimmer, or actionable empty state.
class FriendsConnectionsSection extends StatelessWidget {
  final List<FriendModel> friends;
  final bool isLoading;
  final bool showAll;
  final VoidCallback onToggleShowAll;
  final ValueChanged<FriendModel> onFriendTap;
  final VoidCallback onAddFriend;

  const FriendsConnectionsSection({
    super.key,
    required this.friends,
    required this.isLoading,
    required this.showAll,
    required this.onToggleShowAll,
    required this.onFriendTap,
    required this.onAddFriend,
  });

  static const int _collapsedLimit = 4;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final canExpand = friends.length > _collapsedLimit;
    final visibleFriends = (!canExpand || showAll)
        ? friends
        : friends.take(_collapsedLimit).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PeopleGroupsSectionHeader(
          title: 'Friends',
          count: friends.length,
          actionLabel: canExpand ? (showAll ? 'Show Less' : 'View All') : null,
          onActionPressed: canExpand ? onToggleShowAll : null,
        ),
        const SizedBox(height: AppSpacing.xs),
        if (isLoading && friends.isEmpty)
          const PeopleGroupsSurfaceCard(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: ShimmerScope(
              child: Column(
                children: [
                  _FriendRowSkeleton(),
                  SizedBox(height: 12),
                  _FriendRowSkeleton(),
                ],
              ),
            ),
          )
        else if (friends.isEmpty)
          PeopleGroupsSurfaceCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.16 : 0.09),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.person_add_alt_1_outlined,
                    size: 19,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'No friends yet',
                        style: AppTypography.titleSmall(isDark)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        'Add a friend by email to split directly.',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySmall(isDark),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: onAddFriend,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: accent,
                    side: BorderSide(color: accent.withValues(alpha: 0.45)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    minimumSize: const Size(0, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.roundedMd,
                    ),
                  ),
                  child: const Text(
                    'Add Friend',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          PeopleGroupsSurfaceCard(
            child: ClipRRect(
              borderRadius: AppRadius.roundedLg,
              child: Column(
                children: [
                  for (int i = 0; i < visibleFriends.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 66,
                        endIndent: 14,
                        color: isDark
                            ? AppColors.darkBorderSubtle
                            : AppColors.lightBorderSubtle,
                      ),
                    CompactFriendRow(
                      friend: visibleFriends[i],
                      onTap: () => onFriendTap(visibleFriends[i]),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _FriendRowSkeleton extends StatelessWidget {
  const _FriendRowSkeleton();

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        LoadingSkeleton(
          width: 40,
          height: 40,
          borderRadius: AppRadius.roundedPill,
        ),
        SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LoadingSkeleton(width: 112, height: 13),
              SizedBox(height: 6),
              LoadingSkeleton(width: 150, height: 10),
            ],
          ),
        ),
        SizedBox(width: 12),
        LoadingSkeleton(
          width: 64,
          height: 22,
          borderRadius: AppRadius.roundedSm,
        ),
      ],
    );
  }
}

/// Compact, informative Group card preserving group customization, invite copy, and net balance.
class CompactGroupCard extends StatelessWidget {
  final GroupModel group;
  final VoidCallback onTap;
  final ValueChanged<String>? onCopyInviteCode;

  const CompactGroupCard({
    super.key,
    required this.group,
    required this.onTap,
    this.onCopyInviteCode,
  });

  String _formattedType(String raw) {
    final clean = raw.trim().toUpperCase();
    if (clean.isEmpty) return 'GROUP';
    return clean;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final secondary = isDark
        ? AppColors.darkTextSecondary
        : AppColors.lightTextSecondary;

    return PeopleGroupsSurfaceCard(
      margin: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: Key('group_card_${group.id}'),
          borderRadius: AppRadius.roundedLg,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11.5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    GroupAvatar.fromGroup(group, size: 42),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            group.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.titleMedium(isDark).copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? AppColors.darkElevated
                                      : accent.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _formattedType(group.type),
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.2,
                                    color: isDark
                                        ? AppColors.darkTextSecondary
                                        : accent,
                                  ),
                                ),
                              ),
                              Text(
                                '${group.memberCount} ${group.memberCount == 1 ? 'member' : 'members'} • ${group.currency}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _GroupBalanceColumn(group: group, isDark: isDark),
                    const SizedBox(width: 4),
                    Icon(Icons.chevron_right_rounded, size: 18, color: muted),
                  ],
                ),
                if (group.inviteCode.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 53, top: 5),
                    child: InkWell(
                      onTap: onCopyInviteCode != null
                          ? () => onCopyInviteCode!(group.inviteCode)
                          : null,
                      borderRadius: AppRadius.roundedSm,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? AppColors.darkCardSubtle
                              : AppColors.lightCardSubtle,
                          borderRadius: AppRadius.roundedSm,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 11.5, color: muted),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'Code ${group.inviteCode}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.3,
                                  color: muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GroupBalanceColumn extends StatelessWidget {
  final GroupModel group;
  final bool isDark;

  const _GroupBalanceColumn({required this.group, required this.isDark});

  @override
  Widget build(BuildContext context) {
    if (group.netBalance.abs() < 0.001) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkCardSubtle : AppColors.lightCardSubtle,
          borderRadius: isDark
              ? BorderRadius.circular(6)
              : AppRadius.roundedPill,
          border: isDark ? Border.all(color: AppColors.darkBorder) : null,
        ),
        child: Text(
          'Settled up',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
          ),
        ),
      );
    }

    final isOwed = group.netBalance > 0;
    final color = isOwed
        ? (isDark ? AppColors.positiveGreenDark : AppColors.positiveGreen)
        : (isDark ? AppColors.negativeRedDark : AppColors.negativeRed);
    final formatted = CurrencyConstants.formatAmount(
      group.netBalance.abs(),
      group.currency,
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 118),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            isOwed ? 'You are owed' : 'You owe',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          const SizedBox(height: 1),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              formatted,
              maxLines: 1,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact inline invitation card shown cleanly when pending group invites exist.
class PendingInvitationCard extends StatelessWidget {
  final GroupInvitationModel invitation;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  const PendingInvitationCard({
    super.key,
    required this.invitation,
    required this.busy,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);

    return PeopleGroupsSurfaceCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkElevated
                      : accent.withValues(alpha: 0.09),
                  borderRadius: AppRadius.roundedSm,
                  border: isDark
                      ? Border.all(color: AppColors.darkBorder)
                      : null,
                ),
                child: Icon(
                  Icons.mail_outline_rounded,
                  size: 18,
                  color: accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      invitation.groupName ?? 'Group Invitation',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleSmall(isDark)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      'Invited by ${invitation.inviterName ?? 'Group Admin'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall(isDark),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: busy ? null : onDecline,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 34),
                ),
                child: const Text('Decline'),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: busy ? null : onAccept,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  minimumSize: const Size(0, 36),
                ),
                child: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Accept'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact actionable friend request card rendered only when pending friend requests exist.
class PendingFriendRequestCard extends StatelessWidget {
  final FriendRequestModel request;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  const PendingFriendRequestCard({
    super.key,
    required this.request,
    required this.busy,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isIncoming = request.direction.toUpperCase() == 'INCOMING';

    return PeopleGroupsSurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        children: [
          UserAvatar(name: request.name, imageUrl: request.avatarUrl, size: 38),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  request.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleSmall(isDark)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  isIncoming
                      ? request.email
                      : 'Pending acceptance • ${request.email}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySmall(isDark),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isIncoming) ...[
            TextButton(
              onPressed: busy ? null : onDecline,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 34),
              ),
              child: const Text('Decline'),
            ),
            const SizedBox(width: 4),
            ElevatedButton(
              onPressed: busy ? null : onAccept,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                minimumSize: const Size(0, 34),
              ),
              child: busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Accept'),
            ),
          ] else
            TextButton(
              onPressed: busy ? null : onDecline,
              child: const Text('Cancel'),
            ),
        ],
      ),
    );
  }
}

/// Subtle single-line inline strip preserving invite code joining without cluttering the header or card flow.
class InlineInviteCodeBar extends StatelessWidget {
  final VoidCallback onJoinTap;

  const InlineInviteCodeBar({super.key, required this.onJoinTap});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final secondary = isDark
        ? AppColors.darkTextSecondary
        : AppColors.lightTextSecondary;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : AppColors.lightCardSubtle,
        borderRadius: AppRadius.roundedMd,
        border: Border.all(
          color: isDark
              ? AppColors.darkBorderSubtle
              : AppColors.lightBorderSubtle,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.vpn_key_outlined, size: 17, color: accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Have a group invite code?',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodySmall(isDark)
                  .copyWith(fontWeight: FontWeight.w500, color: secondary),
            ),
          ),
          TextButton(
            onPressed: onJoinTap,
            style: TextButton.styleFrom(
              foregroundColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Join with code',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
