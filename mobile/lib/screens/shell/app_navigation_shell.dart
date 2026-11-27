import 'package:flutter/material.dart';
import '../../core/di/injection.dart';
import '../../core/services/app_data_cache.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/logo/evenbill_logo.dart';
import '../../core/models/group_model.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/expense_model.dart';
import '../overview/overview_screen.dart';
import '../groups/groups_list_screen.dart';
import '../groups/group_details_screen.dart';
import '../friends/friend_details_screen.dart';
import '../activity/activity_screen.dart';
import '../profile/profile_settings_screen.dart';
import '../expenses/add_edit_expense_screen.dart';
import '../expenses/expense_details_screen.dart';
import '../settlements/record_settlement_screen.dart';
import '../subscription/pro_paywall_screen.dart';
import '../analytics/spending_insights_screen.dart';
import '../expenses/search_expenses_sheet.dart';
import '../payments/scan_and_pay_screen.dart';
import '../notifications/notifications_screen.dart';
import '../../features/voice/evenbill_voice_screen.dart';
import '../../features/voice/voice_models.dart';

class AppNavigationShell extends StatefulWidget {
  final ThemeMode currentThemeMode;
  final ValueChanged<ThemeMode> onThemeChanged;
  final VoidCallback onSignOut;

  const AppNavigationShell({
    super.key,
    required this.currentThemeMode,
    required this.onThemeChanged,
    required this.onSignOut,
  });

  @override
  State<AppNavigationShell> createState() => _AppNavigationShellState();
}

class _AppNavigationShellState extends State<AppNavigationShell> {
  int _currentIndex = 0;

  // Active Sub-screen State
  GroupModel? _selectedGroup;
  FriendModel? _selectedFriend;
  ExpenseModel? _selectedExpense;
  VoiceExpenseDraft? _pendingVoiceDraft;
  bool _isAddingExpense = false;
  bool _isRecordingSettlement = false;
  bool _isOpenPaywall = false;
  bool _isOpenInsights = false;
  bool _isOpenSearch = false;
  bool _isOpenActivity = false;
  bool _isOpenNotifications = false;
  bool _isOpenVoice = false;
  bool _isScanningAndPaying = false;
  late String _activeCurrency;
  late GroupLoadStatus _groupLoadStatus;
  int _unreadNotifications = 0;

  // Settlement prefill
  FriendModel? _settlementFriend;
  String? _settlementRecipientId;
  String? _settlementRecipientName;
  double? _settlementAmount;
  String? _settlementCurrency;
  String? _settlementGroupId;

  @override
  void initState() {
    super.initState();
    _activeCurrency = Injection.currencyPreference.current;
    _groupLoadStatus = Injection.dataCache.groupLoadStatus;
    _unreadNotifications = Injection.dataCache.unreadNotificationsCount;
    Injection.currencyPreference.notifier.addListener(_onCurrencyPrefChanged);
    Injection.dataCache.groupStatusNotifier.addListener(_onGroupStatusChanged);
    Injection.dataCache.unreadNotificationsNotifier.addListener(_onUnreadChanged);
    Injection.dataCache.notificationsVersion.addListener(_refreshUnreadCount);
    _loadUserCurrency();
    _refreshUnreadCount();
  }

  @override
  void dispose() {
    Injection.currencyPreference.notifier.removeListener(_onCurrencyPrefChanged);
    Injection.dataCache.groupStatusNotifier.removeListener(_onGroupStatusChanged);
    Injection.dataCache.unreadNotificationsNotifier.removeListener(_onUnreadChanged);
    Injection.dataCache.notificationsVersion.removeListener(_refreshUnreadCount);
    super.dispose();
  }

  void _onUnreadChanged() {
    final next = Injection.dataCache.unreadNotificationsCount;
    if (mounted && next != _unreadNotifications) {
      setState(() => _unreadNotifications = next);
    }
  }

  Future<void> _refreshUnreadCount() async {
    try {
      final count = await Injection.dataCache.deduplicate(
        'notifications:unread_count',
        () => Injection.notificationRepository
            .getUnreadCount()
            .timeout(const Duration(seconds: 12)),
      );
      Injection.dataCache.setUnreadNotificationsCount(count);
    } catch (_) {}
  }

  Future<void> _openGroupFromDeepLink(String groupId) async {
    final cachedList = Injection.dataCache.cachedGroups ?? const <GroupModel>[];
    final localMatch = cachedList.where((g) => g.id == groupId).firstOrNull;
    if (localMatch != null && mounted) {
      setState(() {
        _isOpenNotifications = false;
        _selectedGroup = localMatch;
      });
      return;
    }
    try {
      final detail = await Injection.groupRepository
          .getGroupDetails(groupId)
          .timeout(const Duration(seconds: 15));
      if (mounted) {
        setState(() {
          _isOpenNotifications = false;
          _selectedGroup = detail.group;
        });
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Unable to open group: $e');
      }
    }
  }

  Future<void> _openExpenseFromDeepLink(String expenseId, String? groupId) async {
    try {
      final expense = await Injection.expenseRepository
          .getExpense(expenseId)
          .timeout(const Duration(seconds: 15));
      if (mounted) {
        setState(() {
          _isOpenNotifications = false;
          _selectedExpense = expense;
        });
      }
    } catch (_) {
      if (groupId != null && groupId.isNotEmpty) {
        await _openGroupFromDeepLink(groupId);
      } else if (mounted) {
        AppSnackbar.showInfo(context, 'That expense is no longer available.');
      }
    }
  }

  void _onCurrencyPrefChanged() {
    final next = Injection.currencyPreference.current;
    if (mounted && next != _activeCurrency) {
      setState(() => _activeCurrency = next);
    }
  }

  void _onGroupStatusChanged() {
    final next = Injection.dataCache.groupLoadStatus;
    if (mounted && next != _groupLoadStatus) {
      setState(() => _groupLoadStatus = next);
    }
  }

  Future<void> _loadUserCurrency() async {
    try {
      final user = await Injection.authRepository.getCachedUser();
      Injection.dataCache.bindOwner(user?.id);
      final resolved = await Injection.currencyPreference.load(user: user);
      if (mounted && resolved != _activeCurrency) {
        setState(() => _activeCurrency = resolved);
      }
    } catch (_) {}
  }

  bool get _hasValidActiveGroup =>
      Injection.dataCache.hasValidActiveGroup ||
      (_selectedGroup != null && !_selectedGroup!.isArchived);

  void _requestAddExpense({GroupModel? forGroup}) {
    final targetGroup = forGroup ?? _selectedGroup;
    if (targetGroup == null && !Injection.dataCache.hasValidActiveGroup) {
      if (Injection.dataCache.groupLoadStatus == GroupLoadStatus.loading) {
        AppSnackbar.showInfo(
          context,
          'Still checking your groups. Please wait a moment.',
        );
      } else if (Injection.dataCache.groupLoadStatus == GroupLoadStatus.error) {
        AppSnackbar.showError(
          context,
          'Unable to verify your groups right now. Retry loading groups first.',
        );
      } else {
        AppSnackbar.showInfo(
          context,
          'Create a group first before adding shared expenses.',
        );
        setState(() => _currentIndex = 1);
      }
      return;
    }

    setState(() {
      if (forGroup != null) {
        _selectedGroup = forGroup;
      }
      _isAddingExpense = true;
    });
  }

  void _openSettlement({
    FriendModel? friend,
    String? recipientId,
    String? recipientName,
    double? amount,
    String? currency,
    String? groupId,
  }) {
    setState(() {
      _settlementFriend = friend;
      _settlementRecipientId = recipientId;
      _settlementRecipientName = recipientName;
      _settlementAmount = amount;
      _settlementCurrency = currency ?? _activeCurrency;
      _settlementGroupId = groupId;
      _isRecordingSettlement = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Sub-screen routing
    if (_isOpenNotifications) {
      return NotificationsScreen(
        onBack: () {
          setState(() => _isOpenNotifications = false);
          _refreshUnreadCount();
        },
        onOpenGroup: _openGroupFromDeepLink,
        onOpenExpense: _openExpenseFromDeepLink,
      );
    }

    if (_isOpenActivity) {
      return ActivityScreen(onBack: () => setState(() => _isOpenActivity = false));
    }

    if (_isOpenVoice) {
      return EvenBillVoiceScreen(
        onBack: () => setState(() => _isOpenVoice = false),
        onReviewDraft: (draft) {
          setState(() {
            _isOpenVoice = false;
            _selectedExpense = null;
            _pendingVoiceDraft = draft;
            _isAddingExpense = true;
          });
        },
      );
    }

    if (_isOpenPaywall) {
      return ProPaywallScreen(onBack: () => setState(() => _isOpenPaywall = false));
    }

    if (_isOpenInsights) {
      return SpendingInsightsScreen(
        initialCurrency: _activeCurrency,
        onBack: () => setState(() => _isOpenInsights = false),
      );
    }

    if (_isOpenSearch) {
      return SearchExpensesSheet(onBack: () => setState(() => _isOpenSearch = false));
    }

    if (_isScanningAndPaying) {
      return ScanAndPayScreen(
        onBack: () => setState(() => _isScanningAndPaying = false),
        defaultCurrency: _activeCurrency,
        onPaymentRecorded: (exp) {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _isScanningAndPaying = false;
          });
        },
      );
    }

    if (_isAddingExpense) {
      return AddEditExpenseScreen(
        initialExpense: _selectedExpense,
        initialVoiceDraft: _pendingVoiceDraft,
        preselectedGroupId: _selectedGroup?.id ?? _pendingVoiceDraft?.group?.groupId,
        preselectedCurrency:
            _selectedExpense?.currency ?? _pendingVoiceDraft?.currency ?? _activeCurrency,
        onSaved: () {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _isAddingExpense = false;
            _selectedExpense = null;
            _pendingVoiceDraft = null;
          });
        },
        onBack: () => setState(() {
          _isAddingExpense = false;
          _selectedExpense = null;
          _pendingVoiceDraft = null;
        }),
      );
    }

    if (_isRecordingSettlement) {
      return RecordSettlementScreen(
        preselectedFriend: _settlementFriend ?? _selectedFriend,
        preselectedRecipientId: _settlementRecipientId,
        preselectedRecipientName: _settlementRecipientName,
        preselectedAmount: _settlementAmount,
        preselectedCurrency: _settlementCurrency,
        preselectedGroupId: _settlementGroupId,
        onSettled: () {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _isRecordingSettlement = false;
            _settlementFriend = null;
            _settlementRecipientId = null;
            _settlementRecipientName = null;
          });
        },
        onBack: () => setState(() {
          _isRecordingSettlement = false;
          _settlementFriend = null;
          _settlementRecipientId = null;
          _settlementRecipientName = null;
        }),
      );
    }

    if (_selectedExpense != null) {
      return ExpenseDetailsScreen(
        expense: _selectedExpense!,
        onEdit: () => setState(() => _isAddingExpense = true),
        onDelete: () {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _selectedExpense = null;
          });
        },
        onBack: () => setState(() => _selectedExpense = null),
      );
    }

    if (_selectedGroup != null) {
      return GroupDetailsScreen(
        group: _selectedGroup!,
        onAddExpense: () => _requestAddExpense(forGroup: _selectedGroup),
        onExpenseTap: (exp) => setState(() => _selectedExpense = exp),
        onSettleDebt: (debtorId, debtorName, creditorId, creditorName, amount, currency) {
          _openSettlement(
            recipientId: creditorId,
            recipientName: creditorName,
            amount: amount,
            currency: currency,
            groupId: _selectedGroup!.id,
          );
        },
        onBack: () {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _selectedGroup = null;
          });
        },
      );
    }

    if (_selectedFriend != null) {
      return FriendDetailsScreen(
        friend: _selectedFriend!,
        onSettleUp: () => _openSettlement(friend: _selectedFriend),
        onExpenseTap: (exp) => setState(() => _selectedExpense = exp),
        onBack: () {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _selectedFriend = null;
          });
        },
      );
    }

    final showVoiceFab = _currentIndex != 2;
    final showAddExpenseFab = _currentIndex != 2 &&
        _groupLoadStatus == GroupLoadStatus.loadedHasGroups &&
        _hasValidActiveGroup;

    return Scaffold(
      appBar: _currentIndex == 0
          ? AppBar(
              title: const EvenBillLogo(size: 28, showWordmark: true),
              actions: [
                IconButton(
                  icon: const Icon(Icons.search_rounded),
                  tooltip: 'Search Expenses',
                  onPressed: () => setState(() => _isOpenSearch = true),
                ),
                IconButton(
                  icon: Badge(
                    isLabelVisible: _unreadNotifications > 0,
                    label: Text(
                      _unreadNotifications > 99 ? '99+' : '$_unreadNotifications',
                      style: const TextStyle(fontSize: 10),
                    ),
                    child: const Icon(Icons.notifications_outlined),
                  ),
                  tooltip: 'Notifications',
                  onPressed: () => setState(() => _isOpenNotifications = true),
                ),
                const SizedBox(width: 8),
              ],
            )
          : null,
      body: _buildTabContent(),
      floatingActionButton: showVoiceFab
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                FloatingActionButton.small(
                  key: const Key('voice_fab'),
                  heroTag: 'voice_assistant_fab',
                  tooltip: 'EvenBill Voice',
                  backgroundColor: isDark ? AppColors.darkCard : Colors.white,
                  foregroundColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                          .withValues(alpha: 0.35),
                    ),
                  ),
                  onPressed: () => setState(() => _isOpenVoice = true),
                  child: const Icon(Icons.graphic_eq_rounded, size: 22),
                ),
                if (showAddExpenseFab) ...[
                  const SizedBox(height: 10),
                  FloatingActionButton.extended(
                    key: const Key('add_expense_fab'),
                    heroTag: 'add_expense_fab',
                    backgroundColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                    foregroundColor: isDark ? AppColors.darkBackground : Colors.white,
                    icon: const Icon(Icons.add_rounded, size: 22),
                    label: const Text('Add Expense', style: TextStyle(fontWeight: FontWeight.w700)),
                    onPressed: () => _requestAddExpense(),
                  ),
                ],
              ],
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (idx) => setState(() => _currentIndex = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: 'Overview',
          ),
          NavigationDestination(
            icon: Icon(Icons.group_outlined),
            selectedIcon: Icon(Icons.group_rounded),
            label: 'Groups',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: 'Settings',
          ),
        ],
      ),
    );
  }

  Widget _buildTabContent() {
    return IndexedStack(
      index: _currentIndex,
      children: [
        OverviewScreen(
          onExpenseTap: (exp) => setState(() => _selectedExpense = exp),
          onGroupTap: (grp) => setState(() => _selectedGroup = grp),
          onSettleUpTap: () => _openSettlement(),
          onScanReceiptTap: () => setState(() => _isScanningAndPaying = true),
          onAddExpenseTap: () => _requestAddExpense(),
          onSessionExpired: widget.onSignOut,
          onCurrencyChanged: (curr) {
            Injection.currencyPreference.setCurrency(curr);
            if (mounted && _activeCurrency != curr) {
              setState(() => _activeCurrency = curr);
            }
          },
          onActivityTap: null,
        ),
        GroupsListScreen(
          defaultCurrency: _activeCurrency,
          onGroupTap: (grp) => setState(() => _selectedGroup = grp),
          onActivityTap: () => setState(() => _isOpenNotifications = true),
        ),
        ProfileSettingsScreen(
          currentThemeMode: widget.currentThemeMode,
          onThemeChanged: widget.onThemeChanged,
          onCurrencyChanged: (curr) {
            Injection.currencyPreference.setCurrency(curr);
            if (mounted && _activeCurrency != curr) {
              setState(() => _activeCurrency = curr);
            }
          },
          onOpenPaywall: () => setState(() => _isOpenPaywall = true),
          onSignOut: widget.onSignOut,
          onActivityTap: () => setState(() => _isOpenNotifications = true),
        ),
      ],
    );
  }
}
