import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/financial/category_icon.dart';
import '../../core/widgets/financial/expense_row.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/inputs/app_text_field.dart';
import '../../core/di/injection.dart';
import '../../core/constants/api_constants.dart';
import '../../core/models/group_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/models/settlement_model.dart';
import '../../core/network/api_client.dart';
import '../../core/services/app_data_cache.dart';
import '../../core/utils/identity_utils.dart';
import '../expenses/split_preset_picker_modal.dart';
import '../analytics/spending_insights_screen.dart';
import 'group_appearance_picker.dart';
import 'group_members_screen.dart';
import 'splitwise_import_screen.dart';
import 'widgets/group_dashboard_widgets.dart';
import 'widgets/group_settings_sheet.dart';

class GroupDetailsScreen extends StatefulWidget {
  final GroupModel group;
  final int refreshTrigger;
  final VoidCallback onAddExpense;
  final Function(ExpenseModel) onExpenseTap;
  final Function(
    String debtorId,
    String debtorName,
    String creditorId,
    String creditorName,
    double amount,
    String currency,
  )?
  onSettleDebt;
  final VoidCallback? onSettleUp;
  final ValueChanged<GroupModel>? onGroupUpdated;
  final VoidCallback onBack;

  const GroupDetailsScreen({
    super.key,
    required this.group,
    this.refreshTrigger = 0,
    required this.onAddExpense,
    required this.onExpenseTap,
    this.onSettleDebt,
    this.onSettleUp,
    this.onGroupUpdated,
    required this.onBack,
  });

  @override
  State<GroupDetailsScreen> createState() => _GroupDetailsScreenState();
}

class _GroupDetailsScreenState extends State<GroupDetailsScreen> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  bool _isLoadingDetail = true;
  bool _isLoadingExpenses = true;
  bool _isRefreshing = false;
  bool _isLoadingMore = false;
  bool _isFilteringExpenses = false;
  bool _hasMoreExpenses = true;
  bool _showSearch = false;

  int _loadGeneration = 0;
  int _filterGeneration = 0;

  String? _detailErrorMessage;
  String? _expenseErrorMessage;
  String? _currentUserId;
  GroupDetailModel? _groupDetail;
  List<ExpenseModel> _expenses = [];
  List<SettlementModel> _settlements = [];
  List<HistoricalAdjustmentModel> _historicalAdjustments = [];
  List<GroupInvitationModel> _pendingInvitations = [];

  String _historyTab = 'ALL'; // 'ALL' | 'EXPENSES' | 'PAYMENTS'
  String? _filterCategory;
  String? _filterParticipantId;
  DateTimeRange? _filterDateRange;
  String _sortBy = 'date_desc';

  static const int _pageSize = 20;

  static const List<String> _monthNames = [
    '',
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  static const List<String> _expenseCategories = [
    'FOOD',
    'GROCERIES',
    'TRAVEL',
    'UTILITIES',
    'RENT',
    'ENTERTAINMENT',
    'SHOPPING',
    'HEALTHCARE',
    'GENERAL',
  ];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _hydrateFromCacheAndLoad();
  }

  @override
  void didUpdateWidget(covariant GroupDetailsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group.id != widget.group.id) {
      _loadGeneration++;
      _filterGeneration++;
      _searchDebounce?.cancel();
      _searchController.clear();
      _showSearch = false;
      _filterCategory = null;
      _filterParticipantId = null;
      _filterDateRange = null;
      _sortBy = 'date_desc';
      _hydrateFromCacheAndLoad();
    } else if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      _loadData(forceRefresh: true);
    }
  }

  void _hydrateFromCacheAndLoad() {
    _currentUserId = Injection.dataCache.cachedProfile?.id;
    final cachedSnap = Injection.dataCache.cachedGroupDashboard(
      widget.group.id,
    );
    if (cachedSnap != null) {
      _groupDetail = cachedSnap.detail;
      _expenses = List<ExpenseModel>.from(cachedSnap.firstPageExpenses);
      _settlements = List<SettlementModel>.from(cachedSnap.settlements);
      _historicalAdjustments = List<HistoricalAdjustmentModel>.from(
        cachedSnap.historicalAdjustments,
      );
      _pendingInvitations = List<GroupInvitationModel>.from(
        cachedSnap.pendingInvitations,
      );
      _hasMoreExpenses = cachedSnap.hasMoreExpenses;
      _isLoadingDetail = false;
      _isLoadingExpenses = false;
      _detailErrorMessage = null;
      _expenseErrorMessage = null;
      if (!Injection.dataCache.isGroupDashboardFresh(widget.group.id)) {
        _loadData();
      }
      return;
    }

    _groupDetail = null;
    _expenses = [];
    _settlements = [];
    _historicalAdjustments = [];
    _pendingInvitations = [];
    _hasMoreExpenses = true;
    _isLoadingDetail = true;
    _isLoadingExpenses = true;
    _detailErrorMessage = null;
    _expenseErrorMessage = null;
    _loadData();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 280) {
      _loadMoreExpenses();
    }
  }

  bool get _hasActiveFiltersOrSort =>
      _searchController.text.trim().isNotEmpty ||
      (_filterCategory != null && _filterCategory!.isNotEmpty) ||
      (_filterParticipantId != null && _filterParticipantId!.isNotEmpty) ||
      _filterDateRange != null ||
      _sortBy != 'date_desc';

  String? get _callerRole {
    final uid = _currentUserId;
    if (uid == null || uid.isEmpty) return null;
    final fromMembers = _groupDetail?.members
        .where((m) => m.userId == uid)
        .firstOrNull
        ?.role;
    if (fromMembers != null && fromMembers.isNotEmpty) return fromMembers;
    if ((_groupDetail?.group ?? widget.group).createdBy == uid) return 'OWNER';
    return null;
  }

  bool get _canManageGroup => _callerRole == 'OWNER' || _callerRole == 'ADMIN';

  List<GroupDebtEdge> get _effectiveDebts {
    final detail = _groupDetail;
    if (detail == null) return const [];
    final activeGroup = detail.group;
    if (activeGroup.simplifyDebts && detail.simplifiedDebts.isNotEmpty) {
      return detail.simplifiedDebts
          .map(
            (s) => GroupDebtEdge(
              debtorId: s.debtorId,
              debtorName: s.debtorName,
              creditorId: s.creditorId,
              creditorName: s.creditorName,
              amount: s.amount,
              currency: s.currency,
            ),
          )
          .toList();
    }
    return detail.bilateralDebts
        .map(
          (b) => GroupDebtEdge(
            debtorId: b.debtorId,
            debtorName: b.debtorName,
            creditorId: b.creditorId,
            creditorName: b.creditorName,
            amount: b.amount,
            currency: b.currency,
          ),
        )
        .toList();
  }

  double get _currentUserNetBalance {
    final uid = _currentUserId;
    if (uid == null || uid.isEmpty)
      return (_groupDetail?.group ?? widget.group).netBalance;
    final fromDetail = _groupDetail?.netBalances
        .where((nb) => nb.userId == uid)
        .firstOrNull
        ?.netBalance;
    return fromDetail ?? (_groupDetail?.group ?? widget.group).netBalance;
  }

  bool _isExpenseConvertibleFallback(ExpenseModel e, String groupCurrency) {
    final gCurr = groupCurrency.toUpperCase().trim();
    final eCurr = e.currency.toUpperCase().trim();
    if (eCurr == gCurr) return true;
    final src = e.exchangeRateSource.toUpperCase().trim();
    return e.exchangeRate != 1.0 &&
        src != 'DEFAULT' &&
        src != 'UNAVAILABLE_FALLBACK' &&
        src != 'SNAPSHOT_FALLBACK';
  }

  double _totalLoadedExpensesFor(GroupModel activeGroup) {
    final gCurr = activeGroup.currency.toUpperCase().trim();
    return _expenses
        .where((e) => e.transactionType.toUpperCase() == 'EXPENSE')
        .where((e) => _isExpenseConvertibleFallback(e, gCurr))
        .fold(0.0, (sum, e) {
          final eCurr = e.currency.toUpperCase().trim();
          return sum + (eCurr == gCurr ? e.totalAmount : e.baseCurrencyAmount);
        });
  }

  bool _hasUnconvertedFallbackExpenses(GroupModel activeGroup) {
    final gCurr = activeGroup.currency.toUpperCase().trim();
    return _expenses
        .where((e) => e.transactionType.toUpperCase() == 'EXPENSE')
        .any((e) => !_isExpenseConvertibleFallback(e, gCurr));
  }

  Future<List<ExpenseModel>> _fetchExpensePage({required int offset}) async {
    final q = _searchController.text.trim();
    if (!_hasActiveFiltersOrSort) {
      return Injection.expenseRepository.listGroupExpenses(
        widget.group.id,
        limit: _pageSize,
        offset: offset,
      );
    }

    try {
      final serverResults = await Injection.expenseRepository
          .queryGroupExpenses(
            widget.group.id,
            limit: _pageSize,
            offset: offset,
            q: q.isEmpty ? null : q,
            category: _filterCategory,
            startDate: _filterDateRange?.start,
            endDate: _filterDateRange?.end,
            participantId: _filterParticipantId,
            sortBy: _sortBy,
          );
      return _applyLocalFilterAndSort(serverResults, applyFilter: false);
    } catch (_) {
      final fallback = await Injection.expenseRepository.listGroupExpenses(
        widget.group.id,
        limit: 100,
        offset: 0,
      );
      final filtered = _applyLocalFilterAndSort(fallback, applyFilter: true);
      if (offset >= filtered.length) return const <ExpenseModel>[];
      final end = (offset + _pageSize).clamp(0, filtered.length);
      return filtered.sublist(offset, end);
    }
  }

  List<ExpenseModel> _applyLocalFilterAndSort(
    List<ExpenseModel> source, {
    required bool applyFilter,
  }) {
    final query = _searchController.text.trim().toLowerCase();
    Iterable<ExpenseModel> items = source;

    if (applyFilter) {
      if (query.isNotEmpty) {
        items = items.where(
          (e) =>
              e.description.toLowerCase().contains(query) ||
              (e.notes?.toLowerCase().contains(query) ?? false) ||
              e.category.toLowerCase().contains(query) ||
              e.creatorName.toLowerCase().contains(query) ||
              e.payers.any((p) => p.fullName.toLowerCase().contains(query)),
        );
      }
      if (_filterCategory != null && _filterCategory!.isNotEmpty) {
        final targetCat = _filterCategory!.toUpperCase();
        items = items.where((e) => e.category.toUpperCase() == targetCat);
      }
      if (_filterParticipantId != null && _filterParticipantId!.isNotEmpty) {
        final pid = _filterParticipantId!;
        items = items.where(
          (e) =>
              e.payers.any((p) => p.userId == pid) ||
              e.splits.any((s) => s.userId == pid),
        );
      }
      if (_filterDateRange != null) {
        final start = DateTime(
          _filterDateRange!.start.year,
          _filterDateRange!.start.month,
          _filterDateRange!.start.day,
        );
        final end = DateTime(
          _filterDateRange!.end.year,
          _filterDateRange!.end.month,
          _filterDateRange!.end.day,
          23,
          59,
          59,
        );
        items = items.where(
          (e) => !e.expenseDate.isBefore(start) && !e.expenseDate.isAfter(end),
        );
      }
    }

    final list = items.toList();
    switch (_sortBy) {
      case 'date_asc':
        list.sort((a, b) {
          final cmp = a.expenseDate.compareTo(b.expenseDate);
          return cmp != 0 ? cmp : a.createdAt.compareTo(b.createdAt);
        });
        break;
      case 'amount_desc':
        list.sort(
          (a, b) => b.baseCurrencyAmount.compareTo(a.baseCurrencyAmount),
        );
        break;
      case 'amount_asc':
        list.sort(
          (a, b) => a.baseCurrencyAmount.compareTo(b.baseCurrencyAmount),
        );
        break;
      case 'date_desc':
      default:
        list.sort((a, b) {
          final cmp = b.expenseDate.compareTo(a.expenseDate);
          return cmp != 0 ? cmp : b.createdAt.compareTo(a.createdAt);
        });
        break;
    }
    return list;
  }

  String _friendlyErrorMessage(Object error) {
    if (error is TimeoutException) {
      return 'Request timed out. Check your connection and try again.';
    }
    if (error is ApiException) {
      return error.message;
    }
    return 'Unable to load group data. Please try again.';
  }

  Future<void> _loadData({bool forceRefresh = false}) async {
    final targetGroupId = widget.group.id;
    if (!forceRefresh &&
        !_hasActiveFiltersOrSort &&
        _groupDetail != null &&
        _detailErrorMessage == null &&
        _expenseErrorMessage == null &&
        Injection.dataCache.isGroupDashboardFresh(targetGroupId)) {
      return;
    }

    final gen = ++_loadGeneration;
    final ownerAtStart = Injection.dataCache.ownerKey;
    final hasAnyCachedData = _groupDetail != null || _expenses.isNotEmpty;

    setState(() {
      if (hasAnyCachedData) {
        _isRefreshing = true;
      }
      if (_groupDetail == null) {
        _isLoadingDetail = true;
        _detailErrorMessage = null;
      }
      if (_expenses.isEmpty) {
        _isLoadingExpenses = true;
        _expenseErrorMessage = null;
      }
    });

    const timeout = Duration(seconds: 22);

    bool isStaleRequest() {
      if (!mounted ||
          gen != _loadGeneration ||
          widget.group.id != targetGroupId) {
        return true;
      }
      final currentOwner = Injection.dataCache.ownerKey;
      if (ownerAtStart != null &&
          currentOwner != null &&
          ownerAtStart != currentOwner) {
        return true;
      }
      return false;
    }

    // Resolve user ID lazily only when missing/placeholder so local I/O never blocks network requests.
    Future<String?> resolveUserIdIfNeeded() async {
      final cachedId = Injection.dataCache.cachedProfile?.id ?? _currentUserId;
      if (cachedId != null && !isPlaceholderUserId(cachedId)) {
        return cachedId;
      }
      try {
        final user = await resolveAuthenticatedUser().timeout(timeout);
        return user?.id;
      } catch (_) {
        return cachedId;
      }
    }

    if (!_hasActiveFiltersOrSort) {
      try {
        final dedupeKey =
            'group_dashboard_${ownerAtStart ?? 'anon'}_$targetGroupId';
        final results = await Injection.dataCache.deduplicate<List<dynamic>>(
          dedupeKey,
          () => Future.wait<dynamic>([
            resolveUserIdIfNeeded(),
            Injection.groupRepository
                .getGroupDashboard(targetGroupId, expenseLimit: _pageSize)
                .timeout(timeout),
          ]),
        );
        if (isStaleRequest()) return;

        final uid = results[0] as String?;
        final dash = results[1] as GroupDashboardModel;
        final pendingInvites = dash.pendingInvitations
            .where((i) => i.status == 'PENDING')
            .toList();

        Injection.dataCache.setGroupDashboard(
          targetGroupId,
          GroupDashboardSnapshot(
            detail: dash.detail,
            firstPageExpenses: dash.expenses,
            hasMoreExpenses: dash.hasMoreExpenses,
            pendingInvitations: pendingInvites,
            settlements: dash.settlements,
            historicalAdjustments: dash.historicalAdjustments,
            fetchedAt: DateTime.now(),
          ),
        );

        setState(() {
          _currentUserId = uid ?? _currentUserId;
          _groupDetail = dash.detail;
          _expenses = dash.expenses;
          _settlements = dash.settlements;
          _historicalAdjustments = dash.historicalAdjustments;
          _hasMoreExpenses = dash.hasMoreExpenses;
          _pendingInvitations = pendingInvites;
          _isLoadingDetail = false;
          _isLoadingExpenses = false;
          _isRefreshing = false;
          _isFilteringExpenses = false;
          _detailErrorMessage = null;
          _expenseErrorMessage = null;
        });
        return;
      } on ApiException catch (e) {
        if (isStaleRequest()) return;
        // Graceful fallback only if server doesn't expose composite /dashboard yet
        if (e.statusCode != 404) {
          final friendly = _friendlyErrorMessage(e);
          setState(() {
            _isLoadingDetail = false;
            _isLoadingExpenses = false;
            _isRefreshing = false;
            _isFilteringExpenses = false;
            if (_groupDetail == null) _detailErrorMessage = friendly;
            if (_expenses.isEmpty) _expenseErrorMessage = friendly;
          });
          return;
        }
      } catch (e) {
        if (isStaleRequest()) return;
        final friendly = _friendlyErrorMessage(e);
        setState(() {
          _isLoadingDetail = false;
          _isLoadingExpenses = false;
          _isRefreshing = false;
          _isFilteringExpenses = false;
          if (_groupDetail == null) _detailErrorMessage = friendly;
          if (_expenses.isEmpty) _expenseErrorMessage = friendly;
        });
        return;
      }
    }

    // Parallel independent section loading (filtered/sorted view or 404 fallback)
    GroupDetailModel? loadedDetail;
    Object? detailErr;
    List<ExpenseModel>? loadedExpenses;
    Object? expenseErr;
    List<SettlementModel>? loadedSettlements;
    String? resolvedUid = await resolveUserIdIfNeeded();
    if (isStaleRequest()) return;

    await Future.wait<void>([
      () async {
        try {
          loadedDetail = await Injection.groupRepository
              .getGroupDetails(targetGroupId)
              .timeout(timeout);
        } catch (err) {
          detailErr = err;
        }
      }(),
      () async {
        try {
          loadedExpenses = await _fetchExpensePage(offset: 0).timeout(timeout);
        } catch (err) {
          expenseErr = err;
        }
      }(),
      () async {
        try {
          loadedSettlements = await Injection.settlementRepository
              .listGroupSettlements(targetGroupId)
              .timeout(timeout);
        } catch (_) {
          // Non-blocking fallback for older backend deployments.
        }
      }(),
    ]);

    if (isStaleRequest()) return;

    if (!_hasActiveFiltersOrSort &&
        loadedDetail != null &&
        loadedExpenses != null) {
      Injection.dataCache.setGroupDashboard(
        targetGroupId,
        GroupDashboardSnapshot(
          detail: loadedDetail!,
          firstPageExpenses: loadedExpenses!,
          hasMoreExpenses: loadedExpenses!.length >= _pageSize,
          pendingInvitations: _pendingInvitations,
          settlements: loadedSettlements ?? _settlements,
          historicalAdjustments: _historicalAdjustments,
          fetchedAt: DateTime.now(),
        ),
      );
    }

    setState(() {
      _currentUserId = resolvedUid ?? _currentUserId;
      if (loadedDetail != null) {
        _groupDetail = loadedDetail;
        _detailErrorMessage = null;
      } else if (_groupDetail == null && detailErr != null) {
        _detailErrorMessage = _friendlyErrorMessage(detailErr!);
      }
      if (loadedExpenses != null) {
        _expenses = loadedExpenses!;
        _hasMoreExpenses = loadedExpenses!.length >= _pageSize;
        _expenseErrorMessage = null;
      } else if (_expenses.isEmpty && expenseErr != null) {
        _expenseErrorMessage = _friendlyErrorMessage(expenseErr!);
      }
      if (loadedSettlements != null) {
        _settlements = loadedSettlements!;
      }
      _isLoadingDetail = false;
      _isLoadingExpenses = false;
      _isRefreshing = false;
      _isFilteringExpenses = false;
    });
  }

  Future<void> _reloadFilteredExpenses() async {
    if (!mounted) return;
    final targetGroupId = widget.group.id;
    final fGen = ++_filterGeneration;
    setState(() {
      _isFilteringExpenses = true;
      _expenseErrorMessage = null;
    });
    try {
      final page = await _fetchExpensePage(offset: 0)
          .timeout(const Duration(seconds: 20));
      if (!mounted ||
          fGen != _filterGeneration ||
          widget.group.id != targetGroupId) {
        return;
      }
      setState(() {
        _expenses = page;
        _hasMoreExpenses = page.length >= _pageSize;
        _isFilteringExpenses = false;
        _isLoadingExpenses = false;
      });
    } catch (_) {
      if (!mounted ||
          fGen != _filterGeneration ||
          widget.group.id != targetGroupId) {
        return;
      }
      setState(() {
        _expenses = _applyLocalFilterAndSort(_expenses, applyFilter: true);
        _isFilteringExpenses = false;
        _isLoadingExpenses = false;
      });
    }
  }

  Future<void> _loadMoreExpenses() async {
    if (_isLoadingMore ||
        !_hasMoreExpenses ||
        _isFilteringExpenses ||
        _isLoadingExpenses ||
        _expenses.isEmpty ||
        _expenseErrorMessage != null) {
      return;
    }
    final targetGroupId = widget.group.id;
    final gen = _loadGeneration;
    final fGen = _filterGeneration;
    setState(() => _isLoadingMore = true);
    try {
      final more = await _fetchExpensePage(offset: _expenses.length)
          .timeout(const Duration(seconds: 20));
      if (!mounted ||
          gen != _loadGeneration ||
          fGen != _filterGeneration ||
          widget.group.id != targetGroupId) {
        return;
      }
      final existingIds = _expenses.map((e) => e.id).toSet();
      final appended = more.where((e) => !existingIds.contains(e.id)).toList();
      setState(() {
        _expenses.addAll(appended);
        _hasMoreExpenses = more.length >= _pageSize && appended.isNotEmpty;
        _isLoadingMore = false;
      });
    } catch (_) {
      if (mounted &&
          gen == _loadGeneration &&
          widget.group.id == targetGroupId) {
        setState(() => _isLoadingMore = false);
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
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
          final accent = AppColors.accent(isDark);
          final hasPreview = resolvedPreview != null;
          final canConfirm =
              resolvedPreview != null && !resolvedPreview!.isAlreadyMember;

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
                    style: AppTypography.bodyMedium(isDark)
                        .copyWith(fontSize: 12),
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
                      if (resolvedPreview != null ||
                          resultState != null ||
                          inlineError != null) {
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
                      style: TextStyle(
                        color: AppColors.negative(isDark),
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
                        color:
                            (resolvedPreview!.isRegistered
                                    ? AppColors.positive(isDark)
                                    : (resolvedPreview!.isAlreadyMember
                                          ? AppColors.infoCol(isDark)
                                          : AppColors.warningCol(isDark)))
                                .withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color:
                              (resolvedPreview!.isRegistered
                                      ? AppColors.positive(isDark)
                                      : (resolvedPreview!.isAlreadyMember
                                            ? AppColors.infoCol(isDark)
                                            : AppColors.warningCol(isDark)))
                                  .withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (resolvedPreview!.isRegistered &&
                              resolvedPreview!.fullName != null)
                            UserAvatar(
                              name: resolvedPreview!.fullName!,
                              size: 38,
                            )
                          else
                            Icon(
                              resolvedPreview!.isAlreadyMember
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.mark_email_unread_outlined,
                              color: resolvedPreview!.isAlreadyMember
                                  ? AppColors.infoCol(isDark)
                                  : AppColors.warningCol(isDark),
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  resolvedPreview!.isRegistered
                                      ? (resolvedPreview!.fullName ??
                                            resolvedPreview!.email)
                                      : (resolvedPreview!.isAlreadyMember
                                            ? '${resolvedPreview!.fullName ?? resolvedPreview!.email} (Already in group)'
                                            : resolvedPreview!.email),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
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
                        color:
                            (resultState!.isAdded
                                    ? AppColors.positive(isDark)
                                    : AppColors.warningCol(isDark))
                                .withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color:
                              (resultState!.isAdded
                                      ? AppColors.positive(isDark)
                                      : AppColors.warningCol(isDark))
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
                            color: resultState!.isAdded
                                ? AppColors.positive(isDark)
                                : AppColors.warningCol(isDark),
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
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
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
                          foregroundColor: AppColors.onAccent(isDark),
                        ),
                        icon: isResolving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.search_rounded, size: 18),
                        label: Text(
                          isResolving
                              ? 'Looking up account...'
                              : 'Find Account Holder',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        onPressed: isResolving
                            ? null
                            : () async {
                                final rawEmail = emailController.text
                                    .trim()
                                    .toLowerCase();
                                if (!emailRegex.hasMatch(rawEmail)) {
                                  setSheetState(() {
                                    inlineError =
                                        'Please enter a valid email address';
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
                                  final lookup = await Injection.groupRepository
                                      .resolveGroupMember(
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
                          foregroundColor: AppColors.onAccent(isDark),
                        ),
                        icon: isAdding
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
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
                                final rawEmail = resolvedPreview!.email
                                    .trim()
                                    .toLowerCase();
                                setSheetState(() {
                                  isAdding = true;
                                  inlineError = null;
                                });
                                try {
                                  final res = await Injection.groupRepository
                                      .addGroupMember(
                                        groupId: widget.group.id,
                                        email: rawEmail,
                                      );
                                  Injection.dataCache.invalidateAfterMutation();
                                  await _loadData(forceRefresh: true);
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
                                  if (e is ApiException &&
                                      e.statusCode == 409) {
                                    Injection.dataCache
                                        .invalidateAfterMutation();
                                    await _loadData(forceRefresh: true);
                                    if (sheetContext.mounted) {
                                      setSheetState(() {
                                        inlineError = 'This email is already an active member of this group.';
                                      });
                                    }
                                  } else if (sheetContext.mounted) {
                                    setSheetState(
                                      () => inlineError = e.toString(),
                                    );
                                  }
                                }
                              },
                      ),
                    ),
                  const SizedBox(height: AppSpacing.xs),
                  Center(
                    child: TextButton.icon(
                      icon: const Icon(Icons.link_rounded, size: 16),
                      label: const Text(
                        'Or share invite code / manage pending invites',
                      ),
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
    bool startedInviteFetch = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
          final inviteLink = ApiConstants.groupInviteLink(
            widget.group.inviteCode,
          );

          if (!startedInviteFetch) {
            startedInviteFetch = true;
            Injection.groupRepository
                .listInvitations(widget.group.id)
                .then((invs) {
                  if (sheetContext.mounted) {
                    setSheetState(() {
                      invitations = invs;
                      loadingInvites = false;
                    });
                  }
                })
                .catchError((_) {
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
                      Text(
                        'Invite to ${widget.group.name}',
                        style: AppTypography.titleLarge(isDark),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),

                  // Shareable Link Section
                  Card(
                    color: isDark
                        ? AppColors.darkCard
                        : AppColors.lightCardSubtle,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.link_rounded,
                                color: AppColors.accent(isDark),
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'Shareable Group Invite Link',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            inviteLink,
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.textMutedCol(isDark),
                              fontFamily: 'monospace',
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                ),
                                icon: const Icon(Icons.copy_rounded, size: 16),
                                label: const Text(
                                  'Copy Link',
                                  style: TextStyle(fontSize: 12),
                                ),
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(text: inviteLink),
                                  );
                                  AppSnackbar.showSuccess(
                                    sheetContext,
                                    'Shareable invite link copied to clipboard!',
                                  );
                                },
                              ),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                ),
                                icon: const Icon(Icons.share_rounded, size: 16),
                                label: const Text(
                                  'Share Link',
                                  style: TextStyle(fontSize: 12),
                                ),
                                onPressed: () {
                                  SharePlus.instance.share(
                                    ShareParams(
                                      text:
                                          'Join "${widget.group.name}" on EvenBill: $inviteLink\nInvite Code: ${widget.group.inviteCode}',
                                      subject:
                                          'Join ${widget.group.name} on EvenBill',
                                    ),
                                  );
                                },
                              ),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.vpn_key_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  'Code: ${widget.group.inviteCode}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(
                                      text: widget.group.inviteCode,
                                    ),
                                  );
                                  AppSnackbar.showSuccess(
                                    sheetContext,
                                    'Invite code copied!',
                                  );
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
                  Text(
                    'Or Send Email Invitation',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontSize: 13),
                  ),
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
                                    AppSnackbar.showError(
                                      sheetContext,
                                      'Please enter a valid email address',
                                    );
                                    return;
                                  }

                                  setSheetState(() => isInviting = true);
                                  try {
                                    final inv = await Injection.groupRepository
                                        .createInvitation(
                                          groupId: widget.group.id,
                                          email: email,
                                        );
                                    emailController.clear();
                                    setSheetState(() {
                                      final existingIdx = invitations.indexWhere(
                                        (i) => i.id == inv.id,
                                      );
                                      if (existingIdx >= 0) {
                                        invitations[existingIdx] = inv;
                                      } else {
                                        invitations.insert(0, inv);
                                      }
                                      isInviting = false;
                                    });
                                    if (sheetContext.mounted) {
                                      if (inv.emailDelivered == true) {
                                        AppSnackbar.showSuccess(
                                          sheetContext,
                                          'Invitation email sent to $email!',
                                        );
                                      } else if (inv.emailDeliveryStatus ==
                                          'FAILED') {
                                        AppSnackbar.showWarning(
                                          sheetContext,
                                          inv.emailDeliveryMessage ??
                                              'Invitation saved, but email delivery failed. Share the link or code below.',
                                        );
                                      } else {
                                        AppSnackbar.showInfo(
                                          sheetContext,
                                          inv.emailDeliveryMessage ??
                                              'Invitation created for $email. Share the invite link or code below so they can join.',
                                        );
                                      }
                                    }
                                  } catch (e) {
                                    setSheetState(() => isInviting = false);
                                    if (sheetContext.mounted) {
                                      AppSnackbar.showError(
                                        sheetContext,
                                        'Failed to send invite: $e',
                                      );
                                    }
                                  }
                                },
                          child: isInviting
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppColors.onAccent(isDark),
                                  ),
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
                      Text(
                        'Sent Invitations (${invitations.length})',
                        style: AppTypography.labelLarge(isDark),
                      ),
                      if (loadingInvites)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),

                  if (!loadingInvites && invitations.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12.0),
                      child: Text(
                        'No invitations pending.',
                        style: TextStyle(
                          color: AppColors.textMutedCol(isDark),
                          fontSize: 12,
                        ),
                      ),
                    )
                  else
                    ...invitations.map((inv) {
                      final isDarkDialog =
                          Theme.of(sheetContext).brightness == Brightness.dark;
                      Color statusColor = AppColors.warningCol(isDarkDialog);
                      if (inv.isAccepted)
                        statusColor = AppColors.positive(isDarkDialog);
                      if (inv.isExpired)
                        statusColor = AppColors.textMutedCol(isDarkDialog);
                      if (inv.isRevoked)
                        statusColor = AppColors.negative(isDarkDialog);

                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          inv.isAccepted
                              ? Icons.check_circle_rounded
                              : (inv.isExpired || inv.isRevoked
                                    ? Icons.cancel_outlined
                                    : Icons.hourglass_top_rounded),
                          color: statusColor,
                          size: 20,
                        ),
                        title: Text(
                          inv.email,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        subtitle: Text(
                          'Status: ${inv.status} • Expires: ${inv.expiresAt.toIso8601String().substring(0, 10)}',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppColors.textMutedCol(isDarkDialog),
                          ),
                        ),
                        trailing: inv.isPending
                            ? TextButton(
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.negative(
                                    isDarkDialog,
                                  ),
                                ),
                                onPressed: () {
                                  _confirmRevokeInvitation(
                                    sheetContext,
                                    inv,
                                    () {
                                      setSheetState(() {
                                        final idx = invitations.indexWhere(
                                          (i) => i.id == inv.id,
                                        );
                                        if (idx >= 0) {
                                          invitations[idx] = inv.copyWith(
                                            status: 'REVOKED',
                                          );
                                        }
                                      });
                                    },
                                  );
                                },
                                child: const Text(
                                  'Revoke',
                                  style: TextStyle(fontSize: 11),
                                ),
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

  Future<void> _confirmRevokeInvitation(
    BuildContext context,
    GroupInvitationModel inv,
    VoidCallback onSuccess,
  ) async {
    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.unsubscribe_outlined,
      title: 'Revoke Invitation?',
      message:
          'Are you sure you want to cancel the invitation for ${inv.email}?',
      cancelLabel: 'Back',
      confirmLabel: 'Revoke',
      isDestructive: true,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await Injection.groupRepository.revokeInvitation(inv.id);
      if (context.mounted) {
        AppSnackbar.showSuccess(
          context,
          'Invitation for ${inv.email} revoked.',
        );
      }
      onSuccess();
    } catch (e) {
      if (context.mounted) {
        AppSnackbar.showError(context, 'Failed to revoke: $e');
      }
    }
  }

  ({
    double totalExpenses,
    int expenseCount,
    bool totalIsPartial,
    bool hasUnconvertedCurrencies,
  })
  _computeGroupTotals(GroupModel activeGroup) {
    final hasServerTotal = _groupDetail?.totalExpensesAmount != null;
    final totalExpenses = hasServerTotal
        ? _groupDetail!.totalExpensesAmount!
        : _totalLoadedExpensesFor(activeGroup);
    final hasUnconvertedFallback =
        !hasServerTotal && _hasUnconvertedFallbackExpenses(activeGroup);
    final totalIsPartial =
        (!hasServerTotal && _hasMoreExpenses) || hasUnconvertedFallback;
    final totalExpenseCount =
        _groupDetail?.expenseCount ??
        (_expenses.length + _historicalAdjustments.length);
    return (
      totalExpenses: totalExpenses,
      expenseCount: totalExpenseCount,
      totalIsPartial: totalIsPartial,
      hasUnconvertedCurrencies: hasUnconvertedFallback,
    );
  }

  Future<void> _openSplitwiseImport(BuildContext context) async {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final imported = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => SplitwiseImportScreen(initialGroup: activeGroup),
      ),
    );
    if (imported == true && mounted) {
      Injection.dataCache.invalidateAfterMutation();
      await _loadData(forceRefresh: true);
    }
  }

  void _showGroupOptions(BuildContext context) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final totals = _computeGroupTotals(activeGroup);

    showGroupSettingsSheet(
      context: context,
      group: activeGroup,
      callerRole: _callerRole,
      memberCount: _groupDetail?.members.length ?? activeGroup.memberCount,
      totalExpenses: totals.totalExpenses,
      expenseCount: totals.expenseCount,
      totalIsPartial: totals.totalIsPartial,
      hasUnconvertedCurrencies: totals.hasUnconvertedCurrencies,
      isSummaryLoading: _isLoadingDetail && _groupDetail == null,
      pendingInvitations: _pendingInvitations,
      onEditGroup: () => _showEditGroupDialog(context),
      onInviteMembers: () => _showInviteSheet(context),
      onOpenSplitPresets: () => _showSplitPresetsSheet(context),
      onImportCsv: _canManageGroup
          ? () => _openSplitwiseImport(context)
          : null,
      onLeaveGroup: () => _confirmLeaveGroup(context),
      onDeleteGroup: () => _confirmDeleteGroup(context),
    );
  }

  Future<void> _confirmLeaveGroup(BuildContext context) async {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final uid = _currentUserId;
    if (uid == null || uid.isEmpty) return;

    final balances = _groupDetail?.netBalances ?? const <NetBalanceModel>[];
    NetBalanceModel? callerBal;
    for (final b in balances) {
      if (b.userId == uid) {
        callerBal = b;
        break;
      }
    }
    final netAmt = callerBal?.netBalance ?? 0.0;
    if (netAmt.abs() > 0.01) {
      final curr = callerBal?.currency ?? activeGroup.currency;
      final balanceText = netAmt < 0
          ? 'You currently owe $curr ${netAmt.abs().toStringAsFixed(2)}'
          : 'You are currently owed $curr ${netAmt.toStringAsFixed(2)}';
      await showEvenBillBottomSheet<void>(
        context: context,
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const EvenBillBottomSheetHeader(
              icon: Icons.account_balance_wallet_outlined,
              title: 'Cannot Leave Group Yet',
            ),
            const SizedBox(height: 10),
            Text(
              '$balanceText in "${activeGroup.name}". Settle all balances in this group to 0 before leaving.',
              style: const TextStyle(fontSize: 14, height: 1.45),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 46,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Got it'),
              ),
            ),
          ],
        ),
      );
      return;
    }

    final members = _groupDetail?.members ?? const <GroupMemberModel>[];
    final activeOwners = members.where((m) => m.role == 'OWNER').toList();
    final isSoleOwnerWithOthers =
        _callerRole == 'OWNER' &&
        activeOwners.length <= 1 &&
        members.length > 1;

    if (isSoleOwnerWithOthers) {
      await showEvenBillBottomSheet<void>(
        context: context,
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const EvenBillBottomSheetHeader(
              icon: Icons.admin_panel_settings_outlined,
              title: 'Transfer Ownership First',
            ),
            const SizedBox(height: 10),
            Text(
              'You are the only active owner of "${activeGroup.name}". Transfer ownership to another member from Members, or archive/delete the group from Group Settings.',
              style: const TextStyle(fontSize: 14, height: 1.45),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Close'),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openMembersScreen(context);
                      },
                      child: const Text('Open Members'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
      return;
    }

    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.exit_to_app_rounded,
      title: 'Leave Group?',
      message:
          'Are you sure you want to leave "${activeGroup.name}"? Your past expenses remain recorded accurately on the group ledger.',
      confirmLabel: 'Leave',
      isDestructive: true,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await Injection.groupRepository.removeGroupMember(
        groupId: activeGroup.id,
        userId: uid,
      );
      Injection.dataCache.onGroupDeleted(activeGroup.id);
      if (context.mounted) {
        AppSnackbar.showInfo(context, 'You left ${activeGroup.name}.');
        widget.onBack();
      }
    } catch (e) {
      if (context.mounted) {
        final msg = e is ApiException ? e.message : 'Failed to leave group: $e';
        AppSnackbar.showError(context, msg);
      }
    }
  }

  void _openMembersScreen(BuildContext context) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final members = _groupDetail?.members ?? const <GroupMemberModel>[];
    final netBalances = _groupDetail?.netBalances ?? const <NetBalanceModel>[];
    final debts = _effectiveDebts;
    final canManage = _canManageGroup;

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GroupMembersScreen(
          group: activeGroup,
          initialMembers: members,
          initialNetBalances: netBalances,
          effectiveDebts: debts,
          bilateralDebts: _groupDetail?.bilateralDebts ?? const [],
          initialExpenses: _expenses,
          initialSettlements: _settlements,
          initialHistoricalAdjustments: _historicalAdjustments,
          initialPendingInvitations: _pendingInvitations,
          currentUserId: _currentUserId,
          canManageGroup: canManage,
          onAddMember: canManage ? () => _showAddMemberSheet(context) : null,
          onInviteMembers: canManage ? () => _showInviteSheet(context) : null,
          onExpenseTap: widget.onExpenseTap,
          onSettleMember: widget.onSettleDebt != null
              ? _triggerMemberSettlement
              : null,
          onLeaveGroup: () => _confirmLeaveGroup(context),
          onMembersChanged: () => _loadData(forceRefresh: true),
        ),
      ),
    );
  }

  void _triggerMemberSettlement(GroupMemberModel member, double relativeNet) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    final uid = _currentUserId;
    if (uid == null || uid.isEmpty || relativeNet.abs() < 0.01) {
      _openQuickSettleUp();
      return;
    }

    final currentName =
        _groupDetail?.members
            .where((m) => m.userId == uid)
            .firstOrNull
            ?.fullName ??
        'You';

    if (widget.onSettleDebt != null) {
      if (relativeNet < 0) {
        widget.onSettleDebt!(
          uid,
          currentName,
          member.userId,
          member.fullName,
          -relativeNet,
          activeGroup.currency,
        );
      } else {
        widget.onSettleDebt!(
          member.userId,
          member.fullName,
          uid,
          currentName,
          relativeNet,
          activeGroup.currency,
        );
      }
      return;
    }
    _openQuickSettleUp();
  }

  void _openQuickSettleUp() {
    final debts = _effectiveDebts;
    if (debts.isNotEmpty && widget.onSettleDebt != null) {
      _showSettlementPlanSheet(context, debts);
      return;
    }

    if (widget.onSettleUp != null) {
      widget.onSettleUp!();
      return;
    }

    AppSnackbar.showInfo(context, 'All group balances are already settled!');
  }

  void _showSettlementPlanSheet(
    BuildContext context,
    List<GroupDebtEdge> debts,
  ) {
    final activeGroup = _groupDetail?.group ?? widget.group;
    showModalBottomSheet<void>(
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
                    Icon(Icons.auto_graph_rounded, size: 20, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        activeGroup.simplifyDebts
                            ? 'Simplified Settlement Plan'
                            : 'Group Balances to Settle',
                        style: AppTypography.titleLarge(isDark),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  activeGroup.simplifyDebts
                      ? 'Debt simplification minimizes transfers while keeping every member’s net balance exact.'
                      : 'Direct member-to-member balances in this group.',
                  style: AppTypography.bodySmall(isDark),
                ),
                const SizedBox(height: 12),
                ...debts.map(
                  (edge) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      title: Text(
                        '${edge.debtorName} pays ${edge.creditorName}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      trailing: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: AppColors.onAccent(isDark),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          widget.onSettleDebt?.call(
                            edge.debtorId,
                            edge.debtorName,
                            edge.creditorId,
                            edge.creditorName,
                            edge.amount,
                            edge.currency,
                          );
                        },
                        child: Text(
                          'Settle ${AmountDisplay.format(edge.amount, edge.currency)}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.onSettleUp != null) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        widget.onSettleUp!();
                      },
                      child: const Text('Record Custom Payment'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _openGroupCharts() {
    final activeGroup = _groupDetail?.group ?? widget.group;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpendingInsightsScreen(
          groupId: widget.group.id,
          initialCurrency: activeGroup.currency,
          onBack: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }

  void _showFilterSheet(BuildContext context) {
    final members = _groupDetail?.members ?? const <GroupMemberModel>[];
    String? tempCategory = _filterCategory;
    String? tempParticipant = _filterParticipantId;
    DateTimeRange? tempRange = _filterDateRange;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final isDark = Theme.of(sheetCtx).brightness == Brightness.dark;
          final accent = AppColors.accent(isDark);

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Filter Group Expenses',
                        style: AppTypography.titleLarge(isDark),
                      ),
                      TextButton(
                        onPressed: () {
                          setSheetState(() {
                            tempCategory = null;
                            tempParticipant = null;
                            tempRange = null;
                          });
                        },
                        child: const Text('Reset'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text('Category', style: AppTypography.labelLarge(isDark)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: _expenseCategories.map((cat) {
                      final selected = tempCategory == cat;
                      return ChoiceChip(
                        label: Text(cat),
                        selected: selected,
                        onSelected: (v) {
                          setSheetState(() => tempCategory = v ? cat : null);
                        },
                      );
                    }).toList(),
                  ),
                  if (members.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      'Member Involved',
                      style: AppTypography.labelLarge(isDark),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: members.map((m) {
                        final selected = tempParticipant == m.userId;
                        return ChoiceChip(
                          label: Text(
                            m.userId == _currentUserId
                                ? '${m.fullName} (You)'
                                : m.fullName,
                          ),
                          selected: selected,
                          onSelected: (v) {
                            setSheetState(
                              () => tempParticipant = v ? m.userId : null,
                            );
                          },
                        );
                      }).toList(),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text('Date Range', style: AppTypography.labelLarge(isDark)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.date_range_rounded, size: 18),
                          label: Text(
                            tempRange == null
                                ? 'Any dates'
                                : '${formatCreatedDate(tempRange!.start)} – ${formatCreatedDate(tempRange!.end)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: () async {
                            final picked = await showDateRangePicker(
                              context: sheetCtx,
                              firstDate: DateTime(2020),
                              lastDate: DateTime.now().add(
                                const Duration(days: 1),
                              ),
                              initialDateRange: tempRange,
                            );
                            if (picked != null && sheetCtx.mounted) {
                              setSheetState(() => tempRange = picked);
                            }
                          },
                        ),
                      ),
                      if (tempRange != null)
                        IconButton(
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () =>
                              setSheetState(() => tempRange = null),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: AppColors.onAccent(isDark),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        setState(() {
                          _filterCategory = tempCategory;
                          _filterParticipantId = tempParticipant;
                          _filterDateRange = tempRange;
                        });
                        _reloadFilteredExpenses();
                      },
                      child: const Text(
                        'Apply Filters',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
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
          AppSnackbar.showSuccess(
            context,
            'Selected preset "${tmpl.name}" as default.',
          );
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
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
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
                      Text(
                        'Customize Group',
                        style: AppTypography.titleLarge(isDark),
                      ),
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
                    children:
                        [
                          'TRIP',
                          'HOME',
                          'FOOD',
                          'SHOPPING',
                          'WORK',
                          'FRIENDS',
                          'COUPLE',
                          'OTHER',
                        ].map((type) {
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
                      onIconChanged: (val) =>
                          setSheetState(() => selectedIconKey = val),
                      onAccentChanged: (val) =>
                          setSheetState(() => selectedAccentColor = val),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Simplify Debts',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    value: simplifyDebts,
                    onChanged: (val) =>
                        setSheetState(() => simplifyDebts = val),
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
                                AppSnackbar.showError(
                                  ctx,
                                  'Please enter a group name',
                                );
                                return;
                              }
                              setSheetState(() => isSaving = true);
                              try {
                                final updated = await Injection.groupRepository
                                    .updateGroup(
                                      groupId: activeGroup.id,
                                      name: name,
                                      groupType: selectedType,
                                      simplifyDebts: simplifyDebts,
                                      iconKey: selectedIconKey,
                                      accentColor: selectedAccentColor,
                                      clearCustomization:
                                          selectedIconKey == null &&
                                          selectedAccentColor == null,
                                    );
                                Injection.dataCache.invalidateAfterMutation();
                                widget.onGroupUpdated?.call(updated);
                                if (ctx.mounted) Navigator.pop(ctx);
                                if (mounted) {
                                  AppSnackbar.showSuccess(
                                    context,
                                    'Group updated!',
                                  );
                                  _loadData(forceRefresh: true);
                                }
                              } catch (e) {
                                setSheetState(() => isSaving = false);
                                if (ctx.mounted) {
                                  AppSnackbar.showError(
                                    ctx,
                                    'Failed to update: $e',
                                  );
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

  Future<void> _confirmDeleteGroup(BuildContext context) async {
    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.delete_forever_outlined,
      title: 'Delete Group?',
      message:
          'Are you sure you want to archive "${widget.group.name}"? This action cannot be undone.',
      confirmLabel: 'Delete',
      isDestructive: true,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await Injection.groupRepository.deleteGroup(widget.group.id);
      Injection.dataCache.onGroupDeleted(widget.group.id);
      if (context.mounted) {
        AppSnackbar.showSuccess(
          context,
          'Group "${widget.group.name}" archived.',
        );
        widget.onBack();
      }
    } catch (e) {
      if (context.mounted) {
        AppSnackbar.showError(context, 'Failed to delete group: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeGroup = _groupDetail?.group ?? widget.group;
    final accent = AppColors.accent(isDark);
    final members = _groupDetail?.members ?? const <GroupMemberModel>[];
    final canManage = _canManageGroup;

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
          if (canManage) ...[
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
          ],
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Group Settings',
            onPressed: () => _showGroupOptions(context),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadData(forceRefresh: true),
        color: accent,
        child: _buildDashboardScrollView(
          context,
          isDark: isDark,
          accent: accent,
          activeGroup: activeGroup,
          members: members,
          canManage: canManage,
        ),
      ),
    );
  }

  Widget _buildDashboardScrollView(
    BuildContext context, {
    required bool isDark,
    required Color accent,
    required GroupModel activeGroup,
    required List<GroupMemberModel> members,
    required bool canManage,
  }) {
    final totals = _computeGroupTotals(activeGroup);
    final isGroupSettled =
        _effectiveDebts.isEmpty && _currentUserNetBalance.abs() < 0.01;
    final showDateHeaders = _sortBy == 'date_desc' || _sortBy == 'date_asc';
    final visibleEntries = _buildVisibleHistoryEntries();

    return CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (_isRefreshing)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: SyncingProgressStrip(label: 'Refreshing group...'),
            ),
          ),

        // 1. Compact Group Header
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          sliver: SliverToBoxAdapter(
            child: GroupDashboardHeaderCard(
              group: activeGroup,
              memberCount: members.isNotEmpty
                  ? members.length
                  : activeGroup.memberCount,
              pendingInviteCount: _pendingInvitations.length,
              onInvite: canManage ? () => _showInviteSheet(context) : null,
            ),
          ),
        ),

        // 2. Compact Primary Actions
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          sliver: SliverToBoxAdapter(
            child: GroupQuickActionsRow(
              onAddExpense: widget.onAddExpense,
              onSettleUp: _openQuickSettleUp,
              onOpenCharts: _openGroupCharts,
            ),
          ),
        ),

        // 3. Dedicated Members Row (with compact user balance standing)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          sliver: SliverToBoxAdapter(
            child: GroupMembersActionRow(
              memberCount: members.isNotEmpty
                  ? members.length
                  : activeGroup.memberCount,
              pendingInviteCount: _pendingInvitations.length,
              isLoading: _isLoadingDetail && _groupDetail == null,
              userNetBalance: _groupDetail != null ? _currentUserNetBalance : null,
              currency: activeGroup.currency,
              onTap: () => _openMembersScreen(context),
            ),
          ),
        ),

        // 5. Group Expense & Payment History Controls
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _historyHeaderTitle(totals.expenseCount),
                        style: AppTypography.titleSmall(isDark)
                            .copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        _showSearch
                            ? Icons.search_off_rounded
                            : Icons.search_rounded,
                        size: 20,
                      ),
                      tooltip: 'Search group expenses',
                      onPressed: () {
                        setState(() {
                          _showSearch = !_showSearch;
                          if (!_showSearch &&
                              _searchController.text.isNotEmpty) {
                            _searchController.clear();
                            _reloadFilteredExpenses();
                          }
                        });
                      },
                    ),
                    IconButton(
                      icon: Badge(
                        isLabelVisible:
                            _filterCategory != null ||
                            _filterParticipantId != null ||
                            _filterDateRange != null,
                        child: const Icon(Icons.filter_list_rounded, size: 20),
                      ),
                      tooltip: 'Filter group expenses',
                      onPressed: () => _showFilterSheet(context),
                    ),
                    IconButton(
                      icon: const Icon(Icons.sort_rounded, size: 20),
                      tooltip: 'Sort expenses',
                      onPressed: () async {
                        final selected = await showEvenBillOptionsSheet<String>(
                          context: context,
                          title: 'Sort Expenses',
                          icon: Icons.sort_rounded,
                          selectedValue: _sortBy,
                          options: const [
                            EvenBillSheetOption(
                              value: 'date_desc',
                              label: 'Newest first',
                              icon: Icons.schedule_rounded,
                            ),
                            EvenBillSheetOption(
                              value: 'date_asc',
                              label: 'Oldest first',
                              icon: Icons.history_rounded,
                            ),
                            EvenBillSheetOption(
                              value: 'amount_desc',
                              label: 'Highest amount',
                              icon: Icons.arrow_upward_rounded,
                            ),
                            EvenBillSheetOption(
                              value: 'amount_asc',
                              label: 'Lowest amount',
                              icon: Icons.arrow_downward_rounded,
                            ),
                          ],
                        );
                        if (selected != null && selected != _sortBy) {
                          setState(() => _sortBy = selected);
                          _reloadFilteredExpenses();
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _buildHistoryTabSelector(isDark, accent, totals.expenseCount),
                if (_showSearch) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _searchController,
                    onChanged: (_) {
                      _searchDebounce?.cancel();
                      _searchDebounce = Timer(
                        const Duration(milliseconds: 300),
                        () {
                          _reloadFilteredExpenses();
                        },
                      );
                    },
                    decoration: InputDecoration(
                      hintText: 'Search description, notes, or category...',
                      prefixIcon: const Icon(Icons.search_rounded, size: 19),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 18),
                              onPressed: () {
                                _searchController.clear();
                                _reloadFilteredExpenses();
                              },
                            )
                          : null,
                      isDense: true,
                      filled: true,
                      fillColor: isDark ? AppColors.darkCard : Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
                if (_hasActiveFiltersOrSort) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (_filterCategory != null)
                        InputChip(
                          label: Text(_filterCategory!),
                          onDeleted: () {
                            setState(() => _filterCategory = null);
                            _reloadFilteredExpenses();
                          },
                        ),
                      if (_filterParticipantId != null)
                        InputChip(
                          label: Text(
                            members
                                    .where(
                                      (m) => m.userId == _filterParticipantId,
                                    )
                                    .firstOrNull
                                    ?.fullName ??
                                'Member',
                          ),
                          onDeleted: () {
                            setState(() => _filterParticipantId = null);
                            _reloadFilteredExpenses();
                          },
                        ),
                      if (_filterDateRange != null)
                        InputChip(
                          label: Text(
                            '${formatCreatedDate(_filterDateRange!.start)} – ${formatCreatedDate(_filterDateRange!.end)}',
                          ),
                          onDeleted: () {
                            setState(() => _filterDateRange = null);
                            _reloadFilteredExpenses();
                          },
                        ),
                      if (_sortBy != 'date_desc')
                        InputChip(
                          label: Text(_sortLabel(_sortBy)),
                          onDeleted: () {
                            setState(() => _sortBy = 'date_desc');
                            _reloadFilteredExpenses();
                          },
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),

        if (_isFilteringExpenses)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SyncingProgressStrip(label: 'Updating expenses...'),
            ),
          ),

        // 6. Transaction List, Loading, Error, or Empty State
        if (_isLoadingExpenses &&
            visibleEntries.isEmpty &&
            _historyTab != 'PAYMENTS')
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverToBoxAdapter(
              child: ExpenseListSkeleton(itemCount: 3),
            ),
          )
        else if (_expenseErrorMessage != null && visibleEntries.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: ErrorStateView(
                  title: _historyTab == 'PAYMENTS'
                      ? 'Could Not Load Payments'
                      : 'Could Not Load Expenses',
                  message: _expenseErrorMessage!,
                  onRetry: () => _loadData(forceRefresh: true),
                ),
              ),
            ),
          )
        else if (visibleEntries.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: EmptyStateView(
                  icon: _hasActiveFiltersOrSort
                      ? Icons.filter_alt_off_outlined
                      : (_historyTab == 'PAYMENTS'
                            ? Icons.handshake_outlined
                            : Icons.receipt_long_outlined),
                  title: _hasActiveFiltersOrSort
                      ? (_historyTab == 'PAYMENTS'
                            ? 'No Matching Payments'
                            : 'No Matching Expenses')
                      : (_historyTab == 'PAYMENTS'
                            ? 'No Payments Recorded'
                            : 'No Expenses Recorded'),
                  description: _hasActiveFiltersOrSort
                      ? 'No transactions matched your current search or filter settings.'
                      : (_historyTab == 'PAYMENTS'
                            ? 'Payments and historical settlements in ${activeGroup.name} will appear here.'
                            : 'Start tracking shared bills for ${activeGroup.name}.'),
                  buttonLabel: _hasActiveFiltersOrSort
                      ? 'Clear Filters'
                      : (_historyTab == 'PAYMENTS'
                            ? 'Settle Up'
                            : 'Add First Group Expense'),
                  onButtonPressed: _hasActiveFiltersOrSort
                      ? () {
                          _searchController.clear();
                          setState(() {
                            _filterCategory = null;
                            _filterParticipantId = null;
                            _filterDateRange = null;
                            _sortBy = 'date_desc';
                          });
                          _reloadFilteredExpenses();
                        }
                      : (_historyTab == 'PAYMENTS'
                            ? _openQuickSettleUp
                            : widget.onAddExpense),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              itemCount: visibleEntries.length,
              itemBuilder: (context, index) {
                final entry = visibleEntries[index];
                final showHeader =
                    showDateHeaders &&
                    (index == 0 ||
                        visibleEntries[index - 1].date.year !=
                            entry.date.year ||
                        visibleEntries[index - 1].date.month !=
                            entry.date.month);

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showHeader)
                      Padding(
                        padding: EdgeInsets.only(
                          top: index == 0 ? 4 : 12,
                          bottom: 6,
                        ),
                        child: Text(
                          '${_monthNames[entry.date.month.clamp(1, 12)]} ${entry.date.year}',
                          style: AppTypography.labelSmall(isDark).copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.4,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : AppColors.lightTextSecondary,
                          ),
                        ),
                      ),
                    if (entry.kind == _HistoryEntryKind.expense)
                      _buildExpenseHistoryTile(
                        entry.expense!,
                        activeGroup: activeGroup,
                        isGroupSettled: isGroupSettled,
                      )
                    else if (entry.kind == _HistoryEntryKind.adjustment)
                      _buildHistoricalAdjustmentTile(
                        entry.adjustment!,
                        activeGroup: activeGroup,
                        isDark: isDark,
                        accent: accent,
                      )
                    else
                      _buildSettlementTile(
                        entry.settlement!,
                        activeGroup: activeGroup,
                        isDark: isDark,
                        accent: accent,
                      ),
                  ],
                );
              },
            ),
          ),

        // 7. Pagination Footer
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            child: _historyTab == 'PAYMENTS'
                ? const SizedBox.shrink()
                : (_isLoadingMore
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        )
                      : (_hasMoreExpenses && _expenses.isNotEmpty
                            ? Center(
                                child: OutlinedButton(
                                  onPressed: _loadMoreExpenses,
                                  child: const Text('Load older expenses'),
                                ),
                              )
                            : const SizedBox.shrink())),
          ),
        ),
      ],
    );
  }

  String _historyHeaderTitle(int totalExpenseCount) {
    if (_historyTab == 'PAYMENTS') {
      return 'Settlement History (${_settlements.length})';
    }
    if (_hasActiveFiltersOrSort) {
      return 'Expense History (${_expenses.length} shown)';
    }
    return 'Expense History ($totalExpenseCount)';
  }

  Widget _buildHistoryTabSelector(
    bool isDark,
    Color accent,
    int totalExpenseCount,
  ) {
    final options = <(String key, String label)>[
      ('ALL', 'All'),
      ('EXPENSES', 'Expenses ($totalExpenseCount)'),
      ('PAYMENTS', 'Payments (${_settlements.length})'),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: options.map((opt) {
        final selected = _historyTab == opt.$1;
        return ChoiceChip(
          label: Text(opt.$2),
          selected: selected,
          onSelected: (_) {
            if (_historyTab != opt.$1) {
              setState(() => _historyTab = opt.$1);
            }
          },
          selectedColor: accent.withValues(alpha: 0.16),
          labelStyle: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: selected
                ? accent
                : (isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.lightTextSecondary),
          ),
          visualDensity: VisualDensity.compact,
        );
      }).toList(),
    );
  }

  List<_GroupHistoryEntry> _buildVisibleHistoryEntries() {
    final q = _searchController.text.trim().toLowerCase();
    final filterCat = _filterCategory?.toUpperCase().trim();
    final pid = _filterParticipantId;
    final range = _filterDateRange;

    bool matchesDate(DateTime dt) {
      if (range == null) return true;
      final start = DateTime(
        range.start.year,
        range.start.month,
        range.start.day,
      );
      final end = DateTime(
        range.end.year,
        range.end.month,
        range.end.day,
        23,
        59,
        59,
      );
      return !dt.isBefore(start) && !dt.isAfter(end);
    }

    final entries = <_GroupHistoryEntry>[];
    if (_historyTab != 'PAYMENTS') {
      for (final e in _expenses) {
        entries.add(
          _GroupHistoryEntry(
            kind: _HistoryEntryKind.expense,
            date: e.expenseDate,
            createdAt: e.createdAt,
            baseAmount: e.baseCurrencyAmount,
            expense: e,
          ),
        );
      }
      for (final adj in _historicalAdjustments) {
        if (q.isNotEmpty &&
            !adj.description.toLowerCase().contains(q) &&
            !adj.category.toLowerCase().contains(q) &&
            !(adj.notes ?? '').toLowerCase().contains(q)) {
          continue;
        }
        if (filterCat != null &&
            filterCat.isNotEmpty &&
            adj.category.toUpperCase() != filterCat) {
          continue;
        }
        if (pid != null &&
            pid.isNotEmpty &&
            !adj.entries.any(
              (entry) => entry.userId == pid && entry.netAmount.abs() >= 0.001,
            )) {
          continue;
        }
        if (!matchesDate(adj.adjustmentDate)) continue;
        entries.add(
          _GroupHistoryEntry(
            kind: _HistoryEntryKind.adjustment,
            date: adj.adjustmentDate,
            createdAt: adj.createdAt,
            baseAmount: adj.baseCurrencyAmount,
            adjustment: adj,
          ),
        );
      }
    }

    if (_historyTab != 'EXPENSES') {
      for (final s in _settlements) {
        if (q.isNotEmpty &&
            !s.payerName.toLowerCase().contains(q) &&
            !s.recipientName.toLowerCase().contains(q) &&
            !(s.notes ?? '').toLowerCase().contains(q)) {
          continue;
        }
        if (filterCat != null &&
            filterCat.isNotEmpty &&
            filterCat != 'PAYMENT') {
          continue;
        }
        if (pid != null &&
            pid.isNotEmpty &&
            s.payerId != pid &&
            s.recipientId != pid) {
          continue;
        }
        if (!matchesDate(s.settledAt)) continue;
        entries.add(
          _GroupHistoryEntry(
            kind: _HistoryEntryKind.settlement,
            date: s.settledAt,
            createdAt: s.settledAt,
            baseAmount: s.amount,
            settlement: s,
          ),
        );
      }
    }

    switch (_sortBy) {
      case 'date_asc':
        entries.sort((a, b) {
          final cmp = a.date.compareTo(b.date);
          return cmp != 0 ? cmp : a.createdAt.compareTo(b.createdAt);
        });
        break;
      case 'amount_desc':
        entries.sort((a, b) => b.baseAmount.compareTo(a.baseAmount));
        break;
      case 'amount_asc':
        entries.sort((a, b) => a.baseAmount.compareTo(b.baseAmount));
        break;
      case 'date_desc':
      default:
        entries.sort((a, b) {
          final cmp = b.date.compareTo(a.date);
          return cmp != 0 ? cmp : b.createdAt.compareTo(a.createdAt);
        });
        break;
    }
    return entries;
  }

  Widget _buildExpenseHistoryTile(
    ExpenseModel exp, {
    required GroupModel activeGroup,
    required bool isGroupSettled,
  }) {
    final hasUid = _currentUserId != null && _currentUserId!.isNotEmpty;
    final paidByMe = hasUid && exp.payers.any((p) => p.userId == _currentUserId);
    final payerText = paidByMe
        ? (exp.payers.length > 1
              ? '+${exp.payers.length - 1} other payer(s)'
              : 'Upfront payment')
        : exp.paidBy;
    final netShare = hasUid
        ? exp.getUserNetShare(_currentUserId!)
        : exp.yourNetShare;
    final rowSettled =
        isGroupSettled || exp.transactionType.toUpperCase() == 'SETTLEMENT';

    return ExpenseRow(
      description: exp.description,
      category: exp.category,
      groupName: activeGroup.name,
      dateFormatted: exp.dateFormatted,
      payerText: payerText,
      netShare: netShare,
      currency: exp.currency,
      totalAmount: exp.totalAmount,
      userPaidAmount: hasUid ? exp.getUserPaidAmount(_currentUserId!) : null,
      userOwedAmount: hasUid ? exp.getUserOwedAmount(_currentUserId!) : null,
      isUserInvolved: hasUid ? exp.isUserInvolved(_currentUserId!) : null,
      paidByCurrentUser: paidByMe,
      isSettled: rowSettled,
      badgeLabel: exp.isHistoricalImport ? 'Splitwise' : null,
      onTap: () => widget.onExpenseTap(exp),
    );
  }

  Widget _buildHistoricalAdjustmentTile(
    HistoricalAdjustmentModel adj, {
    required GroupModel activeGroup,
    required bool isDark,
    required Color accent,
  }) {
    final hasUid = _currentUserId != null && _currentUserId!.isNotEmpty;
    final myDelta = hasUid ? adj.getUserNetShare(_currentUserId!) : 0.0;
    final pos = myDelta > 0.005;
    final neg = myDelta < -0.005;
    final statusColor = pos
        ? AppColors.positive(isDark)
        : (neg ? AppColors.negative(isDark) : AppColors.textMutedCol(isDark));
    final statusLabel = pos
        ? 'you lent'
        : (neg ? 'you borrowed' : 'no balance');

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: isDark ? 0 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isDark
              ? AppColors.darkBorder
              : AppColors.lightBorder.withValues(alpha: 0.5),
        ),
      ),
      child: InkWell(
        onTap: () => _showHistoricalAdjustmentSheet(adj, activeGroup),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              CategoryIcon(category: adj.category, size: 44),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      adj.description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleMedium(isDark),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${activeGroup.name} • ${adj.dateFormatted}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(
                        isDark,
                      ).copyWith(fontSize: 12),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            'Historical Adjustment',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkElevated
                                : AppColors.lightCardSubtle,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: isDark
                                  ? AppColors.darkBorder
                                  : AppColors.lightBorder,
                            ),
                          ),
                          child: Text(
                            'Splitwise',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: isDark
                                  ? AppColors.darkTextSecondary
                                  : AppColors.lightTextSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    statusLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: statusColor,
                    ),
                  ),
                  AmountDisplay(
                    amount: myDelta.abs() >= 0.005
                        ? myDelta.abs()
                        : adj.originalAmount,
                    currency: adj.currency,
                    overrideColor: statusColor,
                  ),
                  Text(
                    'Total ${AmountDisplay.format(adj.originalAmount, adj.currency)}',
                    style: AppTypography.labelSmall(
                      isDark,
                    ).copyWith(color: AppColors.textMutedCol(isDark)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettlementTile(
    SettlementModel s, {
    required GroupModel activeGroup,
    required bool isDark,
    required Color accent,
  }) {
    final hasUid = _currentUserId != null && _currentUserId!.isNotEmpty;
    final isPayer = hasUid && s.payerId == _currentUserId;
    final isRecipient = hasUid && s.recipientId == _currentUserId;
    final amountColor = isPayer
        ? AppColors.positive(isDark)
        : (isRecipient ? AppColors.negative(isDark) : accent);
    final roleLabel = isPayer
        ? 'you paid'
        : (isRecipient ? 'you received' : 'payment');
    final dateStr =
        '${s.settledAt.year}-${s.settledAt.month.toString().padLeft(2, '0')}-${s.settledAt.day.toString().padLeft(2, '0')}';

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: isDark ? 0 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isDark
              ? AppColors.darkBorder
              : AppColors.lightBorder.withValues(alpha: 0.5),
        ),
      ),
      child: InkWell(
        onTap: () => _showSettlementDetailSheet(s, dateStr),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.handshake_outlined,
                  color: accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${s.payerName} paid ${s.recipientName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleMedium(isDark),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${activeGroup.name} • $dateStr',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(
                        isDark,
                      ).copyWith(fontSize: 12),
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        Text(
                          s.isHistoricalImport
                              ? 'Historical Payment'
                              : s.paymentMethod,
                          style: AppTypography.labelSmall(
                            isDark,
                          ).copyWith(color: AppColors.textMutedCol(isDark)),
                        ),
                        if (s.isHistoricalImport)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? AppColors.darkElevated
                                  : AppColors.lightCardSubtle,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: isDark
                                    ? AppColors.darkBorder
                                    : AppColors.lightBorder,
                              ),
                            ),
                            child: Text(
                              'Splitwise',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.lightTextSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    roleLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: amountColor,
                    ),
                  ),
                  AmountDisplay(
                    amount: s.amount,
                    currency: s.currency,
                    overrideColor: amountColor,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showHistoricalAdjustmentSheet(
    HistoricalAdjustmentModel adj,
    GroupModel activeGroup,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CategoryIcon(category: adj.category, size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          adj.description,
                          style: AppTypography.titleLarge(isDark),
                        ),
                        Text(
                          '${adj.dateFormatted} • ${adj.category} • ${AmountDisplay.format(adj.originalAmount, adj.currency)}',
                          style: AppTypography.bodySmall(isDark),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accent.withValues(alpha: 0.25)),
                ),
                child: Text(
                  adj.notes ??
                      'Preserved as a zero-sum historical balance adjustment because the source CSV did not uniquely specify multi-payer splits.',
                  style: AppTypography.bodySmall(isDark),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Member Contributions',
                style: AppTypography.titleSmall(
                  isDark,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              ...adj.entries.map((e) {
                final pos = e.netAmount > 0.005;
                final neg = e.netAmount < -0.005;
                final c = pos
                    ? AppColors.positive(isDark)
                    : (neg
                          ? AppColors.negative(isDark)
                          : AppColors.textMutedCol(isDark));
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          e.fullName,
                          style: AppTypography.bodyMedium(isDark),
                        ),
                      ),
                      Text(
                        '${pos ? '+' : (neg ? '-' : '')}${AmountDisplay.format(e.netAmount.abs(), adj.currency)}',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: c,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  void _showSettlementDetailSheet(SettlementModel s, String dateStr) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${s.payerName} paid ${s.recipientName}',
                style: AppTypography.titleLarge(isDark),
              ),
              const SizedBox(height: 6),
              Text(
                '${AmountDisplay.format(s.amount, s.currency)} • $dateStr',
                style: AppTypography.titleMedium(isDark),
              ),
              const SizedBox(height: 10),
              Text(
                s.isHistoricalImport
                    ? 'Source: Historical Splitwise CSV Import (${s.reconstructionMode ?? 'DIRECT_PAYMENT'})'
                    : 'Payment method: ${s.paymentMethod}',
                style: AppTypography.bodySmall(isDark),
              ),
              if (s.notes != null && s.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(s.notes!, style: AppTypography.bodySmall(isDark)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _sortLabel(String value) {
    switch (value) {
      case 'date_asc':
        return 'Sort: Oldest';
      case 'amount_desc':
        return 'Sort: Highest';
      case 'amount_asc':
        return 'Sort: Lowest';
      default:
        return 'Sort: Newest';
    }
  }
}

enum _HistoryEntryKind { expense, adjustment, settlement }

class _GroupHistoryEntry {
  final _HistoryEntryKind kind;
  final DateTime date;
  final DateTime createdAt;
  final double baseAmount;
  final ExpenseModel? expense;
  final HistoricalAdjustmentModel? adjustment;
  final SettlementModel? settlement;

  const _GroupHistoryEntry({
    required this.kind,
    required this.date,
    required this.createdAt,
    required this.baseAmount,
    this.expense,
    this.adjustment,
    this.settlement,
  });
}
