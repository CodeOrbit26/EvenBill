import 'package:flutter/material.dart';

import '../../constants/currency_constants.dart';
import '../../di/injection.dart';
import '../../models/group_invitation_model.dart';
import '../../models/group_model.dart';
import '../../network/api_client.dart';
import '../../services/deep_link_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';
import '../feedback/app_snackbar.dart';
import 'evenbill_bottom_sheet.dart';

class GroupInvitePreviewOutcome {
  final GroupModel? joinedOrExistingGroup;
  final bool openManualEntry;

  const GroupInvitePreviewOutcome({
    this.joinedOrExistingGroup,
    this.openManualEntry = false,
  });
}

Future<GroupInvitePreviewOutcome?> showGroupInvitePreviewSheet({
  required BuildContext context,
  required PendingGroupInvite invite,
}) {
  return showEvenBillBottomSheet<GroupInvitePreviewOutcome>(
    context: context,
    isDismissible: true,
    builder: (_) => _GroupInvitePreviewSheet(invite: invite),
  );
}

class _GroupInvitePreviewSheet extends StatefulWidget {
  final PendingGroupInvite invite;

  const _GroupInvitePreviewSheet({required this.invite});

  @override
  State<_GroupInvitePreviewSheet> createState() =>
      _GroupInvitePreviewSheetState();
}

class _GroupInvitePreviewSheetState extends State<_GroupInvitePreviewSheet> {
  bool _loading = true;
  bool _joining = false;
  GroupJoinPreviewModel? _preview;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final preview = await Injection.groupRepository
          .previewGroupJoin(
            widget.invite.inviteCode,
            inviteToken: widget.invite.inviteToken,
          )
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException
          ? e.message
          : 'Unable to load invitation details. You can also enter the code manually.';
      setState(() {
        _errorMessage = msg;
        _loading = false;
      });
    }
  }

  Future<void> _handlePrimaryAction() async {
    final preview = _preview;
    if (preview == null || _joining) return;

    if (preview.alreadyMember) {
      try {
        final detail = await Injection.groupRepository
            .getGroupDetails(preview.groupId)
            .timeout(const Duration(seconds: 15));
        if (!mounted) return;
        Navigator.of(
          context,
        ).pop(GroupInvitePreviewOutcome(joinedOrExistingGroup: detail.group));
        return;
      } catch (_) {
        if (!mounted) return;
        Navigator.of(context).pop(
          GroupInvitePreviewOutcome(
            joinedOrExistingGroup: GroupModel(
              id: preview.groupId,
              name: preview.groupName,
              groupType: preview.groupType,
              baseCurrency: preview.baseCurrency,
              inviteCode: preview.inviteCode,
              createdBy: '',
              memberCount: preview.memberCount,
            ),
          ),
        );
        return;
      }
    }

    if (!preview.canJoin) return;

    setState(() => _joining = true);
    try {
      final group = await Injection.groupRepository
          .joinGroupByCode(
            widget.invite.inviteCode,
            inviteToken: widget.invite.inviteToken,
            idempotent: true,
          )
          .timeout(const Duration(seconds: 20));
      Injection.dataCache.onGroupCreated(group);
      if (!mounted) return;
      Navigator.of(
        context,
      ).pop(GroupInvitePreviewOutcome(joinedOrExistingGroup: group));
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : 'Could not join group: $e';
      setState(() {
        _joining = false;
        _errorMessage = msg;
      });
      AppSnackbar.showError(context, msg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final preview = _preview;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: AppColors.accentSubtle(isDark),
                child: Icon(Icons.group_add_rounded, color: accent, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Group Invitation',
                      style: AppTypography.titleLarge(isDark),
                    ),
                    Text(
                      'Code: ${widget.invite.inviteCode}',
                      style: AppTypography.bodySmall(isDark).copyWith(
                        fontFamily: 'monospace',
                        color: AppColors.textMutedCol(isDark),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (preview != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : AppColors.lightCardSubtle,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.borderCol(isDark)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    preview.groupName,
                    style: AppTypography.titleLarge(
                      isDark,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${preview.groupType} • ${CurrencyConstants.symbolFor(preview.baseCurrency)} ${preview.baseCurrency} • ${preview.memberCount} member${preview.memberCount == 1 ? '' : 's'}',
                    style: AppTypography.bodySmall(isDark),
                  ),
                  if (preview.inviterName != null &&
                      preview.inviterName!.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Invited by ${preview.inviterName}',
                      style: AppTypography.bodySmall(
                        isDark,
                      ).copyWith(color: AppColors.textMutedCol(isDark)),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    preview.message,
                    style: AppTypography.bodySmall(isDark).copyWith(
                      color: preview.canJoin || preview.alreadyMember
                          ? AppColors.textPrimaryCol(isDark)
                          : AppColors.negative(isDark),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            if (preview.alreadyMember || preview.canJoin)
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  key: const Key('invite_preview_join_button'),
                  onPressed: _joining ? null : _handlePrimaryAction,
                  child: _joining
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          preview.alreadyMember ? 'Open Group' : 'Join Group',
                        ),
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(
                        context,
                      ).pop(const GroupInvitePreviewOutcome(openManualEntry: true)),
                      child: const Text('Enter Code Manually'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                  ),
                ],
              ),
          ] else ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.negative(isDark).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppColors.negative(isDark).withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                _errorMessage ?? 'Unable to open this invitation.',
                style: AppTypography.bodyMedium(isDark),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(
                      context,
                    ).pop(const GroupInvitePreviewOutcome(openManualEntry: true)),
                    child: const Text('Enter Code'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    onPressed: _loadPreview,
                    child: const Text('Retry'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
