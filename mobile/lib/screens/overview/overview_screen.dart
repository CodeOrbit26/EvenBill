import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../core/config/app_config.dart';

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

class _OverviewScreenState extends State<OverviewScreen>
    with WidgetsBindingObserver {
  static const Duration _loadTimeout = Duration(seconds: 22);
  static const Duration _coldStartLoadTimeout = Duration(seconds: 95);

  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _hasCachedContent = false;
  bool _isShowingColdSavedSnapshot = false;
  bool _showSlowWakeRetryAction = false;
  int _loadSeq = 0;
  int _recoveryAttemptCount = 0;
  String? _inFlightCurrency;
  CancelToken? _activeCancelToken;
  Timer? _slowWakeStageTimer;
  Timer? _retryButtonTimer;
  Timer? _recoveryTimer;
  String _syncProgressLabel = 'Updating balances...';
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
    WidgetsBinding.instance.addObserver(this);
    Injection.dataCache.overviewVersion.addListener(_onCacheInvalidated);
    Injection.currencyPreference.notifier.addListener(_onCurrencyPrefChanged);
    Injection.apiClient.backendReachableNotifier.addListener(
      _onBackendReachabilityChanged,
    );
    _hydrateSyncCacheImmediately();
    _restoreFromCacheAndLoad();
  }

  void _hydrateSyncCacheImmediately() {
    var cachedUser = Injection.dataCache.cachedProfile;
    var needsDeferredProfileSeed = false;
    if (cachedUser != null) {
      Injection.dataCache.bindOwner(cachedUser.id);
    } else {
      final syncUser = Injection.tokenStorage.getCachedUserSync();
      if (syncUser != null) {
        cachedUser = syncUser;
        Injection.dataCache.bindOwner(syncUser.id);
        needsDeferredProfileSeed = true;
      }
    }
    if (cachedUser != null) {
      final userSnapshot = cachedUser;
      // Defer notifier mutations until after the current build phase finishes
      // so listeners on ancestor widgets never call setState() during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (needsDeferredProfileSeed &&
            Injection.dataCache.cachedProfile == null) {
          Injection.dataCache.setProfile(userSnapshot);
        }
        Injection.currencyPreference.syncFromUser(userSnapshot);
      });
    }
    var cached = Injection.dataCache.overviewSnapshot;
    if (cached == null && cachedUser != null) {
      cached = Injection.dataCache.restorePersistedOverviewSync(
        Injection.tokenStorage,
        cachedUser.id,
      );
    }
    if (cached != null) {
      StartupPerf.mark(
        'overview_cached_paint',
        detail: 'cold_persisted=${cached.isPersistedColdSnapshot}',
      );
      StartupPerf.markOnce(
        'first_interactive_dashboard',
        detail:
            'source=${cached.isPersistedColdSnapshot ? "cached_persisted" : "cached_memory"}',
      );
      _summary = cached.summary;
      _activities = cached.activities;
      _groups = cached.groups;
      _hasMoreActivities = cached.activities.length >= _activityPageSize;
      _hasCachedContent = true;
      _isShowingColdSavedSnapshot = cached.isPersistedColdSnapshot;
      _lastUpdatedAt = cached.fetchedAt.year > 1971 ? cached.fetchedAt : null;
      _isLoading = false;
      if (!Injection.dataCache.isOverviewFresh(currency: cached.currency)) {
        _isRefreshing = true;
        _syncProgressLabel = cached.isPersistedColdSnapshot
            ? 'Showing saved view • Waking server & syncing...'
            : 'Refreshing balances...';
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelSyncTimers();
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
    if (_activeCancelToken != null && !_activeCancelToken!.isCancelled) {
      _activeCancelToken!.cancel('disposed');
    }
    Injection.dataCache.overviewVersion.removeListener(_onCacheInvalidated);
    Injection.currencyPreference.notifier.removeListener(
      _onCurrencyPrefChanged,
    );
    Injection.apiClient.backendReachableNotifier.removeListener(
      _onBackendReachabilityChanged,
    );
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      if (_isRefreshing) return;
      if (_refreshErrorMessage != null ||
          _errorMessage != null ||
          !Injection.dataCache.isOverviewFresh(currency: _summary.currency)) {
        _loadOverviewData();
      }
    }
  }

  void _onBackendReachabilityChanged() {
    if (!mounted) return;
    if (Injection.apiClient.isBackendReachable &&
        !_isRefreshing &&
        (_refreshErrorMessage != null ||
            (_errorMessage != null && !_isAuthError))) {
      _recoveryTimer?.cancel();
      _recoveryTimer = null;
      _recoveryAttemptCount = 0;
      _loadOverviewData();
    }
  }

  void _cancelSyncTimers() {
    _slowWakeStageTimer?.cancel();
    _slowWakeStageTimer = null;
    _retryButtonTimer?.cancel();
    _retryButtonTimer = null;
  }

  void _startSyncProgressTimers({required bool isColdWake}) {
    _cancelSyncTimers();
    _showSlowWakeRetryAction = false;
    _syncProgressLabel = isColdWake
        ? 'Showing saved view • Waking server & syncing...'
        : 'Refreshing balances...';

    if (ApiClient.isTestEnvironment) return;

    _slowWakeStageTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !_isRefreshing) return;
      setState(() {
        _syncProgressLabel = _hasCachedContent
            ? 'Showing saved view • Waking server...'
            : 'Waking server...';
      });
    });

    _retryButtonTimer = Timer(const Duration(seconds: 12), () {
      if (!mounted || !_isRefreshing) return;
      setState(() {
        _showSlowWakeRetryAction = true;
        _syncProgressLabel = _hasCachedContent
            ? 'Showing saved view • Server waking up...'
            : 'Server waking up...';
      });
    });
  }

  void _scheduleAutoRecoveryIfNeeded() {
    if (ApiClient.isTestEnvironment || !mounted || _isAuthError) return;
    if (_recoveryAttemptCount >= 3) return;
    _recoveryTimer?.cancel();
    const baseSeconds = [6, 15, 30];
    final delaySec =
        baseSeconds[_recoveryAttemptCount.clamp(0, baseSeconds.length - 1)];
    final jitterMs = Random().nextInt(1500);
    _recoveryAttemptCount++;
    _recoveryTimer = Timer(
      Duration(seconds: delaySec, milliseconds: jitterMs),
      () async {
        if (!mounted || _isRefreshing) return;
        final uri = Uri.tryParse(AppConfig.apiBaseUrl);
        final host = uri?.host ?? '';
        if (host.isNotEmpty &&
            host != 'localhost' &&
            host != '127.0.0.1' &&
            host != '10.0.2.2') {
          try {
            final resolved = await InternetAddress.lookup(host)
                .timeout(const Duration(seconds: 3));
            if (resolved.isEmpty) {
              _scheduleAutoRecoveryIfNeeded();
              return;
            }
          } catch (_) {
            _scheduleAutoRecoveryIfNeeded();
            return;
          }
        }
        if (mounted && !_isRefreshing) {
          unawaited(_loadOverviewData());
        }
      },
    );
  }

  void _onCacheInvalidated() {
    if (mounted) {
      _loadOverviewData(forceRefresh: true);
    }
  }

  void _onCurrencyPrefChanged() {
    final target = Injection.currencyPreference.current;
    if (!mounted || !_hasCachedContent) return;
    if (_summary.currency.toUpperCase() == target.toUpperCase()) return;
    if (_isRefreshing &&
        (_inFlightCurrency ?? '').toUpperCase() == target.toUpperCase()) {
      return;
    }
    _loadOverviewData(currencyOverride: target, forceRefresh: true);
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

    if (cached != null && mounted && !_hasCachedContent) {
      StartupPerf.mark(
        'overview_cached_paint',
        detail: 'cold_persisted=${cached.isPersistedColdSnapshot}',
      );
      StartupPerf.markOnce(
        'first_interactive_dashboard',
        detail:
            'source=${cached.isPersistedColdSnapshot ? "cached_persisted" : "cached_memory"}',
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
    } else if (!_hasCachedContent) {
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

    final normalizedCurrency = (requestedCurrency ?? _summary.currency)
        .toUpperCase();
    if (!forceRefresh &&
        _isRefreshing &&
        _inFlightCurrency == normalizedCurrency) {
      return;
    }

    if (forceRefresh &&
        _activeCancelToken != null &&
        !_activeCancelToken!.isCancelled) {
      _activeCancelToken!.cancel('superseded');
    }

    final cancelToken = CancelToken();
    _activeCancelToken = cancelToken;
    _inFlightCurrency = normalizedCurrency;
    _recoveryTimer?.cancel();
    _recoveryTimer = null;

    final seq = ++_loadSeq;
    final hasData = _hasCachedContent;
    final isColdSyncAttempt =
        _isShowingColdSavedSnapshot ||
        !Injection.dataCache.hasInitialOverviewSettled ||
        !Injection.apiClient.isBackendReachable;

    setState(() {
      _startSyncProgressTimers(isColdWake: isColdSyncAttempt);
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
      final cacheKey = 'overview_${requestedCurrency ?? 'auto'}';
      final attemptTimeout = isColdSyncAttempt
          ? _coldStartLoadTimeout
          : _loadTimeout;

      Future<ActivityOverviewBundle> executeFetchAttempt() {
        StartupPerf.startSpan('overview_sync_bundle');
        final completer = Completer<ActivityOverviewBundle>();
        final attemptCancel = CancelToken();
        cancelToken.whenCancel.then((_) {
          if (!attemptCancel.isCancelled) {
            attemptCancel.cancel('superseded');
          }
          if (!completer.isCompleted) {
            completer.completeError(
              ApiException('Request cancelled.', isCancelled: true),
            );
          }
        });
        final timer = Timer(attemptTimeout, () {
          if (!attemptCancel.isCancelled) {
            attemptCancel.cancel('timeout');
          }
          if (!completer.isCompleted) {
            completer.completeError(
              TimeoutException('Overview sync timed out'),
            );
          }
        });
        Injection.activityRepository
            .fetchActivityOverview(
              groupRepository: Injection.groupRepository,
              currency: requestedCurrency,
              limit: _activityPageSize,
              cancelToken: attemptCancel,
              receiveTimeout: attemptTimeout,
            )
            .then(
              (value) {
                if (!completer.isCompleted) {
                  completer.complete(value);
                }
              },
              onError: (Object err, StackTrace st) {
                if (!completer.isCompleted) {
                  completer.completeError(err, st);
                }
              },
            );
        return completer.future.whenComplete(() {
          timer.cancel();
          StartupPerf.endSpan('overview_sync_bundle');
        });
      }

      Future<ActivityOverviewBundle> executeFetchWithBoundedRetry() async {
        final sw = Stopwatch()..start();
        try {
          return await executeFetchAttempt();
        } on TimeoutException {
          if (cancelToken.isCancelled ||
              sw.elapsed >= const Duration(seconds: 35)) {
            rethrow;
          }
          final backoffMs = ApiClient.isTestEnvironment
              ? 40
              : 600 + Random().nextInt(300);
          await Future<void>.delayed(Duration(milliseconds: backoffMs));
          if (cancelToken.isCancelled) {
            throw ApiException('Request cancelled.', isCancelled: true);
          }
          return await executeFetchAttempt();
        } on ApiException catch (e) {
          if (cancelToken.isCancelled || e.isCancelled || !e.isRetryable) {
            rethrow;
          }
          if (e.isTimeout && sw.elapsed >= const Duration(seconds: 35)) {
            rethrow;
          }
          final backoffMs = ApiClient.isTestEnvironment
              ? 40
              : 600 + Random().nextInt(300);
          await Future<void>.delayed(Duration(milliseconds: backoffMs));
          if (cancelToken.isCancelled) {
            throw ApiException('Request cancelled.', isCancelled: true);
          }
          return await executeFetchAttempt();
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
        _cancelSyncTimers();
        _recoveryAttemptCount = 0;
        StartupPerf.mark(
          'overview_fresh_sync_done',
          detail: 'groups=${groups.length}',
        );
        StartupPerf.markOnce(
          'first_interactive_dashboard',
          detail: 'source=live groups=${groups.length}',
        );
        StartupPerf.mark(
          'balance_sync_done',
          detail: 'currency=${summary.currency}',
        );
        StartupPerf.mark(
          'group_sync_done',
          detail: 'source=overview count=${groups.length}',
        );
        StartupPerf.mark(
          'expense_sync_done',
          detail: 'source=overview count=${activities.length}',
        );
        setState(() {
          _summary = summary;
          _activities = activities;
          _hasMoreActivities = activities.length >= _activityPageSize;
          _groups = groups;
          _hasCachedContent = true;
          _isShowingColdSavedSnapshot = false;
          _showSlowWakeRetryAction = false;
          _lastUpdatedAt = DateTime.now();
          _isLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
          _refreshErrorMessage = null;
        });
      }
    } on TimeoutException {
      if (seq != _loadSeq || cancelToken.isCancelled) return;
      _handleLoadFailure(
        title: 'Request Timed Out',
        message: 'The server took too long to respond. Please check your connection and tap Try Again.',
        isAuth: false,
      );
      _scheduleAutoRecoveryIfNeeded();
    } catch (e) {
      if (seq != _loadSeq || cancelToken.isCancelled) return;
      if (e is ApiException) {
        if (e.isCancelled) return;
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
        } else {
          _scheduleAutoRecoveryIfNeeded();
        }
      } else {
        _handleLoadFailure(
          title: 'Unable to Load Overview',
          message: e.toString(),
          isAuth: false,
        );
        _scheduleAutoRecoveryIfNeeded();
      }
    } finally {
      if (seq == _loadSeq) {
        _cancelSyncTimers();
        _inFlightCurrency = null;
        Injection.dataCache.markInitialOverviewSettled();
        StartupPerf.markOverviewSettled();
      }
    }
  }

  void _handleLoadFailure({
    required String title,
    required String message,
    required bool isAuth,
  }) {
    _cancelSyncTimers();
    Injection.dataCache.markGroupsError();
    if (!mounted) return;
    if (_hasCachedContent && !isAuth) {
      setState(() {
        _isLoading = false;
        _isRefreshing = false;
        _showSlowWakeRetryAction = false;
        _refreshErrorMessage =
            'Could not refresh latest balances. Showing saved view.';
      });
    } else {
      setState(() {
        _isLoading = false;
        _isRefreshing = false;
        _showSlowWakeRetryAction = false;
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
    final itemTypeUpper = item.itemType.toUpperCase();
    if (itemTypeUpper == 'SETTLEMENT' ||
        itemTypeUpper == 'HISTORICAL_ADJUSTMENT') {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final isHist = itemTypeUpper == 'HISTORICAL_ADJUSTMENT';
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
                      isHist
                          ? Icons.history_edu_rounded
                          : Icons.handshake_rounded,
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
                          : (isHist
                                ? 'Historical Balance Adjustment'
                                : 'Settlement Recorded'),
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
              if (isHist) ...[
                const SizedBox(height: 6),
                Text(
                  'Your net contribution: ${item.userNetShare >= 0 ? '+' : '-'}${CurrencyConstants.formatAmount(item.userNetShare.abs(), item.currency)}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: item.userNetShare >= 0
                        ? AppColors.positive(isDark)
                        : AppColors.negative(isDark),
                  ),
                ),
              ],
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
                label: _syncProgressLabel,
                actionLabel: _showSlowWakeRetryAction ? 'Retry' : null,
                onActionTap: _showSlowWakeRetryAction
                    ? () => _loadOverviewData(forceRefresh: true)
                    : null,
              ),
            ),
          if (_refreshErrorMessage != null && !_isRefreshing)
            InlineRefreshErrorBanner(
              message: _refreshErrorMessage!,
              subtitle: _lastUpdatedAt != null
                  ? 'Last synced: ${_formatLastUpdated(_lastUpdatedAt!)}'
                  : null,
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
          if (_lastUpdatedAt != null)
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
