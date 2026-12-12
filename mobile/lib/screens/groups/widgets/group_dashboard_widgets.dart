import 'package:flutter/material.dart';

import '../../../core/constants/group_styles.dart';
import '../../../core/models/group_model.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/avatars/group_avatar.dart';
import '../../../core/widgets/avatars/user_avatar.dart';
import '../../../core/widgets/financial/amount_display.dart';

/// Represents a directional debt edge displayed in the group dashboard.
class GroupDebtEdge {
  final String debtorId;
  final String debtorName;
  final String creditorId;
  final String creditorName;
  final double amount;
  final String currency;

  const GroupDebtEdge({
    required this.debtorId,
    required this.debtorName,
    required this.creditorId,
    required this.creditorName,
    required this.amount,
    required this.currency,
  });
}

String readableGroupCategory(String rawType) {
  switch (rawType.trim().toUpperCase()) {
    case 'HOME':
      return 'Home';
    case 'TRIP':
      return 'Trip';
    case 'FOOD':
      return 'Food & Dining';
    case 'SHOPPING':
      return 'Shopping';
    case 'WORK':
      return 'Office & Work';
    case 'FRIENDS':
      return 'Friends';
    case 'COUPLE':
      return 'Couple';
    default:
      return 'General';
  }
}

String formatCreatedDate(DateTime? dt) {
  if (dt == null) return 'Active';
  const months = [
    '',
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final local = dt.toLocal();
  final monthLabel = (local.month >= 1 && local.month <= 12)
      ? months[local.month]
      : '';
  return '$monthLabel ${local.day}, ${local.year}';
}

String sanitizeMemberContact(String email) {
  final trimmed = email.trim();
  if (trimmed.isEmpty ||
      trimmed.toLowerCase().endsWith('@member.evenbill.local')) {
    return 'Added directly';
  }
  return trimmed;
}

class GroupDashboardHeaderCard extends StatelessWidget {
  final GroupModel group;
  final int memberCount;
  final int pendingInviteCount;
  final VoidCallback? onInvite;

  const GroupDashboardHeaderCard({
    super.key,
    required this.group,
    required this.memberCount,
    required this.pendingInviteCount,
    this.onInvite,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final appearance = GroupStyles.resolve(
      groupId: group.id,
      groupType: group.groupType,
      iconKey: group.iconKey,
      accentColor: group.accentColor,
    );
    final accent = appearance.displayColor(isDark);
    final cardBg = isDark ? AppColors.darkCard : Colors.white;
    final borderColor = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          GroupAvatar.fromGroup(group, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.22 : 0.11),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    readableGroupCategory(group.groupType),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ),
                Text(
                  '• ${group.currency}',
                  style: AppTypography.bodySmall(isDark)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  '• $memberCount ${memberCount == 1 ? 'member' : 'members'}',
                  style: AppTypography.bodySmall(isDark),
                ),
              ],
            ),
          ),
          if (pendingInviteCount > 0 && onInvite != null) ...[
            const SizedBox(width: 8),
            InkWell(
              onTap: onInvite,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.warningCol(isDark).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$pendingInviteCount pending',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.warningCol(isDark),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class GroupFinancialSummaryCard extends StatelessWidget {
  final String currency;
  final double totalExpenses;
  final int expenseCount;
  final bool totalIsPartial;
  final bool hasUnconvertedCurrencies;
  final double netBalance;
  final bool isLoading;

  const GroupFinancialSummaryCard({
    super.key,
    required this.currency,
    required this.totalExpenses,
    required this.expenseCount,
    this.totalIsPartial = false,
    this.hasUnconvertedCurrencies = false,
    required this.netBalance,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final positiveColor = isDark
        ? AppColors.positiveGreenDark
        : AppColors.positiveGreen;
    final negativeColor = isDark
        ? AppColors.negativeRedDark
        : AppColors.negativeRed;
    final neutralColor = isDark
        ? AppColors.darkTextSecondary
        : AppColors.lightTextSecondary;

    final netColor = netBalance > 0.005
        ? positiveColor
        : (netBalance < -0.005 ? negativeColor : neutralColor);
    final netSubtitle = netBalance > 0.005
        ? 'Overall others owe you'
        : (netBalance < -0.005 ? 'Overall you owe' : 'Settled up');

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: _SummaryMetricTile(
              label: 'Your Net Balance',
              value: isLoading
                  ? '—'
                  : (netBalance.abs() < 0.005
                        ? AmountDisplay.format(0, currency)
                        : '${netBalance >= 0 ? '+' : '-'}${AmountDisplay.format(netBalance.abs(), currency)}'),
              subtitle: isLoading ? 'Calculating...' : netSubtitle,
              valueColor: isLoading ? neutralColor : netColor,
              isDark: isDark,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _SummaryMetricTile(
              label: 'Total Group Spend',
              value: isLoading
                  ? '—'
                  : '${AmountDisplay.format(totalExpenses, currency)}${totalIsPartial ? '+' : ''}',
              subtitle: isLoading
                  ? 'Loading...'
                  : (hasUnconvertedCurrencies
                        ? '$expenseCount expenses (partial FX)'
                        : '$expenseCount ${expenseCount == 1 ? 'expense' : 'expenses'}'),
              valueColor: isDark
                  ? AppColors.darkTextPrimary
                  : AppColors.lightTextPrimary,
              isDark: isDark,
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryMetricTile extends StatelessWidget {
  final String label;
  final String value;
  final String subtitle;
  final Color valueColor;
  final bool isDark;

  const _SummaryMetricTile({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.valueColor,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCardSubtle : AppColors.lightCardSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: (isDark ? AppColors.darkBorder : AppColors.lightBorder)
              .withValues(alpha: 0.7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.labelSmall(isDark).copyWith(
              color: isDark
                  ? AppColors.darkTextSecondary
                  : AppColors.lightTextSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: AppTypography.titleMedium(isDark)
                  .copyWith(fontWeight: FontWeight.w800, color: valueColor),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: isDark
                  ? AppColors.darkTextMuted
                  : AppColors.lightTextMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class GroupQuickActionsRow extends StatelessWidget {
  final VoidCallback onAddExpense;
  final VoidCallback onSettleUp;
  final VoidCallback onOpenCharts;

  const GroupQuickActionsRow({
    super.key,
    required this.onAddExpense,
    required this.onSettleUp,
    required this.onOpenCharts,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);

    return Row(
      children: [
        Expanded(
          child: _QuickActionCard(
            icon: Icons.add_circle_outline_rounded,
            label: 'Add Expense',
            accentColor: accent,
            isPrimary: true,
            onTap: onAddExpense,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _QuickActionCard(
            icon: Icons.handshake_outlined,
            label: 'Settle Up',
            accentColor: isDark
                ? AppColors.darkTextSecondary
                : AppColors.positive(isDark),
            isPrimary: false,
            onTap: onSettleUp,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _QuickActionCard(
            icon: Icons.insights_rounded,
            label: 'Charts',
            accentColor: isDark
                ? AppColors.darkTextSecondary
                : AppColors.infoCol(isDark),
            isPrimary: false,
            onTap: onOpenCharts,
          ),
        ),
      ],
    );
  }
}

class _QuickActionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accentColor;
  final bool isPrimary;
  final VoidCallback onTap;

  const _QuickActionCard({
    required this.icon,
    required this.label,
    required this.accentColor,
    required this.isPrimary,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isPrimary
        ? (isDark
              ? AppColors.darkElevated
              : accentColor.withValues(alpha: 0.12))
        : (isDark ? AppColors.darkCard : Colors.white);
    final border = isPrimary
        ? (isDark
              ? accentColor.withValues(alpha: 0.45)
              : accentColor.withValues(alpha: 0.45))
        : (isDark ? AppColors.darkBorder : AppColors.lightBorder);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: accentColor),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: isDark
                        ? AppColors.darkTextPrimary
                        : AppColors.lightTextPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class GroupMemberBalanceSection extends StatelessWidget {
  final GroupModel group;
  final List<GroupMemberModel> members;
  final List<NetBalanceModel> netBalances;
  final List<GroupDebtEdge> effectiveDebts;
  final String? currentUserId;
  final bool isLoading;
  final String? errorMessage;
  final VoidCallback? onRetry;
  final VoidCallback onViewAllMembers;
  final void Function(GroupMemberModel member, double relativeNet)
  onSettleMember;

  const GroupMemberBalanceSection({
    super.key,
    required this.group,
    required this.members,
    required this.netBalances,
    required this.effectiveDebts,
    required this.currentUserId,
    this.isLoading = false,
    this.errorMessage,
    this.onRetry,
    required this.onViewAllMembers,
    required this.onSettleMember,
  });

  double _relativeNetForMember(String memberUserId) {
    if (currentUserId == null || currentUserId!.isEmpty) return 0.0;
    if (memberUserId == currentUserId) {
      return _overallNetForMember(memberUserId);
    }
    double memberOwesMe = 0.0;
    double iOweMember = 0.0;
    for (final d in effectiveDebts) {
      if (d.debtorId == memberUserId && d.creditorId == currentUserId) {
        memberOwesMe += d.amount;
      } else if (d.debtorId == currentUserId && d.creditorId == memberUserId) {
        iOweMember += d.amount;
      }
    }
    return memberOwesMe - iOweMember;
  }

  double _overallNetForMember(String memberUserId) {
    return netBalances
            .where((nb) => nb.userId == memberUserId)
            .firstOrNull
            ?.netBalance ??
        0.0;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final positiveColor = AppColors.positive(isDark);
    final negativeColor = AppColors.negative(isDark);

    // Sort: current user first, unsettled relationships with user next, other unsettled net balances next.
    final sortedMembers = List<GroupMemberModel>.from(members)
      ..sort((a, b) {
        if (a.userId == currentUserId) return -1;
        if (b.userId == currentUserId) return 1;
        final aRel = _relativeNetForMember(a.userId).abs();
        final bRel = _relativeNetForMember(b.userId).abs();
        if ((bRel - aRel).abs() >= 0.01) return bRel.compareTo(aRel);
        return _overallNetForMember(b.userId)
            .abs()
            .compareTo(_overallNetForMember(a.userId).abs());
      });

    final visibleMembers = sortedMembers.take(4).toList();
    final headerCount = members.isNotEmpty ? members.length : group.memberCount;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Members ($headerCount)',
                  style: AppTypography.titleSmall(isDark)
                      .copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: onViewAllMembers,
                child: Text(
                  'View all members',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (isLoading && members.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (errorMessage != null && members.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      errorMessage!,
                      style: AppTypography.bodySmall(isDark),
                    ),
                  ),
                  if (onRetry != null)
                    TextButton(onPressed: onRetry, child: const Text('Retry')),
                ],
              ),
            )
          else if (members.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No active members in this group.',
                style: AppTypography.bodySmall(isDark),
              ),
            )
          else
            ...visibleMembers.asMap().entries.map((entry) {
              final idx = entry.key;
              final member = entry.value;
              final isMe =
                  currentUserId != null && member.userId == currentUserId;
              final relNet = _relativeNetForMember(member.userId);
              final overallNet = _overallNetForMember(member.userId);
              final isRelSettled = relNet.abs() < 0.01;
              final isOverallSettled = overallNet.abs() < 0.01;
              final Color statusColor;
              final String statusText;

              if (isMe) {
                statusColor = isOverallSettled
                    ? (isDark
                          ? AppColors.darkTextMuted
                          : AppColors.lightTextMuted)
                    : (overallNet > 0 ? positiveColor : negativeColor);
                statusText = isOverallSettled
                    ? 'Settled'
                    : (overallNet > 0
                          ? 'Gets back ${AmountDisplay.format(overallNet, group.currency)}'
                          : 'Owes ${AmountDisplay.format(-overallNet, group.currency)}');
              } else if (!isRelSettled) {
                statusColor = relNet > 0 ? positiveColor : negativeColor;
                statusText = relNet > 0
                    ? 'Owes you ${AmountDisplay.format(relNet, group.currency)}'
                    : 'You owe ${AmountDisplay.format(-relNet, group.currency)}';
              } else if (!isOverallSettled) {
                statusColor = overallNet > 0 ? positiveColor : negativeColor;
                statusText = overallNet > 0
                    ? 'Gets back ${AmountDisplay.format(overallNet, group.currency)}'
                    : 'Owes ${AmountDisplay.format(-overallNet, group.currency)}';
              } else {
                statusColor = isDark
                    ? AppColors.darkTextMuted
                    : AppColors.lightTextMuted;
                statusText = 'Settled';
              }

              return Padding(
                padding: EdgeInsets.only(
                  bottom: idx == visibleMembers.length - 1 ? 0 : 8,
                ),
                child: Row(
                  children: [
                    UserAvatar(
                      name: member.fullName,
                      imageUrl: member.avatarUrl,
                      size: 32,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              isMe
                                  ? '${member.fullName} (You)'
                                  : member.fullName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.bodyMedium(isDark)
                                  .copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (member.role == 'OWNER') ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? AppColors.darkElevated
                                    : accent.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(4),
                                border: isDark
                                    ? Border.all(color: AppColors.darkBorder)
                                    : null,
                              ),
                              child: Text(
                                'Owner',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: isDark
                                      ? AppColors.darkTextSecondary
                                      : accent,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!isMe && !isRelSettled)
                      InkWell(
                        onTap: () => onSettleMember(member, relNet),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(
                              alpha: isDark ? 0.16 : 0.1,
                            ),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            statusText,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: statusColor,
                            ),
                          ),
                        ),
                      )
                    else
                      Text(
                        statusText,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                  ],
                ),
              );
            }),
          if (sortedMembers.length > visibleMembers.length)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '+${sortedMembers.length - visibleMembers.length} more in View all members',
                style: TextStyle(
                  fontSize: 11,
                  color: isDark
                      ? AppColors.darkTextMuted
                      : AppColors.lightTextMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Clean, full-width Members navigation row displayed inside GroupDetailsScreen.
class GroupMembersActionRow extends StatelessWidget {
  final int memberCount;
  final int pendingInviteCount;
  final bool isLoading;
  final double? userNetBalance;
  final String currency;
  final VoidCallback onTap;

  const GroupMembersActionRow({
    super.key,
    required this.memberCount,
    this.pendingInviteCount = 0,
    this.isLoading = false,
    this.userNetBalance,
    this.currency = 'INR',
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final subtitleText = pendingInviteCount > 0
        ? '$memberCount active • $pendingInviteCount pending invite${pendingInviteCount == 1 ? '' : 's'}'
        : '$memberCount ${memberCount == 1 ? 'member' : 'members'} • View balances & roles';
    final hasNet = userNetBalance != null;
    final netVal = userNetBalance ?? 0.0;
    final isSettled = netVal.abs() < 0.01;
    final netColor = isSettled
        ? muted
        : (netVal > 0 ? AppColors.positive(isDark) : AppColors.negative(isDark));
    final netLabel = isSettled
        ? 'Settled'
        : (netVal > 0
              ? 'Gets back ${AmountDisplay.format(netVal, currency)}'
              : 'Owes ${AmountDisplay.format(-netVal, currency)}');

    return Material(
      color: isDark ? AppColors.darkCard : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('group_members_row_button'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkElevated
                      : accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: isDark
                      ? Border.all(color: AppColors.darkBorder)
                      : null,
                ),
                child: Icon(Icons.group_outlined, size: 19, color: accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Members',
                          style: AppTypography.titleSmall(isDark)
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkCardSubtle
                                : AppColors.lightCardSubtle,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '$memberCount',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                        if (hasNet && !isLoading)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: isSettled
                                  ? (isDark
                                        ? AppColors.darkElevated
                                        : AppColors.lightCardSubtle)
                                  : netColor.withValues(
                                      alpha: isDark ? 0.16 : 0.1,
                                    ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              netLabel,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: netColor,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      isLoading ? 'Loading group members...' : subtitleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall(isDark)
                          .copyWith(fontSize: 12, color: muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, size: 20, color: muted),
            ],
          ),
        ),
      ),
    );
  }
}
