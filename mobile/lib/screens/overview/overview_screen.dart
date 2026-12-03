import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/constants/group_styles.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/avatars/group_avatar.dart';
import '../../core/widgets/buttons/action_pill.dart';
import '../../core/widgets/financial/balance_summary_card.dart';
import '../../core/widgets/financial/expense_row.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/inputs/currency_picker_sheet.dart';
import '../../core/di/injection.dart';
import '../../core/network/api_client.dart';
import '../../core/models/activity_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/group_model.dart';
import '../../core/repositories/activity_repository.dart';
import '../../core/services/startup_perf.dart';
import '../../core/widgets/financial/debt_indicator_badge.dart';
import '../groups/create_group_bottom_sheet.dart';

class OverviewScreen extends StatefulWidget {
  final Function(ExpenseModel) onExpenseTap;
  final VoidCallback onSettleUpTap;
  final VoidCallback? onScanReceiptTap;
  final bool showScanAndPay;
  final VoidCallback onAddExpenseTap;
  final VoidCallback? onSessionExpired;
  final ValueChanged<String>? onCurrencyChanged;
  final Function(GroupModel)? onGroupTap;
  final VoidCallback? onCreateGroupTap;
  final VoidCallback? onActivityTap;

  const OverviewScreen({
    super.key,
    required this.onExpenseTap,
    required this.onSettleUpTap,
    this.onScanReceiptTap,
    this.showScanAndPay = false,
    required this.onAddExpenseTap,
    this.onSessionExpired,
    this.onCurrencyChanged,
    this.onGroupTap,
    this.onCreateGroupTap,
    this.onActivityTap,
  });

  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen> {
  static const Duration _loadTimeout = Duration(seconds: 22);
  static const Duration _coldStartLoadTimeout = Duration(seconds: 38);

  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _hasCachedContent = false;
  bool _isShowingColdSavedSnapshot = false;
  int _loadSeq = 0;
  String? _errorMessage;
  String _errorTitle = 'Unable to Load Overview';
  bool _isAuthError = false;
  String? _refreshErrorMessage;
  ActivitySummaryModel _summary = ActivitySummaryModel.empty();
  List<ActivityItemModel> _activities = [];
  List<GroupModel> _groups = [];
  bool _hasMoreActivities = false;
  bool _isLoadingMoreActivities = false;
  DateTime? _lastUpdatedAt;
  String _overviewSection = 'GROUPS'; // 'GROUPS' or 'EXPENSES'
  String _activeFilter = 'ALL'; // ALL, LENT, BORROWED

  static const int _activityPageSize = 20;

  @override
  void initState() {
    super.initState();
    Injection.dataCache.overviewVersion.addListener(_onCacheInvalidated);
    Injection.currencyPreference.notifier.addListener(_onCurrencyPrefChanged);
    _restoreFromCacheAndLoad();
  }

  @override
  void dispose() {
    Injection.dataCache.overviewVersion.removeListener(_onCacheInvalidated);
    Injection.currencyPreference.notifier.removeListener(
      _onCurrencyPrefChanged,
    );
    super.dispose();
  }

  void _onCacheInvalidated() {
    if (mounted) {
      _loadOverviewData(forceRefresh: true);
    }
  }

  void _onCurrencyPrefChanged() {
    final target = Injection.currencyPreference.current;
    if (mounted &&
        _hasCachedContent &&
        _summary.currency.toUpperCase() != target.toUpperCase()) {
      _loadOverviewData(currencyOverride: target, forceRefresh: true);
    }
  }

  Future<void> _restoreFromCacheAndLoad() async {
    var cachedUser = Injection.dataCache.cachedProfile;
    if (cachedUser == null) {
      try {
        cachedUser = await Injection.authRepository.getCachedUser();
        Injection.dataCache.bindOwner(cachedUser?.id);
        if (cachedUser != null) {
          Injection.currencyPreference.syncFromUser(cachedUser);
        } else {
          await Injection.currencyPreference.load();
        }
      } catch (_) {}
    } else {
      Injection.dataCache.bindOwner(cachedUser.id);
      Injection.currencyPreference.syncFromUser(cachedUser);
    }

    var cached = Injection.dataCache.overviewSnapshot;
    if (cached == null && cachedUser != null) {
      cached = await Injection.dataCache.restorePersistedOverview(
        Injection.tokenStorage,
        cachedUser.id,
      );
    }

    if (cached != null && mounted) {
      StartupPerf.mark(
        'overview_cached_paint',
        detail: 'cold_persisted=${cached.isPersistedColdSnapshot}',
      );
      setState(() {
        _summary = cached!.summary;
        _activities = cached.activities;
        _groups = cached.groups;
        _hasMoreActivities = cached.activities.length >= _activityPageSize;
        _hasCachedContent = true;
        _isShowingColdSavedSnapshot = cached.isPersistedColdSnapshot;
        _lastUpdatedAt = cached.fetchedAt.year > 1971 ? cached.fetchedAt : null;
        _isLoading = false;
      });
    } else {
      StartupPerf.mark('overview_skeleton_paint');
      Injection.dataCache.markGroupsLoading();
    }

    final preferredCurrency = Injection.currencyPreference.current;
    final skipAutoRefetch =
        cached != null &&
        Injection.dataCache.isOverviewFresh(currency: preferredCurrency);

    if (skipAutoRefetch) {
      Injection.dataCache.markInitialOverviewSettled();
    } else {
      await _loadOverviewData(forceRefresh: cached == null);
    }
  }

  Future<void> _loadOverviewData({
    String? currencyOverride,
    bool forceRefresh = false,
  }) async {
    if (!mounted) return;
    final seq = ++_loadSeq;

    final hasData = _hasCachedContent;
    setState(() {
      if (hasData) {
        _isRefreshing = true;
        _refreshErrorMessage = null;
      } else {
        _isLoading = true;
        _errorMessage = null;
        _isAuthError = false;
      }
    });

    if (!hasData) {
      Injection.dataCache.markGroupsLoading();
    }

    try {
      final cachedUser =
          Injection.dataCache.cachedProfile ??
          await Injection.authRepository.getCachedUser();
      Injection.dataCache.bindOwner(cachedUser?.id);

      String? requestedCurrency = currencyOverride;
      if (requestedCurrency == null || requestedCurrency.isEmpty) {
        if (cachedUser != null && cachedUser.defaultCurrency.isNotEmpty) {
          Injection.currencyPreference.syncFromUser(cachedUser);
          requestedCurrency = cachedUser.defaultCurrency;
        } else if (Injection.currencyPreference.hasExplicitUserCurrency) {
          requestedCurrency = Injection.currencyPreference.current;
        }
      }

      final cacheKey = 'overview_${requestedCurrency ?? 'auto'}';
      final isColdSyncAttempt =
          _isShowingColdSavedSnapshot ||
          !Injection.dataCache.hasInitialOverviewSettled;
      final attemptTimeout = isColdSyncAttempt
          ? _coldStartLoadTimeout
          : _loadTimeout;

      Future<ActivityOverviewBundle> executeFetchAttempt() {
        return Injection.activityRepository
            .getActivityOverview(
              groupRepository: Injection.groupRepository,
              currency: requestedCurrency,
              limit: _activityPageSize,
            )
            .timeout(attemptTimeout);
      }

      Future<ActivityOverviewBundle> executeFetchWithBoundedRetry() async {
        try {
          return await executeFetchAttempt();
        } on TimeoutException {
          unawaited(Injection.apiClient.warmUpBackend());
          await Future<void>.delayed(const Duration(milliseconds: 800));
          return await executeFetchAttempt();
        } on ApiException catch (e) {
          if (e.isConnectionError && !e.isAuthError) {
            unawaited(Injection.apiClient.warmUpBackend());
            await Future<void>.delayed(const Duration(milliseconds: 800));
            return await executeFetchAttempt();
          }
          rethrow;
        }
      }

      final bundle = forceRefresh
          ? await executeFetchWithBoundedRetry()
          : await Injection.dataCache.deduplicate(
              cacheKey,
              executeFetchWithBoundedRetry,
            );
      if (!mounted || seq != _loadSeq) return;

      final summary = bundle.summary;
      final activities = bundle.activities;
      final groups = bundle.groups;

      final effectiveCurrency =
          (requestedCurrency != null && requestedCurrency.isNotEmpty)
          ? requestedCurrency
          : summary.currency;

      Injection.dataCache.setOverviewSnapshot(
        summary: summary,
        activities: activities,
        groups: groups,
        currency: effectiveCurrency,
      );
      final latestSnap = Injection.dataCache.overviewSnapshot;
      if (cachedUser != null && latestSnap != null) {
        unawaited(
          Injection.dataCache.persistOverviewSnapshot(
            Injection.tokenStorage,
            cachedUser.id,
            latestSnap,
          ),
        );
      }
      if (effectiveCurrency.isNotEmpty) {
        await Injection.currencyPreference.setCurrency(
          effectiveCurrency,
          persist: currencyOverride != null,
        );
      }

      if (mounted && seq == _loadSeq) {
        StartupPerf.mark(
          'overview_fresh_sync_done',
          detail: 'groups=${groups.length}',
        );
        setState(() {
          _summary = summary;
          _activities = activities;
          _hasMoreActivities = activities.length >= _activityPageSize;
          _groups = groups;
          _hasCachedContent = true;
          _isShowingColdSavedSnapshot = false;
          _lastUpdatedAt = DateTime.now();
          _isLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
          _refreshErrorMessage = null;
        });
      }
    } on TimeoutException {
      if (seq != _loadSeq) return;
      _handleLoadFailure(
        title: 'Request Timed Out',
        message: 'The server took too long to respond. Please check your connection and tap Try Again.',
        isAuth: false,
      );
    } catch (e) {
      if (seq != _loadSeq) return;
      if (e is ApiException) {
        String title = 'Unable to Load Overview';
        String msg = e.message;
        if (e.isAuthError) {
          title = 'Authentication Required';
          msg = 'Your session has expired or is not authenticated. Please sign in again to view your dashboard.';
        } else if (e.isConnectionError) {
          title = 'Connection Disrupted';
          msg = 'Unable to connect to EvenBill server. Please check your network and verify the backend is running.';
        } else if (e.isForbidden) {
          title = 'Access Restricted';
        }
        _handleLoadFailure(title: title, message: msg, isAuth: e.isAuthError);
        if (e.isAuthError) {
          widget.onSessionExpired?.call();
        }
      } else {
        _handleLoadFailure(
          title: 'Unable to Load Overview',
          message: e.toString(),
          isAuth: false,
        );
      }
    } finally {
      if (seq == _loadSeq) {
        Injection.dataCache.markInitialOverviewSettled();
      }
    }
  }

  void _handleLoadFailure({
    required String title,
    required String message,
    required bool isAuth,
  }) {
    Injection.dataCache.markGroupsError();
    if (!mounted) return;
    if (_hasCachedContent && !isAuth) {
      setState(() {
        _isLoading = false;
        _isRefreshing = false;
        _refreshErrorMessage =
            'Could not refresh latest balances. Showing saved view.';
      });
    } else {
      setState(() {
        _isLoading = false;
        _isRefreshing = false;
        _isAuthError = isAuth;
        _errorTitle = title;
        _errorMessage = message;
      });
    }
  }

  String _formatLastUpdated(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 45) return 'updated just now';
    if (diff.inMinutes < 60) return 'updated ${diff.inMinutes}m ago';
    if (diff.inHours < 24) return 'updated ${diff.inHours}h ago';
    final local = dt.toLocal();
    final mm = local.minute.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    return 'saved ${local.month}/${local.day} $hh:$mm';
  }

  void _showCurrencyPicker(BuildContext context) {
    showCurrencyPickerSheet(
      context: context,
      selectedCurrency: _summary.currency,
      title: 'Active Currency',
      onSelected: (meta) async {
        try {
          final updated = await Injection.authRepository
              .updateMe(defaultCurrency: meta.code)
              .timeout(_loadTimeout);
          await Injection.currencyPreference.setCurrency(
            updated.defaultCurrency,
          );
          Injection.dataCache.setProfile(updated);
          widget.onCurrencyChanged?.call(updated.defaultCurrency);
          if (mounted) {
            AppSnackbar.showSuccess(
              context,
              'Primary currency set to ${meta.flag} ${meta.code} (${meta.symbol.trim()})',
            );
            await _loadOverviewData(
              currencyOverride: updated.defaultCurrency,
              forceRefresh: true,
            );
          }
        } catch (e) {
          if (mounted) {
            AppSnackbar.showError(context, 'Failed to update currency: $e');
          }
        }
      },
    );
  }

  Future<void> _loadMoreActivities() async {
    if (_isLoadingMoreActivities || !_hasMoreActivities) return;
    setState(() => _isLoadingMoreActivities = true);
    try {
      final more = await Injection.activityRepository
          .listActivity(limit: _activityPageSize, offset: _activities.length)
          .timeout(_loadTimeout);
      if (mounted) {
        final seen = _activities.map((a) => '${a.itemType}:${a.id}').toSet();
        final next = [
          ..._activities,
          ...more.where((a) => seen.add('${a.itemType}:${a.id}')),
        ];
        setState(() {
          _activities = next;
          _hasMoreActivities = more.length >= _activityPageSize;
          _isLoadingMoreActivities = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingMoreActivities = false);
        AppSnackbar.showError(context, 'Unable to load more activity: $e');
      }
    }
  }

  Future<void> _handleExpenseTap(ActivityItemModel item) async {
    if (item.itemType.toUpperCase() == 'SETTLEMENT') {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      showModalBottomSheet(
        context: context,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.roundedTopSheet,
        ),
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: isDark
                        ? AppColors.darkElevated
                        : AppColors.positive(false).withValues(alpha: 0.14),
                    child: Icon(
                      Icons.handshake_rounded,
                      color: isDark
                          ? AppColors.darkAccent
                          : AppColors.positive(false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      item.title.isNotEmpty
                          ? item.title
                          : 'Settlement Recorded',
                      style: Theme.of(ctx).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                CurrencyConstants.formatAmount(item.totalAmount, item.currency),
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: AppColors.accent(isDark),
                ),
              ),
              const SizedBox(height: 6),
              if (item.description.isNotEmpty)
                Text(item.description, style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 4),
              Text(
                '${item.groupName ?? 'Direct'} • ${_formatDate(item.timestamp)}',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark
                      ? AppColors.darkTextMuted
                      : AppColors.lightTextMuted,
                ),
              ),
            ],
          ),
        ),
      );
      return;
    }

    try {
      final expense = await Injection.expenseRepository
          .getExpense(item.id)
          .timeout(_loadTimeout);
      widget.onExpenseTap(expense);
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Unable to load expense details: $e');
      }
    }
  }

  void _startNewGroup(BuildContext context) {
    if (widget.onCreateGroupTap != null) {
      widget.onCreateGroupTap!();
      return;
    }
    showCreateGroupModal(
      context: context,
      defaultCurrency: _summary.currency,
      onGroupCreated: (newGroup) {
        _loadOverviewData(forceRefresh: true);
        widget.onGroupTap?.call(newGroup);
      },
    );
  }

  String _formatDate(DateTime dt) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(dt.year, dt.month, dt.day);
    final diffDays = today.difference(date).inDays;

    if (diffDays == 0) return 'Today';
    if (diffDays == 1) return 'Yesterday';

    const months = [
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
    return '${months[dt.month - 1]} ${dt.day}, ${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () => _loadOverviewData(forceRefresh: true),
          color: AppColors.accent(isDark),
          child: _buildContent(isDark),
        ),
      ),
    );
  }

  Widget _buildContent(bool isDark) {
    if (_isLoading && !_hasCachedContent) {
      return const OverviewLoadingSkeleton();
    }

    if (_errorMessage != null && !_hasCachedContent) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            padding: const EdgeInsets.all(24.0),
            child: ErrorStateView(
              title: _errorTitle,
              message: _errorMessage!,
              retryLabel: _isAuthError ? 'Sign In Again' : 'Try Again',
              retryIcon: _isAuthError
                  ? Icons.login_rounded
                  : Icons.refresh_rounded,
              onRetry: () {
                if (_isAuthError) {
                  widget.onSessionExpired?.call();
                  Injection.apiClient.onSessionExpired?.call(
                    'Session expired. Please sign in again.',
                  );
                } else {
                  _loadOverviewData(forceRefresh: true);
                }
              },
            ),
          ),
        ],
      );
    }

    final activeGroups = _groups.where((g) => !g.isArchived).toList();
    final hasGroups = activeGroups.isNotEmpty;

    final lentCount = _activities
        .where((act) => act.userNetShare > 0.001)
        .length;
    final oweCount = _activities
        .where((act) => act.userNetShare < -0.001)
        .length;

    final filteredActivities = _activities.where((act) {
      if (_activeFilter == 'LENT') return act.userNetShare > 0.001;
      if (_activeFilter == 'BORROWED') return act.userNetShare < -0.001;
      return true;
    }).toList();

    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: AppSpacing.screenPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_isRefreshing)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: SyncingProgressStrip(
                label: _isShowingColdSavedSnapshot
                    ? 'Showing saved view • Waking server & syncing...'
                    : 'Refreshing balances...',
              ),
            ),
          if (_refreshErrorMessage != null && !_isRefreshing)
            InlineRefreshErrorBanner(
              message: _refreshErrorMessage!,
              onRetry: () => _loadOverviewData(forceRefresh: true),
            ),

          // Balance Summary Hero Card with API Data & Currency Customizer
          BalanceSummaryCard(
            totalNetBalance: _summary.totalNetBalance,
            youAreOwed: _summary.youAreOwedTotal,
            youOwe: _summary.youOweTotal,
            currency: _summary.currency,
            onSettleUp: widget.onSettleUpTap,
            onScanReceipt: widget.onScanReceiptTap,
            showScanAndPay: widget.showScanAndPay,
            onCurrencyTap: () => _showCurrencyPicker(context),
          ),
          if (_lastUpdatedAt != null && !_isRefreshing)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4, right: 4),
              child: Row(
                children: [
                  Icon(
                    (_isShowingColdSavedSnapshot ||
                            _refreshErrorMessage != null)
                        ? Icons.history_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 12,
                    color: AppColors.textMutedCol(isDark),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    (_isShowingColdSavedSnapshot ||
                            _refreshErrorMessage != null)
                        ? 'Saved view • ${_formatLastUpdated(_lastUpdatedAt!)}'
                        : 'Synced • ${_formatLastUpdated(_lastUpdatedAt!)}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMutedCol(isDark),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: AppSpacing.md),

          // Section Navigation Pills: Your Groups vs Recent Expenses
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                ActionPill(
                  label: 'Your Groups (${activeGroups.length})',
                  isSelected: _overviewSection == 'GROUPS',
                  onTap: () => setState(() => _overviewSection = 'GROUPS'),
                ),
                const SizedBox(width: AppSpacing.xs),
                ActionPill(
                  label: 'Recent Expenses',
                  isSelected: _overviewSection == 'EXPENSES',
                  onTap: () => setState(() => _overviewSection = 'EXPENSES'),
                ),
                if (_overviewSection == 'GROUPS' && hasGroups) ...[
                  const SizedBox(width: AppSpacing.xs),
                  ActionPill(
                    icon: Icons.add_rounded,
                    label: 'Start New',
                    isSelected: false,
                    onTap: () => _startNewGroup(context),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // Display Active Section: Groups or Recent Expenses
          if (_overviewSection == 'GROUPS') ...[
            if (!hasGroups)
              EmptyStateView(
                icon: Icons.group_work_outlined,
                title: 'No Groups Yet',
                description: 'Create a group first before adding shared expenses or splitting bills with friends.',
                buttonLabel: 'Start a new group',
                onButtonPressed: () => _startNewGroup(context),
              )
            else ...[
              ...activeGroups.map((grp) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => widget.onGroupTap?.call(grp),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: isDark
                                ? AppColors.darkBorder
                                : Colors.grey.shade200,
                          ),
                          boxShadow: [
                            if (!isDark)
                              BoxShadow(
                                color: Colors.black.withOpacity(0.04),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                          ],
                        ),
                        child: Row(
                          children: [
                            GroupAvatar.fromGroup(grp, size: 46),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    grp.name,
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: isDark
                                          ? AppColors.darkTextPrimary
                                          : AppColors.primaryText,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Builder(
                                        builder: (context) {
                                          final tagColor = GroupStyles.resolve(
                                            groupId: grp.id,
                                            groupType: grp.type,
                                            iconKey: grp.iconKey,
                                            accentColor: grp.accentColor,
                                          ).displayColor(isDark);
                                          return Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: tagColor.withValues(
                                                alpha: isDark ? 0.14 : 0.12,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              grp.type,
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w700,
                                                color: tagColor,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          '• ${grp.memberCount} ${grp.memberCount == 1 ? "member" : "members"}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: isDark
                                                ? AppColors.darkTextMuted
                                                : AppColors.lightTextMuted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            DebtIndicatorBadge(
                              netAmount: grp.netBalance,
                              currency: grp.currency,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }),
              const SizedBox(height: AppSpacing.xs),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => _startNewGroup(context),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkSurface : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isDark
                            ? AppColors.darkBorder
                            : AppColors.forestGreen.withValues(alpha: 0.25),
                        width: isDark ? 1 : 1.5,
                      ),
                      boxShadow: [
                        if (!isDark)
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.03),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                      ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkElevated
                                : AppColors.forestGreen.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.group_add_rounded,
                            size: 18,
                            color: AppColors.accent(isDark),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Start a new group',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? AppColors.darkTextPrimary
                                : AppColors.forestGreen,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ] else ...[
            // Sub-filters for Recent Expenses
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  ActionPill(
                    label: 'All (${_activities.length})',
                    isSelected: _activeFilter == 'ALL',
                    onTap: () => setState(() => _activeFilter = 'ALL'),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  ActionPill(
                    label: 'You Lent ($lentCount)',
                    isSelected: _activeFilter == 'LENT',
                    onTap: () => setState(() => _activeFilter = 'LENT'),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  ActionPill(
                    label: 'You Owe ($oweCount)',
                    isSelected: _activeFilter == 'BORROWED',
                    onTap: () => setState(() => _activeFilter = 'BORROWED'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.sm),

            // Activities List or Empty State
            if (filteredActivities.isEmpty)
              _activities.isNotEmpty
                  ? EmptyStateView(
                      icon: Icons.filter_alt_off_outlined,
                      title: 'No matching expenses',
                      description: 'No recent expenses match this filter. Switch back to view all activity.',
                      buttonLabel: 'Show All',
                      onButtonPressed: () =>
                          setState(() => _activeFilter = 'ALL'),
                    )
                  : hasGroups
                  ? EmptyStateView(
                      icon: Icons.receipt_long_outlined,
                      title: 'No expenses recorded yet',
                      description: 'Tap "+ Add Expense" below to start sharing bills with precision and clarity.',
                      buttonLabel: 'Add Expense',
                      onButtonPressed: widget.onAddExpenseTap,
                    )
                  : EmptyStateView(
                      icon: Icons.group_add_outlined,
                      title: 'Create a Group First',
                      description: 'A group is required before adding shared expenses. Create your first group to start tracking bills.',
                      buttonLabel: 'Create Group',
                      onButtonPressed: () => _startNewGroup(context),
                    )
            else ...[
              ...filteredActivities.map((act) {
                final payerText = act.description.isNotEmpty
                    ? act.description
                    : (act.createdByName.isNotEmpty
                          ? 'Paid by ${act.createdByName}'
                          : act.itemType);
                return Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: ExpenseRow(
                    description: act.title,
                    category: act.category,
                    groupName: act.groupName ?? 'General',
                    dateFormatted: _formatDate(act.timestamp),
                    payerText: payerText,
                    netShare: act.userNetShare,
                    currency: act.currency,
                    totalAmount: act.totalAmount,
                    userPaidAmount: act.userPaidAmount,
                    userOwedAmount: act.userOwedAmount,
                    isUserInvolved: act.resolvedIsUserInvolved(),
                    onTap: () => _handleExpenseTap(act),
                  ),
                );
              }),
              if (_hasMoreActivities)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: OutlinedButton.icon(
                    onPressed: _isLoadingMoreActivities
                        ? null
                        : _loadMoreActivities,
                    icon: _isLoadingMoreActivities
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.expand_more_rounded),
                    label: Text(
                      _isLoadingMoreActivities
                          ? 'Loading...'
                          : 'Load More Activity',
                    ),
                  ),
                ),
            ],
          ],
          const SizedBox(height: 128),
        ],
      ),
    );
  }
}
