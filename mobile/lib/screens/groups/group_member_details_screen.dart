import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/group_model.dart';
import '../../core/models/settlement_model.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/financial/category_icon.dart';
import 'widgets/group_dashboard_widgets.dart';

/// Detailed bilateral group balance & transaction history screen for an individual group member.
class GroupMemberDetailsScreen extends StatefulWidget {
  final GroupModel group;
  final GroupMemberModel member;
  final double memberNetBalance;
  final List<GroupDebtEdge> effectiveDebts;
  final List<BilateralDebtModel> bilateralDebts;
  final List<ExpenseModel> initialExpenses;
  final List<SettlementModel> initialSettlements;
  final List<HistoricalAdjustmentModel> initialHistoricalAdjustments;
  final String? currentUserId;
  final void Function(ExpenseModel expense)? onExpenseTap;
  final void Function(GroupMemberModel member, double relativeNet)?
  onSettleMember;

  const GroupMemberDetailsScreen({
    super.key,
    required this.group,
    required this.member,
    required this.memberNetBalance,
    this.effectiveDebts = const [],
    this.bilateralDebts = const [],
    this.initialExpenses = const [],
    this.initialSettlements = const [],
    this.initialHistoricalAdjustments = const [],
    this.currentUserId,
    this.onExpenseTap,
    this.onSettleMember,
  });

  @override
  State<GroupMemberDetailsScreen> createState() =>
      _GroupMemberDetailsScreenState();
}

enum _MemberHistoryFilter { all, expenses, payments }

class _MemberHistoryEntry {
  final DateTime date;
  final DateTime sortTs;
  final String kind; // EXPENSE | SETTLEMENT | HISTORICAL_ADJUSTMENT
  final String title;
  final String category;
  final double totalAmount;
  final double memberNetDelta;
  final String subtitle;
  final bool isHistoricalImport;
  final ExpenseModel? expense;
  final SettlementModel? settlement;
  final HistoricalAdjustmentModel? adjustment;

  const _MemberHistoryEntry({
    required this.date,
    required this.sortTs,
    required this.kind,
    required this.title,
    required this.category,
    required this.totalAmount,
    required this.memberNetDelta,
    required this.subtitle,
    this.isHistoricalImport = false,
    this.expense,
    this.settlement,
    this.adjustment,
  });
}

class _GroupMemberDetailsScreenState extends State<GroupMemberDetailsScreen> {
  late List<ExpenseModel> _expenses;
  late List<SettlementModel> _settlements;
  late List<HistoricalAdjustmentModel> _adjustments;
  bool _isLoadingHistory = false;
  _MemberHistoryFilter _filter = _MemberHistoryFilter.all;

  @override
  void initState() {
    super.initState();
    _expenses = List<ExpenseModel>.from(widget.initialExpenses);
    _settlements = List<SettlementModel>.from(widget.initialSettlements);
    _adjustments = List<HistoricalAdjustmentModel>.from(
      widget.initialHistoricalAdjustments,
    );
    _loadCompleteMemberHistory();
  }

  Future<void> _loadCompleteMemberHistory() async {
    if (!mounted) return;
    setState(() => _isLoadingHistory = true);
    try {
      final results = await Future.wait<dynamic>([
        Injection.expenseRepository
            .queryGroupExpenses(
              widget.group.id,
              limit: 200,
              offset: 0,
              participantId: widget.member.userId,
              sortBy: 'date_desc',
            )
            .catchError((_) => _expenses),
        Injection.settlementRepository
            .listGroupSettlements(widget.group.id)
            .catchError((_) => _settlements),
      ]);
      if (!mounted) return;
      final fetchedExpenses = results[0] as List<ExpenseModel>;
      final fetchedSettlements = results[1] as List<SettlementModel>;
      setState(() {
        if (fetchedExpenses.isNotEmpty) {
          _expenses = fetchedExpenses;
        }
        if (fetchedSettlements.isNotEmpty) {
          _settlements = fetchedSettlements;
        }
        _isLoadingHistory = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingHistory = false);
      }
    }
  }

  bool get _isMe =>
      widget.currentUserId != null &&
      widget.currentUserId == widget.member.userId;

  double get _directBilateralNetWithMe {
    if (_isMe || widget.currentUserId == null || widget.currentUserId!.isEmpty) {
      return 0.0;
    }
    double memberOwesMe = 0.0;
    double iOweMember = 0.0;
    for (final b in widget.bilateralDebts) {
      if (b.debtorId == widget.member.userId &&
          b.creditorId == widget.currentUserId) {
        memberOwesMe += b.amount;
      } else if (b.debtorId == widget.currentUserId &&
          b.creditorId == widget.member.userId) {
        iOweMember += b.amount;
      }
    }
    return memberOwesMe - iOweMember;
  }

  double get _simplifiedNetWithMe {
    if (_isMe || widget.currentUserId == null || widget.currentUserId!.isEmpty) {
      return 0.0;
    }
    double memberOwesMe = 0.0;
    double iOweMember = 0.0;
    for (final d in widget.effectiveDebts) {
      if (d.debtorId == widget.member.userId &&
          d.creditorId == widget.currentUserId) {
        memberOwesMe += d.amount;
      } else if (d.debtorId == widget.currentUserId &&
          d.creditorId == widget.member.userId) {
        iOweMember += d.amount;
      }
    }
    return memberOwesMe - iOweMember;
  }

  List<_MemberHistoryEntry> _buildEntries() {
    final uid = widget.member.userId;
    final items = <_MemberHistoryEntry>[];

    for (final e in _expenses) {
      if (!e.isUserInvolved(uid)) continue;
      final paid = e.getUserPaidAmount(uid);
      final owed = e.getUserOwedAmount(uid);
      final net = paid - owed;
      final parts = <String>[];
      if (paid > 0.005) {
        parts.add('Paid ${AmountDisplay.format(paid, e.currency)}');
      }
      if (owed > 0.005) {
        parts.add('Share ${AmountDisplay.format(owed, e.currency)}');
      }
      items.add(
        _MemberHistoryEntry(
          date: e.expenseDate,
          sortTs: e.createdAt,
          kind: 'EXPENSE',
          title: e.description,
          category: e.category,
          totalAmount: e.totalAmount,
          memberNetDelta: net,
          subtitle: parts.isNotEmpty ? parts.join(' • ') : e.paidBy,
          isHistoricalImport: e.isHistoricalImport,
          expense: e,
        ),
      );
    }

    for (final adj in _adjustments) {
      if (!adj.isUserInvolved(uid)) continue;
      final net = adj.getUserNetShare(uid);
      items.add(
        _MemberHistoryEntry(
          date: adj.adjustmentDate,
          sortTs: adj.createdAt,
          kind: 'HISTORICAL_ADJUSTMENT',
          title: adj.description,
          category: adj.category,
          totalAmount: adj.originalAmount,
          memberNetDelta: net,
          subtitle: 'Historical net contribution (${adj.dateFormatted})',
          isHistoricalImport: true,
          adjustment: adj,
        ),
      );
    }

    for (final s in _settlements) {
      if (s.payerId != uid && s.recipientId != uid) continue;
      final isPayer = s.payerId == uid;
      final net = isPayer ? s.amount : -s.amount;
      items.add(
        _MemberHistoryEntry(
          date: s.settledAt,
          sortTs: s.settledAt,
          kind: 'SETTLEMENT',
          title: '${s.payerName} paid ${s.recipientName}',
          category: 'PAYMENT',
          totalAmount: s.amount,
          memberNetDelta: net,
          subtitle: isPayer
              ? 'Paid ${AmountDisplay.format(s.amount, s.currency)} to ${s.recipientName}'
              : 'Received ${AmountDisplay.format(s.amount, s.currency)} from ${s.payerName}',
          isHistoricalImport: s.isHistoricalImport,
          settlement: s,
        ),
      );
    }

    final filtered = items.where((item) {
      if (_filter == _MemberHistoryFilter.expenses) {
        return item.kind == 'EXPENSE' || item.kind == 'HISTORICAL_ADJUSTMENT';
      }
      if (_filter == _MemberHistoryFilter.payments) {
        return item.kind == 'SETTLEMENT';
      }
      return true;
    }).toList();

    filtered.sort((a, b) {
      final dCmp = b.date.compareTo(a.date);
      return dCmp != 0 ? dCmp : b.sortTs.compareTo(a.sortTs);
    });
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final positiveColor = AppColors.positive(isDark);
    final negativeColor = AppColors.negative(isDark);
    final mutedColor = AppColors.textMutedCol(isDark);
    final currency = widget.group.currency;

    final net = widget.memberNetBalance;
    final isSettled = net.abs() < 0.01;
    final isCreditor = net > 0.01;
    final netColor = isSettled
        ? mutedColor
        : (isCreditor ? positiveColor : negativeColor);
    final netStatusLabel = isSettled
        ? 'Settled'
        : (isCreditor ? 'Gets back' : 'Owes');

    final bilateralNet = _directBilateralNetWithMe;
    final simplifiedNet = _simplifiedNetWithMe;
    final entries = _buildEntries();

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _isMe ? '${widget.member.fullName} (You)' : widget.member.fullName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              widget.group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodySmall(isDark).copyWith(fontSize: 11.5),
            ),
          ],
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadCompleteMemberHistory,
        color: accent,
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            12,
            16,
            MediaQuery.paddingOf(context).bottom + 24,
          ),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  children: [
                    UserAvatar(
                      name: widget.member.fullName,
                      imageUrl: widget.member.avatarUrl,
                      size: 62,
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            _isMe
                                ? '${widget.member.fullName} (You)'
                                : widget.member.fullName,
                            style: AppTypography.titleLarge(
                              isDark,
                            ).copyWith(fontWeight: FontWeight.w800),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkElevated
                                : accent.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            widget.member.role,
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
                    ),
                    const SizedBox(height: 3),
                    Text(
                      sanitizeMemberContact(widget.member.email),
                      style: AppTypography.bodySmall(
                        isDark,
                      ).copyWith(color: mutedColor),
                    ),
                    const SizedBox(height: 14),
                    const Divider(height: 1),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: netColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '$netStatusLabel in ${widget.group.name}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: netColor,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    AmountDisplay(
                      amount: net.abs(),
                      currency: currency,
                      isLarge: true,
                      overrideColor: netColor,
                    ),
                    if (!_isMe) ...[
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
                          border: Border.all(
                            color: AppColors.borderCol(isDark),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Bilateral Group Balance with You',
                              style: AppTypography.labelSmall(isDark).copyWith(
                                fontWeight: FontWeight.w700,
                                color: mutedColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              bilateralNet.abs() < 0.01
                                  ? 'No direct bilateral balance between you and ${widget.member.fullName}.'
                                  : (bilateralNet > 0
                                        ? '${widget.member.fullName} owes you ${AmountDisplay.format(bilateralNet, currency)} directly'
                                        : 'You owe ${widget.member.fullName} ${AmountDisplay.format(-bilateralNet, currency)} directly'),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: bilateralNet.abs() < 0.01
                                    ? mutedColor
                                    : (bilateralNet > 0
                                          ? positiveColor
                                          : negativeColor),
                              ),
                            ),
                            if (widget.group.simplifyDebts &&
                                simplifiedNet.abs() >= 0.01) ...[
                              const SizedBox(height: 4),
                              Text(
                                simplifiedNet > 0
                                    ? 'Simplified plan: ${widget.member.fullName} pays you ${AmountDisplay.format(simplifiedNet, currency)}'
                                    : 'Simplified plan: You pay ${widget.member.fullName} ${AmountDisplay.format(-simplifiedNet, currency)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (widget.onSettleMember != null &&
                          (simplifiedNet.abs() >= 0.01 ||
                              bilateralNet.abs() >= 0.01)) ...[
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            icon: const Icon(Icons.handshake_outlined, size: 18),
                            label: Text(
                              'Settle ${AmountDisplay.format((simplifiedNet.abs() >= 0.01 ? simplifiedNet : bilateralNet).abs(), currency)}',
                            ),
                            onPressed: () {
                              final amountNet = simplifiedNet.abs() >= 0.01
                                  ? simplifiedNet
                                  : bilateralNet;
                              Navigator.of(context).pop();
                              widget.onSettleMember!(widget.member, amountNet);
                            },
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Group Transaction History (${entries.length})',
                    style: AppTypography.titleSmall(
                      isDark,
                    ).copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                if (_isLoadingHistory)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: _filter == _MemberHistoryFilter.all,
                  onSelected: (_) =>
                      setState(() => _filter = _MemberHistoryFilter.all),
                ),
                ChoiceChip(
                  label: const Text('Expenses'),
                  selected: _filter == _MemberHistoryFilter.expenses,
                  onSelected: (_) =>
                      setState(() => _filter = _MemberHistoryFilter.expenses),
                ),
                ChoiceChip(
                  label: const Text('Payments'),
                  selected: _filter == _MemberHistoryFilter.payments,
                  onSelected: (_) =>
                      setState(() => _filter = _MemberHistoryFilter.payments),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (entries.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: EmptyStateView(
                  icon: Icons.receipt_long_outlined,
                  title: 'No Group Transactions',
                  description:
                      'No matching expenses or payments involve this member yet.',
                ),
              )
            else
              ...entries.map((entry) {
                final pos = entry.memberNetDelta > 0.005;
                final neg = entry.memberNetDelta < -0.005;
                final amtColor = pos
                    ? positiveColor
                    : (neg ? negativeColor : mutedColor);
                final formattedDate =
                    '${entry.date.year}-${entry.date.month.toString().padLeft(2, '0')}-${entry.date.day.toString().padLeft(2, '0')}';

                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: entry.expense != null && widget.onExpenseTap != null
                        ? () => widget.onExpenseTap!(entry.expense!)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          CategoryIcon(category: entry.category, size: 38),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '$formattedDate • ${entry.subtitle}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: mutedColor,
                                  ),
                                ),
                                if (entry.isHistoricalImport) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    entry.kind == 'HISTORICAL_ADJUSTMENT'
                                        ? 'Historical adjustment • Total ${AmountDisplay.format(entry.totalAmount, currency)}'
                                        : 'Historical Splitwise import',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: accent,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                entry.kind == 'SETTLEMENT'
                                    ? (pos ? 'paid' : 'received')
                                    : (pos
                                          ? 'gets back'
                                          : (neg ? 'owes' : 'even')),
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: amtColor,
                                ),
                              ),
                              AmountDisplay(
                                amount: entry.memberNetDelta.abs(),
                                currency: currency,
                                overrideColor: amtColor,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
