import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/models/group_invitation_model.dart';
import '../../../core/models/group_model.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/avatars/group_avatar.dart';
import '../../../core/widgets/feedback/app_snackbar.dart';
import '../../../core/widgets/financial/amount_display.dart';
import 'group_dashboard_widgets.dart';

/// Displays Group Settings & management options with role-based permissions.
Future<void> showGroupSettingsSheet({
  required BuildContext context,
  required GroupModel group,
  required String? callerRole,
  required int memberCount,
  required double totalExpenses,
  required int expenseCount,
  bool totalIsPartial = false,
  bool hasUnconvertedCurrencies = false,
  bool isSummaryLoading = false,
  required List<GroupInvitationModel> pendingInvitations,
  required VoidCallback onEditGroup,
  required VoidCallback onInviteMembers,
  required VoidCallback onOpenSplitPresets,
  VoidCallback? onImportCsv,
  required VoidCallback onLeaveGroup,
  required VoidCallback onDeleteGroup,
}) {
  final canManageGroup = callerRole == 'OWNER' || callerRole == 'ADMIN';
  final roleLabel = (callerRole ?? 'MEMBER').toUpperCase();

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: AppRadius.roundedTopSheet,
    ),
    builder: (ctx) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final accent = AppColors.accent(isDark);

      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  GroupAvatar.fromGroup(group, size: 46),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Group Settings',
                          style: AppTypography.titleLarge(isDark),
                        ),
                        Text(
                          '${group.name} • Your role: $roleLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall(isDark),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkCardSubtle
                      : AppColors.lightCardSubtle,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${readableGroupCategory(group.groupType)} • ${group.currency}',
                            style: AppTypography.bodySmall(isDark)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            group.createdAt != null
                                ? 'Created ${formatCreatedDate(group.createdAt)}'
                                : 'Shared group',
                            style: AppTypography.labelSmall(isDark).copyWith(
                              color: isDark
                                  ? AppColors.darkTextMuted
                                  : AppColors.lightTextMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      onTap: () {
                        Clipboard.setData(
                          ClipboardData(text: group.inviteCode),
                        );
                        HapticFeedback.lightImpact();
                        AppSnackbar.showSuccess(
                          context,
                          'Invite code ${group.inviteCode} copied!',
                        );
                      },
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: isDark ? 0.16 : 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 13, color: accent),
                            const SizedBox(width: 5),
                            Text(
                              'Code: ${group.inviteCode}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.3,
                                color: accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Authoritative Group-Scoped Total Spend Summary inside Group Settings
              Container(
                key: const Key('group_settings_total_spend_card'),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: AppColors.cardBg(isDark),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.borderCol(isDark)),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.accentSubtle(isDark),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.receipt_long_rounded,
                        size: 18,
                        color: accent,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Total Group Spend',
                            style: AppTypography.labelSmall(isDark).copyWith(
                              color: AppColors.textSecondaryCol(isDark),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            isSummaryLoading
                                ? 'Updating...'
                                : (hasUnconvertedCurrencies
                                      ? '$expenseCount ${expenseCount == 1 ? 'expense' : 'expenses'} • ${group.currency} equivalent partial'
                                      : '$expenseCount ${expenseCount == 1 ? 'expense' : 'expenses'} in ${group.name}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textMutedCol(isDark),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      isSummaryLoading
                          ? '—'
                          : '${AmountDisplay.format(totalExpenses, group.currency)}${totalIsPartial ? '+' : ''}',
                      style: AppTypography.titleMedium(isDark).copyWith(
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: AppColors.textPrimaryCol(isDark),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              const Divider(height: 1),
              const SizedBox(height: 8),

              if (canManageGroup) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.edit_outlined, color: accent),
                  title: const Text(
                    'Edit Group Details & Appearance',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Name, ${readableGroupCategory(group.groupType)}, icon, theme colour, debt simplification',
                    style: const TextStyle(fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    onEditGroup();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.link_rounded, color: accent),
                  title: const Text(
                    'Manage Invitations',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    pendingInvitations.isEmpty
                        ? 'Share invite code ${group.inviteCode} or invite via email'
                        : '${pendingInvitations.length} pending invitation(s)',
                    style: const TextStyle(fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    onInviteMembers();
                  },
                ),
                if (onImportCsv != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.upload_file_rounded, color: accent),
                    title: const Text(
                      'Import Splitwise CSV',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Import historical expenses, payments & balances',
                      style: TextStyle(fontSize: 12),
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      onImportCsv();
                    },
                  ),
              ] else ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.darkCardSubtle
                        : AppColors.lightCardSubtle,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'Only group owners or admins can edit group name, theme, invitations, or archive this group.',
                    style: AppTypography.bodySmall(isDark),
                  ),
                ),
              ],

              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.tune_rounded,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.secondaryEvergreen,
                ),
                title: const Text(
                  'Saved Split Presets (Pro)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Configure default group split templates',
                  style: TextStyle(fontSize: 12),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onOpenSplitPresets();
                },
              ),

              const Divider(height: 16),

              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.exit_to_app_rounded,
                  color: AppColors.warningCol(isDark),
                ),
                title: Text(
                  'Leave Group',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.warningCol(isDark),
                  ),
                ),
                subtitle: const Text(
                  'Remove yourself from this group',
                  style: TextStyle(fontSize: 12),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onLeaveGroup();
                },
              ),

              if (canManageGroup)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.negative(isDark),
                  ),
                  title: Text(
                    'Archive / Delete Group',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.negative(isDark),
                    ),
                  ),
                  subtitle: const Text(
                    'Archive group for all members (owner/admin only)',
                    style: TextStyle(fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    onDeleteGroup();
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}
