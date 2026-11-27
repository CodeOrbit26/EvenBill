import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/config/app_config.dart';
import '../../core/constants/currency_constants.dart';
import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/notification_model.dart';
import '../../core/models/user_model.dart';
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

class ProfileSettingsScreen extends StatefulWidget {
  final ThemeMode currentThemeMode;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<String>? onCurrencyChanged;
  final VoidCallback onOpenPaywall;
  final VoidCallback onSignOut;
  final VoidCallback? onActivityTap;

  const ProfileSettingsScreen({
    super.key,
    required this.currentThemeMode,
    required this.onThemeChanged,
    this.onCurrencyChanged,
    required this.onOpenPaywall,
    required this.onSignOut,
    this.onActivityTap,
  });

  @override
  State<ProfileSettingsScreen> createState() => _ProfileSettingsScreenState();
}

class _ProfileSettingsScreenState extends State<ProfileSettingsScreen> {
  static const String _appVersion = '1.0.0+1';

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

  @override
  void initState() {
    super.initState();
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
    _loadProfile(forceRefresh: false);
  }

  void _applyPreferences(NotificationPreferenceModel prefs) {
    _pushConfigured = prefs.pushConfigured;
    _pushNotifications = prefs.pushConfigured && prefs.pushEnabled;
    _expenseNotifications = prefs.expenseAdded;
    _settlementNotifications = prefs.settlementRecorded;
    _groupInviteNotifications = prefs.groupInvitations;
    _emailDigests = prefs.weeklyDigest;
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

  void _showEditProfileDialog(BuildContext context) {
    if (_user == null) return;
    final nameController = TextEditingController(text: _user!.fullName);
    final phoneController = TextEditingController(
      text: _user!.phoneNumber ?? '',
    );
    final avatarController = TextEditingController(
      text: _user!.avatarUrl ?? '',
    );
    final emailReadOnlyController = TextEditingController(text: _user!.email);
    String? inlineError;
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text('Edit Profile'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const Key('edit_profile_name_field'),
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: 'Display Name',
                    prefixIcon: Icon(Icons.person_outline_rounded),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('edit_profile_phone_field'),
                  controller: phoneController,
                  decoration: const InputDecoration(
                    labelText: 'Phone Number (Optional)',
                    hintText: '+1 415 555 0100',
                    prefixIcon: Icon(Icons.phone_outlined),
                  ),
                  keyboardType: TextInputType.phone,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('edit_profile_avatar_field'),
                  controller: avatarController,
                  decoration: const InputDecoration(
                    labelText: 'Avatar Photo URL (Optional)',
                    hintText: 'https://example.com/photo.png',
                    prefixIcon: Icon(Icons.image_outlined),
                  ),
                  keyboardType: TextInputType.url,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: emailReadOnlyController,
                  enabled: false,
                  decoration: const InputDecoration(
                    labelText: 'Account Email (Read-only)',
                    helperText: 'Bound to verified login identity',
                    prefixIcon: Icon(Icons.lock_outline_rounded),
                  ),
                ),
                if (inlineError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    inlineError!,
                    style: const TextStyle(
                      color: AppColors.negativeRed,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              key: const Key('save_profile_button'),
              onPressed: isSaving
                  ? null
                  : () async {
                      final newName = nameController.text.trim();
                      final newPhone = phoneController.text.trim();
                      final newAvatar = avatarController.text.trim();
                      if (newName.isEmpty) {
                        setDialogState(
                          () => inlineError = 'Display name cannot be empty.',
                        );
                        return;
                      }
                      if (newAvatar.isNotEmpty &&
                          !newAvatar.toLowerCase().startsWith('https://')) {
                        setDialogState(
                          () => inlineError =
                              'Avatar URL must start with https://',
                        );
                        return;
                      }

                      setDialogState(() {
                        isSaving = true;
                        inlineError = null;
                      });
                      try {
                        final updated = await Injection.authRepository
                            .updateMe(
                              fullName: newName,
                              phoneNumber: newPhone,
                              avatarUrl: newAvatar,
                            )
                            .timeout(const Duration(seconds: 20));

                        if (ctx.mounted) Navigator.pop(ctx);
                        Injection.dataCache.setProfile(
                          updated,
                          entitlement: _entitlement,
                        );
                        if (mounted) {
                          setState(() => _user = updated);
                        }
                        if (context.mounted) {
                          AppSnackbar.showSuccess(
                            context,
                            'Profile updated successfully!',
                          );
                        }
                      } catch (e) {
                        setDialogState(() {
                          isSaving = false;
                          inlineError = e.toString();
                        });
                      }
                    },
              child: Text(isSaving ? 'Saving...' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }

  void _showChangePasswordDialog(BuildContext context) {
    final pwdController = TextEditingController();
    final confirmController = TextEditingController();
    bool obscure = true;
    bool saving = false;
    String? errorMsg;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dCtx, setDState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text('Change Password'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Use at least 8 characters including letters and numbers.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pwdController,
                obscureText: obscure,
                decoration: InputDecoration(
                  labelText: 'New Password',
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  suffixIcon: IconButton(
                    icon: Icon(
                      obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setDState(() => obscure = !obscure),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: confirmController,
                obscureText: obscure,
                decoration: const InputDecoration(
                  labelText: 'Confirm Password',
                  prefixIcon: Icon(Icons.lock_reset_rounded),
                ),
              ),
              if (errorMsg != null) ...[
                const SizedBox(height: 10),
                Text(
                  errorMsg!,
                  style: const TextStyle(
                    color: AppColors.negativeRed,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final pwd = pwdController.text;
                      final confirm = confirmController.text;
                      final hasAlpha = RegExp(r'[A-Za-z]').hasMatch(pwd);
                      final hasNum = RegExp(r'[0-9]').hasMatch(pwd);
                      if (pwd.length < 8 || !hasAlpha || !hasNum) {
                        setDState(
                          () => errorMsg = 'Password must be 8+ chars with letters and numbers.',
                        );
                        return;
                      }
                      if (pwd != confirm) {
                        setDState(() => errorMsg = 'Passwords do not match.');
                        return;
                      }
                      setDState(() {
                        saving = true;
                        errorMsg = null;
                      });
                      try {
                        final updated = await Injection.authRepository
                            .setPassword(password: pwd)
                            .timeout(const Duration(seconds: 20));
                        Injection.dataCache.setProfile(
                          updated,
                          entitlement: _entitlement,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          setState(() => _user = updated);
                        }
                        if (context.mounted) {
                          AppSnackbar.showSuccess(
                            context,
                            'Password updated cleanly!',
                          );
                        }
                      } catch (e) {
                        setDState(() {
                          saving = false;
                          errorMsg = e.toString();
                        });
                      }
                    },
              child: Text(saving ? 'Updating...' : 'Update Password'),
            ),
          ],
        ),
      ),
    );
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

  void _showInfoDialog({required String title, required String body}) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(title),
        content: SingleChildScrollView(
          child: Text(
            body,
            style: const TextStyle(fontSize: 13.5, height: 1.45),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportDataAndPreview() async {
    try {
      AppSnackbar.showInfo(context, 'Exporting audit ledger...');
      final data = await Injection.authRepository.exportUserData().timeout(
        const Duration(seconds: 20),
      );
      if (!mounted) return;
      final groupCount = (data['groups'] as List?)?.length ?? 0;
      final expenseCount = (data['expenses'] as List?)?.length ?? 0;
      final prettyJson = const JsonEncoder.withIndent('  ').convert(data);
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text('GDPR Data Export Ready'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Archived $groupCount groups and $expenseCount expenses into structured JSON.',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                constraints: const BoxConstraints(maxHeight: 180),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    prettyJson.length > 1200
                        ? '${prettyJson.substring(0, 1200)}\n...'
                        : prettyJson,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('Copy JSON'),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: prettyJson));
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  AppSnackbar.showSuccess(
                    context,
                    'Export JSON copied to clipboard!',
                  );
                }
              },
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Export failed: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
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
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit Profile',
            onPressed: () => _showEditProfileDialog(context),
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
                        color: AppColors.warningAmber.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.warningAmber.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.wifi_off_rounded,
                            size: 16,
                            color: AppColors.warningAmber,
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
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: isDark ? 0.25 : 0.04,
                          ),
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
                                            color: AppColors.mintAccent,
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                          ),
                                          child: const Text(
                                            'PRO',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w900,
                                              color: AppColors.forestGreen,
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
                                      color:
                                          (isPro
                                                  ? AppColors.mintAccent
                                                  : AppColors.forestGreen)
                                              .withValues(alpha: 0.12),
                                      borderRadius: AppRadius.roundedPill,
                                    ),
                                    child: Text(
                                      isPro
                                          ? 'Pro Member • Unlimited'
                                          : 'Free Plan • ${_entitlement != null ? "${_entitlement!.dailyRemaining ?? 4} of ${_entitlement!.dailyLimit ?? 4} left today" : "4 / day"}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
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
                              onPressed: () => _showEditProfileDialog(context),
                            ),
                          ],
                        ),
                        if (!isPro && _entitlement != null) ...[
                          const SizedBox(height: 12),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value:
                                  ((_entitlement!.dailyLimit ?? 4) -
                                      (_entitlement!.dailyRemaining ?? 4)) /
                                  (_entitlement!.dailyLimit ?? 4),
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
                      borderRadius: BorderRadius.circular(18),
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFF0F3B30), Color(0xFF1D5A4A)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(18),
                          boxShadow: [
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
                              decoration: const BoxDecoration(
                                color: AppColors.mintAccent,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.star_rounded,
                                color: AppColors.forestGreen,
                                size: 24,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.md),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Upgrade to EvenBill Pro',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 16,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    'AI receipt OCR, cross-group debt netting, live FX & 5GB vault.',
                                    style: TextStyle(
                                      color: Color(0xFF9BE5C3),
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(
                              Icons.chevron_right_rounded,
                              color: Colors.white,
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
                                ? AppColors.positiveGreen
                                : Colors.grey,
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.badge_outlined),
                          title: const Text(
                            'Profile Details',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            'Name: $userName${(_user?.phoneNumber ?? '').isNotEmpty ? ' • ${_user!.phoneNumber}' : ''}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _showEditProfileDialog(context),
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
                              ? const Icon(
                                  Icons.check_circle_rounded,
                                  size: 18,
                                  color: AppColors.positiveGreen,
                                )
                              : const Icon(Icons.chevron_right_rounded),
                          onTap: isPro
                              ? () => _showInfoDialog(
                                    title: 'EvenBill Pro Active',
                                    body:
                                        'Your Pro membership unlocks OCR receipt scanning, recurring split presets, spending insights, and sandbox bank import previews.',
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
                                              ? 'Dark Forest'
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
                                  segments: const [
                                    ButtonSegment(
                                      value: ThemeMode.light,
                                      icon: Icon(
                                        Icons.light_mode_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Light',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    ButtonSegment(
                                      value: ThemeMode.dark,
                                      icon: Icon(
                                        Icons.dark_mode_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Dark',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    ButtonSegment(
                                      value: ThemeMode.system,
                                      icon: Icon(
                                        Icons.brightness_auto_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'System',
                                        style: TextStyle(fontSize: 12),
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
                                  color: accent.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  currencyCode,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    color: accent,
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
                          title: Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Push Notifications',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                              if (!_pushConfigured)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.grey.withValues(alpha: 0.18),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text(
                                    'Not Configured',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Text(
                            _pushConfigured
                                ? 'Receive mobile push notifications on this device'
                                : 'In-app feed is active. Device push (FCM/APNs) is unavailable in this environment.',
                            style: const TextStyle(fontSize: 12),
                          ),
                          value: _pushConfigured ? _pushNotifications : false,
                          activeThumbColor: accent,
                          onChanged: _pushConfigured
                              ? (val) {
                                  final prev = _pushNotifications;
                                  _updateNotificationPref(
                                    applyOptimistic: () =>
                                        _pushNotifications = val,
                                    rollback: () => _pushNotifications = prev,
                                    request: () => Injection
                                        .notificationRepository
                                        .updatePreferences(pushEnabled: val),
                                    successMessage: val
                                        ? 'Push notifications enabled'
                                        : 'Push notifications paused',
                                  );
                                }
                              : null,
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
                          activeThumbColor: accent,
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
                          activeThumbColor: accent,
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
                          activeThumbColor: accent,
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
                          activeThumbColor: accent,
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
                                _showChangePasswordDialog(context);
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
                            'Download and inspect your full audit ledger as JSON',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _exportDataAndPreview,
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.shield_outlined),
                          title: const Text(
                            'Privacy & Data Protection',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            'Row-Level Security, voice ephemerality & identity isolation',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _showInfoDialog(
                            title: 'Privacy & Data Protection',
                            body:
                                '• Row-Level Security isolates your groups, expenses, settlements, and notifications.\n'
                                '• Your login email and membership permissions are verified by Supabase JWT tokens.\n'
                                '• EvenBill Voice streams audio ephemerally without storing raw voice recordings or transcripts.\n'
                                '• You can export your full JSON ledger at any time.',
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
                                ? 'Verified Supabase session • Password & JWT auth active'
                                : 'Verified Supabase OAuth session • Set direct password anytime',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(
                            Icons.logout_rounded,
                            color: AppColors.negativeRed,
                          ),
                          title: const Text(
                            'Sign Out',
                            style: TextStyle(
                              color: AppColors.negativeRed,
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
                                ? AppColors.positiveGreen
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
                            'Groups, email invitations, splits & EvenBill Voice',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _showInfoDialog(
                            title: 'EvenBill Help & FAQ',
                            body:
                                '1. Adding Members: Enter an email address to resolve verified account holders or send a pending invite.\n'
                                '2. Voice Drafts: Speak an expense cleanly, then tap "Review & Save Expense" to verify and confirm in the form.\n'
                                '3. Default Currency: Changing your preference affects display summaries and new entries without rewriting settled records.',
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.description_outlined),
                          title: const Text(
                            'Terms & Privacy Policy',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _showInfoDialog(
                            title: 'Terms & Privacy Policy',
                            body: 'EvenBill processes shared expense data strictly under authorized group membership policies. Account identity is authenticated via Supabase Auth and all balance calculations remain immutable audit records.',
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
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 36),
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
              backgroundColor: AppColors.negativeRed,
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
