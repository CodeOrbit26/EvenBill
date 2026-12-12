import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/di/injection.dart';
import '../../core/network/api_client.dart';
import '../../core/services/app_data_cache.dart';
import '../../core/services/push_notification_service.dart';
import '../../core/services/qr_scanner_controller.dart';
import '../../core/services/startup_perf.dart';
import '../../core/widgets/dialogs/group_invite_preview_sheet.dart';
import '../../core/widgets/dialogs/join_group_dialog.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/logo/evenbill_logo.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/group_model.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/notification_model.dart';
import '../../core/models/user_model.dart';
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
import '../payments/upi_payment_confirmation_screen.dart'
    show ExternalUpiLauncher;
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
  final int initialTabIndex;
  final QrScannerSessionFactory? scannerSessionFactory;
  final ExternalUpiLauncher? upiLauncher;

  const AppNavigationShell({
    super.key,
    required this.currentThemeMode,
    required this.onThemeChanged,
    required this.onSignOut,
    this.voiceController,
    this.initialTabIndex = 0,
    this.scannerSessionFactory,
    this.upiLauncher,
  });

  @override
  State<AppNavigationShell> createState() => _AppNavigationShellState();
}

class _AppNavigationShellState extends State<AppNavigationShell>
    with WidgetsBindingObserver {
  late int _currentIndex;

  // Active Sub-screen State
  UserModel? _currentUser;
  EntitlementModel? _entitlement;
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
  bool _checkingProGrantPopup = false;
  bool _isHandlingInviteDeepLink = false;
  String? _handledProNoticeId;
  late String _activeCurrency;
  late GroupLoadStatus _groupLoadStatus;
  int _unreadNotifications = 0;
  int _groupRefreshTrigger = 0;
  DateTime? _lastEntitlementSyncAt;
  DateTime? _lastUnreadSyncAt;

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
    _currentIndex = widget.initialTabIndex.clamp(0, 2);
    WidgetsBinding.instance.addObserver(this);
    _currentUser = Injection.dataCache.cachedProfile;
    _entitlement = Injection.dataCache.cachedEntitlement;
    _activeCurrency = Injection.currencyPreference.current;
    _groupLoadStatus = Injection.dataCache.groupLoadStatus;
    _unreadNotifications = Injection.dataCache.unreadNotificationsCount;
    Injection.currencyPreference.notifier.addListener(_onCurrencyPrefChanged);
    Injection.dataCache.groupStatusNotifier.addListener(_onGroupStatusChanged);
    Injection.dataCache.overviewVersion.addListener(_syncCachedUserProfile);
    Injection.dataCache.entitlementNotifier.addListener(_onEntitlementChanged);
    Injection.dataCache.unreadNotificationsNotifier.addListener(
      _onUnreadChanged,
    );
    Injection.dataCache.notificationsVersion.addListener(
      _onNotificationsInvalidated,
    );
    Injection.dataCache.initialOverviewSettledNotifier.addListener(
      _onInitialOverviewSettled,
    );
    Injection.apiClient.backendReachableNotifier.addListener(
      _onBackendReachabilityChanged,
    );
    Injection.deepLinkService.pendingInviteNotifier.addListener(
      _onPendingInviteDeepLinkChanged,
    );
    PushNotificationService.setOnNotificationTap(_handlePushNotificationTap);
    if (Injection.deepLinkService.pendingInvite != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_maybeHandlePendingGroupInvite());
        }
      });
    }
    _loadUserCurrency();
    unawaited(_refreshEntitlementInBackground());
    // Defer low-priority unread count and push sync until Overview/backend settles
    // so primary balance sync never competes on cold starts.
    if (Injection.dataCache.hasInitialOverviewSettled ||
        Injection.apiClient.isBackendReachable) {
      _unreadInitTimer = Timer(const Duration(milliseconds: 150), () {
        if (mounted) {
          _triggerBackgroundNotificationSync();
        }
      });
    } else {
      final fallbackDelay = ApiClient.isTestEnvironment
          ? const Duration(milliseconds: 350)
          : const Duration(seconds: 90);
      _unreadInitTimer = Timer(fallbackDelay, () {
        if (mounted) {
          _triggerBackgroundNotificationSync();
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _syncCachedUserProfile();
      unawaited(_refreshUnreadCount());
      unawaited(_refreshEntitlementInBackground());
      unawaited(_syncPushRegistrationInBackground());
    }
  }

  bool get _canUseVoice =>
      (_entitlement?.isPro ?? false) && (_entitlement?.voiceEnabled ?? false);

  bool get _canUseScanAndPay =>
      (_entitlement?.isPro ?? false) &&
      (_entitlement?.scanAndPayEnabled ?? false);

  void _onEntitlementChanged() {
    final next = Injection.dataCache.cachedEntitlement;
    if (!mounted) return;
    if (next != null) {
      _lastEntitlementSyncAt = DateTime.now();
      unawaited(_maybeShowProGrantNotice(next));
    }
    if (next == _entitlement) return;
    setState(() {
      _entitlement = next;
      if (!_canUseVoice && (_isVoiceOverlayOpen || _isHoldingVoiceFab)) {
        _isVoiceOverlayOpen = false;
        _isHoldingVoiceFab = false;
      }
      if (!_canUseScanAndPay && _isScanningAndPaying) {
        _isScanningAndPaying = false;
      }
    });
  }

  Future<void> _refreshEntitlementInBackground({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh &&
        _lastEntitlementSyncAt != null &&
        DateTime.now().difference(_lastEntitlementSyncAt!) <
            AppDataCache.defaultStaleDuration &&
        (_entitlement != null ||
            Injection.dataCache.cachedEntitlement != null)) {
      StartupPerf.markEntitlementSettled();
      return;
    }
    if (!forceRefresh &&
        Injection.dataCache.overviewSnapshot != null &&
        !Injection.apiClient.isBackendReachable) {
      await Injection.apiClient.waitForBackendReachable(
        timeout: ApiClient.isTestEnvironment
            ? const Duration(seconds: 6)
            : const Duration(seconds: 90),
      );
      if (!mounted) return;
      if (!ApiClient.isTestEnvironment &&
          !Injection.apiClient.isBackendReachable) {
        StartupPerf.markEntitlementSettled();
        return;
      }
    }
    StartupPerf.startSpan('entitlement_sync');
    try {
      final ent = await Injection.dataCache.deduplicate<EntitlementModel>(
        'profile:entitlements',
        () => Injection.subscriptionRepository.getEntitlements().timeout(
          const Duration(seconds: 25),
        ),
      );
      _lastEntitlementSyncAt = DateTime.now();
      Injection.dataCache.setEntitlement(ent);
      if (mounted && _entitlement != ent) {
        setState(() => _entitlement = ent);
      }
      if (mounted) {
        unawaited(_maybeShowProGrantNotice(ent));
      }
    } catch (_) {
    } finally {
      StartupPerf.endSpan('entitlement_sync');
      StartupPerf.markEntitlementSettled();
    }
  }

  void _onPendingInviteDeepLinkChanged() {
    if (!mounted) return;
    if (Injection.deepLinkService.pendingInvite == null) return;
    unawaited(_maybeHandlePendingGroupInvite());
  }

  Future<void> _maybeHandlePendingGroupInvite() async {
    if (!mounted || _isHandlingInviteDeepLink) return;
    final pending = Injection.deepLinkService.pendingInvite;
    if (pending == null) return;

    _isHandlingInviteDeepLink = true;
    try {
      await Injection.deepLinkService.clearPendingInvite();
      if (!mounted) return;
      final outcome = await showGroupInvitePreviewSheet(
        context: context,
        invite: pending,
      );
      if (!mounted || outcome == null) return;

      final targetGroup = outcome.joinedOrExistingGroup;
      if (targetGroup != null) {
        Injection.dataCache.onGroupCreated(targetGroup);
        setState(() {
          _isOpenNotifications = false;
          _isOpenPaywall = false;
          _isOpenInsights = false;
          _isOpenSearch = false;
          _isScanningAndPaying = false;
          _isAddingExpense = false;
          _isRecordingSettlement = false;
          _selectedExpense = null;
          _selectedFriend = null;
          _selectedGroup = targetGroup;
          _currentIndex = 1;
          _groupRefreshTrigger++;
        });
        AppSnackbar.showSuccess(context, 'Opened ${targetGroup.name}!');
        return;
      }

      if (outcome.openManualEntry && mounted) {
        await showJoinGroupDialog(
          context: context,
          onSubmit: (code) async {
            final group = await Injection.groupRepository
                .joinGroupByCode(code, idempotent: true)
                .timeout(const Duration(seconds: 20));
            Injection.dataCache.onGroupCreated(group);
            if (!mounted) return;
            setState(() {
              _isOpenNotifications = false;
              _selectedFriend = null;
              _selectedExpense = null;
              _selectedGroup = group;
              _currentIndex = 1;
              _groupRefreshTrigger++;
            });
            AppSnackbar.showSuccess(
              context,
              'Successfully joined ${group.name}!',
            );
          },
          onAlreadyMember: () {
            if (!mounted) return;
            setState(() {
              _currentIndex = 1;
              _groupRefreshTrigger++;
            });
          },
        );
      }
    } finally {
      _isHandlingInviteDeepLink = false;
    }
  }

  Future<void> _maybeShowProGrantNotice(EntitlementModel ent) async {
    final notice = ent.pendingProGrantNotice;
    if (notice == null || notice.notificationId.trim().isEmpty) return;
    final nid = notice.notificationId.trim();
    if (_checkingProGrantPopup || _handledProNoticeId == nid) return;
    _checkingProGrantPopup = true;
    try {
      var uid =
          _currentUser?.id ??
          Injection.dataCache.cachedProfile?.id ??
          Injection.tokenStorage.getCachedUserSync()?.id;
      if (uid == null || uid.trim().isEmpty) {
        try {
          uid =
              (await Injection.tokenStorage.getCachedUser())?.id ??
              (await Injection.authRepository.getCachedUser())?.id;
        } catch (_) {}
      }
      final alreadyShown = await Injection.tokenStorage.getShownProNoticeId(
        userId: uid,
      );
      if (alreadyShown == nid) {
        _handledProNoticeId = nid;
        return;
      }
      _handledProNoticeId = nid;
      await Injection.tokenStorage.markProNoticeShown(nid, userId: uid);
      try {
        await Injection.notificationRepository.markAsRead(nid);
      } catch (_) {}
      if (!mounted) return;
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final accent = AppColors.accent(isDark);
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          icon: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.workspace_premium_rounded,
              color: accent,
              size: 28,
            ),
          ),
          title: Text(
            notice.title.isNotEmpty ? notice.title : "You're now a Pro member!",
            textAlign: TextAlign.center,
          ),
          content: Text(
            notice.body.isNotEmpty ? notice.body : 'Your EvenBill Pro membership is now active with Voice Assistant, Scan & Pay, Receipt OCR, and unlimited tracking.',
            textAlign: TextAlign.center,
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            FilledButton(
              key: const Key('pro_grant_welcome_ok_button'),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Awesome!'),
            ),
          ],
        ),
      );
    } finally {
      _checkingProGrantPopup = false;
    }
  }

  void _requestScanAndPay() {
    if (!_canUseScanAndPay) {
      setState(() => _isOpenPaywall = true);
      return;
    }
    setState(() => _isScanningAndPaying = true);
  }

  void _syncCachedUserProfile() {
    final latest = Injection.dataCache.cachedProfile;
    if (mounted &&
        latest != null &&
        (latest.id != _currentUser?.id ||
            latest.fullName != _currentUser?.fullName ||
            latest.avatarUrl != _currentUser?.avatarUrl)) {
      setState(() => _currentUser = latest);
    }
    if (mounted &&
        _entitlement == null &&
        Injection.dataCache.cachedEntitlement == null) {
      unawaited(_refreshEntitlementInBackground());
    }
  }

  void _onInitialOverviewSettled() {
    if (!mounted ||
        _backgroundStartupSynced ||
        !Injection.dataCache.hasInitialOverviewSettled) {
      return;
    }
    if (!ApiClient.isTestEnvironment &&
        Injection.dataCache.overviewSnapshot != null &&
        !Injection.apiClient.isBackendReachable) {
      return;
    }
    _unreadInitTimer?.cancel();
    _unreadInitTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) {
        _triggerBackgroundNotificationSync();
      }
    });
  }

  void _onBackendReachabilityChanged() {
    if (!mounted || !Injection.apiClient.isBackendReachable) return;
    if (!_backgroundStartupSynced) {
      _unreadInitTimer?.cancel();
      _unreadInitTimer = Timer(const Duration(milliseconds: 150), () {
        if (mounted) {
          _triggerBackgroundNotificationSync();
        }
      });
    }
    if (_lastEntitlementSyncAt == null) {
      unawaited(_refreshEntitlementInBackground());
    }
  }

  void _triggerBackgroundNotificationSync() {
    if (_backgroundStartupSynced || !mounted) return;
    _backgroundStartupSynced = true;
    StartupPerf.startSpan('background_sync');
    unawaited(
      Future.wait<void>([
        _refreshUnreadCount(),
        _syncPushRegistrationInBackground(),
      ]).whenComplete(() {
        StartupPerf.endSpan('background_sync');
        StartupPerf.markOnce('background_sync_done');
        StartupPerf.logSummary();
      }),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _unreadInitTimer?.cancel();
    _unreadInitTimer = null;
    PushNotificationService.setOnNotificationTap(null);
    Injection.currencyPreference.notifier.removeListener(
      _onCurrencyPrefChanged,
    );
    Injection.dataCache.groupStatusNotifier.removeListener(
      _onGroupStatusChanged,
    );
    Injection.dataCache.overviewVersion.removeListener(_syncCachedUserProfile);
    Injection.dataCache.entitlementNotifier.removeListener(
      _onEntitlementChanged,
    );
    Injection.dataCache.unreadNotificationsNotifier.removeListener(
      _onUnreadChanged,
    );
    Injection.dataCache.notificationsVersion.removeListener(
      _onNotificationsInvalidated,
    );
    Injection.dataCache.initialOverviewSettledNotifier.removeListener(
      _onInitialOverviewSettled,
    );
    Injection.apiClient.backendReachableNotifier.removeListener(
      _onBackendReachabilityChanged,
    );
    Injection.deepLinkService.pendingInviteNotifier.removeListener(
      _onPendingInviteDeepLinkChanged,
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
    if (!_canUseVoice) {
      setState(() => _isOpenPaywall = true);
      return;
    }
    _ensureVoiceController();
    setState(() => _isVoiceOverlayOpen = true);
  }

  void _handleVoiceHoldStart() {
    if (!_canUseVoice) {
      setState(() => _isOpenPaywall = true);
      return;
    }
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
      final normalized = route.toUpperCase().trim();
      if (normalized == 'GROUPS' || normalized == 'FRIENDS') {
        _currentIndex = 1;
      } else if (normalized == 'SETTINGS' ||
          normalized == 'ACCOUNT' ||
          normalized == 'ACCOUNTS') {
        _currentIndex = 2;
      } else if (normalized == 'NOTIFICATIONS' || normalized == 'ACTIVITY') {
        _isOpenNotifications = true;
      } else {
        _currentIndex = 0;
      }
    });
  }

  void _onUnreadChanged() {
    final next = Injection.dataCache.unreadNotificationsCount;
    if (mounted && next != _unreadNotifications) {
      setState(() => _unreadNotifications = next);
    }
  }

  void _onNotificationsInvalidated() {
    _lastUnreadSyncAt = null;
    unawaited(_refreshUnreadCount(forceRefresh: true));
  }

  Future<void> _refreshUnreadCount({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _lastUnreadSyncAt != null &&
        DateTime.now().difference(_lastUnreadSyncAt!) <
            AppDataCache.defaultStaleDuration) {
      return;
    }
    try {
      final count = await Injection.dataCache.deduplicate(
        'notifications:unread_count',
        () => Injection.notificationRepository.getUnreadCount().timeout(
          const Duration(seconds: 12),
        ),
      );
      _lastUnreadSyncAt = DateTime.now();
      Injection.dataCache.setUnreadNotificationsCount(count);
    } catch (_) {}
  }

  Future<void> _syncPushRegistrationInBackground({
    bool forceRefresh = false,
  }) async {
    final uid =
        _currentUser?.id ??
        Injection.dataCache.cachedProfile?.id ??
        Injection.tokenStorage.getCachedUserSync()?.id;

    if (!forceRefresh &&
        await PushNotificationService.hasFreshPersistedSync(userId: uid)) {
      return;
    }

    if (!mounted) return;

    var prefs = Injection.dataCache.cachedNotificationPreferences;
    try {
      Map<String, dynamic>? pushStatus;
      try {
        pushStatus = await Injection.dataCache.deduplicate(
          'profile:push_status',
          () => Injection.notificationRepository.getPushStatus().timeout(
            const Duration(seconds: 12),
          ),
        );
      } catch (_) {}

      final backendConfigured =
          pushStatus?['push_configured'] as bool? ??
          prefs?.pushConfigured ??
          false;
      final backendPushEnabled =
          pushStatus?['push_enabled'] as bool? ?? prefs?.pushEnabled ?? false;
      final activeDevicesCount =
          (pushStatus?['active_devices_count'] as num?)?.toInt() ?? 0;
      final fcmAuthInitialized = pushStatus?['fcm_auth_initialized'] as bool?;
      final initError = pushStatus?['initialization_error']?.toString();

      if (pushStatus != null) {
        final hydrated = prefs != null
            ? prefs.copyWith(
                pushConfigured: backendConfigured,
                pushEnabled: backendPushEnabled,
              )
            : NotificationPreferenceModel(
                userId: uid ?? '',
                pushConfigured: backendConfigured,
                pushEnabled: backendPushEnabled,
              );
        Injection.dataCache.setNotificationPreferences(hydrated);
      }

      var shouldRequestPermission = false;
      if (backendConfigured && backendPushEnabled) {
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
        pushEnabled: backendPushEnabled,
        requestPermissionIfNeeded: shouldRequestPermission,
        currentUserId: uid,
        backendActiveDevicesCount: activeDevicesCount,
        backendDeviceCountKnown: pushStatus != null,
        backendStatusKnown: pushStatus != null,
        backendFcmAuthInitialized: fcmAuthInitialized,
        backendInitError: initError,
      );
    } catch (_) {}
  }

  void _handlePushNotificationTap(String? deepLink, Map<String, dynamic> data) {
    if (!mounted) return;
    final groupId = data['group_id']?.toString();
    final expenseId = data['expense_id']?.toString();
    final ntype = data['notification_type']?.toString() ?? '';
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
    if (ntype == 'GROUP_INVITATION_SENT' ||
        link.startsWith('/invitations') ||
        link == '/activity') {
      setState(() {
        _isOpenNotifications = true;
        _selectedGroup = null;
        _selectedExpense = null;
        _selectedFriend = null;
      });
      return;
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
    if (ntype.startsWith('FRIEND_REQUEST') || link.startsWith('/friends')) {
      setState(() {
        _isOpenNotifications = false;
        _selectedGroup = null;
        _selectedExpense = null;
        _selectedFriend = null;
        _currentIndex = 1;
      });
      return;
    }
    if (link == '/account' || link == '/accounts' || link == '/settings') {
      setState(() {
        _isOpenNotifications = false;
        _selectedGroup = null;
        _selectedExpense = null;
        _selectedFriend = null;
        _currentIndex = 2;
      });
      return;
    }
    if (link == '/overview') {
      setState(() {
        _isOpenNotifications = false;
        _selectedGroup = null;
        _selectedExpense = null;
        _selectedFriend = null;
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
    if (!mounted || next == _activeCurrency) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final latest = Injection.currencyPreference.current;
        if (mounted && _activeCurrency != latest) {
          setState(() => _activeCurrency = latest);
        }
      });
      return;
    }
    setState(() => _activeCurrency = next);
  }

  void _onGroupStatusChanged() {
    final next = Injection.dataCache.groupLoadStatus;
    if (!mounted || next == _groupLoadStatus) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final latest = Injection.dataCache.groupLoadStatus;
        if (mounted && _groupLoadStatus != latest) {
          setState(() => _groupLoadStatus = latest);
        }
      });
      return;
    }
    setState(() => _groupLoadStatus = next);
  }

  Future<void> _loadUserCurrency() async {
    try {
      final user =
          Injection.dataCache.cachedProfile ??
          await Injection.authRepository.getCachedUser();
      Injection.dataCache.bindOwner(user?.id);
      if (mounted && user != null) {
        setState(() => _currentUser = user);
      }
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

  bool get _hasAnyOpenOverlay =>
      _isVoiceOverlayOpen ||
      _isAddingExpense ||
      _isRecordingSettlement ||
      _isScanningAndPaying ||
      _isOpenNotifications ||
      _isOpenPaywall ||
      _isOpenInsights ||
      _isOpenSearch ||
      _selectedExpense != null ||
      _selectedFriend != null ||
      _selectedGroup != null;

  void _handleAndroidBack() {
    if (_isVoiceOverlayOpen) {
      final ctrl = widget.voiceController ?? _ownedVoiceController;
      if (ctrl != null) {
        unawaited(ctrl.disconnect(clearTranscriptBuffers: true));
      }
      setState(() {
        _isVoiceOverlayOpen = false;
        _isHoldingVoiceFab = false;
      });
      return;
    }
    if (_isAddingExpense) {
      setState(() {
        _isAddingExpense = false;
        _pendingVoiceDraft = null;
      });
      return;
    }
    if (_isRecordingSettlement) {
      setState(() {
        _isRecordingSettlement = false;
        _settlementFriend = null;
        _settlementRecipientId = null;
        _settlementRecipientName = null;
      });
      return;
    }
    if (_isScanningAndPaying) {
      setState(() => _isScanningAndPaying = false);
      return;
    }
    if (_isOpenNotifications) {
      setState(() => _isOpenNotifications = false);
      _refreshUnreadCount();
      return;
    }
    if (_isOpenPaywall) {
      setState(() => _isOpenPaywall = false);
      return;
    }
    if (_isOpenInsights) {
      setState(() => _isOpenInsights = false);
      return;
    }
    if (_isOpenSearch) {
      setState(() => _isOpenSearch = false);
      return;
    }
    if (_selectedExpense != null) {
      setState(() => _selectedExpense = null);
      return;
    }
    if (_selectedFriend != null) {
      Injection.dataCache.invalidateAfterMutation();
      setState(() => _selectedFriend = null);
      return;
    }
    if (_selectedGroup != null) {
      setState(() => _selectedGroup = null);
      return;
    }
    if (_currentIndex != 0) {
      setState(() => _currentIndex = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSystemPop = !_hasAnyOpenOverlay && _currentIndex == 0;
    return PopScope(
      canPop: canSystemPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleAndroidBack();
        }
      },
      child: _buildActiveView(context),
    );
  }

  Widget _buildActiveView(BuildContext context) {
    // Sub-screen routing
    if (_isOpenNotifications) {
      return NotificationsScreen(
        onBack: () {
          setState(() => _isOpenNotifications = false);
          _refreshUnreadCount();
        },
        onSessionExpired: widget.onSignOut,
        onOpenGroup: _openGroupFromDeepLink,
        onOpenExpense: _openExpenseFromDeepLink,
        onOpenFriends: () {
          setState(() {
            _isOpenNotifications = false;
            _selectedGroup = null;
            _selectedExpense = null;
            _currentIndex = 1;
          });
          _refreshUnreadCount();
        },
      );
    }

    if (_isOpenPaywall) {
      return ProPaywallScreen(
        onBack: () => setState(() => _isOpenPaywall = false),
        onUpgradeSuccess: () {
          unawaited(_refreshEntitlementInBackground());
          setState(() {
            _entitlement = Injection.dataCache.cachedEntitlement;
            _isOpenPaywall = false;
          });
        },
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
      if (!_canUseScanAndPay) {
        return ProPaywallScreen(
          onBack: () => setState(() => _isScanningAndPaying = false),
          onUpgradeSuccess: () {
            unawaited(_refreshEntitlementInBackground());
            setState(
              () => _entitlement = Injection.dataCache.cachedEntitlement,
            );
          },
        );
      }
      return ScanAndPayScreen(
        onBack: () => setState(() => _isScanningAndPaying = false),
        defaultCurrency: _activeCurrency,
        scannerSessionFactory: widget.scannerSessionFactory,
        upiLauncher: widget.upiLauncher,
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

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final showVoiceFab =
        _canUseVoice &&
        _currentIndex != 2 &&
        (!_isVoiceOverlayOpen || _isHoldingVoiceFab);
    final showAddExpenseFab =
        _currentIndex != 2 &&
        _groupLoadStatus == GroupLoadStatus.loadedHasGroups &&
        _hasValidActiveGroup;

    return Scaffold(
      appBar: _currentIndex == 0
          ? AppBar(
              title: const FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: EvenBillLogo(size: 28, showWordmark: true),
              ),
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
          if (_canUseVoice && _isVoiceOverlayOpen) ...[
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
      floatingActionButton: (showVoiceFab || showAddExpenseFab)
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (showVoiceFab)
                  HoldToTalkVoiceFab(
                    isHolding: _isHoldingVoiceFab,
                    onQuickTap: _handleVoiceQuickTap,
                    onHoldStart: _handleVoiceHoldStart,
                    onHoldEnd: _handleVoiceHoldEnd,
                    onHoldCancel: _handleVoiceHoldCancel,
                  ),
                if (showAddExpenseFab)
                  Visibility(
                    visible: !(_canUseVoice && _isVoiceOverlayOpen),
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showVoiceFab) const SizedBox(height: 12),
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
                  icon: Icon(Icons.person_outline_rounded),
                  selectedIcon: Icon(Icons.person_rounded),
                  label: 'Accounts',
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
            showScanAndPay: _canUseScanAndPay,
            onScanReceiptTap: _canUseScanAndPay ? _requestScanAndPay : null,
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
            showScanAndPay: _canUseScanAndPay,
            onScanAndPayTap: _canUseScanAndPay ? _requestScanAndPay : null,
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
