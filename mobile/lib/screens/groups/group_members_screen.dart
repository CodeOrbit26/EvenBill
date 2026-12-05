import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/models/group_model.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/financial/debt_indicator_badge.dart';
import 'widgets/group_dashboard_widgets.dart';

/// Dedicated full-screen member directory & invitation manager for a group.
class GroupMembersScreen extends StatefulWidget {
  final GroupModel group;
  final List<GroupMemberModel> initialMembers;
  final List<NetBalanceModel> initialNetBalances;
  final List<GroupDebtEdge> effectiveDebts;
  final List<GroupInvitationModel> initialPendingInvitations;
  final String? currentUserId;
  final bool canManageGroup;
  final VoidCallback? onAddMember;
  final VoidCallback? onInviteMembers;
  final void Function(GroupMemberModel member, double relativeNet)?
  onSettleMember;
  final VoidCallback? onLeaveGroup;
  final Future<void> Function()? onMembersChanged;

  const GroupMembersScreen({
    super.key,
    required this.group,
    required this.initialMembers,
    required this.initialNetBalances,
    required this.effectiveDebts,
    required this.initialPendingInvitations,
    required this.currentUserId,
    required this.canManageGroup,
    this.onAddMember,
    this.onInviteMembers,
    this.onSettleMember,
    this.onLeaveGroup,
    this.onMembersChanged,
  });

  @override
  State<GroupMembersScreen> createState() => _GroupMembersScreenState();
}

class _GroupMembersScreenState extends State<GroupMembersScreen> {
  late GroupModel _group;
  late List<GroupMemberModel> _members;
  late List<NetBalanceModel> _netBalances;
  late List<GroupInvitationModel> _pendingInvitations;
  bool _isRefreshing = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _group = widget.group;
    _members = List<GroupMemberModel>.from(widget.initialMembers);
    _netBalances = List<NetBalanceModel>.from(widget.initialNetBalances);
    _pendingInvitations = List<GroupInvitationModel>.from(
      widget.initialPendingInvitations,
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _isRefreshing = true;
      _errorMessage = null;
    });
    try {
      final detail = await Injection.groupRepository
          .getGroupDetails(_group.id)
          .timeout(const Duration(seconds: 20));
      List<GroupInvitationModel> invs = _pendingInvitations;
      if (widget.canManageGroup) {
        try {
          invs = await Injection.groupRepository
              .listInvitations(_group.id)
              .timeout(const Duration(seconds: 15));
          invs = invs.where((i) => i.isPending).toList();
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _group = detail.group;
        _members = detail.members;
        _netBalances = detail.netBalances;
        _pendingInvitations = invs;
        _isRefreshing = false;
      });
      await widget.onMembersChanged?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isRefreshing = false;
        if (_members.isEmpty) {
          _errorMessage = e.toString();
        }
      });
    }
  }

  Future<void> _removeMember(GroupMemberModel member) async {
    try {
      await Injection.groupRepository.removeGroupMember(
        groupId: _group.id,
        userId: member.userId,
      );
      Injection.dataCache.invalidateAfterMutation();
      if (!mounted) return;
      AppSnackbar.showSuccess(
        context,
        'Removed ${member.fullName} from group.',
      );
      await _refresh();
    } catch (e) {
      if (mounted) {
        final msg = e is ApiException
            ? e.message
            : 'Failed to remove member: $e';
        AppSnackbar.showError(context, msg);
      }
    }
  }

  Future<void> _confirmTransferOwnership(GroupMemberModel member) async {
    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.admin_panel_settings_outlined,
      title: 'Transfer Group Ownership?',
      message:
          'Make ${member.fullName} the Owner of "${_group.name}"? You will become an Admin and will then be able to leave the group once balances are settled.',
      confirmLabel: 'Transfer',
    );
    if (!confirmed || !mounted) return;
    try {
      await Injection.groupRepository.transferGroupOwnership(
        groupId: _group.id,
        newOwnerUserId: member.userId,
        demoteCurrentOwnerTo: 'ADMIN',
      );
      Injection.dataCache.invalidateAfterMutation();
      if (!mounted) return;
      AppSnackbar.showSuccess(
        context,
        'Ownership transferred to ${member.fullName}.',
      );
      await _refresh();
    } catch (e) {
      if (mounted) {
        final msg = e is ApiException
            ? e.message
            : 'Failed to transfer ownership: $e';
        AppSnackbar.showError(context, msg);
      }
    }
  }

  Future<void> _revokeInvitation(GroupInvitationModel inv) async {
    try {
      await Injection.groupRepository.revokeInvitation(inv.id);
      Injection.dataCache.invalidateAfterMutation();
      if (!mounted) return;
      setState(() {
        _pendingInvitations.removeWhere((item) => item.id == inv.id);
      });
      AppSnackbar.showInfo(context, 'Revoked invite for ${inv.email}');
      await widget.onMembersChanged?.call();
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Failed to revoke invite: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final positiveColor = AppColors.positive(isDark);
    final negativeColor = AppColors.negative(isDark);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Members (${_members.length})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              _group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodySmall(isDark).copyWith(fontSize: 11.5),
            ),
          ],
        ),
        actions: [
          if (widget.canManageGroup && widget.onAddMember != null)
            IconButton(
              icon: const Icon(Icons.person_add_alt_1_outlined),
              tooltip: 'Add Member',
              onPressed: () {
                Navigator.of(context).pop();
                widget.onAddMember!();
              },
            ),
          if (widget.canManageGroup && widget.onInviteMembers != null)
            IconButton(
              icon: const Icon(Icons.link_rounded),
              tooltip: 'Invite Members',
              onPressed: () {
                Navigator.of(context).pop();
                widget.onInviteMembers!();
              },
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: accent,
        child: _errorMessage != null && _members.isEmpty
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                children: [
                  ErrorStateView(
                    title: 'Unable to Load Members',
                    message: _errorMessage!,
                    onRetry: _refresh,
                  ),
                ],
              )
            : _members.isEmpty
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                children: const [
                  EmptyStateView(
                    icon: Icons.group_outlined,
                    title: 'No Active Members',
                    description:
                        'Invite friends or add members to start splitting.',
                  ),
                ],
              )
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  16,
                  12,
                  16,
                  MediaQuery.paddingOf(context).bottom + 24,
                ),
                children: [
                  if (_isRefreshing)
                    const Padding(
                      padding: EdgeInsets.only(bottom: AppSpacing.sm),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                  ..._members.map((m) {
                    final callerIsOwner =
                        widget.currentUserId != null &&
                        _members.any(
                          (item) =>
                              item.userId == widget.currentUserId &&
                              item.role.toUpperCase() == 'OWNER',
                        );
                    final isMe =
                        widget.currentUserId != null &&
                        m.userId == widget.currentUserId;
                    final netBal = _netBalances.firstWhere(
                      (nb) => nb.userId == m.userId,
                      orElse: () => NetBalanceModel(
                        userId: m.userId,
                        fullName: m.fullName,
                        netBalance: 0.0,
                        currency: _group.currency,
                      ),
                    );
                    double memberOwesMe = 0.0;
                    double iOweMember = 0.0;
                    for (final d in widget.effectiveDebts) {
                      if (d.debtorId == m.userId &&
                          d.creditorId == widget.currentUserId) {
                        memberOwesMe += d.amount;
                      } else if (d.debtorId == widget.currentUserId &&
                          d.creditorId == m.userId) {
                        iOweMember += d.amount;
                      }
                    }
                    final relativeNet = isMe
                        ? netBal.netBalance
                        : (memberOwesMe - iOweMember);
                    final isSettled = relativeNet.abs() < 0.01;
                    final displayContact = sanitizeMemberContact(m.email);
                    final canRemove =
                        widget.currentUserId != null &&
                        (widget.canManageGroup || isMe) &&
                        m.role != 'OWNER';

                    final String relativeLabel;
                    if (isMe) {
                      relativeLabel = isSettled
                          ? 'Settled overall'
                          : (relativeNet > 0
                                ? 'Overall +${AmountDisplay.format(relativeNet, _group.currency)}'
                                : 'Overall -${AmountDisplay.format(-relativeNet, _group.currency)}');
                    } else if (isSettled) {
                      relativeLabel = 'Settled';
                    } else if (relativeNet > 0) {
                      relativeLabel =
                          'Owes you ${AmountDisplay.format(relativeNet, _group.currency)}';
                    } else {
                      relativeLabel =
                          'You owe ${AmountDisplay.format(-relativeNet, _group.currency)}';
                    }

                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            UserAvatar(
                              name: m.fullName,
                              imageUrl: m.avatarUrl,
                              size: 40,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          isMe
                                              ? '${m.fullName} (You)'
                                              : m.fullName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 14.5,
                                          ),
                                        ),
                                      ),
                                      if (m.role.isNotEmpty) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? AppColors.darkElevated
                                                : accent.withValues(alpha: 0.1),
                                            borderRadius: BorderRadius.circular(
                                              5,
                                            ),
                                          ),
                                          child: Text(
                                            m.role,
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
                                  const SizedBox(height: 2),
                                  Text(
                                    displayContact,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textMutedCol(isDark),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    relativeLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: isSettled
                                          ? FontWeight.w500
                                          : FontWeight.w700,
                                      color: isSettled
                                          ? AppColors.textMutedCol(isDark)
                                          : (relativeNet > 0
                                                ? positiveColor
                                                : negativeColor),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (!isMe &&
                                !isSettled &&
                                widget.onSettleMember != null)
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: accent,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onSettleMember!(m, relativeNet);
                                },
                                child: const Text(
                                  'Settle',
                                  style: TextStyle(fontSize: 11.5),
                                ),
                              )
                            else
                              DebtIndicatorBadge(
                                netAmount: netBal.netBalance,
                                currency: netBal.currency,
                              ),
                            if (callerIsOwner && !isMe)
                              IconButton(
                                key: Key('transfer_owner_${m.userId}'),
                                icon: const Icon(
                                  Icons.admin_panel_settings_outlined,
                                  size: 18,
                                ),
                                tooltip: 'Make Owner',
                                onPressed: () => _confirmTransferOwnership(m),
                              ),
                            if (canRemove)
                              IconButton(
                                icon: const Icon(
                                  Icons.person_remove_outlined,
                                  size: 18,
                                ),
                                tooltip: isMe ? 'Leave Group' : 'Remove Member',
                                onPressed: () {
                                  if (isMe && widget.onLeaveGroup != null) {
                                    Navigator.of(context).pop();
                                    widget.onLeaveGroup!();
                                    return;
                                  }
                                  _removeMember(m);
                                },
                              ),
                          ],
                        ),
                      ),
                    );
                  }),
                  if (_pendingInvitations.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Pending Email Invitations (${_pendingInvitations.length})',
                      style: AppTypography.labelLarge(isDark),
                    ),
                    const SizedBox(height: 6),
                    ..._pendingInvitations.map(
                      (inv) => Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: const CircleAvatar(
                            child: Icon(Icons.mail_outline_rounded, size: 18),
                          ),
                          title: Text(
                            inv.email,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                          subtitle: const Text(
                            'Awaiting sign-up / verification to auto-join',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: widget.canManageGroup
                              ? TextButton(
                                  onPressed: () => _revokeInvitation(inv),
                                  child: Text(
                                    'Revoke',
                                    style: TextStyle(color: negativeColor),
                                  ),
                                )
                              : null,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}
