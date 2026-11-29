import 'package:flutter/material.dart';

import '../../../core/models/group_invitation_model.dart';
import '../../../core/models/group_model.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/avatars/group_avatar.dart';
import 'group_dashboard_widgets.dart';

/// Displays Group Settings & management options with role-based permissions.
Future<void> showGroupSettingsSheet({
  required BuildContext context,
  required GroupModel group,
  required String? callerRole,
  required int memberCount,
  required List<GroupInvitationModel> pendingInvitations,
  required VoidCallback onEditGroup,
  required VoidCallback onViewMembers,
  required VoidCallback onInviteMembers,
  required VoidCallback onOpenSplitPresets,
  required VoidCallback onLeaveGroup,
  required VoidCallback onDeleteGroup,
}) {
  final canManageGroup = callerRole == 'OWNER' || callerRole == 'ADMIN';
  final roleLabel = (callerRole ?? 'MEMBER').toUpperCase();

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: AppRadius.roundedTopSheet),
    builder: (ctx) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;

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
                leading: Icon(Icons.group_outlined, color: accent),
                title: const Text(
                  'View All Members',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '$memberCount active ${memberCount == 1 ? 'member' : 'members'}',
                  style: const TextStyle(fontSize: 12),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onViewMembers();
                },
              ),

              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.tune_rounded,
                  color: AppColors.secondaryEvergreen,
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
                leading: const Icon(
                  Icons.exit_to_app_rounded,
                  color: AppColors.warningAmber,
                ),
                title: const Text(
                  'Leave Group',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.warningAmber,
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
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.negativeRed,
                  ),
                  title: const Text(
                    'Archive / Delete Group',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.negativeRed,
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
