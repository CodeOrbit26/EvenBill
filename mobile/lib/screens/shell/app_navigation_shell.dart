import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/services/app_data_cache.dart';
import '../../core/services/push_notification_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/logo/evenbill_logo.dart';
import '../../core/models/group_model.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/notification_model.dart';
import '../overview/overview_screen.dart';
import '../groups/groups_list_screen.dart';
import '../groups/group_details_screen.dart';
import '../friends/friend_details_screen.dart';
import '../profile/profile_settings_screen.dart';
import '../expenses/add_edit_expense_screen.dart';
import '../expenses/expense_details_screen.dart';
import '../settlements/record_settlement_screen.dart';
import '../subscription/pro_paywall_screen.dart';
import '../analytics/spending_insights_screen.dart';
import '../expenses/search_expenses_sheet.dart';
import '../payments/scan_and_pay_screen.dart';
import '../notifications/notifications_screen.dart';
import '../../features/voice/hold_to_talk_voice_fab.dart';
import '../../features/voice/hold_to_talk_voice_overlay.dart';
import '../../features/voice/voice_models.dart';
import '../../features/voice/voice_session_controller.dart';

class AppNavigationShell extends StatefulWidget {
  final ThemeMode currentThemeMode;
  final ValueChanged<ThemeMode> onThemeChanged;
  final VoidCallback onSignOut;
  final VoiceSessionController? voiceController;

  const AppNavigationShell({
    super.key,
    required this.currentThemeMode,
    required this.onThemeChanged,
    required this.onSignOut,
    this.voiceController,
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
  bool _isOpenNotifications = false;
  bool _isVoiceOverlayOpen = false;
  bool _isHoldingVoiceFab = false;
  VoiceSessionController? _ownedVoiceController;
  Timer? _unreadInitTimer;
  bool _backgroundStartupSynced = false;
  bool _isScanningAndPaying = false;
  late String _activeCurrency;
  late GroupLoadStatus _groupLoadStatus;
  int _unreadNotifications = 0;
  int _groupRefreshTrigger = 0;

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
    Injection.dataCache.unreadNotificationsNotifier.addListener(
      _onUnreadChanged,
    );
    Injection.dataCache.notificationsVersion.addListener(_refreshUnreadCount);
    Injection.dataCache.initialOverviewSettledNotifier.addListener(
      _onInitialOverviewSettled,
    );
    PushNotificationService.setOnNotificationTap(_handlePushNotificationTap);
    _loadUserCurrency();
    // Defer low-priority unread count and push sync until Overview settles (or 6s fallback)
    // so critical balance sync lands first without competing on Render cold starts.
    if (Injection.dataCache.hasInitialOverviewSettled) {
      _unreadInitTimer = Timer(const Duration(milliseconds: 250), () {
        if (mounted) {
          _triggerBackgroundNotificationSync();
        }
      });
    } else {
      _unreadInitTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) {
          _triggerBackgroundNotificationSync();
        }
      });
    }
  }

  void _onInitialOverviewSettled() {
    if (!mounted ||
        _backgroundStartupSynced ||
        !Injection.dataCache.hasInitialOverviewSettled) {
      return;
    }
    _unreadInitTimer?.cancel();
    _unreadInitTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) {
        _triggerBackgroundNotificationSync();
      }
    });
  }

  void _triggerBackgroundNotificationSync() {
    if (_backgroundStartupSynced || !mounted) return;
    _backgroundStartupSynced = true;
    _refreshUnreadCount();
    unawaited(_syncPushRegistrationInBackground());
  }

  @override
  void dispose() {
    _unreadInitTimer?.cancel();
    _unreadInitTimer = null;
    PushNotificationService.setOnNotificationTap(null);
    Injection.currencyPreference.notifier.removeListener(
      _onCurrencyPrefChanged,
    );
    Injection.dataCache.groupStatusNotifier.removeListener(
      _onGroupStatusChanged,
    );
    Injection.dataCache.unreadNotificationsNotifier.removeListener(
      _onUnreadChanged,
    );
    Injection.dataCache.notificationsVersion.removeListener(
      _refreshUnreadCount,
    );
    Injection.dataCache.initialOverviewSettledNotifier.removeListener(
      _onInitialOverviewSettled,
    );
    _ownedVoiceController?.dispose();
    _ownedVoiceController = null;
    super.dispose();
  }

  VoiceSessionController _ensureVoiceController() {
    final existing = widget.voiceController ?? _ownedVoiceController;
    if (existing != null) return existing;
    final created = HoldToTalkVoiceOverlay.createDefaultController();
    _ownedVoiceController = created;
    return created;
  }

  void _handleVoiceQuickTap() {
    _ensureVoiceController();
    setState(() => _isVoiceOverlayOpen = true);
  }

  void _handleVoiceHoldStart() {
    final controller = _ensureVoiceController();
    setState(() {
      _isVoiceOverlayOpen = true;
      _isHoldingVoiceFab = true;
    });
    unawaited(controller.beginHoldToTalk());
  }

  void _handleVoiceHoldEnd() {
    if (_isHoldingVoiceFab && mounted) {
      setState(() => _isHoldingVoiceFab = false);
    }
    final controller = widget.voiceController ?? _ownedVoiceController;
    if (controller != null) {
      unawaited(controller.endHoldToTalk());
    }
  }

  void _handleVoiceHoldCancel() {
    if (_isHoldingVoiceFab && mounted) {
      setState(() => _isHoldingVoiceFab = false);
    }
    final controller = widget.voiceController ?? _ownedVoiceController;
    if (controller != null) {
      unawaited(controller.cancelHoldToTalk());
    }
  }

  void _handleVoiceSuggestedRoute(String route) {
    final controller = widget.voiceController ?? _ownedVoiceController;
    if (controller != null) {
      unawaited(controller.disconnect(clearTranscriptBuffers: false));
    }
    if (route == 'SETTLE_UP') {
      setState(() {
        _isVoiceOverlayOpen = false;
        _isHoldingVoiceFab = false;
      });
      _openSettlement();
      return;
    }
    setState(() {
      _isVoiceOverlayOpen = false;
      _isHoldingVoiceFab = false;
      _currentIndex = route == 'GROUPS' ? 1 : 0;
    });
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
        () => Injection.notificationRepository.getUnreadCount().timeout(
          const Duration(seconds: 12),
        ),
      );
      Injection.dataCache.setUnreadNotificationsCount(count);
    } catch (_) {}
  }

  Future<void> _syncPushRegistrationInBackground() async {
    try {
      var prefs = Injection.dataCache.cachedNotificationPreferences;
      if (prefs == null ||
          !Injection.dataCache.isNotificationPreferencesFresh()) {
        final fresh = await Injection.dataCache
            .deduplicate<NotificationPreferenceModel>(
              'profile:notification_prefs',
              () => Injection.notificationRepository.getPreferences().timeout(
                const Duration(seconds: 12),
              ),
            );
        Injection.dataCache.setNotificationPreferences(fresh);
        prefs = fresh;
      }

      if (!mounted) return;

      final backendConfigured = prefs.pushConfigured;
      final pushEnabled = prefs.pushEnabled;
      var shouldRequestPermission = false;
      if (backendConfigured && pushEnabled) {
        final alreadyPrompted = await Injection.tokenStorage
            .hasPromptedPushPermission();
        if (!alreadyPrompted) {
          shouldRequestPermission = true;
          await Injection.tokenStorage.markPushPermissionPrompted();
        }
      }

      if (!mounted) return;
      await PushNotificationService.evaluateAndSync(
        backendPushConfigured: backendConfigured,
        pushEnabled: pushEnabled,
        requestPermissionIfNeeded: shouldRequestPermission,
      );
    } catch (_) {}
  }

  void _handlePushNotificationTap(String? deepLink, Map<String, dynamic> data) {
    if (!mounted) return;
    final groupId = data['group_id']?.toString();
    final expenseId = data['expense_id']?.toString();
    final link = (deepLink ?? '').trim();

    if (expenseId != null && expenseId.isNotEmpty) {
      unawaited(_openExpenseFromDeepLink(expenseId, groupId));
      return;
    }
    if (link.startsWith('/expenses/')) {
      final parsedId = link.substring('/expenses/'.length).trim();
      if (parsedId.isNotEmpty) {
        unawaited(_openExpenseFromDeepLink(parsedId, groupId));
        return;
      }
    }
    if (groupId != null && groupId.isNotEmpty) {
      unawaited(_openGroupFromDeepLink(groupId));
      return;
    }
    if (link.startsWith('/groups/')) {
      final parsedId = link.substring('/groups/'.length).trim();
      if (parsedId.isNotEmpty) {
        unawaited(_openGroupFromDeepLink(parsedId));
        return;
      }
    }
    if (link == '/overview') {
      setState(() {
        _isOpenNotifications = false;
        _selectedGroup = null;
        _selectedExpense = null;
        _currentIndex = 0;
      });
      return;
    }
    setState(() => _isOpenNotifications = true);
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

  Future<void> _openExpenseFromDeepLink(
    String expenseId,
    String? groupId,
  ) async {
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
      final user =
          Injection.dataCache.cachedProfile ??
          await Injection.authRepository.getCachedUser();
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

  Widget _buildAddExpenseScreen() {
    return AddEditExpenseScreen(
      initialExpense: _selectedExpense,
      initialVoiceDraft: _pendingVoiceDraft,
      preselectedGroupId:
          _selectedGroup?.id ?? _pendingVoiceDraft?.group?.groupId,
      preselectedCurrency:
          _selectedExpense?.currency ??
          _pendingVoiceDraft?.currency ??
          _activeCurrency,
      onSaved: () {
        Injection.dataCache.invalidateAfterMutation();
        setState(() {
          _groupRefreshTrigger++;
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

  Widget _buildRecordSettlementScreen() {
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
          _groupRefreshTrigger++;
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

  Widget _buildExpenseDetailsScreen() {
    return ExpenseDetailsScreen(
      expense: _selectedExpense!,
      onEdit: () => setState(() => _isAddingExpense = true),
      onDelete: () {
        Injection.dataCache.invalidateAfterMutation();
        setState(() {
          _groupRefreshTrigger++;
          _selectedExpense = null;
        });
      },
      onBack: () => setState(() => _selectedExpense = null),
    );
  }

  Widget _buildGroupDetailsScreen() {
    final group = _selectedGroup!;
    return GroupDetailsScreen(
      key: ValueKey('group_details_${group.id}'),
      group: group,
      refreshTrigger: _groupRefreshTrigger,
      onAddExpense: () => _requestAddExpense(forGroup: group),
      onExpenseTap: (exp) => setState(() => _selectedExpense = exp),
      onSettleUp: () =>
          _openSettlement(currency: group.currency, groupId: group.id),
      onSettleDebt:
          (debtorId, debtorName, creditorId, creditorName, amount, currency) {
            final currentUid = Injection.dataCache.cachedProfile?.id;
            if (currentUid != null && creditorId == currentUid) {
              _openSettlement(
                friend: FriendModel(
                  id: debtorId,
                  name: debtorName,
                  email: '',
                  netBalance: amount,
                  currency: currency,
                ),
                currency: currency,
                groupId: group.id,
              );
            } else {
              _openSettlement(
                friend: FriendModel(
                  id: creditorId,
                  name: creditorName,
                  email: '',
                  netBalance: -amount,
                  currency: currency,
                ),
                recipientId: creditorId,
                recipientName: creditorName,
                amount: amount,
                currency: currency,
                groupId: group.id,
              );
            }
          },
      onGroupUpdated: (updatedGroup) {
        if (mounted) {
          setState(() => _selectedGroup = updatedGroup);
        }
      },
      onBack: () {
        setState(() {
          _selectedGroup = null;
        });
      },
    );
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

    if (_isOpenPaywall) {
      return ProPaywallScreen(
        onBack: () => setState(() => _isOpenPaywall = false),
      );
    }

    if (_isOpenInsights) {
      return SpendingInsightsScreen(
        initialCurrency: _activeCurrency,
        onBack: () => setState(() => _isOpenInsights = false),
      );
    }

    if (_isOpenSearch) {
      return SearchExpensesSheet(
        onBack: () => setState(() => _isOpenSearch = false),
      );
    }

    if (_isScanningAndPaying) {
      return ScanAndPayScreen(
        onBack: () => setState(() => _isScanningAndPaying = false),
        defaultCurrency: _activeCurrency,
        onPaymentRecorded: (exp) {
          Injection.dataCache.invalidateAfterMutation();
          setState(() {
            _groupRefreshTrigger++;
            _isScanningAndPaying = false;
          });
        },
      );
    }

    if (_selectedGroup != null && _selectedFriend == null) {
      final hasChildOverlay =
          _isAddingExpense ||
          _isRecordingSettlement ||
          _selectedExpense != null;
      return Stack(
        children: [
          Offstage(
            offstage: hasChildOverlay,
            child: TickerMode(
              enabled: !hasChildOverlay,
              child: _buildGroupDetailsScreen(),
            ),
          ),
          if (_selectedExpense != null && !_isAddingExpense)
            _buildExpenseDetailsScreen(),
          if (_isRecordingSettlement) _buildRecordSettlementScreen(),
          if (_isAddingExpense) _buildAddExpenseScreen(),
        ],
      );
    }

    if (_isAddingExpense) {
      return _buildAddExpenseScreen();
    }

    if (_isRecordingSettlement) {
      return _buildRecordSettlementScreen();
    }

    if (_selectedExpense != null) {
      return _buildExpenseDetailsScreen();
    }

    if (_selectedFriend != null) {
      return FriendDetailsScreen(
        friend: _selectedFriend!,
        availableGroups: Injection.dataCache.cachedGroups,
        onGroupTap: (grp) => setState(() {
          _selectedFriend = null;
          _selectedGroup = grp;
        }),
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

    final showVoiceFab =
        _currentIndex != 2 && (!_isVoiceOverlayOpen || _isHoldingVoiceFab);
    final showAddExpenseFab =
        _currentIndex != 2 &&
        _groupLoadStatus == GroupLoadStatus.loadedHasGroups &&
        _hasValidActiveGroup;

    return Scaffold(
      appBar: _currentIndex == 0
          ? AppBar(
              title: const EvenBillLogo(size: 28, showWordmark: true),
              bottom: isDark
                  ? const PreferredSize(
                      preferredSize: Size.fromHeight(1),
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: AppColors.darkDivider,
                      ),
                    )
                  : null,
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
                      _unreadNotifications > 99
                          ? '99+'
                          : '$_unreadNotifications',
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
      body: Stack(
        children: [
          _buildTabContent(),
          if (_isVoiceOverlayOpen) ...[
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _isHoldingVoiceFab
                    ? null
                    : () {
                        final ctrl =
                            widget.voiceController ?? _ownedVoiceController;
                        if (ctrl != null) {
                          unawaited(
                            ctrl.disconnect(clearTranscriptBuffers: true),
                          );
                        }
                        setState(() => _isVoiceOverlayOpen = false);
                      },
                child: Container(color: Colors.black.withValues(alpha: 0.22)),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: _isHoldingVoiceFab ? 78 : 0,
              child: HoldToTalkVoiceOverlay(
                controller: _ensureVoiceController(),
                onClose: () => setState(() {
                  _isVoiceOverlayOpen = false;
                  _isHoldingVoiceFab = false;
                }),
                onReviewExpenseDraft: (draft) {
                  setState(() {
                    _isVoiceOverlayOpen = false;
                    _isHoldingVoiceFab = false;
                    _selectedExpense = null;
                    _pendingVoiceDraft = draft;
                    _isAddingExpense = true;
                  });
                },
                onReviewSettlement: (proposal) {
                  setState(() {
                    _isVoiceOverlayOpen = false;
                    _isHoldingVoiceFab = false;
                  });
                  _openSettlement(
                    recipientId: proposal.recipientId,
                    recipientName: proposal.recipientName,
                    amount: proposal.amount,
                    currency: proposal.currency,
                    groupId: proposal.group?.groupId,
                  );
                },
                onSuggestedRoute: _handleVoiceSuggestedRoute,
              ),
            ),
          ],
        ],
      ),
      floatingActionButton: showVoiceFab
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                HoldToTalkVoiceFab(
                  isHolding: _isHoldingVoiceFab,
                  onQuickTap: _handleVoiceQuickTap,
                  onHoldStart: _handleVoiceHoldStart,
                  onHoldEnd: _handleVoiceHoldEnd,
                  onHoldCancel: _handleVoiceHoldCancel,
                ),
                if (showAddExpenseFab)
                  Visibility(
                    visible: !_isVoiceOverlayOpen,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(height: 12),
                        FloatingActionButton.extended(
                          key: const Key('add_expense_fab'),
                          heroTag: 'add_expense_fab',
                          backgroundColor: AppColors.accent(isDark),
                          foregroundColor: AppColors.onAccent(isDark),
                          elevation: isDark ? 0 : 4,
                          shape: RoundedRectangleBorder(
                            borderRadius: AppRadius.roundedMd,
                          ),
                          icon: const Icon(Icons.add_rounded, size: 20),
                          label: const Text(
                            'Add Expense',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          onPressed: () => _requestAddExpense(),
                        ),
                      ],
                    ),
                  ),
              ],
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      bottomNavigationBar: ColoredBox(
        color: AppColors.surfaceBg(isDark),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: isDark
                    ? AppColors.darkBorder
                    : AppColors.lightBorderSubtle,
                width: 1,
              ),
            ),
          ),
          child: SafeArea(
            top: false,
            child: NavigationBar(
              key: const Key('main_bottom_navigation_bar'),
              selectedIndex: _currentIndex,
              onDestinationSelected: (idx) =>
                  setState(() => _currentIndex = idx),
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
          ),
        ),
      ),
    );
  }

  Widget _buildTabContent() {
    return IndexedStack(
      index: _currentIndex,
      children: [
        TickerMode(
          enabled: _currentIndex == 0,
          child: OverviewScreen(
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
        ),
        TickerMode(
          enabled: _currentIndex == 1,
          child: GroupsListScreen(
            defaultCurrency: _activeCurrency,
            isTabActive: _currentIndex == 1,
            onGroupTap: (grp) => setState(() => _selectedGroup = grp),
            onFriendTap: (friend) => setState(() => _selectedFriend = friend),
            onActivityTap: () => setState(() => _isOpenNotifications = true),
          ),
        ),
        TickerMode(
          enabled: _currentIndex == 2,
          child: ProfileSettingsScreen(
            currentThemeMode: widget.currentThemeMode,
            isTabActive: _currentIndex == 2,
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
        ),
      ],
    );
  }
}
