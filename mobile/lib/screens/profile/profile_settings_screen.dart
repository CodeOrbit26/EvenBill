import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/notification_model.dart';
import '../../core/models/user_model.dart';
import '../../core/services/push_notification_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/identity_utils.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/inputs/currency_picker_sheet.dart';
import '../admin/admin_audit_logs_screen.dart';
import '../admin/admin_plan_config_screen.dart';
import '../admin/admin_users_screen.dart';
import '../admin/super_admin_dashboard_screen.dart';
import '../settings/data_export_sheet.dart';
import '../settings/delete_account_flow_sheet.dart';
import '../settings/help_faq_screen.dart';
import '../settings/privacy_security_screen.dart';
import '../settings/report_problem_screen.dart';
import 'edit_profile_screen.dart';

class ProfileSettingsScreen extends StatefulWidget {
  final ThemeMode currentThemeMode;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<String>? onCurrencyChanged;
  final VoidCallback onOpenPaywall;
  final VoidCallback onSignOut;
  final VoidCallback? onActivityTap;
  final bool isTabActive;

  const ProfileSettingsScreen({
    super.key,
    required this.currentThemeMode,
    required this.onThemeChanged,
    this.onCurrencyChanged,
    required this.onOpenPaywall,
    required this.onSignOut,
    this.onActivityTap,
    this.isTabActive = true,
  });

  @override
  State<ProfileSettingsScreen> createState() => _ProfileSettingsScreenState();
}

class _ProfileSettingsScreenState extends State<ProfileSettingsScreen>
    with WidgetsBindingObserver {
  String _appVersion = '1.0.0';
  String _fullAppVersion = '1.0.0+1';

  UserModel? _user;
  EntitlementModel? _entitlement;
  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _isDeletingAccount = false;
  String? _loadError;
  String? _refreshError;

  bool _notificationsEnabled = false;
  bool _pushConfigured = false;
  int _pushActiveDevicesCount = 0;
  bool? _pushFcmAuthInitialized;
  bool _hasLoadedFullPreferences = false;
  bool _hasSyncedPushStatus = false;
  bool _isUpdatingNotifications = false;
  bool _osPermissionDeclined = false;
  bool _pendingEnableAfterSettings = false;
  PushNotificationSnapshot _pushSnapshot =
      PushNotificationService.currentSnapshot;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Injection.dataCache.profileNotifier.addListener(_onCachedProfileChanged);
    _loadPackageVersion();
    _isLoading = widget.isTabActive;
    final cachedProfile = Injection.dataCache.cachedProfile;
    final cachedEnt = Injection.dataCache.cachedEntitlement;
    final cachedPrefs = Injection.dataCache.cachedNotificationPreferences;
    if (cachedProfile != null && !isPlaceholderUserId(cachedProfile.id)) {
      _user = cachedProfile;
      _entitlement = cachedEnt;
      _isLoading = false;
    }
    if (cachedPrefs != null) {
      _applyPreferences(cachedPrefs, syncDevice: widget.isTabActive);
    } else if (widget.isTabActive) {
      unawaited(
        _syncPushStatus(
          NotificationPreferenceModel(
            userId: cachedProfile?.id ?? '',
            pushConfigured: false,
            pushEnabled: false,
          ),
          backendStatusKnown: false,
        ),
      );
    }
    if (widget.isTabActive) {
      _loadProfile(forceRefresh: false);
    }
  }

  @override
  void dispose() {
    Injection.dataCache.profileNotifier.removeListener(_onCachedProfileChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onCachedProfileChanged() {
    if (!mounted) return;
    final nextProfile = Injection.dataCache.profileNotifier.value;
    if (nextProfile == null || isPlaceholderUserId(nextProfile.id)) return;
    if (_user == null ||
        _user!.id != nextProfile.id ||
        _user!.fullName != nextProfile.fullName ||
        _user!.avatarUrl != nextProfile.avatarUrl ||
        _user!.googleAvatarUrl != nextProfile.googleAvatarUrl ||
        _user!.uploadedAvatarUrl != nextProfile.uploadedAvatarUrl ||
        _user!.isPro != nextProfile.isPro ||
        _user!.isVerified != nextProfile.isVerified) {
      void applyProfile() {
        final latest = Injection.dataCache.profileNotifier.value;
        if (!mounted || latest == null || isPlaceholderUserId(latest.id)) {
          return;
        }
        setState(() {
          _user = latest;
          _isLoading = false;
        });
      }

      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) => applyProfile());
      } else {
        applyProfile();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      if (!widget.isTabActive) return;
      if (_pendingEnableAfterSettings) {
        _pendingEnableAfterSettings = false;
        unawaited(_handleToggleMasterNotifications(true, fromSettingsReturn: true));
        return;
      }
      final prefs = Injection.dataCache.cachedNotificationPreferences;
      unawaited(
        _syncPushStatus(
          prefs ??
              NotificationPreferenceModel(
                userId: _user?.id ?? '',
                pushConfigured: _pushConfigured,
                pushEnabled: _notificationsEnabled,
              ),
        ),
      );
    }
  }

  Future<void> _loadPackageVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted || info.version.isEmpty) return;
      final cleanVer = info.version.trim().split('+').first.trim();
      final build = info.buildNumber.isNotEmpty ? info.buildNumber : '1';
      setState(() {
        _appVersion = cleanVer.isEmpty ? '1.0.0' : cleanVer;
        _fullAppVersion = '$_appVersion+$build';
      });
    } catch (_) {}
  }

  Future<void> _syncPushStatus(
    NotificationPreferenceModel prefs, {
    bool requestPermissionIfNeeded = false,
    bool? backendStatusKnown,
  }) async {
    final snap = await PushNotificationService.evaluateAndSync(
      backendPushConfigured: prefs.pushConfigured,
      pushEnabled: prefs.pushEnabled,
      requestPermissionIfNeeded: requestPermissionIfNeeded,
      currentUserId: _user?.id,
      backendActiveDevicesCount: _pushActiveDevicesCount,
      backendDeviceCountKnown: _hasSyncedPushStatus,
      backendStatusKnown: backendStatusKnown ?? _hasSyncedPushStatus,
      backendFcmAuthInitialized: _pushFcmAuthInitialized,
    );
    if (!mounted) return;
    setState(() {
      _pushSnapshot = snap;
      _pushConfigured = snap.clientConfigured && snap.backendConfigured;
      _notificationsEnabled = snap.pushEnabled;
      if (snap.hasPermission) {
        _osPermissionDeclined = false;
      } else if (snap.osPermanentlyDenied) {
        _osPermissionDeclined = true;
      }
    });
  }

  Future<void> _handleToggleMasterNotifications(
    bool enable, {
    bool fromSettingsReturn = false,
  }) async {
    if (_isUpdatingNotifications) return;

    if (!enable) {
      final prev = _notificationsEnabled;
      setState(() => _isUpdatingNotifications = true);
      try {
        await _updateNotificationPref(
          applyOptimistic: () => _notificationsEnabled = false,
          rollback: () => _notificationsEnabled = prev,
          request: () => Injection.notificationRepository.updatePreferences(
            pushEnabled: false,
          ),
          successMessage: 'Notifications disabled',
        );
      } finally {
        if (mounted) {
          setState(() => _isUpdatingNotifications = false);
        }
      }
      return;
    }

    setState(() => _isUpdatingNotifications = true);
    try {
      var currentPrefs = Injection.dataCache.cachedNotificationPreferences;
      try {
        final pushStatus = await Injection.notificationRepository
            .getPushStatus()
            .timeout(const Duration(seconds: 8));
        final backendConfigured =
            pushStatus['push_configured'] as bool? ??
            currentPrefs?.pushConfigured ??
            _pushConfigured;
        final activeCount =
            (pushStatus['active_devices_count'] as num?)?.toInt() ?? 0;
        final fcmInit = pushStatus['fcm_auth_initialized'] as bool?;
        _pushActiveDevicesCount = activeCount;
        _pushFcmAuthInitialized = fcmInit;
        _pushConfigured = backendConfigured;
        _hasSyncedPushStatus = true;
        currentPrefs = (currentPrefs ??
                NotificationPreferenceModel(
                  userId: _user?.id ?? '',
                  pushEnabled: false,
                ))
            .copyWith(pushConfigured: backendConfigured);
        Injection.dataCache.setNotificationPreferences(currentPrefs);
      } catch (_) {}

      final alreadyPrompted =
          await Injection.tokenStorage.hasPromptedPushPermission();
      final canPrompt =
          !fromSettingsReturn &&
          !_osPermissionDeclined &&
          !_pushSnapshot.osPermanentlyDenied &&
          !alreadyPrompted;

      final prefs =
          currentPrefs ??
          NotificationPreferenceModel(
            userId: _user?.id ?? '',
            pushConfigured: _pushConfigured,
            pushEnabled: true,
          );

      if (canPrompt) {
        await Injection.tokenStorage.markPushPermissionPrompted();
      }

      final snap = await PushNotificationService.evaluateAndSync(
        backendPushConfigured: prefs.pushConfigured,
        pushEnabled: true,
        requestPermissionIfNeeded: canPrompt,
        currentUserId: _user?.id,
        backendActiveDevicesCount: _pushActiveDevicesCount,
        backendDeviceCountKnown: _hasSyncedPushStatus,
        backendStatusKnown: _hasSyncedPushStatus,
        backendFcmAuthInitialized: _pushFcmAuthInitialized,
      );
      if (!mounted) return;

      if (!snap.hasPermission) {
        _osPermissionDeclined = true;
        setState(() {
          _pushSnapshot = snap;
          _notificationsEnabled = false;
        });
        AppSnackbar.showInfo(
          context,
          'Allow notifications in device settings to enable alerts.',
        );
        return;
      }

      if (!snap.clientConfigured || !snap.backendConfigured) {
        setState(() {
          _pushSnapshot = snap;
          _notificationsEnabled = false;
        });
        AppSnackbar.showInfo(
          context,
          'Notifications are currently unavailable on this device. In-app alerts remain active.',
        );
        return;
      }

      if (snap.status == PushNotificationStatus.temporarilyUnavailable ||
          !snap.deviceRegistered) {
        setState(() {
          _pushSnapshot = snap;
          _notificationsEnabled = false;
        });
        AppSnackbar.showError(
          context,
          'Could not enable notifications right now. Please try again shortly.',
        );
        return;
      }

      final prev = _notificationsEnabled;
      await _updateNotificationPref(
        applyOptimistic: () {
          _pushSnapshot = snap;
          _notificationsEnabled = true;
        },
        rollback: () => _notificationsEnabled = prev,
        request: () => Injection.notificationRepository.updatePreferences(
          pushEnabled: true,
          emailEnabled: true,
          expenseAdded: true,
          settlementRecorded: true,
          groupInvitations: true,
          friendRequests: true,
        ),
        successMessage: 'Notifications enabled',
      );
    } finally {
      if (mounted) {
        setState(() => _isUpdatingNotifications = false);
      }
    }
  }

  @override
  void didUpdateWidget(covariant ProfileSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isTabActive && !oldWidget.isTabActive) {
      final cachedProfile = Injection.dataCache.cachedProfile;
      final cachedEnt = Injection.dataCache.cachedEntitlement;
      if (cachedProfile != null &&
          !isPlaceholderUserId(cachedProfile.id) &&
          (_user?.id != cachedProfile.id ||
              _user?.isPro != cachedProfile.isPro ||
              (cachedEnt != null &&
                  (_entitlement?.isPro != cachedEnt.isPro ||
                      _entitlement?.plan != cachedEnt.plan)))) {
        setState(() {
          _user = cachedProfile;
          _entitlement = cachedEnt ?? _entitlement;
          _isLoading = false;
        });
      }
      _loadProfile(forceRefresh: false);
    }
  }

  void _applyPreferences(
    NotificationPreferenceModel prefs, {
    bool syncDevice = true,
  }) {
    _pushConfigured = prefs.pushConfigured;
    _notificationsEnabled = prefs.pushConfigured && prefs.pushEnabled;
    if (syncDevice) {
      unawaited(
        _syncPushStatus(
          prefs,
          backendStatusKnown: _hasLoadedFullPreferences || _hasSyncedPushStatus,
        ),
      );
    }
  }

  Future<void> _loadProfile({bool forceRefresh = true}) async {
    final hasCached = _user != null && !isPlaceholderUserId(_user!.id);
    final needProfile =
        forceRefresh || !hasCached || !Injection.dataCache.isProfileFresh();
    final needEntitlement =
        forceRefresh ||
        (_entitlement == null && Injection.dataCache.cachedEntitlement == null) ||
        !Injection.dataCache.isProfileFresh();
    final needPrefs =
        forceRefresh ||
        !_hasLoadedFullPreferences ||
        !Injection.dataCache.isNotificationPreferencesFresh();
    final needPushStatus = forceRefresh || !_hasSyncedPushStatus;

    if (!needProfile && !needEntitlement && !needPrefs && !needPushStatus) {
      return;
    }

    setState(() {
      if (hasCached) {
        _isRefreshing = true;
        _refreshError = null;
      } else {
        _isLoading = true;
        _loadError = null;
      }
    });

    const timeout = Duration(seconds: 22);
    try {
      if (forceRefresh) {
        await Injection.authRepository.refreshSupabaseIdentityMetadata(
          force: true,
        );
      }
      final results = await Future.wait([
        needProfile
            ? Injection.dataCache.deduplicate(
                'profile:me',
                () => Injection.authRepository.getMe().timeout(timeout),
              )
            : Future<UserModel>.value(_user!),
        needEntitlement
            ? Injection.dataCache.deduplicate(
                'profile:entitlements',
                () => Injection.subscriptionRepository
                    .getEntitlements()
                    .timeout(timeout)
                    .then<EntitlementModel?>((value) => value)
                    .catchError((_) => null),
              )
            : Future<EntitlementModel?>.value(
                _entitlement ?? Injection.dataCache.cachedEntitlement,
              ),
        needPrefs
            ? Injection.dataCache.deduplicate(
                'profile:notification_prefs',
                () => Injection.notificationRepository
                    .getPreferences()
                    .timeout(timeout)
                    .then<NotificationPreferenceModel?>((value) => value)
                    .catchError((_) => null),
              )
            : Future<NotificationPreferenceModel?>.value(
                Injection.dataCache.cachedNotificationPreferences,
              ),
        needPushStatus
            ? Injection.dataCache.deduplicate(
                'profile:push_status',
                () => Injection.notificationRepository
                    .getPushStatus()
                    .timeout(timeout)
                    .then<Map<String, dynamic>?>((value) => value)
                    .catchError((_) => null),
              )
            : Future<Map<String, dynamic>?>.value(null),
      ]);

      final user = results[0] as UserModel;
      final ent = results[1] as EntitlementModel?;
      var prefs = results[2] as NotificationPreferenceModel?;
      final pushStatus = results[3] as Map<String, dynamic>?;
      if (needPrefs && prefs != null) {
        _hasLoadedFullPreferences = true;
      }
      if (needPushStatus && pushStatus != null) {
        _hasSyncedPushStatus = true;
      }
      if (pushStatus != null) {
        final backendConfigured =
            pushStatus['push_configured'] as bool? ??
            prefs?.pushConfigured ??
            false;
        final backendPushEnabled =
            pushStatus['push_enabled'] as bool? ?? prefs?.pushEnabled ?? true;
        final activeCount =
            (pushStatus['active_devices_count'] as num?)?.toInt() ?? 0;
        final fcmAuthInit = pushStatus['fcm_auth_initialized'] as bool?;
        _pushActiveDevicesCount = activeCount;
        _pushFcmAuthInitialized = fcmAuthInit;
        if (prefs == null) {
          prefs = NotificationPreferenceModel(
            userId: user.id,
            pushConfigured: backendConfigured,
            pushEnabled: backendPushEnabled,
          );
        } else if (prefs.pushConfigured != backendConfigured ||
            prefs.pushEnabled != backendPushEnabled) {
          prefs = prefs.copyWith(
            pushConfigured: backendConfigured,
            pushEnabled: backendPushEnabled,
          );
        }
      }
      Injection.currencyPreference.syncFromUser(user);
      Injection.dataCache.setProfile(user, entitlement: ent);
      if (prefs != null) {
        Injection.dataCache.setNotificationPreferences(prefs);
      }

      if (mounted) {
        setState(() {
          _user = user;
          _entitlement = ent ?? _entitlement;
          if (prefs != null) {
            _applyPreferences(prefs);
          } else {
            unawaited(
              _syncPushStatus(
                Injection.dataCache.cachedNotificationPreferences ??
                    NotificationPreferenceModel(
                      userId: user.id,
                      pushConfigured: false,
                      pushEnabled: false,
                    ),
              ),
            );
          }
          _isLoading = false;
          _isRefreshing = false;
          _loadError = null;
          _refreshError = null;
        });
      }
    } catch (_) {
      final cached = _user ?? await Injection.authRepository.getCachedUser();
      if (mounted) {
        if (cached != null && !isPlaceholderUserId(cached.id)) {
          Injection.currencyPreference.syncFromUser(cached);
          setState(() {
            _user = cached;
            _isLoading = false;
            _isRefreshing = false;
            _refreshError =
                'Unable to refresh account settings. Showing cached data.';
          });
        } else {
          setState(() {
            _user = null;
            _loadError = 'Unable to load your profile. Please check your connection and try again.';
            _isLoading = false;
            _isRefreshing = false;
          });
        }
      }
    }
  }

  Future<void> _updateNotificationPref({
    required VoidCallback applyOptimistic,
    required VoidCallback rollback,
    required Future<NotificationPreferenceModel> Function() request,
    required String successMessage,
  }) async {
    setState(applyOptimistic);
    try {
      final updated = await request().timeout(const Duration(seconds: 15));
      Injection.dataCache.setNotificationPreferences(updated);
      if (mounted) {
        setState(() => _applyPreferences(updated));
        AppSnackbar.showInfo(context, successMessage);
      }
    } catch (e) {
      if (mounted) {
        setState(rollback);
        AppSnackbar.showError(context, 'Failed to save preference: $e');
      }
    }
  }

  void _openEditProfileScreen(BuildContext context) async {
    if (_user == null) return;
    final updated = await Navigator.of(context).push<UserModel>(
      MaterialPageRoute(
        builder: (_) => EditProfileScreen(
          user: _user!,
          entitlement: _entitlement,
          onProfileUpdated: (nextUser) {
            if (mounted) {
              setState(() => _user = nextUser);
            }
          },
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _user = updated);
    }
  }

  void _showCurrencyPicker(BuildContext context) {
    final currentCurrency = Injection.currencyPreference.resolveSync(
      user: _user,
    );
    showCurrencyPickerSheet(
      context: context,
      selectedCurrency: currentCurrency,
      title: 'Select Default Currency',
      badgeText: 'New expenses & totals',
      onSelected: (selected) async {
        try {
          final updated = await Injection.authRepository
              .updateMe(defaultCurrency: selected.code)
              .timeout(const Duration(seconds: 20));
          await Injection.currencyPreference.setCurrency(
            updated.defaultCurrency,
          );
          Injection.dataCache.setProfile(updated, entitlement: _entitlement);
          Injection.dataCache.invalidateAfterMutation();
          if (mounted) {
            setState(() => _user = updated);
          }
          widget.onCurrencyChanged?.call(updated.defaultCurrency);
          if (context.mounted) {
            AppSnackbar.showSuccess(
              context,
              'Default currency set to ${selected.flag} ${selected.code} (${selected.symbol.trim()})',
            );
          }
        } catch (e) {
          if (context.mounted) {
            AppSnackbar.showError(context, 'Failed to update currency: $e');
          }
        }
      },
    );
  }

  Future<void> _launchSupportEmail({
    required String subject,
    required String body,
  }) async {
    final mailUri = Uri(
      scheme: 'mailto',
      path: 'support@evenbill.app',
      queryParameters: {'subject': subject, 'body': body},
    );
    var launched = false;
    try {
      launched = await launchUrl(mailUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      launched = false;
    }
    if (!launched && mounted) {
      await showEvenBillBottomSheet<void>(
        context: context,
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EvenBillBottomSheetHeader(
              icon: Icons.support_agent_rounded,
              title: subject,
              subtitle: 'No email app opened on this device. You can copy our support email below:',
            ),
            const SizedBox(height: 12),
            SelectableText(
              'support@evenbill.app',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15,
                color: AppColors.accent(
                  Theme.of(ctx).brightness == Brightness.dark,
                ),
              ),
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
                        Clipboard.setData(
                          const ClipboardData(text: 'support@evenbill.app'),
                        );
                        Navigator.pop(ctx);
                        AppSnackbar.showSuccess(
                          context,
                          'Copied support@evenbill.app to clipboard',
                        );
                      },
                      child: const Text('Copy Email'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final userName = _user?.fullName ?? 'EvenBill User';
    final userEmail = _user?.email ?? 'loading...';
    final isPro = _user?.isPro ?? false;
    final currencyCode = Injection.currencyPreference.resolveSync(user: _user);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Accounts'),
        actions: [
          if (widget.onActivityTap != null)
            ValueListenableBuilder<int>(
              valueListenable: Injection.dataCache.unreadNotificationsNotifier,
              builder: (_, unread, _) => IconButton(
                icon: Badge(
                  isLabelVisible: unread > 0,
                  label: Text(
                    unread > 99 ? '99+' : '$unread',
                    style: const TextStyle(fontSize: 10),
                  ),
                  child: const Icon(Icons.notifications_outlined),
                ),
                tooltip: 'Notifications',
                onPressed: widget.onActivityTap,
              ),
            ),
        ],
      ),
      body: ListTileTheme.merge(
        dense: true,
        visualDensity: VisualDensity.compact,
        minVerticalPadding: 6,
        horizontalTitleGap: 12,
        child: _isLoading
            ? const SettingsLoadingSkeleton()
            : _loadError != null && _user == null
            ? RefreshIndicator(
                onRefresh: () => _loadProfile(forceRefresh: true),
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    const SizedBox(height: 60),
                    ErrorStateView(
                      title: 'Unable to Load Profile',
                      message: _loadError!,
                      onRetry: () => _loadProfile(forceRefresh: true),
                    ),
                  ],
                ),
              )
            : RefreshIndicator(
                onRefresh: () => _loadProfile(forceRefresh: true),
                color: accent,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.sm + 4,
                    AppSpacing.md,
                    MediaQuery.paddingOf(context).bottom + 36,
                  ),
                  children: [
                    if (_isRefreshing) ...[
                      const SyncingProgressStrip(
                        label: 'Syncing profile & preferences...',
                      ),
                      const SizedBox(height: AppSpacing.sm),
                    ] else if (_refreshError != null) ...[
                      _InlineWarningStrip(
                        message: _refreshError!,
                        onRetry: () => _loadProfile(forceRefresh: true),
                        isDark: isDark,
                      ),
                      const SizedBox(height: AppSpacing.sm),
                    ],

                    // Profile Header Card
                    _buildProfileHeaderCard(
                      context: context,
                      isDark: isDark,
                      accent: accent,
                      userName: userName,
                      userEmail: userEmail,
                      isPro: isPro,
                    ),
                    const SizedBox(height: AppSpacing.md),

                    // 1. ACCOUNT
                    _SettingsSectionHeading(title: 'ACCOUNT', isDark: isDark),
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            leading: Icon(
                              isPro
                                  ? Icons.workspace_premium_rounded
                                  : Icons.card_membership_outlined,
                              color: isPro ? accent : null,
                            ),
                            title: const Text(
                              'Subscription & Pro Status',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              isPro
                                  ? 'EvenBill Pro Active (${_entitlement?.plan ?? 'PRO'})'
                                  : 'Free Plan • Standard group splitting & daily INR cap',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: isPro
                                ? Icon(
                                    Icons.check_circle_rounded,
                                    size: 18,
                                    color: isDark
                                        ? AppColors.darkAccent
                                        : AppColors.positive(isDark),
                                  )
                                : TextButton(
                                    onPressed: widget.onOpenPaywall,
                                    style: TextButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    child: const Text(
                                      'Upgrade',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                            onTap: isPro
                                ? () => _showProDetailsDialog(context)
                                : widget.onOpenPaywall,
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(
                              Icons.download_for_offline_outlined,
                            ),
                            title: const Text(
                              'Export My Data',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Download personal ledger archive as JSON or CSV',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => showDataExportSheet(context),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    // 2. PREFERENCES
                    _SettingsSectionHeading(
                      title: 'PREFERENCES',
                      isDark: isDark,
                    ),
                    Card(
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.palette_outlined,
                                      size: 22,
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Appearance',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 15,
                                            ),
                                          ),
                                          Text(
                                            widget.currentThemeMode ==
                                                    ThemeMode.dark
                                                ? 'Dark Charcoal'
                                                : (widget.currentThemeMode ==
                                                          ThemeMode.light
                                                      ? 'Light Daylight'
                                                      : 'Follow System'),
                                            style: AppTypography.bodySmall(
                                              isDark,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                SizedBox(
                                  width: double.infinity,
                                  child: SegmentedButton<ThemeMode>(
                                    showSelectedIcon: false,
                                    style: const ButtonStyle(
                                      visualDensity: VisualDensity.compact,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      padding: WidgetStatePropertyAll(
                                        EdgeInsets.symmetric(horizontal: 2),
                                      ),
                                    ),
                                    segments: const [
                                      ButtonSegment(
                                        value: ThemeMode.light,
                                        icon: Icon(
                                          Icons.light_mode_outlined,
                                          size: 15,
                                        ),
                                        label: Text(
                                          'Light',
                                          style: TextStyle(fontSize: 11.5),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      ButtonSegment(
                                        value: ThemeMode.dark,
                                        icon: Icon(
                                          Icons.dark_mode_outlined,
                                          size: 15,
                                        ),
                                        label: Text(
                                          'Dark',
                                          style: TextStyle(fontSize: 11.5),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      ButtonSegment(
                                        value: ThemeMode.system,
                                        icon: Icon(
                                          Icons.brightness_auto_outlined,
                                          size: 15,
                                        ),
                                        label: Text(
                                          'System',
                                          style: TextStyle(fontSize: 11.5),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                    selected: {widget.currentThemeMode},
                                    onSelectionChanged: (set) =>
                                        widget.onThemeChanged(set.first),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(
                              Icons.currency_exchange_rounded,
                            ),
                            title: const Text(
                              'Currency',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '${CurrencyConstants.flagFor(currencyCode)} $currencyCode • Default currency for new bills',
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? AppColors.darkElevated
                                        : accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(6),
                                    border: isDark
                                        ? Border.all(
                                            color: AppColors.darkBorder,
                                          )
                                        : null,
                                  ),
                                  child: Text(
                                    currencyCode,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                      color: isDark
                                          ? AppColors.darkTextPrimary
                                          : accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(Icons.chevron_right_rounded),
                              ],
                            ),
                            onTap: () => _showCurrencyPicker(context),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    // 3. NOTIFICATIONS PREFERENCES (under Preferences)
                    _SettingsSectionHeading(
                      title: 'NOTIFICATIONS',
                      isDark: isDark,
                    ),
                    Card(
                      child: Column(
                        children: [
                          SwitchListTile(
                            key: const Key('master_notifications_switch'),
                            secondary: Icon(
                              _isMasterNotificationsActive()
                                  ? Icons.notifications_active_outlined
                                  : Icons.notifications_off_outlined,
                            ),
                            title: const Text(
                              'Notifications',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              _masterNotificationsSubtitle(),
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: _isMasterNotificationsActive(),
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged: _isUpdatingNotifications
                                ? null
                                : (val) =>
                                    _handleToggleMasterNotifications(val),
                          ),
                          if (_shouldShowOpenNotificationSettingsButton())
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  key: const Key(
                                    'open_notification_settings_button',
                                  ),
                                  icon: const Icon(
                                    Icons.settings_outlined,
                                    size: 16,
                                  ),
                                  label: const Text('Open System Settings'),
                                  onPressed: () {
                                    _pendingEnableAfterSettings = true;
                                    PushNotificationService
                                        .openSystemNotificationSettings();
                                  },
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    if (_user?.isSuperAdmin == true) ...[
                      _SettingsSectionHeading(
                        title: 'Administration',
                        isDark: isDark,
                      ),
                      Card(
                        child: Column(
                          children: [
                            ListTile(
                              leading: Icon(
                                Icons.admin_panel_settings_rounded,
                                color: accent,
                              ),
                              title: const Text(
                                'Admin Dashboard',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'System metrics, recent accounts & controls',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => SuperAdminDashboardScreen(
                                    onEntitlementsMutated: () {
                                      Injection.dataCache.invalidateProfile();
                                      _loadProfile(forceRefresh: true);
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(
                                Icons.manage_accounts_rounded,
                              ),
                              title: const Text(
                                'User Management',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Search accounts, inspect & manage plans',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => AdminUsersScreen(
                                    onEntitlementsMutated: () {
                                      Injection.dataCache.invalidateProfile();
                                      _loadProfile(forceRefresh: true);
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(
                                Icons.workspace_premium_outlined,
                              ),
                              title: const Text(
                                'Subscription Management',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Grant, extend or revoke manual Pro access',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => AdminUsersScreen(
                                    initialFilter: 'PRO',
                                    title: 'Subscription Management',
                                    onEntitlementsMutated: () {
                                      Injection.dataCache.invalidateProfile();
                                      _loadProfile(forceRefresh: true);
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.tune_rounded),
                              title: const Text(
                                'Subscription Configuration',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Configure Free/Pro caps, features & durations',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => AdminPlanConfigScreen(
                                    onConfigUpdated: () {
                                      Injection.dataCache.invalidateProfile();
                                      _loadProfile(forceRefresh: true);
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.receipt_long_outlined),
                              title: const Text(
                                'Admin Audit Logs',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Immutable audit ledger of all admin changes',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const AdminAuditLogsScreen(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                    ],

                    // 4. PRIVACY & SECURITY
                    _SettingsSectionHeading(
                      title: 'PRIVACY & SECURITY',
                      isDark: isDark,
                    ),
                    Card(
                      child: ListTile(
                        key: const Key('accounts_privacy_security_tile'),
                        leading: Icon(Icons.shield_outlined, color: accent),
                        title: const Text(
                          'Privacy & Security',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          'Data protection, active sessions & legal policies',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => _openPrivacySecurityScreen(context),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    // 5. SUPPORT (Concise list)
                    _SettingsSectionHeading(title: 'SUPPORT', isDark: isDark),
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.help_outline_rounded),
                            title: const Text(
                              'Help Center',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Groups, expenses, settlements & notifications',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const HelpFaqScreen(),
                              ),
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.support_agent_outlined),
                            title: const Text(
                              'Contact Support',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'support@evenbill.app',
                              style: TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => _launchSupportEmail(
                              subject:
                                  'EvenBill Support Request (v$_appVersion)',
                              body:
                                  'Account Email: $userEmail\nApp Version: $_fullAppVersion\n\nHow can we help?\n',
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            key: const Key('accounts_report_problem_tile'),
                            leading: const Icon(Icons.bug_report_outlined),
                            title: const Text(
                              'Report a Problem',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Send issue details with optional screenshots',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const ReportProblemScreen(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    // 7. ACCOUNT ACTIONS
                    _SettingsSectionHeading(
                      title: 'ACCOUNT ACTIONS',
                      isDark: isDark,
                    ),
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            key: const Key('settings_logout_tile'),
                            leading: Icon(
                              Icons.logout_rounded,
                              color: AppColors.negative(isDark),
                            ),
                            title: Text(
                              'Sign out',
                              style: TextStyle(
                                color: AppColors.negative(isDark),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: const Text(
                              'Sign out and deactivate push registration on this device',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                            onTap: () => _showSignOutDialog(context),
                          ),
                          if (_user?.isSuperAdmin != true) ...[
                            const Divider(height: 1),
                            ListTile(
                              key: const Key('settings_delete_account_tile'),
                              enabled: !_isDeletingAccount,
                              leading: Icon(
                                Icons.delete_forever_outlined,
                                color: AppColors.negative(isDark),
                              ),
                              title: Text(
                                'Delete account',
                                style: TextStyle(
                                  color: AppColors.negative(isDark),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: const Text(
                                'Permanently anonymize profile data and deactivate login',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: _isDeletingAccount
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.chevron_right_rounded),
                              onTap: _isDeletingAccount
                                  ? null
                                  : () => _showDeleteAccountDialog(context),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Center(
                      child: Column(
                        children: [
                          Text(
                            'EvenBill v$_appVersion',
                            style: AppTypography.bodySmall(isDark)
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Made in India',
                            style: AppTypography.bodySmall(isDark)
                                .copyWith(fontSize: 11.5),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  bool _isMasterNotificationsActive() {
    return _notificationsEnabled &&
        _pushSnapshot.status == PushNotificationStatus.pushDeliveryActive;
  }

  bool _shouldShowOpenNotificationSettingsButton() {
    return _pushSnapshot.osPermanentlyDenied ||
        _pushSnapshot.status == PushNotificationStatus.permissionDenied ||
        (_osPermissionDeclined && !_pushSnapshot.hasPermission);
  }

  String _masterNotificationsSubtitle() {
    if (_shouldShowOpenNotificationSettingsButton()) {
      return 'Notifications are blocked in device settings. Open System Settings to allow alerts.';
    }
    if (!_pushSnapshot.clientConfigured || !_pushSnapshot.backendConfigured) {
      return 'Push notifications are currently unavailable on this device. In-app alerts remain active.';
    }
    if (_pushSnapshot.status == PushNotificationStatus.temporarilyUnavailable) {
      return 'Could not connect notification service right now. In-app alerts remain active.';
    }
    if (_isMasterNotificationsActive()) {
      return 'Notifications enabled';
    }
    return 'Notifications disabled';
  }

  Widget _buildProfileHeaderCard({
    required BuildContext context,
    required bool isDark,
    required Color accent,
    required String userName,
    required String userEmail,
    required bool isPro,
  }) {
    final isSuperAdmin = _user?.isSuperAdmin == true;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.cardBg(isDark),
        borderRadius: AppRadius.roundedLg,
        border: Border.all(color: AppColors.borderCol(isDark)),
        boxShadow: isDark
            ? const []
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              GestureDetector(
                onTap: () => _openEditProfileScreen(context),
                child: _user != null
                    ? UserAvatar.forUser(
                        user: _user!,
                        size: 62,
                        showBadge: _user!.isVerified,
                      )
                    : UserAvatar(name: userName, size: 62),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            userName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.titleLarge(isDark)
                                .copyWith(fontWeight: FontWeight.w800),
                          ),
                        ),
                        if (isSuperAdmin) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: const Key('accounts_admin_badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.admin_panel_settings_rounded,
                                  size: 12,
                                  color: AppColors.onAccent(isDark),
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  'ADMIN',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.4,
                                    color: AppColors.onAccent(isDark),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (isPro) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: const Key('accounts_pro_badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.workspace_premium_rounded,
                                  size: 12,
                                  color: AppColors.onAccent(isDark),
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  'PRO',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.4,
                                    color: AppColors.onAccent(isDark),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            userEmail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.bodyMedium(
                              isDark,
                            ).copyWith(color: AppColors.textMutedCol(isDark)),
                          ),
                        ),
                        if (_user?.isVerified == true) ...[
                          const SizedBox(width: 5),
                          Icon(
                            Icons.verified_rounded,
                            size: 14,
                            color: isDark
                                ? AppColors.darkAccent
                                : AppColors.positive(false),
                          ),
                        ],
                      ],
                    ),
                    if (_user?.phoneNumber != null &&
                        _user!.phoneNumber!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        _user!.phoneNumber!,
                        style: AppTypography.bodySmall(isDark),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.darkElevated
                            : AppColors.forestGreen.withValues(alpha: 0.12),
                        borderRadius: isDark
                            ? BorderRadius.circular(6)
                            : AppRadius.roundedPill,
                        border: isDark
                            ? Border.all(color: AppColors.darkBorder)
                            : null,
                      ),
                      child: Text(
                        isSuperAdmin
                            ? 'Super Admin • Full Platform Access'
                            : (isPro
                                  ? 'Pro Member • Unlimited'
                                  : 'Free Plan • ${CurrencyConstants.formatInr(_entitlement?.dailyRemainingInr ?? 1500)} of ${CurrencyConstants.formatInr(_entitlement?.dailyLimitInr ?? 1500)} left today'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: isDark ? AppColors.darkTextSecondary : accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('edit_profile_button'),
                icon: const Icon(Icons.edit_outlined),
                tooltip: 'Edit Profile',
                onPressed: () => _openEditProfileScreen(context),
              ),
            ],
          ),
          if (!isPro && _entitlement != null) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value:
                    (_entitlement!.dailyUsedInr /
                            ((_entitlement!.dailyLimitInr ?? 1500.0) <= 0
                                ? 1500.0
                                : (_entitlement!.dailyLimitInr ?? 1500.0)))
                        .clamp(0.0, 1.0),
                minHeight: 4,
                backgroundColor: Colors.grey.withValues(alpha: 0.2),
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _openPrivacySecurityScreen(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PrivacySecurityScreen(
          user: _user,
          entitlement: _entitlement,
          appVersion: _appVersion,
          onUserUpdated: (updated) {
            if (mounted) {
              setState(() => _user = updated);
            }
          },
          onSignOutRequested: () async {
            await Injection.authRepository.signOut();
            widget.onSignOut();
          },
          onRevokeAllSessionsRequested: () async {
            await Injection.authRepository.revokeAllSessions();
            widget.onSignOut();
          },
        ),
      ),
    );
  }

  void _showProDetailsDialog(BuildContext context) {
    showEvenBillBottomSheet<void>(
      context: context,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const EvenBillBottomSheetHeader(
            icon: Icons.workspace_premium_rounded,
            title: 'EvenBill Pro Active',
            subtitle: 'Your Pro membership unlocks EvenBill Voice assistant, Scan & Pay QR settlements, OCR receipt scanning, recurring split presets, and unlimited daily expenses.',
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 46,
            child: ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showSignOutDialog(BuildContext context) async {
    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.logout_rounded,
      title: 'Sign out?',
      message: 'Are you sure you want to sign out of your EvenBill account on this device?',
      confirmLabel: 'Sign out',
      isDestructive: true,
    );
    if (confirmed != true) return;
    await Injection.authRepository.signOut();
    widget.onSignOut();
  }

  Future<void> _showDeleteAccountDialog(BuildContext openerContext) async {
    final activeUser = _user;
    if (activeUser == null) return;

    final deleted = await showDeleteAccountFlowSheet(
      context: openerContext,
      user: activeUser,
      onCheckEligibility: () =>
          Injection.authRepository.checkDeletionEligibility(),
      onExportDataRequested: () => showDataExportSheet(openerContext),
      onReauthenticateRequested: () async {
        try {
          await Injection.authRepository.authenticateWithGoogle();
          return true;
        } catch (_) {
          return false;
        }
      },
      onConfirmDelete:
          ({
            required String confirmationText,
            String? password,
            String? reason,
          }) async {
            setState(() => _isDeletingAccount = true);
            try {
              await Injection.authRepository
                  .deleteAccount(
                    confirmationText: confirmationText,
                    password: password,
                    reason: reason,
                  )
                  .timeout(const Duration(seconds: 25));
            } finally {
              if (mounted) {
                setState(() => _isDeletingAccount = false);
              }
            }
          },
    );

    if (deleted && mounted) {
      AppSnackbar.showSuccess(
        context,
        'Your account and personal data have been permanently deleted.',
      );
      widget.onSignOut();
    }
  }
}

class _SettingsSectionHeading extends StatelessWidget {
  final String title;
  final bool isDark;

  const _SettingsSectionHeading({required this.title, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: AppSpacing.xs),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
          color: AppColors.textMutedCol(isDark),
        ),
      ),
    );
  }
}

class _InlineWarningStrip extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final bool isDark;

  const _InlineWarningStrip({
    required this.message,
    required this.onRetry,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.warningCol(isDark).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: AppColors.warningCol(isDark).withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.wifi_off_rounded,
            size: 16,
            color: AppColors.warningCol(isDark),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: AppTypography.bodySmall(isDark)),
          ),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}
