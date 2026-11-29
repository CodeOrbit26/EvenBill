import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/constants/group_styles.dart';
import '../../../core/models/group_invitation_model.dart';
import '../../../core/models/group_model.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/avatars/group_avatar.dart';
import '../../../core/widgets/avatars/user_avatar.dart';
import '../../../core/widgets/feedback/app_snackbar.dart';
import '../../../core/widgets/financial/amount_display.dart';
import '../../../core/widgets/financial/debt_indicator_badge.dart';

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
  if (trimmed.isEmpty || trimmed.toLowerCase().endsWith('@member.evenbill.local')) {
    return 'Added directly';
  }
  return trimmed;
}

class GroupDashboardHeaderCard extends StatelessWidget {
  final GroupModel group;
  final int memberCount;
  final int pendingInviteCount;
  final double currentUserNetBalance;
  final VoidCallback onOpenSettings;
  final VoidCallback? onAddMember;
  final VoidCallback onInvite;

  const GroupDashboardHeaderCard({
    super.key,
    required this.group,
    required this.memberCount,
    required this.pendingInviteCount,
    required this.currentUserNetBalance,
    required this.onOpenSettings,
    this.onAddMember,
    required this.onInvite,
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
    final accent = isDark
        ? Color.lerp(appearance.color, AppColors.mintAccent, 0.35)!
        : appearance.color;
    final cardBg = isDark ? AppColors.darkCard : Colors.white;
    final borderColor = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final createdLabel = formatCreatedDate(group.createdAt);

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: borderColor,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 4,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.85),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(17)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GroupAvatar.fromGroup(group, size: 54),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            group.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.titleLarge(isDark).copyWith(
                              fontWeight: FontWeight.w800,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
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
                                style: AppTypography.bodySmall(isDark).copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '• $memberCount ${memberCount == 1 ? 'member' : 'members'}',
                                style: AppTypography.bodySmall(isDark),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${group.createdAt != null ? 'Created $createdLabel' : 'Shared group'}${pendingInviteCount > 0 ? ' • $pendingInviteCount pending invite${pendingInviteCount == 1 ? '' : 's'}' : ''}',
                            style: AppTypography.labelSmall(isDark).copyWith(
                              color: isDark
                                  ? AppColors.darkTextMuted
                                  : AppColors.lightTextMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    DebtIndicatorBadge(
                      netAmount: currentUserNetBalance,
                      currency: group.currency,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    InkWell(
                      onTap: () {
                        final code = group.inviteCode;
                        Clipboard.setData(ClipboardData(text: code));
                        HapticFeedback.lightImpact();
                        AppSnackbar.showSuccess(context, 'Invite code $code copied!');
                      },
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: isDark ? 0.16 : 0.09),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 13, color: accent),
                            const SizedBox(width: 6),
                            Text(
                              'Code: ${group.inviteCode}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.4,
                                color: accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (onAddMember != null)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: InkWell(
                              onTap: onAddMember,
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: isDark ? 0.16 : 0.09),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.person_add_rounded, size: 13, color: accent),
                                    const SizedBox(width: 5),
                                    Text(
                                      '+ Add',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        InkWell(
                          onTap: onOpenSettings,
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? AppColors.darkCardSubtle
                                  : AppColors.lightCardSubtle,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: borderColor),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.tune_rounded,
                                  size: 13,
                                  color: isDark
                                      ? AppColors.darkTextSecondary
                                      : AppColors.lightTextSecondary,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Settings',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? AppColors.darkTextPrimary
                                        : AppColors.lightTextPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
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
  final double youOwe;
  final double youAreOwed;
  final double netBalance;

  const GroupFinancialSummaryCard({
    super.key,
    required this.currency,
    required this.totalExpenses,
    required this.expenseCount,
    this.totalIsPartial = false,
    this.hasUnconvertedCurrencies = false,
    required this.youOwe,
    required this.youAreOwed,
    required this.netBalance,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final positiveColor = isDark ? AppColors.positiveGreenDark : AppColors.positiveGreen;
    final negativeColor = isDark ? AppColors.negativeRedDark : AppColors.negativeRed;
    final primaryAccent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
    final neutralColor = isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

    final netColor = netBalance > 0.005
        ? positiveColor
        : (netBalance < -0.005 ? negativeColor : neutralColor);
    final netSubtitle = netBalance > 0.005
        ? 'Overall others owe you'
        : (netBalance < -0.005 ? 'Overall you owe' : 'Completely settled');

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: isDark ? AppColors.darkBorder : AppColors.lightBorder),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Group Summary',
                style: AppTypography.titleSmall(isDark).copyWith(fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: primaryAccent.withValues(alpha: isDark ? 0.18 : 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Base $currency',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: primaryAccent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _SummaryMetricTile(
                  label: 'Total Group Spend',
                  value: '${AmountDisplay.format(totalExpenses, currency)}${totalIsPartial ? '+' : ''}',
                  subtitle: hasUnconvertedCurrencies
                      ? '$expenseCount ${expenseCount == 1 ? 'expense' : 'expenses'} ($currency only)'
                      : '$expenseCount ${expenseCount == 1 ? 'expense' : 'expenses'}',
                  valueColor: isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary,
                  isDark: isDark,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _SummaryMetricTile(
                  label: 'Net Balance',
                  value: netBalance.abs() < 0.005
                      ? AmountDisplay.format(0, currency)
                      : '${netBalance >= 0 ? '+' : '-'}${AmountDisplay.format(netBalance.abs(), currency)}',
                  subtitle: netSubtitle,
                  valueColor: netColor,
                  isDark: isDark,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _SummaryMetricTile(
                  label: 'You Owe',
                  value: AmountDisplay.format(youOwe, currency),
                  subtitle: youOwe > 0.005 ? 'To group members' : 'Nothing owed',
                  valueColor: youOwe > 0.005 ? negativeColor : neutralColor,
                  isDark: isDark,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _SummaryMetricTile(
                  label: 'Others Owe You',
                  value: AmountDisplay.format(youAreOwed, currency),
                  subtitle: youAreOwed > 0.005 ? 'To collect' : 'Nothing owed to you',
                  valueColor: youAreOwed > 0.005 ? positiveColor : neutralColor,
                  isDark: isDark,
                ),
              ),
            ],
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
          color: (isDark ? AppColors.darkBorder : AppColors.lightBorder).withValues(alpha: 0.7),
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
              color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: AppTypography.titleMedium(isDark).copyWith(
                fontWeight: FontWeight.w800,
                color: valueColor,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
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
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;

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
            accentColor: AppColors.secondaryEvergreen,
            isPrimary: false,
            onTap: onSettleUp,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _QuickActionCard(
            icon: Icons.insights_rounded,
            label: 'Charts',
            accentColor: AppColors.infoBlue,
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
        ? accentColor.withValues(alpha: isDark ? 0.2 : 0.1)
        : (isDark ? AppColors.darkCard : Colors.white);
    final border = isPrimary
        ? accentColor.withValues(alpha: 0.45)
        : (isDark ? AppColors.darkBorder : AppColors.lightBorder);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: accentColor),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary,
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
  final List<GroupInvitationModel> pendingInvitations;
  final List<NetBalanceModel> netBalances;
  final List<GroupDebtEdge> effectiveDebts;
  final List<SimplifiedDebtModel> simplifiedDebts;
  final String? currentUserId;
  final VoidCallback onViewAllMembers;
  final VoidCallback? onAddMember;
  final void Function(GroupMemberModel member, double relativeNet) onSettleMember;
  final void Function(SimplifiedDebtModel transfer)? onSettleSimplifiedTransfer;

  const GroupMemberBalanceSection({
    super.key,
    required this.group,
    required this.members,
    required this.pendingInvitations,
    required this.netBalances,
    required this.effectiveDebts,
    required this.simplifiedDebts,
    required this.currentUserId,
    required this.onViewAllMembers,
    this.onAddMember,
    required this.onSettleMember,
    this.onSettleSimplifiedTransfer,
  });

  double _relativeNetForMember(String memberUserId) {
    if (currentUserId == null || currentUserId!.isEmpty) return 0.0;
    if (memberUserId == currentUserId) {
      return netBalances
              .where((nb) => nb.userId == currentUserId)
              .firstOrNull
              ?.netBalance ??
          0.0;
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

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
    final positiveColor = isDark ? AppColors.positiveGreenDark : AppColors.positiveGreen;
    final negativeColor = isDark ? AppColors.negativeRedDark : AppColors.negativeRed;

    // Sort: unsettled relationships with user first, current user next, settled others after.
    final sortedMembers = List<GroupMemberModel>.from(members)
      ..sort((a, b) {
        if (a.userId == currentUserId) return -1;
        if (b.userId == currentUserId) return 1;
        final aBal = _relativeNetForMember(a.userId).abs();
        final bBal = _relativeNetForMember(b.userId).abs();
        return bBal.compareTo(aBal);
      });

    final visibleMembers = sortedMembers.take(5).toList();
    final visiblePending = pendingInvitations.take(3).toList();

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: isDark ? AppColors.darkBorder : AppColors.lightBorder),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Member Balances (${members.length})',
                  style: AppTypography.titleSmall(isDark).copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
          const SizedBox(height: 8),
          if (members.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'No active members loaded yet.',
                style: AppTypography.bodySmall(isDark),
              ),
            )
          else
            ...visibleMembers.map((member) {
              final isMe = currentUserId != null && member.userId == currentUserId;
              final relNet = _relativeNetForMember(member.userId);
              final isSettled = relNet.abs() < 0.01;
              final Color statusColor = isSettled
                  ? (isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted)
                  : (relNet > 0 ? positiveColor : negativeColor);

              final String statusText;
              if (isMe) {
                if (isSettled) {
                  statusText = 'Net settled';
                } else if (relNet > 0) {
                  statusText = 'Net +${AmountDisplay.format(relNet, group.currency)}';
                } else {
                  statusText = 'Net -${AmountDisplay.format(-relNet, group.currency)}';
                }
              } else if (isSettled) {
                statusText = 'Settled';
              } else if (relNet > 0) {
                statusText = 'Owes you ${AmountDisplay.format(relNet, group.currency)}';
              } else {
                statusText = 'You owe ${AmountDisplay.format(-relNet, group.currency)}';
              }

              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    UserAvatar(
                      name: member.fullName,
                      imageUrl: member.avatarUrl,
                      size: 38,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  isMe ? '${member.fullName} (You)' : member.fullName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTypography.bodyMedium(isDark).copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (member.role == 'OWNER' || member.role == 'ADMIN') ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    member.role,
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      color: accent,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            statusText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: isSettled ? FontWeight.w500 : FontWeight.w700,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!isMe && !isSettled)
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: accent,
                          side: BorderSide(color: accent.withValues(alpha: 0.5)),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: () => onSettleMember(member, relNet),
                        child: const Text(
                          'Settle Up',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: (isDark
                                  ? AppColors.darkCardSubtle
                                  : AppColors.lightCardSubtle),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          isMe ? (isSettled ? 'Balanced' : 'Active') : 'Settled',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? AppColors.darkTextMuted
                                : AppColors.lightTextMuted,
                          ),
                        ),
                      ),
                  ],
                ),
              );
            }),
          if (sortedMembers.length > visibleMembers.length)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 6),
              child: Text(
                '+ ${sortedMembers.length - visibleMembers.length} more member(s) in "View all members"',
                style: TextStyle(
                  fontSize: 11,
                  color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                ),
              ),
            ),
          if (visiblePending.isNotEmpty) ...[
            const Divider(height: 18),
            Text(
              'Pending Invitations (${pendingInvitations.length})',
              style: AppTypography.labelSmall(isDark).copyWith(
                fontWeight: FontWeight.w700,
                color: AppColors.warningAmber,
              ),
            ),
            const SizedBox(height: 6),
            ...visiblePending.map(
              (inv) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: AppColors.warningAmber.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.mail_outline_rounded,
                        size: 16,
                        color: AppColors.warningAmber,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        inv.email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySmall(isDark).copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.warningAmber.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'Pending',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: AppColors.warningAmber,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (group.simplifyDebts && simplifiedDebts.isNotEmpty) ...[
            const Divider(height: 18),
            Row(
              children: [
                Icon(Icons.auto_graph_rounded, size: 15, color: accent),
                const SizedBox(width: 6),
                Text(
                  'Debt Simplification Active',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ...simplifiedDebts.take(3).map(
              (transfer) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: InkWell(
                  onTap: onSettleSimplifiedTransfer != null
                      ? () => onSettleSimplifiedTransfer!(transfer)
                      : null,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${transfer.debtorName} pays ${transfer.creditorName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.bodySmall(isDark).copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          AmountDisplay.format(transfer.amount, transfer.currency),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      ],
                    ),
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
