import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/action_pill.dart';
import '../../core/widgets/financial/category_icon.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/di/injection.dart';
import '../../core/models/activity_model.dart';
import '../notifications/notifications_screen.dart';

class ActivityScreen extends StatefulWidget {
  final VoidCallback? onBack;
  final bool isTabActive;
  final int unreadNotifications;
  final VoidCallback? onOpenNotifications;
  final Function(String groupId)? onOpenGroup;
  final Function(String expenseId, String? groupId)? onOpenExpense;
  final VoidCallback? onOpenFriends;

  const ActivityScreen({
    super.key,
    this.onBack,
    this.isTabActive = true,
    this.unreadNotifications = 0,
    this.onOpenNotifications,
    this.onOpenGroup,
    this.onOpenExpense,
    this.onOpenFriends,
  });

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _hasLoadedOnce = false;
  bool _showNotificationsTab = false;
  String? _errorMessage;
  String? _refreshError;
  ActivitySummaryModel _summary = ActivitySummaryModel.empty();
  List<ActivityItemModel> _activities = [];

  String _typeFilter = 'ALL'; // ALL, EXPENSES, SETTLEMENTS
  String _categoryFilter = 'ALL';
  final TextEditingController _searchController = TextEditingController();

  final List<String> _categories = [
    'ALL',
    'FOOD',
    'GROCERIES',
    'TRAVEL',
    'HOME',
    'UTILITIES',
    'ENTERTAINMENT',
    'GENERAL',
  ];

  @override
  void initState() {
    super.initState();
    Injection.dataCache.overviewVersion.addListener(_onActivityInvalidated);
    _loadData();
  }

  @override
  void didUpdateWidget(covariant ActivityScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isTabActive && !oldWidget.isTabActive) {
      _loadData();
    }
  }

  @override
  void dispose() {
    Injection.dataCache.overviewVersion.removeListener(_onActivityInvalidated);
    _searchController.dispose();
    super.dispose();
  }

  void _onActivityInvalidated() {
    if (mounted && widget.isTabActive) {
      _loadData();
    }
  }

  Future<void> _loadData() async {
    setState(() {
      if (_hasLoadedOnce) {
        _isRefreshing = true;
        _refreshError = null;
      } else {
        _isLoading = true;
        _errorMessage = null;
      }
    });

    const timeout = Duration(seconds: 22);
    try {
      final summaryFuture = Injection.activityRepository
          .getActivitySummary()
          .timeout(timeout);
      final activitiesFuture = Injection.activityRepository
          .listActivity(
            category: _categoryFilter == 'ALL' ? null : _categoryFilter,
            search: _searchController.text.trim(),
            limit: 50,
          )
          .timeout(timeout);

      final results = await Future.wait([summaryFuture, activitiesFuture]);
      if (mounted) {
        setState(() {
          _summary = results[0] as ActivitySummaryModel;
          _activities = results[1] as List<ActivityItemModel>;
          _hasLoadedOnce = true;
          _isLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
          _refreshError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
          if (_hasLoadedOnce) {
            _refreshError = 'Unable to refresh activity. Showing cached feed.';
          } else {
            _errorMessage = e.toString();
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack != null
            ? IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: widget.onBack,
              )
            : null,
        title: const Text('Activity'),
        actions: [
          if (widget.onOpenNotifications != null)
            IconButton(
              tooltip: 'Notifications',
              onPressed: widget.onOpenNotifications,
              icon: Badge.count(
                count: widget.unreadNotifications,
                isLabelVisible: widget.unreadNotifications > 0,
                child: const Icon(Icons.notifications_outlined),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh Feed',
            onPressed: _loadData,
          ),
        ],
      ),
      body: Column(
        children: [
          if (widget.onOpenGroup != null ||
              widget.onOpenExpense != null ||
              widget.onOpenNotifications != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment<bool>(
                    value: false,
                    icon: Icon(Icons.receipt_long_outlined, size: 16),
                    label: Text('Transactions'),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    icon: Badge.count(
                      count: widget.unreadNotifications,
                      isLabelVisible: widget.unreadNotifications > 0,
                      child: const Icon(
                        Icons.notifications_none_rounded,
                        size: 16,
                      ),
                    ),
                    label: const Text('Notifications'),
                  ),
                ],
                selected: {_showNotificationsTab},
                onSelectionChanged: (selection) =>
                    setState(() => _showNotificationsTab = selection.first),
              ),
            ),
          Expanded(
            child: _showNotificationsTab
                ? NotificationsScreen(
                    embedded: true,
                    onBack: () => setState(() => _showNotificationsTab = false),
                    onOpenGroup: widget.onOpenGroup,
                    onOpenExpense: widget.onOpenExpense,
                    onOpenFriends: widget.onOpenFriends,
                  )
                : RefreshIndicator(
                    onRefresh: _loadData,
                    color: AppColors.accent(isDark),
                    child: _buildBody(isDark),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(bool isDark) {
    if (_isLoading) {
      return ShimmerScope(
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: AppSpacing.screenPadding,
          children: const [
            SyncingProgressStrip(label: 'Loading activity feed...'),
            SizedBox(height: AppSpacing.sm),
            LoadingSkeleton(
              width: double.infinity,
              height: 90,
              borderRadius: AppRadius.roundedMd,
            ),
            SizedBox(height: AppSpacing.md),
            ExpenseListSkeleton(),
          ],
        ),
      );
    }

    if (_errorMessage != null && !_hasLoadedOnce) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: ErrorStateView(
            title: 'Could Not Load Activity',
            message: _errorMessage!,
            onRetry: _loadData,
          ),
        ),
      );
    }

    final filteredActivities = _activities.where((act) {
      if (_typeFilter == 'EXPENSES' && act.itemType != 'EXPENSE') return false;
      if (_typeFilter == 'SETTLEMENTS' && act.itemType != 'SETTLEMENT')
        return false;
      return true;
    }).toList();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: AppSpacing.screenPadding,
      children: [
        if (_isRefreshing) ...[
          const SyncingProgressStrip(label: 'Refreshing activity feed...'),
          const SizedBox(height: AppSpacing.sm),
        ],
        if (_refreshError != null && !_isRefreshing)
          InlineRefreshErrorBanner(message: _refreshError!, onRetry: _loadData),
        // Meaningful Spending Totals Card
        Container(
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkCard : Colors.white,
            borderRadius: isDark
                ? AppRadius.roundedLg
                : BorderRadius.circular(18),
            border: Border.all(
              color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
            ),
            boxShadow: [
              if (!isDark)
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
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
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Monthly Spending',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.darkElevated
                          : AppColors.accentSubtle(false),
                      borderRadius: isDark
                          ? AppRadius.roundedSm
                          : AppRadius.roundedPill,
                      border: isDark
                          ? Border.all(color: AppColors.darkBorder)
                          : null,
                    ),
                    child: Text(
                      'Total: ${_summary.currency} ${_summary.monthlySpending.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: isDark
                            ? AppColors.darkTextPrimary
                            : AppColors.accent(false),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.arrow_downward_rounded,
                              size: 13,
                              color: isDark
                                  ? AppColors.positiveGreenDark
                                  : AppColors.positiveGreen,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'You Are Owed',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.lightTextMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        AmountDisplay(
                          amount: _summary.youAreOwedTotal,
                          currency: _summary.currency,
                          overrideColor: isDark
                              ? AppColors.positiveGreenDark
                              : AppColors.positiveGreen,
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 38,
                    color: isDark
                        ? AppColors.darkBorder
                        : AppColors.lightBorder,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.arrow_upward_rounded,
                              size: 13,
                              color: isDark
                                  ? AppColors.negativeRedDark
                                  : AppColors.negativeRed,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'You Owe',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.lightTextMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        AmountDisplay(
                          amount: _summary.youOweTotal,
                          currency: _summary.currency,
                          overrideColor: isDark
                              ? AppColors.negativeRedDark
                              : AppColors.negativeRed,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),

        // Search Bar
        Container(
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkCard : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
            ),
          ),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search by description or friend...',
              hintStyle: TextStyle(
                fontSize: 14,
                color: isDark
                    ? AppColors.darkTextMuted
                    : AppColors.lightTextMuted,
              ),
              prefixIcon: const Icon(Icons.search_rounded),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 12,
              ),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        _searchController.clear();
                        _loadData();
                      },
                    )
                  : null,
            ),
            onSubmitted: (_) => _loadData(),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),

        // Type Filter Row
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ActionPill(
                label: 'All Activity',
                isSelected: _typeFilter == 'ALL',
                onTap: () => setState(() => _typeFilter = 'ALL'),
              ),
              const SizedBox(width: 8),
              ActionPill(
                label: 'Expenses Only',
                isSelected: _typeFilter == 'EXPENSES',
                onTap: () => setState(() => _typeFilter = 'EXPENSES'),
              ),
              const SizedBox(width: 8),
              ActionPill(
                label: 'Settlements Only',
                isSelected: _typeFilter == 'SETTLEMENTS',
                onTap: () => setState(() => _typeFilter = 'SETTLEMENTS'),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xs),

        // Category Filter Row
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: _categories.map((c) {
              final isSelected = _categoryFilter == c;
              return Padding(
                padding: const EdgeInsets.only(right: 6.0),
                child: FilterChip(
                  label: Text(
                    c,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                  selected: isSelected,
                  onSelected: (val) {
                    if (val) {
                      setState(() => _categoryFilter = c);
                      _loadData();
                    }
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: AppSpacing.md),

        if (filteredActivities.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40.0),
            child: EmptyStateView(
              icon: Icons.history_rounded,
              title: 'No Matching Activity',
              description: 'Try adjusting your search query or filters.',
            ),
          )
        else
          ...filteredActivities.map((act) {
            final isExpense = act.itemType == 'EXPENSE';
            final isSettlement = act.itemType == 'SETTLEMENT';
            final isLent = !isSettlement && act.userNetShare > 0.001;
            final isBorrowed = !isSettlement && act.userNetShare < -0.001;
            final isZeroNetExpense = !isSettlement && !isLent && !isBorrowed;
            final involved = act.resolvedIsUserInvolved();
            final isNotInvolved = isZeroNetExpense && !involved;
            final isSoloPersonal =
                isZeroNetExpense &&
                involved &&
                act.totalAmount > 0.001 &&
                ((act.userPaidAmount ?? 0) - act.totalAmount).abs() < 0.01 &&
                ((act.userOwedAmount ?? 0) - act.totalAmount).abs() < 0.01;
            final color = isSettlement
                ? AppColors.accent(isDark)
                : (isLent
                      ? AppColors.positive(isDark)
                      : (isBorrowed
                            ? AppColors.negative(isDark)
                            : (involved
                                  ? AppColors.accent(isDark)
                                  : AppColors.textMutedCol(isDark))));
            final badgeLabel = isSettlement
                ? 'settled'
                : (isLent
                      ? 'lent'
                      : (isBorrowed
                            ? 'borrowed'
                            : (isSoloPersonal
                                  ? 'personal'
                                  : (involved ? 'even share' : 'no balance'))));
            final zeroNetAmount = isSoloPersonal
                ? act.totalAmount
                : ((act.userPaidAmount ?? 0) > 0.001
                      ? act.userPaidAmount!
                      : ((act.userOwedAmount ?? 0) > 0.001
                            ? act.userOwedAmount!
                            : act.totalAmount));

            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
                boxShadow: [
                  if (!isDark)
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.03),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                ],
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  isExpense
                      ? CategoryIcon(category: act.category, size: 46)
                      : Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: color.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: color.withOpacity(0.25)),
                          ),
                          child: Icon(
                            Icons.handshake_rounded,
                            color: color,
                            size: 24,
                          ),
                        ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          act.title.isNotEmpty ? act.title : act.description,
                          style: AppTypography.titleMedium(
                            isDark,
                          ).copyWith(fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.accentSubtle(isDark),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                act.groupName ?? 'Direct',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.accent(isDark),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                act.description.isNotEmpty
                                    ? act.description
                                    : 'By ${act.createdByName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.bodyMedium(isDark)
                                    .copyWith(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${act.timestamp.year}-${act.timestamp.month.toString().padLeft(2, '0')}-${act.timestamp.day.toString().padLeft(2, '0')}',
                          style: AppTypography.labelSmall(isDark).copyWith(
                            color: isDark
                                ? AppColors.darkTextMuted
                                : AppColors.lightTextMuted,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (isNotInvolved)
                        Text(
                          'not involved',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: color,
                          ),
                        )
                      else
                        AmountDisplay(
                          amount: isSettlement
                              ? act.totalAmount
                              : (isZeroNetExpense
                                    ? zeroNetAmount
                                    : act.userNetShare.abs()),
                          currency: act.currency,
                          overrideColor: color,
                        ),
                      const SizedBox(height: 3),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: color.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          badgeLabel,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }),
        const SizedBox(height: 112),
      ],
    );
  }
}
