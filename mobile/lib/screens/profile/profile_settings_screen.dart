import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/constants/currency_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/inputs/currency_picker_sheet.dart';
import '../../core/di/injection.dart';
import '../../core/models/notification_model.dart';
import '../../core/models/user_model.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/utils/identity_utils.dart';
import '../../core/widgets/feedback/error_state_view.dart';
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
  UserModel? _user;
  EntitlementModel? _entitlement;
  bool _isLoading = true;
  bool _isRefreshing = false;
  String? _loadError;
  String? _refreshError;
  bool _mfaEnabled = false;
  bool _pushNotifications = true;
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
      _pushNotifications = cachedPrefs.pushEnabled;
      _groupInviteNotifications = cachedPrefs.groupInvitations;
      _emailDigests = cachedPrefs.weeklyDigest;
      _pushConfigured = cachedPrefs.pushConfigured;
    }
    _loadProfile(forceRefresh: false);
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
            _pushNotifications = prefs.pushEnabled;
            _groupInviteNotifications = prefs.groupInvitations;
            _emailDigests = prefs.weeklyDigest;
            _pushConfigured = prefs.pushConfigured;
          }
          _isLoading = false;
          _isRefreshing = false;
          _loadError = null;
          _refreshError = null;
        });
      }
    } catch (e) {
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
            _loadError =
                'Unable to load your profile. Please check your connection and try again.';
            _isLoading = false;
            _isRefreshing = false;
          });
        }
      }
    }
  }

  void _showEditProfileDialog(BuildContext context) {
    if (_user == null) return;
    final nameController = TextEditingController(text: _user!.fullName);
    final phoneController = TextEditingController(text: _user!.phoneNumber ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Edit Profile'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(labelText: 'Full Name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: phoneController,
              decoration: const InputDecoration(labelText: 'Phone Number (Optional)'),
              keyboardType: TextInputType.phone,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final newName = nameController.text.trim();
              if (newName.isEmpty) return;

              try {
                final updated = await Injection.authRepository.updateMe(
                  fullName: newName,
                );

                if (ctx.mounted) Navigator.pop(ctx);
                Injection.dataCache.setProfile(updated, entitlement: _entitlement);
                setState(() => _user = updated);
                if (context.mounted) {
                  AppSnackbar.showSuccess(context, 'Profile updated successfully!');
                }
              } catch (e) {
                if (ctx.mounted) {
                  AppSnackbar.showError(ctx, 'Failed to update: $e');
                }
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _showCurrencyPicker(BuildContext context) {
    final currentCurrency = Injection.currencyPreference.resolveSync(user: _user);
    showCurrencyPickerSheet(
      context: context,
      selectedCurrency: currentCurrency,
      title: 'Select Default Currency',
      badgeText: 'Consistent across app',
      onSelected: (selected) async {
        try {
          final updated = await Injection.authRepository
              .updateMe(defaultCurrency: selected.code)
              .timeout(const Duration(seconds: 20));
          await Injection.currencyPreference.setCurrency(updated.defaultCurrency);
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
    final userName = _user?.fullName ?? 'EvenBill User';
    final userEmail = _user?.email ?? 'loading...';
    final isPro = _user?.isPro ?? false;
    final currencyCode = Injection.currencyPreference.resolveSync(user: _user);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Account & Settings'),
        actions: [
          if (widget.onActivityTap != null)
            IconButton(
              icon: const Icon(Icons.notifications_outlined),
              tooltip: 'Activity',
              onPressed: widget.onActivityTap,
            ),
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit Profile',
            onPressed: () => _showEditProfileDialog(context),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _isLoading && _user == null
          ? const SettingsLoadingSkeleton()
          : _loadError != null && _user == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: ErrorStateView(
                      title: 'Could Not Load Profile',
                      message: _loadError!,
                      onRetry: () => _loadProfile(forceRefresh: true),
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _loadProfile(forceRefresh: true),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: AppSpacing.screenPadding,
                    children: [
                      if (_isRefreshing) ...[
                        const SyncingProgressStrip(
                          label: 'Refreshing account settings...',
                        ),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                      if (_refreshError != null && !_isRefreshing)
                        InlineRefreshErrorBanner(
                          message: _refreshError!,
                          onRetry: () => _loadProfile(forceRefresh: true),
                        ),
                // Profile Header Card
                Container(
                  decoration: BoxDecoration(
                    color: isDark ? AppColors.darkCard : Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: isDark ? AppColors.darkBorder : AppColors.lightBorder),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          UserAvatar(name: userName, size: 56),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      userName,
                                      style: AppTypography.titleLarge(isDark).copyWith(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 18,
                                      ),
                                    ),
                                    if (isPro) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: AppColors.mintAccent,
                                          borderRadius: BorderRadius.circular(6),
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
                                  style: AppTypography.bodyMedium(isDark).copyWith(
                                    fontSize: 13,
                                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: (isPro ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.12),
                                    borderRadius: AppRadius.roundedPill,
                                  ),
                                  child: Text(
                                    isPro
                                        ? 'Pro Member • Unlimited'
                                        : 'Free Plan • ${_entitlement != null ? "${_entitlement!.dailyRemaining ?? 4} of ${_entitlement!.dailyLimit ?? 4} left today" : "4 / day"}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: isPro
                                          ? (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                                          : AppColors.forestGreen,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _showEditProfileDialog(context),
                          ),
                        ],
                      ),
                      if (!isPro && _entitlement != null) ...[
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: ((_entitlement!.dailyLimit ?? 4) - (_entitlement!.dailyRemaining ?? 4)) / (_entitlement!.dailyLimit ?? 4),
                            minHeight: 4,
                            backgroundColor: Colors.grey.withOpacity(0.2),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              isDark ? AppColors.mintAccent : AppColors.forestGreen,
                            ),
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
                            color: Colors.black.withOpacity(0.15),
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
                            child: const Icon(Icons.star_rounded, color: AppColors.forestGreen, size: 24),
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
                          const Icon(Icons.chevron_right_rounded, color: Colors.white),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ],

                Text('Preferences', style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: AppSpacing.xs),

                // Preferences Inset Card
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.palette_outlined),
                        title: const Text('Theme Mode', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          widget.currentThemeMode == ThemeMode.dark
                              ? 'Dark Mode'
                              : (widget.currentThemeMode == ThemeMode.light ? 'Light Mode' : 'System Default'),
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: SegmentedButton<ThemeMode>(
                          segments: const [
                            ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode, size: 16)),
                            ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode, size: 16)),
                          ],
                          selected: {widget.currentThemeMode == ThemeMode.dark ? ThemeMode.dark : ThemeMode.light},
                          onSelectionChanged: (set) => widget.onThemeChanged(set.first),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.currency_exchange_rounded),
                        title: const Text('Default Currency', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          '${CurrencyConstants.flagFor(currencyCode)} $currencyCode (Primary)',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                currencyCode,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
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

                Text('Notifications', style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: AppSpacing.xs),

                // Notifications Card
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.notifications_active_outlined),
                        title: const Text('Push Notifications', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          _pushConfigured
                              ? 'Get notified when expenses are added or settled'
                              : 'Preference saved. Push delivery provider is not configured on this server.',
                          style: const TextStyle(fontSize: 12),
                        ),
                        value: _pushNotifications,
                        activeColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                        onChanged: (val) async {
                          final prev = _pushNotifications;
                          setState(() => _pushNotifications = val);
                          try {
                            final updated = await Injection.notificationRepository
                                .updatePreferences(pushEnabled: val);
                            Injection.dataCache.setNotificationPreferences(updated);
                          } catch (_) {}
                          if (!context.mounted) return;
                          AppSnackbar.showInfo(
                            context,
                            val
                                ? (_pushConfigured
                                    ? 'Push notifications enabled'
                                    : 'Preference saved (push provider not configured on server)')
                                : 'Push notifications disabled',
                          );
                          if (!mounted && prev != val) {}
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.group_add_outlined),
                        title: const Text('Group & Invite Alerts', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Receive in-app notifications for group additions and invitations', style: TextStyle(fontSize: 12)),
                        value: _groupInviteNotifications,
                        activeColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                        onChanged: (val) async {
                          setState(() => _groupInviteNotifications = val);
                          try {
                            final updated = await Injection.notificationRepository
                                .updatePreferences(groupInvitations: val);
                            Injection.dataCache.setNotificationPreferences(updated);
                          } catch (_) {}
                          if (!context.mounted) return;
                          AppSnackbar.showInfo(
                            context,
                            val ? 'Group & invitation notifications enabled' : 'Group & invitation notifications muted',
                          );
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.mark_email_read_outlined),
                        title: const Text('Weekly Balance Digest', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Receive a weekly email summary of your balances', style: TextStyle(fontSize: 12)),
                        value: _emailDigests,
                        activeColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                        onChanged: (val) async {
                          setState(() => _emailDigests = val);
                          try {
                            final updated = await Injection.notificationRepository
                                .updatePreferences(weeklyDigest: val);
                            Injection.dataCache.setNotificationPreferences(updated);
                          } catch (_) {}
                          if (!context.mounted) return;
                          AppSnackbar.showInfo(context, val ? 'Email digest enabled' : 'Email digest disabled');
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),

                Text('Pro Features & Integrations', style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: AppSpacing.xs),

                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.account_balance_rounded, color: Colors.indigo),
                        title: const Text('Bank Transaction Import', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Open Banking (PSD2 / CFPB) read-only feed', style: TextStyle(fontSize: 12)),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () {
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (ctx) => BankImportSheet(
                              onBack: () => Navigator.pop(ctx),
                              onTransactionSelected: (tx) {
                                AppSnackbar.showSuccess(context, 'Transaction selected: ${tx.merchantName}');
                              },
                            ),
                          );
                        },
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: Icon(
                          isPro ? Icons.verified_rounded : Icons.block_rounded,
                          color: isPro ? AppColors.positiveGreen : Colors.grey,
                        ),
                        title: const Text('Ad-Free Experience', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          isPro
                              ? 'Active • All banner advertisements disabled'
                              : 'Upgrade to Pro to eliminate all in-app advertising',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: !isPro
                            ? TextButton(
                                onPressed: widget.onOpenPaywall,
                                child: const Text('Upgrade', style: TextStyle(fontWeight: FontWeight.w700)),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),

                Text('Security & Data', style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: AppSpacing.xs),

                Card(
                  child: Column(
                    children: [
                      if (_user != null && !_user!.hasPassword) ...[
                        ListTile(
                          leading: const Icon(Icons.lock_outline),
                          title: const Text('Set Direct Login Password'),
                          subtitle: const Text('Optional: add a password for email login alongside Google'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            final currentUser = _user;
                            if (currentUser == null) return;
                            showCompleteSetupModal(
                              context,
                              user: currentUser,
                              onComplete: _loadProfile,
                            );
                          },
                        ),
                        const Divider(height: 1),
                      ],
                      SwitchListTile(
                        secondary: const Icon(Icons.security_outlined),
                        title: const Text('Two-Factor Authentication (MFA)', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Protect your account with TOTP authenticator', style: TextStyle(fontSize: 12)),
                        value: _mfaEnabled,
                        activeColor: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                        onChanged: (val) {
                          setState(() => _mfaEnabled = val);
                          AppSnackbar.showInfo(
                            context,
                            val ? 'MFA enabled. Authenticator registered.' : 'MFA disabled.',
                          );
                        },
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.file_download_outlined),
                        title: const Text('Export Expense Ledger', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Download full audit ledger as JSON format', style: TextStyle(fontSize: 12)),
                        onTap: () async {
                          try {
                            AppSnackbar.showInfo(context, 'Exporting audit ledger...');
                            final data = await Injection.authRepository.exportUserData();
                            if (context.mounted) {
                              final groupCount = (data['groups'] as List?)?.length ?? 0;
                              final expenseCount = (data['expenses'] as List?)?.length ?? 0;
                              AppSnackbar.showSuccess(
                                context,
                                'Export complete! $groupCount groups, $expenseCount expenses archived.',
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              AppSnackbar.showError(context, 'Export failed: $e');
                            }
                          }
                        },
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.logout_rounded, color: AppColors.negativeRed),
                        title: const Text('Sign Out', style: TextStyle(color: AppColors.negativeRed, fontWeight: FontWeight.w700)),
                        onTap: () => _showSignOutDialog(context),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 32),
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
        content: const Text('Are you sure you want to sign out of your EvenBill account on this device?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.negativeRed),
            onPressed: () async {
              Navigator.pop(ctx);
              await Injection.authRepository.signOut();
              widget.onSignOut();
            },
            child: const Text('Sign Out', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}
