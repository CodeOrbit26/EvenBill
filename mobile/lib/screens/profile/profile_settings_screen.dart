import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_config.dart';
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
import '../auth/complete_setup_modal.dart';
import '../settings/about_evenbill_screen.dart';
import '../settings/account_security_screen.dart';
import '../settings/data_export_sheet.dart';
import '../settings/delete_account_flow_sheet.dart';
import '../settings/help_faq_screen.dart';
import '../settings/legal_document_screen.dart';
import '../settings/privacy_data_protection_screen.dart';
import '../settings/report_problem_screen.dart';
import '../settings/settings_section_widgets.dart';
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
  String _appVersion = '1.0.0+1';

  UserModel? _user;
  EntitlementModel? _entitlement;
  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _isDeletingAccount = false;
  String? _loadError;
  String? _refreshError;

  bool _pushNotifications = false;
  bool _expenseNotifications = true;
  bool _settlementNotifications = true;
  bool _groupInviteNotifications = true;
  bool _friendRequestNotifications = true;
  bool _emailDigests = true;
  bool _pushConfigured = false;
  bool _showMoreExpanded = false;
  PushNotificationSnapshot _pushSnapshot =
      PushNotificationService.currentSnapshot;

  @override
  void initState() {
    super.initState();
    _showMoreExpanded = Injection.dataCache.accountsShowMoreExpanded;
    WidgetsBinding.instance.addObserver(this);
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
      _applyPreferences(cachedPrefs);
    } else {
      unawaited(
        _syncPushStatus(
          NotificationPreferenceModel(
            userId: cachedProfile?.id ?? '',
            pushConfigured: false,
            pushEnabled: false,
          ),
        ),
      );
    }
    if (widget.isTabActive) {
      _loadProfile(forceRefresh: false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      final prefs = Injection.dataCache.cachedNotificationPreferences;
      unawaited(
        _syncPushStatus(
          prefs ??
              NotificationPreferenceModel(
                userId: _user?.id ?? '',
                pushConfigured: _pushConfigured,
                pushEnabled: _pushNotifications,
              ),
        ),
      );
    }
  }

  Future<void> _loadPackageVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted || info.version.isEmpty) return;
      final build = info.buildNumber.isNotEmpty ? info.buildNumber : '1';
      setState(() => _appVersion = '${info.version}+$build');
    } catch (_) {}
  }

  Future<void> _syncPushStatus(
    NotificationPreferenceModel prefs, {
    bool requestPermissionIfNeeded = false,
  }) async {
    final snap = await PushNotificationService.evaluateAndSync(
      backendPushConfigured: prefs.pushConfigured,
      pushEnabled: prefs.pushEnabled,
      requestPermissionIfNeeded: requestPermissionIfNeeded,
      currentUserId: _user?.id,
    );
    if (!mounted) return;
    setState(() {
      _pushSnapshot = snap;
      _pushConfigured = snap.clientConfigured && snap.backendConfigured;
      _pushNotifications = snap.pushEnabled;
    });
  }

  Future<void> _handleEnablePushWithPermission() async {
    var currentPrefs = Injection.dataCache.cachedNotificationPreferences;
    if (currentPrefs == null) {
      try {
        final fresh = await Injection.notificationRepository
            .getPreferences()
            .timeout(const Duration(seconds: 6));
        Injection.dataCache.setNotificationPreferences(fresh);
        currentPrefs = fresh;
      } catch (_) {}
    }
    final prefs =
        currentPrefs ??
        NotificationPreferenceModel(
          userId: _user?.id ?? '',
          pushConfigured: _pushConfigured,
          pushEnabled: false,
        );
    final snap = await PushNotificationService.evaluateAndSync(
      backendPushConfigured: prefs.pushConfigured,
      pushEnabled: prefs.pushConfigured,
      requestPermissionIfNeeded: true,
      currentUserId: _user?.id,
    );
    if (!mounted) return;
    setState(() => _pushSnapshot = snap);
    if (snap.status == PushNotificationStatus.pushDeliveryActive ||
        snap.status == PushNotificationStatus.deviceRegistered) {
      await _updateNotificationPref(
        applyOptimistic: () => _pushNotifications = true,
        rollback: () => _pushNotifications = false,
        request: () => Injection.notificationRepository.updatePreferences(
          pushEnabled: true,
        ),
        successMessage: 'Push notifications enabled',
      );
    } else if (snap.status == PushNotificationStatus.permissionDenied ||
        snap.osPermanentlyDenied) {
      AppSnackbar.showError(
        context,
        'Notification permission is disabled in system settings.',
      );
    } else {
      AppSnackbar.showInfo(context, snap.detailMessage);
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
          _user?.id != cachedProfile.id) {
        setState(() {
          _user = cachedProfile;
          _entitlement = cachedEnt ?? _entitlement;
          _isLoading = false;
        });
      }
      _loadProfile(forceRefresh: false);
    }
  }

  void _applyPreferences(NotificationPreferenceModel prefs) {
    _pushConfigured = prefs.pushConfigured;
    _pushNotifications = prefs.pushConfigured && prefs.pushEnabled;
    _expenseNotifications = prefs.expenseAdded;
    _settlementNotifications = prefs.settlementRecorded;
    _groupInviteNotifications = prefs.groupInvitations;
    _friendRequestNotifications = prefs.friendRequests;
    _emailDigests = prefs.weeklyDigest;
    unawaited(_syncPushStatus(prefs));
  }

  Future<void> _loadProfile({bool forceRefresh = true}) async {
    final hasCached = _user != null && !isPlaceholderUserId(_user!.id);
    if (!forceRefresh &&
        hasCached &&
        Injection.dataCache.isProfileFresh() &&
        Injection.dataCache.isNotificationPreferencesFresh()) {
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
      final results = await Future.wait([
        Injection.dataCache.deduplicate(
          'profile:me',
          () => Injection.authRepository.getMe().timeout(timeout),
        ),
        Injection.dataCache.deduplicate(
          'profile:entitlements',
          () => Injection.subscriptionRepository
              .getEntitlements()
              .timeout(timeout)
              .then<EntitlementModel?>((value) => value)
              .catchError((_) => null),
        ),
        Injection.dataCache.deduplicate(
          'profile:notification_prefs',
          () => Injection.notificationRepository
              .getPreferences()
              .timeout(timeout)
              .then<NotificationPreferenceModel?>((value) => value)
              .catchError((_) => null),
        ),
        Injection.dataCache.deduplicate(
          'profile:push_status',
          () => Injection.notificationRepository
              .getPushStatus()
              .timeout(timeout)
              .then<Map<String, dynamic>?>((value) => value)
              .catchError((_) => null),
        ),
      ]);

      final user = results[0] as UserModel;
      final ent = results[1] as EntitlementModel?;
      var prefs = results[2] as NotificationPreferenceModel?;
      final pushStatus = results[3] as Map<String, dynamic>?;
      if (pushStatus != null) {
        final backendConfigured =
            pushStatus['push_configured'] as bool? ??
            prefs?.pushConfigured ??
            false;
        final backendPushEnabled =
            pushStatus['push_enabled'] as bool? ?? prefs?.pushEnabled ?? true;
        final regCount =
            (pushStatus['registered_devices_count'] as num?)?.toInt() ?? 0;
        final activeCount =
            (pushStatus['active_devices_count'] as num?)?.toInt() ?? 0;
        final provider = pushStatus['provider']?.toString() ?? 'none';
        debugPrint(
          '[PushStatus] push_configured=$backendConfigured push_enabled=$backendPushEnabled registered=$regCount active=$activeCount provider=$provider',
        );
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
                            leading: const Icon(Icons.person_outline_rounded),
                            title: const Text(
                              'Profile & Personal Details',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              _user?.phoneNumber?.trim().isNotEmpty == true
                                  ? '$userName • ${_user!.phoneNumber}'
                                  : 'Name, phone number & profile photo',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => _openEditProfileScreen(context),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.verified_user_outlined),
                            title: const Text(
                              'Account Security',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '$userEmail • ${_user?.isVerified == true ? 'Verified' : 'Unverified'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => _openSecurityScreen(context),
                          ),
                          const Divider(height: 1),
                          if (_user != null) ...[
                            ListTile(
                              leading: const Icon(Icons.lock_outline_rounded),
                              title: Text(
                                _user!.hasPassword
                                    ? 'Change Password'
                                    : 'Set Direct Login Password',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                _user!.hasPassword
                                    ? 'Update your EvenBill sign-in password'
                                    : 'Add a direct password alongside Google sign-in',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () {
                                if (_user!.hasPassword) {
                                  showChangePasswordDialog(
                                    context,
                                    entitlement: _entitlement,
                                    onPasswordUpdated: (updated) {
                                      if (mounted) {
                                        setState(() => _user = updated);
                                      }
                                    },
                                  );
                                } else {
                                  showCompleteSetupModal(
                                    context,
                                    user: _user!,
                                    onComplete: _loadProfile,
                                  );
                                }
                              },
                            ),
                            const Divider(height: 1),
                          ],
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
                          _buildOsPermissionStatusBanner(
                            context,
                            isDark: isDark,
                            accent: accent,
                          ),
                          const Divider(height: 1),
                          SwitchListTile(
                            secondary: const Icon(
                              Icons.notifications_active_outlined,
                            ),
                            title: Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text(
                                  'Push Notifications',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                                SettingsStatusPill(
                                  label: _pushSnapshot.status.label,
                                  color: _pushStatusColor(isDark, accent),
                                ),
                              ],
                            ),
                            subtitle: Text(
                              _pushSnapshot.detailMessage,
                              style: const TextStyle(fontSize: 12),
                            ),
                            value:
                                _pushSnapshot.status ==
                                    PushNotificationStatus.pushDeliveryActive
                                ? _pushNotifications
                                : false,
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged:
                                _pushSnapshot.status ==
                                    PushNotificationStatus.permissionRequired
                                ? (val) {
                                    if (val) {
                                      _handleEnablePushWithPermission();
                                    }
                                  }
                                : (_pushSnapshot.status.canTogglePreference
                                      ? (val) {
                                          final prev = _pushNotifications;
                                          _updateNotificationPref(
                                            applyOptimistic: () =>
                                                _pushNotifications = val,
                                            rollback: () =>
                                                _pushNotifications = prev,
                                            request: () => Injection
                                                .notificationRepository
                                                .updatePreferences(
                                                  pushEnabled: val,
                                                ),
                                            successMessage: val
                                                ? 'Push notifications enabled'
                                                : 'Push notifications paused',
                                          );
                                        }
                                      : null),
                          ),
                          if (_pushSnapshot.status ==
                              PushNotificationStatus.temporarilyUnavailable)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  icon: const Icon(
                                    Icons.refresh_rounded,
                                    size: 16,
                                  ),
                                  label: const Text('Retry Push Registration'),
                                  onPressed: () {
                                    final prefs = Injection
                                        .dataCache
                                        .cachedNotificationPreferences;
                                    if (prefs != null) {
                                      _syncPushStatus(
                                        prefs,
                                        requestPermissionIfNeeded: true,
                                      );
                                    } else {
                                      _loadProfile(forceRefresh: true);
                                    }
                                  },
                                ),
                              ),
                            ),
                          const Divider(height: 1),
                          SwitchListTile(
                            secondary: const Icon(Icons.groups_outlined),
                            title: const Text(
                              'Group Activity',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Group additions, invitations & membership updates',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _groupInviteNotifications,
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged: (val) {
                              final prev = _groupInviteNotifications;
                              _updateNotificationPref(
                                applyOptimistic: () =>
                                    _groupInviteNotifications = val,
                                rollback: () =>
                                    _groupInviteNotifications = prev,
                                request: () => Injection.notificationRepository
                                    .updatePreferences(groupInvitations: val),
                                successMessage: val
                                    ? 'Group activity alerts enabled'
                                    : 'Group activity alerts muted',
                              );
                            },
                          ),
                          const Divider(height: 1),
                          SwitchListTile(
                            secondary: const Icon(Icons.receipt_long_outlined),
                            title: const Text(
                              'Expense Updates',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Alerts when shared expenses are added or updated',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _expenseNotifications,
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged: (val) {
                              final prev = _expenseNotifications;
                              _updateNotificationPref(
                                applyOptimistic: () =>
                                    _expenseNotifications = val,
                                rollback: () => _expenseNotifications = prev,
                                request: () => Injection.notificationRepository
                                    .updatePreferences(expenseAdded: val),
                                successMessage: val
                                    ? 'Expense alerts enabled'
                                    : 'Expense alerts muted',
                              );
                            },
                          ),
                          const Divider(height: 1),
                          SwitchListTile(
                            secondary: const Icon(Icons.handshake_outlined),
                            title: const Text(
                              'Settlement Updates',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Alerts when someone records a settlement with you',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _settlementNotifications,
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged: (val) {
                              final prev = _settlementNotifications;
                              _updateNotificationPref(
                                applyOptimistic: () =>
                                    _settlementNotifications = val,
                                rollback: () => _settlementNotifications = prev,
                                request: () => Injection.notificationRepository
                                    .updatePreferences(settlementRecorded: val),
                                successMessage: val
                                    ? 'Settlement alerts enabled'
                                    : 'Settlement alerts muted',
                              );
                            },
                          ),
                          const Divider(height: 1),
                          SwitchListTile(
                            secondary: const Icon(Icons.person_add_outlined),
                            title: const Text(
                              'Friend Requests',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Incoming friend requests and acceptances',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _friendRequestNotifications,
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged: (val) {
                              final prev = _friendRequestNotifications;
                              _updateNotificationPref(
                                applyOptimistic: () =>
                                    _friendRequestNotifications = val,
                                rollback: () =>
                                    _friendRequestNotifications = prev,
                                request: () => Injection.notificationRepository
                                    .updatePreferences(friendRequests: val),
                                successMessage: val
                                    ? 'Friend request alerts enabled'
                                    : 'Friend request alerts muted',
                              );
                            },
                          ),
                          const Divider(height: 1),
                          SwitchListTile(
                            secondary: const Icon(
                              Icons.mark_email_read_outlined,
                            ),
                            title: const Text(
                              'Weekly Balance Digest',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: const Text(
                              'Weekly summary preference for your balance activity',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _emailDigests,
                            activeThumbColor: isDark
                                ? AppColors.darkBackground
                                : accent,
                            onChanged: (val) {
                              final prev = _emailDigests;
                              _updateNotificationPref(
                                applyOptimistic: () => _emailDigests = val,
                                rollback: () => _emailDigests = prev,
                                request: () => Injection.notificationRepository
                                    .updatePreferences(
                                      weeklyDigest: val,
                                      emailEnabled: val,
                                    ),
                                successMessage: val
                                    ? 'Weekly balance digest enabled'
                                    : 'Weekly balance digest muted',
                              );
                            },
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

                    // 4. EXPANDABLE "Show more" (Privacy & Security + Legal)
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            key: const Key('accounts_show_more_toggle'),
                            leading: Icon(
                              _showMoreExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              color: accent,
                            ),
                            title: Text(
                              _showMoreExpanded ? 'Show less' : 'Show more',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: const Text(
                              'Privacy & Security, active sessions & legal policies',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                            trailing: Icon(
                              _showMoreExpanded
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.keyboard_arrow_down_rounded,
                            ),
                            onTap: () {
                              setState(() {
                                _showMoreExpanded = !_showMoreExpanded;
                                Injection.dataCache.accountsShowMoreExpanded =
                                    _showMoreExpanded;
                              });
                            },
                          ),
                          if (_showMoreExpanded) ...[
                            const Divider(height: 1),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'PRIVACY & SECURITY',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.7,
                                    color: AppColors.textMutedCol(isDark),
                                  ),
                                ),
                              ),
                            ),
                            ListTile(
                              key: const Key('accounts_privacy_data_tile'),
                              leading: const Icon(Icons.shield_outlined),
                              title: const Text(
                                'Privacy & Data Protection',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Data scope, security, voice privacy & controls',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      const PrivacyDataProtectionScreen(),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              key: const Key(
                                'accounts_permissions_sessions_tile',
                              ),
                              leading: const Icon(Icons.lock_person_outlined),
                              title: const Text(
                                'Account Permissions & Sessions',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Active authentication & sign-in controls',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => _openSecurityScreen(context),
                            ),
                            const Divider(height: 1),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'LEGAL',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.7,
                                    color: AppColors.textMutedCol(isDark),
                                  ),
                                ),
                              ),
                            ),
                            ListTile(
                              leading: const Icon(Icons.privacy_tip_outlined),
                              title: const Text(
                                'Privacy Policy',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const LegalDocumentScreen(
                                    documentType:
                                        LegalDocumentType.privacyPolicy,
                                  ),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.description_outlined),
                              title: const Text(
                                'Terms of Service',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const LegalDocumentScreen(
                                    documentType:
                                        LegalDocumentType.termsOfService,
                                  ),
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.info_outline_rounded),
                              title: const Text(
                                'About EvenBill',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                'Version $_appVersion • ${AppConfig.environmentName.toUpperCase()}',
                                style: const TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => AboutEvenBillScreen(
                                    fallbackVersion: _appVersion,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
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
                                  'Account Email: $userEmail\nApp Version: $_appVersion\n\nHow can we help?\n',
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
                            'Made with care by Abhay',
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

  Color _pushStatusColor(bool isDark, Color accent) {
    switch (_pushSnapshot.status) {
      case PushNotificationStatus.pushDeliveryActive:
        return isDark ? AppColors.darkAccent : AppColors.positive(isDark);
      case PushNotificationStatus.deviceRegistered:
        return accent;
      case PushNotificationStatus.permissionDenied:
      case PushNotificationStatus.temporarilyUnavailable:
        return AppColors.warningCol(isDark);
      case PushNotificationStatus.permissionRequired:
      case PushNotificationStatus.notConfigured:
        return AppColors.textMutedCol(isDark);
    }
  }

  Widget _buildOsPermissionStatusBanner(
    BuildContext context, {
    required bool isDark,
    required Color accent,
  }) {
    final granted = _pushSnapshot.hasPermission;
    final permanentlyDenied =
        _pushSnapshot.osPermanentlyDenied ||
        _pushSnapshot.status == PushNotificationStatus.permissionDenied;
    final statusText = granted
        ? 'Granted'
        : (permanentlyDenied
              ? 'Blocked in Settings'
              : 'Disabled / Not Granted');
    final explanation = !granted
        ? (permanentlyDenied
              ? 'OS notification permission is blocked. EvenBill cannot deliver push notifications until enabled in device settings.'
              : 'OS notification permission has not been granted on this device yet.')
        : (!_pushSnapshot.backendConfigured || !_pushSnapshot.clientConfigured
              ? 'OS permission is granted, but Firebase/APNs credentials are not active for remote delivery yet.'
              : 'OS permission is granted and device delivery is authorized.');

    final statusColor = granted
        ? (isDark ? AppColors.darkAccent : AppColors.positive(isDark))
        : AppColors.warningCol(isDark);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                granted
                    ? Icons.notifications_on_outlined
                    : Icons.notifications_off_outlined,
                size: 20,
                color: statusColor,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Device Notification Permission',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                    SettingsStatusPill(label: statusText, color: statusColor),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(explanation, style: AppTypography.bodySmall(isDark)),
          if (!granted) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const Key('open_notification_settings_button'),
                icon: Icon(
                  permanentlyDenied
                      ? Icons.settings_outlined
                      : Icons.notifications_active_outlined,
                  size: 16,
                ),
                label: Text(
                  permanentlyDenied
                      ? 'Open System Settings'
                      : 'Allow Notifications',
                ),
                onPressed: () {
                  if (permanentlyDenied) {
                    PushNotificationService.openSystemNotificationSettings();
                  } else {
                    _handleEnablePushWithPermission();
                  }
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProfileHeaderCard({
    required BuildContext context,
    required bool isDark,
    required Color accent,
    required String userName,
    required String userEmail,
    required bool isPro,
  }) {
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
                        if (isPro) ...[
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
                        isPro
                            ? 'Pro Member • Unlimited'
                            : 'Free Plan • ${CurrencyConstants.formatInr(_entitlement?.dailyRemainingInr ?? 1500)} of ${CurrencyConstants.formatInr(_entitlement?.dailyLimitInr ?? 1500)} left today',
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

  void _openSecurityScreen(BuildContext context) {
    if (_user == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AccountSecurityScreen(
          user: _user!,
          entitlement: _entitlement,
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
