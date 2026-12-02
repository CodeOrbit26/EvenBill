import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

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
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/inputs/currency_picker_sheet.dart';
import '../auth/complete_setup_modal.dart';
import '../bank/bank_import_sheet.dart';
import '../settings/about_evenbill_screen.dart';
import '../settings/account_security_screen.dart';
import '../settings/data_export_sheet.dart';
import '../settings/help_faq_screen.dart';
import '../settings/legal_document_screen.dart';
import '../settings/privacy_data_protection_screen.dart';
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

class _ProfileSettingsScreenState extends State<ProfileSettingsScreen> {
  String _appVersion = '1.0.0+1';

  UserModel? _user;
  EntitlementModel? _entitlement;
  bool _isLoading = true;
  bool _isRefreshing = false;
  String? _loadError;
  String? _refreshError;

  bool _pushNotifications = false;
  bool _expenseNotifications = true;
  bool _settlementNotifications = true;
  bool _groupInviteNotifications = true;
  bool _emailDigests = true;
  bool _pushConfigured = false;
  PushNotificationSnapshot _pushSnapshot =
      PushNotificationService.currentSnapshot;

  @override
  void initState() {
    super.initState();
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
    }
    if (widget.isTabActive) {
      _loadProfile(forceRefresh: false);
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
    );
    if (!mounted) return;
    setState(() {
      _pushSnapshot = snap;
      _pushConfigured = snap.clientConfigured && snap.backendConfigured;
      _pushNotifications = snap.pushEnabled;
    });
  }

  Future<void> _handleEnablePushWithPermission() async {
    final currentPrefs = Injection.dataCache.cachedNotificationPreferences;
    final prefs =
        currentPrefs ??
        NotificationPreferenceModel(
          userId: _user?.id ?? '',
          pushConfigured: _pushConfigured,
          pushEnabled: true,
        );
    final snap = await PushNotificationService.evaluateAndSync(
      backendPushConfigured: prefs.pushConfigured,
      pushEnabled: true,
      requestPermissionIfNeeded: true,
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
    } else if (snap.status == PushNotificationStatus.permissionDenied) {
      AppSnackbar.showError(
        context,
        'Notification permission denied. Enable notifications in device settings.',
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
      ]);

      final user = results[0] as UserModel;
      final ent = results[1] as EntitlementModel?;
      final prefs = results[2] as NotificationPreferenceModel?;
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
        title: const Text('Account & Settings'),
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
      body: _isLoading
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
                padding: AppSpacing.screenPadding,
                children: [
                  if (_isRefreshing) ...[
                    const SyncingProgressStrip(
                      label: 'Syncing profile & preferences...',
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ] else if (_refreshError != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.warningCol(isDark)
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.warningCol(isDark)
                              .withValues(alpha: 0.35),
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
                            child: Text(
                              _refreshError!,
                              style: AppTypography.bodySmall(isDark),
                            ),
                          ),
                          TextButton(
                            onPressed: () => _loadProfile(forceRefresh: true),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],

                  // Hero Profile Summary Card
                  Container(
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkCard : Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: isDark
                            ? AppColors.darkBorder
                            : AppColors.lightBorder,
                      ),
                      boxShadow: [
                        if (!isDark)
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 12,
                            offset: const Offset(0, 3),
                          ),
                      ],
                    ),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            UserAvatar(
                              name: userName,
                              imageUrl: _user?.avatarUrl,
                              size: 56,
                              showBadge: _user?.isVerified == true,
                            ),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          userName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style:
                                              AppTypography.titleLarge(isDark)
                                                  .copyWith(
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: 18,
                                                  ),
                                        ),
                                      ),
                                      if (isPro) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? AppColors.darkElevated
                                                : AppColors.mintAccent,
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                            border: isDark
                                                ? Border.all(
                                                    color: AppColors.darkBorder,
                                                  )
                                                : null,
                                          ),
                                          child: Text(
                                            'PRO',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w900,
                                              color: isDark
                                                  ? AppColors.darkAccent
                                                  : AppColors.forestGreen,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    userEmail,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.bodyMedium(isDark)
                                        .copyWith(
                                          fontSize: 13,
                                          color: isDark
                                              ? AppColors.darkTextMuted
                                              : AppColors.lightTextMuted,
                                        ),
                                  ),
                                  if ((_user?.phoneNumber ?? '')
                                      .isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      _user!.phoneNumber!,
                                      style: AppTypography.bodySmall(isDark),
                                    ),
                                  ],
                                  const SizedBox(height: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? AppColors.darkElevated
                                          : AppColors.forestGreen.withValues(
                                              alpha: 0.12,
                                            ),
                                      borderRadius: isDark
                                          ? BorderRadius.circular(6)
                                          : AppRadius.roundedPill,
                                      border: isDark
                                          ? Border.all(
                                              color: AppColors.darkBorder,
                                            )
                                          : null,
                                    ),
                                    child: Text(
                                      isPro
                                          ? 'Pro Member • Unlimited'
                                          : 'Free Plan • ${CurrencyConstants.formatInr(_entitlement?.dailyRemainingInr ?? 1500)} of ${CurrencyConstants.formatInr(_entitlement?.dailyLimitInr ?? 1500)} left today',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: isDark
                                            ? AppColors.darkTextSecondary
                                            : accent,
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
                                          ((_entitlement!.dailyLimitInr ??
                                                      1500.0) <=
                                                  0
                                              ? 1500.0
                                              : (_entitlement!.dailyLimitInr ??
                                                    1500.0)))
                                      .clamp(0.0, 1.0),
                              minHeight: 4,
                              backgroundColor: Colors.grey.withValues(
                                alpha: 0.2,
                              ),
                              valueColor: AlwaysStoppedAnimation<Color>(accent),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Pro Upgrade Banner Card
                  if (!isPro) ...[
                    InkWell(
                      onTap: widget.onOpenPaywall,
                      borderRadius: isDark
                          ? AppRadius.roundedLg
                          : BorderRadius.circular(18),
                      child: Container(
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : null,
                          gradient: isDark
                              ? null
                              : const LinearGradient(
                                  colors: [
                                    Color(0xFF0F3B30),
                                    Color(0xFF1D5A4A),
                                  ],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                ),
                          border: isDark
                              ? Border.all(color: AppColors.darkBorder)
                              : null,
                          borderRadius: isDark
                              ? AppRadius.roundedLg
                              : BorderRadius.circular(18),
                          boxShadow: [
                            if (!isDark)
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.15),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                          ],
                        ),
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? AppColors.darkElevated
                                    : AppColors.mintAccent,
                                borderRadius: BorderRadius.circular(
                                  isDark ? 10 : 999,
                                ),
                                border: isDark
                                    ? Border.all(color: AppColors.darkBorder)
                                    : null,
                              ),
                              child: Icon(
                                Icons.star_rounded,
                                color: isDark
                                    ? AppColors.darkAccent
                                    : AppColors.forestGreen,
                                size: 24,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Upgrade to EvenBill Pro',
                                    style: TextStyle(
                                      color: isDark
                                          ? AppColors.darkTextPrimary
                                          : Colors.white,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'AI receipt OCR, cross-group debt netting, live FX & 5GB vault.',
                                    style: TextStyle(
                                      color: isDark
                                          ? AppColors.darkTextSecondary
                                          : const Color(0xFF9BE5C3),
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: isDark
                                  ? AppColors.darkTextMuted
                                  : Colors.white,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                  ],

                  // 1. Account Section
                  Text(
                    'Account',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.alternate_email_rounded),
                          title: const Text(
                            'Verified Email',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '$userEmail • Read-only identity',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: Icon(
                            _user?.isVerified == true
                                ? Icons.verified_rounded
                                : Icons.lock_outline_rounded,
                            size: 18,
                            color: _user?.isVerified == true
                                ? (isDark
                                      ? AppColors.darkAccent
                                      : AppColors.positive(isDark))
                                : AppColors.textMutedCol(isDark),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: Icon(
                            isPro
                                ? Icons.workspace_premium_rounded
                                : Icons.card_membership_outlined,
                            color: isPro ? accent : null,
                          ),
                          title: const Text(
                            'Subscription Status',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            isPro
                                ? 'EvenBill Pro active (${_entitlement?.plan ?? 'PRO'})'
                                : 'Free Plan • Standard group splitting active',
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
                              : const Icon(Icons.chevron_right_rounded),
                          onTap: isPro
                              ? () => showDialog<void>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    title: const Text('EvenBill Pro Active'),
                                    content: const Text(
                                      'Your Pro membership unlocks OCR receipt scanning, recurring split presets, spending insights, and sandbox bank import previews.',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        height: 1.45,
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(ctx),
                                        child: const Text('Close'),
                                      ),
                                    ],
                                  ),
                                )
                              : widget.onOpenPaywall,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // 2. Preferences Section
                  Text(
                    'Preferences',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.xs),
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
                                  const Icon(Icons.palette_outlined, size: 22),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Theme Mode',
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
                          leading: const Icon(Icons.currency_exchange_rounded),
                          title: const Text(
                            'Default Currency',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '${CurrencyConstants.flagFor(currencyCode)} $currencyCode • Applies to new bills without altering past history',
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
                                      ? Border.all(color: AppColors.darkBorder)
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

                  // 3. Notifications Section
                  Text(
                    'Notifications',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Card(
                    child: Column(
                      children: [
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
                                color:
                                    _pushSnapshot.status ==
                                        PushNotificationStatus
                                            .pushDeliveryActive
                                    ? (isDark
                                          ? AppColors.darkAccent
                                          : AppColors.positive(isDark))
                                    : (_pushSnapshot.status ==
                                              PushNotificationStatus
                                                  .deviceRegistered
                                          ? accent
                                          : (_pushSnapshot.status ==
                                                        PushNotificationStatus
                                                            .permissionDenied ||
                                                    _pushSnapshot.status ==
                                                        PushNotificationStatus
                                                            .temporarilyUnavailable
                                                ? AppColors.warningCol(isDark)
                                                : AppColors.textMutedCol(
                                                    isDark,
                                                  ))),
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
                                PushNotificationStatus.permissionDenied ||
                            _pushSnapshot.status ==
                                PushNotificationStatus.temporarilyUnavailable)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                icon: Icon(
                                  _pushSnapshot.status ==
                                          PushNotificationStatus
                                              .permissionDenied
                                      ? Icons.settings_outlined
                                      : Icons.refresh_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  _pushSnapshot.status ==
                                          PushNotificationStatus
                                              .permissionDenied
                                      ? 'Open Device Settings'
                                      : 'Retry Push Registration',
                                ),
                                onPressed: () {
                                  if (_pushSnapshot.status ==
                                      PushNotificationStatus.permissionDenied) {
                                    PushNotificationService.openSystemNotificationSettings();
                                  } else {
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
                                  }
                                },
                              ),
                            ),
                          ),
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.receipt_long_outlined),
                          title: const Text(
                            'Expense Alerts',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'In-app alerts when expenses are added, edited, or deleted',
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
                            'Settlement Alerts',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Alerts when group payments or settlements are recorded',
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
                          secondary: const Icon(Icons.group_add_outlined),
                          title: const Text(
                            'Group & Invite Alerts',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Group additions, invitations, and group settings changes',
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
                              rollback: () => _groupInviteNotifications = prev,
                              request: () => Injection.notificationRepository
                                  .updatePreferences(groupInvitations: val),
                              successMessage: val
                                  ? 'Group & invitation alerts enabled'
                                  : 'Group alerts muted',
                            );
                          },
                        ),
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.mark_email_read_outlined),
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

                  // 4. Security & Privacy Section (Real controls only — zero fake MFA)
                  Text(
                    'Security & Privacy',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Card(
                    child: Column(
                      children: [
                        if (_user != null)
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
                                  : 'Add a direct login password alongside OAuth',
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
                        ListTile(
                          leading: const Icon(Icons.file_download_outlined),
                          title: const Text(
                            'Export Expense Ledger (GDPR)',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Download or inspect your ledger data in JSON & CSV',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => showDataExportSheet(context),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.shield_outlined),
                          title: const Text(
                            'Privacy & Data Protection',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Data scope, security, voice privacy & controls',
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
                          leading: const Icon(Icons.verified_user_outlined),
                          title: const Text(
                            'Account Security',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            _user?.hasPassword == true
                                ? 'Supabase Auth active • Password & session details'
                                : 'Supabase Auth active • View sign-in methods & controls',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () {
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
                                ),
                              ),
                            );
                          },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: Icon(
                            Icons.logout_rounded,
                            color: AppColors.negative(isDark),
                          ),
                          title: Text(
                            'Sign Out',
                            style: TextStyle(
                              color: AppColors.negative(isDark),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          onTap: () => _showSignOutDialog(context),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // 5. Pro Features & Integrations Section
                  Text(
                    'Pro Features & Integrations',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(
                            Icons.account_balance_rounded,
                            color: Colors.indigo,
                          ),
                          title: const Text(
                            'Bank Transaction Import',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Sandbox Preview • Live Open Banking provider not linked',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.amber.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text(
                                  'Sandbox',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(Icons.chevron_right_rounded),
                            ],
                          ),
                          onTap: () {
                            showModalBottomSheet(
                              context: context,
                              isScrollControlled: true,
                              backgroundColor: Colors.transparent,
                              builder: (ctx) => BankImportSheet(
                                onBack: () => Navigator.pop(ctx),
                                onTransactionSelected: (tx) {
                                  AppSnackbar.showInfo(
                                    context,
                                    'Sandbox transaction previewed: ${tx.merchantName}',
                                  );
                                },
                              ),
                            );
                          },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: Icon(
                            isPro
                                ? Icons.verified_rounded
                                : Icons.block_rounded,
                            color: isPro
                                ? (isDark
                                      ? AppColors.darkAccent
                                      : AppColors.positiveGreen)
                                : Colors.grey,
                          ),
                          title: const Text(
                            'Ad-Free Experience',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            isPro ? 'Active • Clean workspace unlocked' : 'Upgrade to Pro to unlock receipt OCR & analytics',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: !isPro
                              ? TextButton(
                                  onPressed: widget.onOpenPaywall,
                                  child: const Text(
                                    'Upgrade',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // 6. Support & App Info Section
                  Text(
                    'Support & About',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.help_outline_rounded),
                          title: const Text(
                            'Help & FAQ',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Groups, expenses, settlements, voice & notifications',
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
                          leading: const Icon(Icons.description_outlined),
                          title: const Text(
                            'Terms of Service',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Product scope, settlements & acceptable use',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const LegalDocumentScreen(
                                documentType: LegalDocumentType.termsOfService,
                              ),
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.privacy_tip_outlined),
                          title: const Text(
                            'Privacy Policy',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Data storage, voice handling & export rights',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const LegalDocumentScreen(
                                documentType: LegalDocumentType.privacyPolicy,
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
                    ),
                  ),
                  const SizedBox(height: 20),
                  Center(
                    child: Text(
                      'EvenBill v$_appVersion • Made with care by Abhay',
                      style: AppTypography.bodySmall(isDark)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 28),
                ],
              ),
            ),
    );
  }

  void _showSignOutDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Sign Out?'),
        content: const Text(
          'Are you sure you want to sign out of your EvenBill account on this device?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.negative(
                Theme.of(ctx).brightness == Brightness.dark,
              ),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              await Injection.authRepository.signOut();
              widget.onSignOut();
            },
            child: const Text(
              'Sign Out',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
