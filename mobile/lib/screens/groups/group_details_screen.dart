import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/avatars/group_avatar.dart';
import '../../core/widgets/financial/debt_indicator_badge.dart';
import '../../core/widgets/financial/expense_row.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/inputs/app_text_field.dart';
import '../../core/di/injection.dart';
import '../../core/models/group_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/network/api_client.dart';
import '../../core/utils/identity_utils.dart';
import '../expenses/split_preset_picker_modal.dart';
import 'group_appearance_picker.dart';

class GroupDetailsScreen extends StatefulWidget {
  final GroupModel group;
  final VoidCallback onAddExpense;
  final Function(ExpenseModel) onExpenseTap;
  final Function(String debtorId, String debtorName, String creditorId, String creditorName, double amount, String currency)? onSettleDebt;
  final VoidCallback onBack;

  const GroupDetailsScreen({
    super.key,
    required this.group,
    required this.onAddExpense,
    required this.onExpenseTap,
    this.onSettleDebt,
    required this.onBack,
  });

  @override
  State<GroupDetailsScreen> createState() => _GroupDetailsScreenState();
}

class _GroupDetailsScreenState extends State<GroupDetailsScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _isLoading = true;
  bool _isRefreshing = false;
  String? _errorMessage;
  String? _currentUserId;
  GroupDetailModel? _groupDetail;
  List<ExpenseModel> _expenses = [];
  List<GroupInvitationModel> _pendingInvitations = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final hasData = _groupDetail != null;
    setState(() {
      if (hasData) {
        _isRefreshing = true;
      } else {
        _isLoading = true;
        _errorMessage = null;
      }
    });

    const timeout = Duration(seconds: 22);
    try {
      final userFuture = resolveAuthenticatedUser().timeout(timeout);
      final detailFuture =
          Injection.groupRepository.getGroupDetails(widget.group.id).timeout(timeout);
      final expensesFuture =
          Injection.expenseRepository.listGroupExpenses(widget.group.id).timeout(timeout);
      final invitesFuture = Injection.groupRepository
          .listInvitations(widget.group.id)
          .timeout(timeout)
          .catchError((_) => <GroupInvitationModel>[]);

      final results = await Future.wait([detailFuture, expensesFuture, invitesFuture]);
      final currentUser = await userFuture;
      if (mounted) {
        final invites = (results[2] as List<GroupInvitationModel>)
            .where((i) => i.status == 'PENDING')
            .toList();
        setState(() {
          _currentUserId = currentUser?.id;
          _groupDetail = results[0] as GroupDetailModel;
          _expenses = results[1] as List<ExpenseModel>;
          _pendingInvitations = invites;
          _isLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
          if (!hasData) {
            _errorMessage = e.toString();
          }
        });
      }
    }
  }

  void _showAddMemberSheet(BuildContext context) {
    final emailController = TextEditingController();
    final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    bool isResolving = false;
    bool isAdding = false;
    GroupMemberResolveResult? resolvedPreview;
    GroupMemberAddResult? resultState;
    String? inlineError;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.roundedTopSheet),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
          final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
          final hasPreview = resolvedPreview != null;
          final canConfirm = resolvedPreview != null && !resolvedPreview!.isAlreadyMember;

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 24,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 24,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Add Member to ${_groupDetail?.group.name ?? widget.group.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.titleLarge(isDark),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  Text(
                    'Enter their email address. EvenBill looks up verified account holders automatically using their real profile name.',
                    style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 12),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    key: const Key('add_member_email_field'),
                    label: 'Member Email',
                    hintText: 'friend@example.com',
                    controller: emailController,
                    prefixIcon: Icons.alternate_email_rounded,
                    keyboardType: TextInputType.emailAddress,
                    onChanged: (_) {
                      if (resolvedPreview != null || resultState != null || inlineError != null) {
                        setSheetState(() {
                          resolvedPreview = null;
                          resultState = null;
                          inlineError = null;
                        });
                      }
                    },
                  ),
                  if (inlineError != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      inlineError!,
                      style: const TextStyle(
                        color: AppColors.negativeRed,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (resolvedPreview != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Container(
                      key: const Key('add_member_resolve_preview'),
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: (resolvedPreview!.isRegistered
                                ? AppColors.positiveGreen
                                : (resolvedPreview!.isAlreadyMember
                                    ? AppColors.infoBlue
                                    : AppColors.warningAmber))
                            .withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: (resolvedPreview!.isRegistered
                                  ? AppColors.positiveGreen
                                  : (resolvedPreview!.isAlreadyMember
                                      ? AppColors.infoBlue
                                      : AppColors.warningAmber))
                              .withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (resolvedPreview!.isRegistered && resolvedPreview!.fullName != null)
                            UserAvatar(name: resolvedPreview!.fullName!, size: 38)
                          else
                            Icon(
                              resolvedPreview!.isAlreadyMember
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.mark_email_unread_outlined,
                              color: resolvedPreview!.isAlreadyMember
                                  ? AppColors.infoBlue
                                  : AppColors.warningAmber,
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  resolvedPreview!.isRegistered
                                      ? (resolvedPreview!.fullName ?? resolvedPreview!.email)
                                      : (resolvedPreview!.isAlreadyMember
                                          ? '${resolvedPreview!.fullName ?? resolvedPreview!.email} (Already in group)'
                                          : resolvedPreview!.email),
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  resolvedPreview!.message,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (resultState != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: (resultState!.isAdded ? AppColors.positiveGreen : Colors.orange)
                            .withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: (resultState!.isAdded ? AppColors.positiveGreen : Colors.orange)
                              .withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            resultState!.isAdded
                                ? Icons.verified_user_rounded
                                : Icons.hourglass_top_rounded,
                            size: 18,
                            color: resultState!.isAdded ? AppColors.positiveGreen : Colors.orange,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  resultState!.isAdded
                                      ? 'Added ${resultState!.fullName}'
                                      : 'Invitation Sent',
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  resultState!.isAdded
                                      ? '${resultState!.fullName} (${resultState!.email}) has been added to ${widget.group.name}.'
                                      : 'Pending invitation sent to ${resultState!.email}. They will appear with their profile name once registered.',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  if (!hasPreview || !canConfirm)
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        key: const Key('lookup_member_email_button'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: isDark ? AppColors.darkBackground : Colors.white,
                        ),
                        icon: isResolving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.search_rounded, size: 18),
                        label: Text(
                          isResolving ? 'Looking up account...' : 'Find Account Holder',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        onPressed: isResolving
                            ? null
                            : () async {
                                final rawEmail = emailController.text.trim().toLowerCase();
                                if (!emailRegex.hasMatch(rawEmail)) {
                                  setSheetState(() {
                                    inlineError = 'Please enter a valid email address';
                                    resolvedPreview = null;
                                  });
                                  return;
                                }
                                setSheetState(() {
                                  isResolving = true;
                                  inlineError = null;
                                  resultState = null;
                                });
                                try {
                                  final lookup = await Injection.groupRepository.resolveGroupMember(
                                    groupId: widget.group.id,
                                    email: rawEmail,
                                  );
                                  if (sheetContext.mounted) {
                                    setSheetState(() {
                                      isResolving = false;
                                      resolvedPreview = lookup;
                                    });
                                  }
                                } catch (e) {
                                  if (sheetContext.mounted) {
                                    setSheetState(() {
                                      isResolving = false;
                                      inlineError = e.toString();
                                    });
                                  }
                                }
                              },
                      ),
                    )
                  else
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        key: const Key('confirm_add_member_button'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: isDark ? AppColors.darkBackground : Colors.white,
                        ),
                        icon: isAdding
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.person_add_rounded, size: 18),
                        label: Text(
                          isAdding
                              ? 'Confirming...'
                              : (resolvedPreview!.isRegistered
                                  ? 'Confirm & Add ${resolvedPreview!.fullName}'
                                  : 'Send Pending Invitation'),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        onPressed: isAdding
                            ? null
                            : () async {
                                final rawEmail = resolvedPreview!.email.trim().toLowerCase();
                                setSheetState(() {
                                  isAdding = true;
                                  inlineError = null;
                                });
                                try {
                                  final res = await Injection.groupRepository.addGroupMember(
                                    groupId: widget.group.id,
                                    email: rawEmail,
                                  );
                                  Injection.dataCache.invalidateAfterMutation();
                                  await _loadData();
                                  if (sheetContext.mounted) {
                                    setSheetState(() {
                                      isAdding = false;
                                      resultState = res;
                                      resolvedPreview = null;
                                      emailController.clear();
                                    });
                                  }
                                  if (mounted) {
                                    if (res.isAdded) {
                                      AppSnackbar.showSuccess(
                                        context,
                                        'Added ${res.fullName} (${res.email}) to ${widget.group.name}!',
                                      );
                                    } else {
                                      AppSnackbar.showInfo(
                                        context,
                                        'Invitation sent to ${res.email}.',
                                      );
                                    }
                                  }
                                } catch (e) {
                                  setSheetState(() => isAdding = false);
                                  if (e is ApiException && e.statusCode == 409) {
                                    Injection.dataCache.invalidateAfterMutation();
                                    await _loadData();
                                    if (sheetContext.mounted) {
                                      setSheetState(() {
                                        inlineError = 'This email is already an active member of this group.';
                                      });
                                    }
                                  } else if (sheetContext.mounted) {
                                    setSheetState(() => inlineError = e.toString());
                                  }
                                }
                              },
                      ),
                    ),
                  const SizedBox(height: AppSpacing.xs),
                  Center(
                    child: TextButton.icon(
                      icon: const Icon(Icons.link_rounded, size: 16),
                      label: const Text('Or share invite code / manage pending invites'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showInviteSheet(context);
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showInviteSheet(BuildContext context) {
    final emailController = TextEditingController();
    bool isInviting = false;
    List<GroupInvitationModel> invitations = [];
    bool loadingInvites = true;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.roundedTopSheet),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
          final inviteLink = 'https://evenbill.app/join/${widget.group.inviteCode}';

          if (loadingInvites) {
            Injection.groupRepository.listInvitations(widget.group.id).then((invs) {
              if (sheetContext.mounted) {
                setSheetState(() {
                  invitations = invs;
                  loadingInvites = false;
                });
              }
            }).catchError((_) {
              if (sheetContext.mounted) {
                setSheetState(() => loadingInvites = false);
              }
            });
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 24,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 24,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Invite to ${widget.group.name}', style: AppTypography.titleLarge(isDark)),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),

                  // Shareable Link Section
                  Card(
                    color: isDark ? AppColors.darkCard : AppColors.lightCardSubtle,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.link_rounded, color: isDark ? AppColors.mintAccent : AppColors.forestGreen),
                              const SizedBox(width: 8),
                              const Text('Shareable Group Invite Link', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            inviteLink,
                            style: const TextStyle(fontSize: 12, color: Colors.grey, fontFamily: 'monospace'),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                ),
                                icon: const Icon(Icons.copy_rounded, size: 16),
                                label: const Text('Copy Link', style: TextStyle(fontSize: 12)),
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: inviteLink));
                                  AppSnackbar.showSuccess(sheetContext, 'Shareable invite link copied to clipboard!');
                                },
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                ),
                                icon: const Icon(Icons.vpn_key_rounded, size: 16),
                                label: Text('Code: ${widget.group.inviteCode}', style: const TextStyle(fontSize: 12)),
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: widget.group.inviteCode));
                                  AppSnackbar.showSuccess(sheetContext, 'Invite code copied!');
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Send Direct Email Invite
                  Text('Or Send Email Invitation', style: AppTypography.labelLarge(isDark).copyWith(fontSize: 13)),
                  const SizedBox(height: AppSpacing.xs),
                  Row(
                    children: [
                      Expanded(
                        child: AppTextField(
                          label: 'Friend\'s Email',
                          hintText: 'alex@example.com',
                          controller: emailController,
                          prefixIcon: Icons.email_outlined,
                          keyboardType: TextInputType.emailAddress,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Padding(
                        padding: const EdgeInsets.only(top: 20),
                        child: ElevatedButton(
                          onPressed: isInviting
                              ? null
                              : () async {
                                  final email = emailController.text.trim();
                                  if (email.isEmpty || !email.contains('@')) {
                                    AppSnackbar.showError(sheetContext, 'Please enter a valid email address');
                                    return;
                                  }

                                  setSheetState(() => isInviting = true);
                                  try {
                                    final inv = await Injection.groupRepository.createInvitation(
                                      groupId: widget.group.id,
                                      email: email,
                                    );
                                    emailController.clear();
                                    setSheetState(() {
                                      invitations.insert(0, inv);
                                      isInviting = false;
                                    });
                                    if (sheetContext.mounted) {
                                      AppSnackbar.showSuccess(sheetContext, 'Invitation sent to $email!');
                                    }
                                  } catch (e) {
                                    setSheetState(() => isInviting = false);
                                    if (sheetContext.mounted) {
                                      AppSnackbar.showError(sheetContext, 'Failed to send invite: $e');
                                    }
                                  }
                                },
                          child: isInviting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : const Text('Send'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),

                  // Active / Pending Invitations List
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Sent Invitations (${invitations.length})', style: AppTypography.labelLarge(isDark)),
                      if (loadingInvites)
                        const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),

                  if (!loadingInvites && invitations.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12.0),
                      child: Text('No invitations pending.', style: TextStyle(color: Colors.grey, fontSize: 12)),
                    )
                  else
                    ...invitations.map((inv) {
                      Color statusColor = Colors.orange;
                      if (inv.isAccepted) statusColor = AppColors.positiveGreen;
                      if (inv.isExpired) statusColor = Colors.grey;
                      if (inv.isRevoked) statusColor = AppColors.negativeRed;

                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          inv.isAccepted
                              ? Icons.check_circle_rounded
                              : (inv.isExpired || inv.isRevoked ? Icons.cancel_outlined : Icons.hourglass_top_rounded),
                          color: statusColor,
                          size: 20,
                        ),
                        title: Text(inv.email, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                        subtitle: Text(
                          'Status: ${inv.status} • Expires: ${inv.expiresAt.toIso8601String().substring(0, 10)}',
                          style: const TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                        trailing: inv.isPending
                            ? TextButton(
                                style: TextButton.styleFrom(foregroundColor: AppColors.negativeRed),
                                onPressed: () {
                                  _confirmRevokeInvitation(sheetContext, inv, () {
                                    setSheetState(() {
                                      final idx = invitations.indexWhere((i) => i.id == inv.id);
                                      if (idx >= 0) {
                                        invitations[idx] = inv.copyWith(status: 'REVOKED');
                                      }
                                    });
                                  });
                                },
                                child: const Text('Revoke', style: TextStyle(fontSize: 11)),
                              )
                            : null,
                      );
                    }),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _confirmRevokeInvitation(BuildContext context, GroupInvitationModel inv, VoidCallback onSuccess) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke Invitation?'),
        content: Text('Are you sure you want to cancel the invitation for ${inv.email}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Back')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.negativeRed),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await Injection.groupRepository.revokeInvitation(inv.id);
                AppSnackbar.showSuccess(context, 'Invitation for ${inv.email} revoked.');
                onSuccess();
              } catch (e) {
                AppSnackbar.showError(context, 'Failed to revoke: $e');
              }
            },
            child: const Text('Revoke', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _showGroupOptions(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.roundedTopSheet),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit Group Details'),
              onTap: () {
                Navigator.pop(ctx);
                _showEditGroupDialog(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.tune_rounded, color: AppColors.secondaryEvergreen),
              title: const Text('Saved Split Presets (Pro)'),
              subtitle: const Text('Configure default group split templates'),
              onTap: () {
                Navigator.pop(ctx);
                _showSplitPresetsSheet(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: AppColors.negativeRed),
              title: const Text('Archive / Delete Group', style: TextStyle(color: AppColors.negativeRed)),
              onTap: () {
                Navigator.pop(ctx);
                _confirmDeleteGroup(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showSplitPresetsSheet(BuildContext context) {
    final membersList = (_groupDetail?.members ?? []).map((m) {
      return {'id': m.userId, 'name': m.fullName};
    }).toList();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SplitPresetPickerModal(
        groupId: widget.group.id,
        members: membersList,
        onTemplateSelected: (tmpl) {
          AppSnackbar.showSuccess(context, 'Selected preset "${tmpl.name}" as default.');
        },
      ),
    );
  }

  void _showEditGroupDialog(BuildContext context) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final nameController = TextEditingController(text: activeGroup.name);
    String selectedType = activeGroup.groupType.toUpperCase();
    bool simplifyDebts = activeGroup.simplifyDebts;
    String? selectedIconKey = activeGroup.iconKey;
    String? selectedAccentColor = activeGroup.accentColor;
    bool isSaving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.roundedTopSheet),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final isDark = Theme.of(sheetCtx).brightness == Brightness.dark;
          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 24,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Customize Group', style: AppTypography.titleLarge(isDark)),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppTextField(
                    label: 'Group Name',
                    controller: nameController,
                    prefixIcon: Icons.group_outlined,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text('Category', style: AppTypography.labelLarge(isDark)),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: ['TRIP', 'HOME', 'FOOD', 'SHOPPING', 'WORK', 'FRIENDS', 'COUPLE', 'OTHER']
                        .map((type) {
                      final isSelected = selectedType == type;
                      return ChoiceChip(
                        label: Text(type),
                        selected: isSelected,
                        onSelected: (val) {
                          if (val) setSheetState(() => selectedType = type);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  ListenableBuilder(
                    listenable: nameController,
                    builder: (_, _) => GroupAppearancePicker(
                      previewName: nameController.text,
                      groupType: selectedType,
                      groupId: activeGroup.id,
                      selectedIconKey: selectedIconKey,
                      selectedAccentColor: selectedAccentColor,
                      onIconChanged: (val) => setSheetState(() => selectedIconKey = val),
                      onAccentChanged: (val) => setSheetState(() => selectedAccentColor = val),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Simplify Debts', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    value: simplifyDebts,
                    onChanged: (val) => setSheetState(() => simplifyDebts = val),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      onPressed: isSaving
                          ? null
                          : () async {
                              final name = nameController.text.trim();
                              if (name.isEmpty) {
                                AppSnackbar.showError(ctx, 'Please enter a group name');
                                return;
                              }
                              setSheetState(() => isSaving = true);
                              try {
                                await Injection.groupRepository.updateGroup(
                                  groupId: activeGroup.id,
                                  name: name,
                                  groupType: selectedType,
                                  simplifyDebts: simplifyDebts,
                                  iconKey: selectedIconKey,
                                  accentColor: selectedAccentColor,
                                  clearCustomization: selectedIconKey == null && selectedAccentColor == null,
                                );
                                Injection.dataCache.invalidateAfterMutation();
                                if (ctx.mounted) Navigator.pop(ctx);
                                if (mounted) {
                                  AppSnackbar.showSuccess(context, 'Group updated!');
                                  _loadData();
                                }
                              } catch (e) {
                                setSheetState(() => isSaving = false);
                                if (ctx.mounted) {
                                  AppSnackbar.showError(ctx, 'Failed to update: $e');
                                }
                              }
                            },
                      child: Text(isSaving ? 'Saving...' : 'Save Changes'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _confirmDeleteGroup(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Group?'),
        content: Text('Are you sure you want to archive "${widget.group.name}"? This action cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.negativeRed),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await Injection.groupRepository.deleteGroup(widget.group.id);
                Injection.dataCache.onGroupDeleted(widget.group.id);
                if (context.mounted) {
                  AppSnackbar.showSuccess(context, 'Group "${widget.group.name}" archived.');
                  widget.onBack();
                }
              } catch (e) {
                AppSnackbar.showError(context, 'Failed to delete group: $e');
              }
            },
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeGroup = _groupDetail?.group ?? widget.group;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
        title: Text(
          activeGroup.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.person_add_alt_1_outlined),
            tooltip: 'Add Member',
            onPressed: () => _showAddMemberSheet(context),
          ),
          IconButton(
            icon: const Icon(Icons.link_rounded),
            tooltip: 'Invite Members',
            onPressed: () => _showInviteSheet(context),
          ),
          IconButton(
            icon: const Icon(Icons.more_vert_rounded),
            onPressed: () => _showGroupOptions(context),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          labelColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
          unselectedLabelColor: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
          indicatorColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
          indicatorWeight: 3,
          tabs: const [
            Tab(text: 'Expenses'),
            Tab(text: 'Balances'),
            Tab(text: 'Members'),
          ],
        ),
      ),
      body: _isLoading && _groupDetail == null
          ? const GroupDetailsLoadingSkeleton()
          : _errorMessage != null && _groupDetail == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: ErrorStateView(
                      title: 'Error Loading Group',
                      message: _errorMessage!,
                      onRetry: _loadData,
                    ),
                  ),
                )
              : Column(
                  children: [
                    if (_isRefreshing)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: SyncingProgressStrip(label: 'Refreshing group...'),
                      ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabController,
                        children: [
                          _buildExpensesTab(isDark),
                          _buildBalancesTab(isDark),
                          _buildMembersTab(isDark),
                        ],
                      ),
                    ),
                  ],
                ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
        foregroundColor: isDark ? AppColors.darkBackground : Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add Expense', style: TextStyle(fontWeight: FontWeight.w700)),
        onPressed: widget.onAddExpense,
      ),
    );
  }

  Widget _buildExpensesTab(bool isDark) {
    return RefreshIndicator(
      onRefresh: _loadData,
      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
      child: ListView(
        padding: AppSpacing.screenPadding,
        children: [
          // Elevated Group Summary Card
          Container(
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: isDark ? AppColors.darkBorder : AppColors.lightBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    GroupAvatar.fromGroup(_groupDetail?.group ?? widget.group, size: 52),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _groupDetail?.group.name ?? widget.group.name,
                            style: AppTypography.titleLarge(isDark).copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _groupDetail?.group.type ?? widget.group.type,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '• Base ${(_groupDetail?.group ?? widget.group).currency}',
                                style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 12),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    DebtIndicatorBadge(
                      netAmount: (_groupDetail != null && _currentUserId != null)
                          ? (_groupDetail!.netBalances
                                  .where((nb) => nb.userId == _currentUserId)
                                  .firstOrNull
                                  ?.netBalance ??
                              (_groupDetail?.group ?? widget.group).netBalance)
                          : (_groupDetail?.group ?? widget.group).netBalance,
                      currency: (_groupDetail?.group ?? widget.group).currency,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    InkWell(
                      onTap: () {
                        final code = (_groupDetail?.group ?? widget.group).inviteCode;
                        Clipboard.setData(ClipboardData(text: code));
                        HapticFeedback.lightImpact();
                        AppSnackbar.showSuccess(context, 'Invite code $code copied!');
                      },
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 13, color: isDark ? AppColors.mintAccent : AppColors.forestGreen),
                            const SizedBox(width: 6),
                            Text(
                              'Code: ${(_groupDetail?.group ?? widget.group).inviteCode}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5,
                                color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: () => _showAddMemberSheet(context),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.person_add_rounded, size: 13, color: isDark ? AppColors.mintAccent : AppColors.forestGreen),
                            const SizedBox(width: 5),
                            Text(
                              '${_groupDetail?.members.length ?? widget.group.memberCount} members • + Add',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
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
          ),
          const SizedBox(height: AppSpacing.md),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Group Expenses (${_expenses.length})', style: AppTypography.labelLarge(isDark)),
              TextButton.icon(
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add', style: TextStyle(fontSize: 12)),
                onPressed: widget.onAddExpense,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),

          if (_expenses.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 36.0),
              child: EmptyStateView(
                icon: Icons.receipt_long_outlined,
                title: 'No Expenses Recorded',
                description: 'Start tracking shared bills for ${widget.group.name}.',
                buttonLabel: 'Add First Group Expense',
                onButtonPressed: widget.onAddExpense,
              ),
            )
          else
            ..._expenses.map(
              (exp) {
                final hasUid = _currentUserId != null && _currentUserId!.isNotEmpty;
                return ExpenseRow(
                  description: exp.description,
                  category: exp.category,
                  groupName: widget.group.name,
                  dateFormatted: exp.dateFormatted,
                  payerText: exp.paidBy,
                  netShare: hasUid ? exp.getUserNetShare(_currentUserId!) : exp.yourNetShare,
                  currency: exp.currency,
                  totalAmount: exp.totalAmount,
                  userPaidAmount: hasUid ? exp.getUserPaidAmount(_currentUserId!) : null,
                  userOwedAmount: hasUid ? exp.getUserOwedAmount(_currentUserId!) : null,
                  isUserInvolved: hasUid ? exp.isUserInvolved(_currentUserId!) : null,
                  onTap: () => widget.onExpenseTap(exp),
                );
              },
            ),
          const SizedBox(height: 70), // Spacing for FAB
        ],
      ),
    );
  }

  Widget _buildBalancesTab(bool isDark) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final simplified = _groupDetail?.simplifiedDebts ?? [];
    final bilateral = _groupDetail?.bilateralDebts ?? [];

    return RefreshIndicator(
      onRefresh: _loadData,
      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
      child: ListView(
        padding: AppSpacing.screenPadding,
        children: [
          Card(
            color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.12),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.auto_graph_rounded, color: isDark ? AppColors.mintAccent : AppColors.forestGreen),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          activeGroup.simplifyDebts ? 'Debt Simplification Active' : 'Standard Bilateral Debts',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                          ),
                        ),
                        Text(
                          activeGroup.simplifyDebts
                              ? 'Transactions minimized mathematically to resolve all debts with fewest cash transfers.'
                              : 'Pairwise individual member balances without graph netting.',
                          style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          Text(
            activeGroup.simplifyDebts
                ? 'Suggested Simplified Transfers (${simplified.length})'
                : 'Bilateral Debts (${bilateral.length})',
            style: AppTypography.labelLarge(isDark),
          ),
          const SizedBox(height: AppSpacing.xs),

          if (activeGroup.simplifyDebts) ...[
            if (simplified.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 36.0),
                child: Center(
                  child: Text('All group debts are completely settled!', style: TextStyle(color: Colors.grey)),
                ),
              )
            else
              ...simplified.map(
                (transfer) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        UserAvatar(name: transfer.debtorName, size: 36),
                        const SizedBox(width: 6),
                        const Icon(Icons.arrow_forward_rounded, size: 16, color: Colors.grey),
                        const SizedBox(width: 6),
                        UserAvatar(name: transfer.creditorName, size: 36),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${transfer.debtorName} pays ${transfer.creditorName}',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                              ),
                              AmountDisplay(
                                amount: transfer.amount,
                                currency: transfer.currency,
                              ),

                            ],
                          ),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          ),
                          onPressed: () {
                            if (widget.onSettleDebt != null) {
                              widget.onSettleDebt!(
                                transfer.debtorId,
                                transfer.debtorName,
                                transfer.creditorId,
                                transfer.creditorName,
                                transfer.amount,
                                transfer.currency,
                              );
                            }
                          },
                          child: const Text('Settle', style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ] else ...[
            if (bilateral.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 36.0),
                child: Center(
                  child: Text('No outstanding bilateral debts.', style: TextStyle(color: Colors.grey)),
                ),
              )
            else
              ...bilateral.map(
                (b) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: UserAvatar(name: b.debtorName, size: 36),
                    title: Text('${b.debtorName} owes ${b.creditorName}'),
                    trailing: AmountDisplay(amount: b.amount, currency: b.currency),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 70),
        ],
      ),
    );
  }

  Widget _buildMembersTab(bool isDark) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final members = _groupDetail?.members ?? [];
    final netBalances = _groupDetail?.netBalances ?? [];
    final callerRole = members
        .where((me) => me.userId == _currentUserId)
        .firstOrNull
        ?.role;
    final canManageInvites = callerRole == 'OWNER' || callerRole == 'ADMIN';

    return RefreshIndicator(
      onRefresh: _loadData,
      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
      child: ListView(
        padding: AppSpacing.screenPadding,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Group Members (${members.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge(isDark),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.link_rounded, size: 15),
                label: const Text('Invite', style: TextStyle(fontSize: 12)),
                onPressed: () => _showInviteSheet(context),
              ),
              const SizedBox(width: 6),
              InkWell(
                onTap: () => _showAddMemberSheet(context),
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.person_add_rounded,
                        size: 14,
                        color: isDark ? AppColors.darkBackground : Colors.white,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Add',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: isDark ? AppColors.darkBackground : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),

          ...members.map((m) {
            final netBal = netBalances.firstWhere(
              (nb) => nb.userId == m.userId,
              orElse: () => NetBalanceModel(userId: m.userId, fullName: m.fullName, netBalance: 0.0, currency: activeGroup.currency),
            );
            final displayContact = m.email.endsWith('@member.evenbill.local')
                ? 'Added directly'
                : m.email;
            final canRemove = _currentUserId != null &&
                (canManageInvites || m.userId == _currentUserId) &&
                m.role != 'OWNER';

            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: UserAvatar(name: m.fullName, imageUrl: m.avatarUrl),
                title: Text(m.fullName, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  '${m.role} • $displayContact',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DebtIndicatorBadge(
                      netAmount: netBal.netBalance,
                      currency: netBal.currency,
                    ),
                    if (canRemove)
                      IconButton(
                        icon: const Icon(Icons.person_remove_outlined, size: 18),
                        tooltip: m.userId == _currentUserId ? 'Leave Group' : 'Remove Member',
                        onPressed: () async {
                          try {
                            await Injection.groupRepository.removeGroupMember(
                              groupId: activeGroup.id,
                              userId: m.userId,
                            );
                            Injection.dataCache.invalidateAfterMutation();
                            if (!context.mounted) return;
                            if (m.userId == _currentUserId) {
                              AppSnackbar.showInfo(context, 'You left ${activeGroup.name}.');
                              widget.onBack();
                            } else {
                              AppSnackbar.showSuccess(context, 'Removed ${m.fullName} from group.');
                              await _loadData();
                            }
                          } catch (e) {
                            if (context.mounted) {
                              AppSnackbar.showError(context, 'Failed to update member: $e');
                            }
                          }
                        },
                      ),
                  ],
                ),
              ),
            );
          }),
          if (_pendingInvitations.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              'Pending Email Invitations (${_pendingInvitations.length})',
              style: AppTypography.labelLarge(isDark),
            ),
            const SizedBox(height: AppSpacing.xs),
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
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Awaiting sign-up / verification to auto-join',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  trailing: canManageInvites
                      ? TextButton(
                          onPressed: () async {
                            try {
                              await Injection.groupRepository.revokeInvitation(inv.id);
                              if (!context.mounted) return;
                              AppSnackbar.showInfo(context, 'Revoked invite for ${inv.email}');
                              await _loadData();
                            } catch (e) {
                              if (context.mounted) {
                                AppSnackbar.showError(context, 'Failed to revoke invite: $e');
                              }
                            }
                          },
                          child: const Text('Revoke', style: TextStyle(color: AppColors.negativeRed)),
                        )
                      : null,
                ),
              ),
            ),
          ],
          const SizedBox(height: 70),
        ],
      ),
    );
  }
}
