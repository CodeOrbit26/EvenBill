import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/group_avatar.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/financial/expense_row.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/di/injection.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/group_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/utils/identity_utils.dart';

class FriendDetailsScreen extends StatefulWidget {
  final FriendModel friend;
  final VoidCallback onSettleUp;
  final Function(ExpenseModel) onExpenseTap;
  final ValueChanged<GroupModel>? onGroupTap;
  final List<GroupModel>? availableGroups;
  final VoidCallback onBack;

  const FriendDetailsScreen({
    super.key,
    required this.friend,
    required this.onSettleUp,
    required this.onExpenseTap,
    this.onGroupTap,
    this.availableGroups,
    required this.onBack,
  });

  @override
  State<FriendDetailsScreen> createState() => _FriendDetailsScreenState();
}

class _FriendDetailsScreenState extends State<FriendDetailsScreen> {
  bool _isLoading = true;
  bool _isOpeningGroup = false;
  double _currentNetBalance = 0.0;
  String? _currentUserId;
  List<ExpenseModel> _sharedExpenses = [];

  List<({FriendSharedGroup summary, GroupModel? fullGroup})>
  _resolveSharedGroups() {
    final cached =
        widget.availableGroups ??
        Injection.dataCache.cachedGroups ??
        const <GroupModel>[];
    final byId = <String, GroupModel>{
      for (final g in cached.where((g) => !g.isArchived)) g.id: g,
    };
    return widget.friend.sharedGroups
        .map((sg) => (summary: sg, fullGroup: byId[sg.id]))
        .toList();
  }

  Future<void> _openSharedGroup(
    FriendSharedGroup summary,
    GroupModel? resolvedGroup,
  ) async {
    if (widget.onGroupTap == null || _isOpeningGroup) return;
    if (resolvedGroup != null) {
      widget.onGroupTap!(resolvedGroup);
      return;
    }
    setState(() => _isOpeningGroup = true);
    try {
      final fetched = await Injection.groupRepository.getGroupDetails(
        summary.id,
      );
      if (mounted) {
        widget.onGroupTap!(fetched.group);
      }
    } catch (_) {
      // Fallback: ignore silently if group cannot be resolved right now
    } finally {
      if (mounted) {
        setState(() => _isOpeningGroup = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _currentNetBalance = widget.friend.netBalance;
    _loadFriendHistory();
  }

  Future<void> _loadFriendHistory() async {
    setState(() => _isLoading = true);
    try {
      final userFuture = resolveAuthenticatedUser();
      final balanceFuture = Injection.expenseRepository.get1on1Balance(
        widget.friend.id,
      );
      final expensesFuture = Injection.expenseRepository.listPersonalExpenses();

      final results = await Future.wait([balanceFuture, expensesFuture]);
      final currentUser = await userFuture;
      final balanceMap = results[0] as Map<String, dynamic>;
      final personalExpenses = results[1] as List<ExpenseModel>;

      if (mounted) {
        setState(() {
          _currentUserId = currentUser?.id;
          _currentNetBalance =
              double.tryParse(balanceMap['net_balance']?.toString() ?? '0') ??
              widget.friend.netBalance;
          _sharedExpenses = personalExpenses.where((exp) {
            return exp.payers.any((p) => p.userId == widget.friend.id) ||
                exp.splits.any((s) => s.userId == widget.friend.id);
          }).toList();
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isOwed = _currentNetBalance > 0.001;
    final isOwes = _currentNetBalance < -0.001;
    final isSettled = !isOwed && !isOwes;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
        title: Text(widget.friend.name),
      ),
      body: RefreshIndicator(
        onRefresh: _loadFriendHistory,
        color: AppColors.accent(isDark),
        child: ListView(
          padding: AppSpacing.screenPadding,
          children: [
            // Friend Balance Profile Card
            Container(
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : Colors.white,
                borderRadius: isDark
                    ? AppRadius.roundedLg
                    : BorderRadius.circular(20),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
                boxShadow: [
                  if (!isDark)
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                ],
              ),
              padding: const EdgeInsets.all(22),
              child: Column(
                children: [
                  UserAvatar(
                    name: widget.friend.name,
                    imageUrl: widget.friend.avatarUrl,
                    size: 68,
                  ),
                  const SizedBox(height: AppSpacing.sm + 2),
                  Text(
                    widget.friend.name,
                    style: AppTypography.titleLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w800, fontSize: 20),
                  ),
                  if (widget.friend.safeEmail.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      widget.friend.safeEmail,
                      style: AppTypography.bodyMedium(isDark).copyWith(
                        color: isDark
                            ? AppColors.darkTextMuted
                            : AppColors.lightTextMuted,
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  const Divider(height: 1),
                  const SizedBox(height: AppSpacing.md),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isSettled
                          ? AppColors.textMutedCol(isDark)
                                .withValues(alpha: 0.14)
                          : (isOwed
                                ? AppColors.positive(isDark)
                                      .withValues(alpha: 0.12)
                                : AppColors.negative(isDark)
                                      .withValues(alpha: 0.12)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      isSettled
                          ? '✓ All Settled Up'
                          : (isOwed
                                ? '${widget.friend.name} owes you'
                                : 'You owe ${widget.friend.name}'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isSettled
                            ? AppColors.textMutedCol(isDark)
                            : (isOwed
                                  ? AppColors.positive(isDark)
                                  : AppColors.negative(isDark)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  AmountDisplay(
                    amount: _currentNetBalance.abs(),
                    currency: widget.friend.currency,
                    isLarge: true,
                    overrideColor: isSettled
                        ? AppColors.textMutedCol(isDark)
                        : (isOwed
                              ? AppColors.positive(isDark)
                              : AppColors.negative(isDark)),
                  ),
                  if (!isSettled) ...[
                    const SizedBox(height: AppSpacing.lg),
                    PrimaryButton(
                      label:
                          'Settle Up with ${widget.friend.name.split(' ')[0]}',
                      icon: Icons.handshake_outlined,
                      onPressed: widget.onSettleUp,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.lg),

            Builder(
              builder: (context) {
                final sharedGroups = _resolveSharedGroups();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Shared Groups (${sharedGroups.length})',
                          style: AppTypography.labelLarge(isDark),
                        ),
                        if (_isOpeningGroup)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    if (sharedGroups.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isDark
                                ? AppColors.darkBorder
                                : AppColors.lightBorder,
                          ),
                        ),
                        child: Text(
                          'No active shared groups yet.',
                          style: AppTypography.bodySmall(isDark),
                        ),
                      )
                    else
                      ...sharedGroups.map((entry) {
                        final sg = entry.summary;
                        final canOpen = widget.onGroupTap != null;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: isDark ? AppColors.darkCard : Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: BorderSide(
                                color: isDark
                                    ? AppColors.darkBorder
                                    : AppColors.lightBorder,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: ListTile(
                              onTap: canOpen
                                  ? () => _openSharedGroup(sg, entry.fullGroup)
                                  : null,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              leading: GroupAvatar(
                                groupId: sg.id,
                                groupType: sg.groupType,
                                iconKey: sg.iconKey,
                                accentColor: sg.accentColor,
                                size: 40,
                              ),
                              title: Text(
                                sg.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              subtitle: Text(
                                sg.groupType[0].toUpperCase() +
                                    sg.groupType.substring(1).toLowerCase(),
                                style: AppTypography.bodySmall(isDark),
                              ),
                              trailing: canOpen
                                  ? const Icon(
                                      Icons.chevron_right_rounded,
                                      size: 20,
                                    )
                                  : null,
                            ),
                          ),
                        );
                      }),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                );
              },
            ),

            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Shared Expenses History (${_sharedExpenses.length})',
                  style: AppTypography.labelLarge(isDark),
                ),
                if (_isLoading)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),

            if (_sharedExpenses.isEmpty && !_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 36.0),
                child: Center(
                  child: Text(
                    'No direct expenses logged with this friend yet.',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
              )
            else
              ..._sharedExpenses.map((exp) {
                final hasUid =
                    _currentUserId != null && _currentUserId!.isNotEmpty;
                return ExpenseRow(
                  description: exp.description,
                  category: exp.category,
                  groupName: 'Direct Expense',
                  dateFormatted: exp.dateFormatted,
                  payerText: exp.paidBy,
                  netShare: hasUid
                      ? exp.getUserNetShare(_currentUserId!)
                      : exp.yourNetShare,
                  currency: exp.currency,
                  totalAmount: exp.totalAmount,
                  userPaidAmount: hasUid
                      ? exp.getUserPaidAmount(_currentUserId!)
                      : null,
                  userOwedAmount: hasUid
                      ? exp.getUserOwedAmount(_currentUserId!)
                      : null,
                  isUserInvolved: hasUid
                      ? exp.isUserInvolved(_currentUserId!)
                      : null,
                  onTap: () => widget.onExpenseTap(exp),
                );
              }),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}
