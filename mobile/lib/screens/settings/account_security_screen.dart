import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/user_model.dart';
import '../../core/services/supabase_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../auth/complete_setup_modal.dart';
import 'settings_section_widgets.dart';

class AccountSecurityScreen extends StatefulWidget {
  final UserModel user;
  final EntitlementModel? entitlement;
  final ValueChanged<UserModel> onUserUpdated;
  final Future<void> Function() onSignOutRequested;
  final Future<void> Function()? onRevokeAllSessionsRequested;

  const AccountSecurityScreen({
    super.key,
    required this.user,
    this.entitlement,
    required this.onUserUpdated,
    required this.onSignOutRequested,
    this.onRevokeAllSessionsRequested,
  });

  @override
  State<AccountSecurityScreen> createState() => _AccountSecurityScreenState();
}

class _AccountSecurityScreenState extends State<AccountSecurityScreen> {
  late UserModel _user;
  Map<String, dynamic>? _sessionSummary;

  @override
  void initState() {
    super.initState();
    _user = widget.user;
    _loadSessionStatus();
  }

  Future<void> _loadSessionStatus() async {
    try {
      final info = await Injection.authRepository.getSessionStatus();
      if (mounted) {
        setState(() => _sessionSummary = info);
      }
    } catch (_) {}
  }

  List<String> _resolveProviders() {
    final session = SupabaseService.client?.auth.currentSession;
    final appMeta = session?.user.appMetadata ?? const <String, dynamic>{};
    final rawProviders = appMeta['providers'] ?? _user.authProviders;
    final providers = <String>[];
    if (rawProviders is List) {
      for (final p in rawProviders) {
        final name = p.toString().trim().toLowerCase();
        if (name == 'google' && !providers.contains('Google OAuth')) {
          providers.add('Google OAuth');
        } else if (name == 'email' && !providers.contains('Email & Password')) {
          providers.add('Email & Password');
        } else if (name.isNotEmpty) {
          final formatted = name[0].toUpperCase() + name.substring(1);
          if (!providers.contains(formatted)) providers.add(formatted);
        }
      }
    }
    if (providers.isEmpty) {
      if (_user.hasPassword) {
        providers.add('Email & Password');
      } else {
        providers.add('OAuth / Supabase Auth');
      }
    }
    return providers;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final supabaseSession = SupabaseService.client?.auth.currentSession;
    final hasSupabaseSession = supabaseSession != null;
    final emailConfirmedAt = supabaseSession?.user.emailConfirmedAt;
    final isEmailVerified =
        _user.isVerified ||
        (emailConfirmedAt != null && emailConfirmedAt.isNotEmpty);
    final providers = _resolveProviders();

    return SettingsSubpageScaffold(
      title: 'Account Security',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SettingsSectionHeader(title: 'Authentication Session'),
          SettingsSectionCard(
            children: [
              ListTile(
                leading: Icon(
                  hasSupabaseSession
                      ? Icons.verified_user_rounded
                      : Icons.security_rounded,
                  color: accent,
                ),
                title: const Text(
                  'Active Session Status',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  hasSupabaseSession
                      ? 'Authenticated via Supabase Auth session'
                      : 'Authenticated via encrypted API token storage',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: SettingsStatusPill(
                  label: 'Active',
                  color: isDark
                      ? AppColors.darkAccent
                      : AppColors.positive(isDark),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(
                  isEmailVerified
                      ? Icons.mark_email_read_outlined
                      : Icons.mark_email_unread_outlined,
                  color: isEmailVerified
                      ? (isDark
                            ? AppColors.darkAccent
                            : AppColors.positive(isDark))
                      : AppColors.warningCol(isDark),
                ),
                title: const Text(
                  'Email Verification',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  _user.email,
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: SettingsStatusPill(
                  label: isEmailVerified ? 'Verified' : 'Unverified',
                  color: isEmailVerified
                      ? (isDark
                            ? AppColors.darkAccent
                            : AppColors.positive(isDark))
                      : AppColors.warningCol(isDark),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.key_outlined),
                title: const Text(
                  'Connected Sign-In Methods',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  providers.join(' • '),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          const SettingsSectionHeader(title: 'Credentials'),
          SettingsSectionCard(
            children: [
              ListTile(
                key: const Key('security_password_tile'),
                leading: const Icon(Icons.lock_reset_rounded),
                title: Text(
                  _user.hasPassword
                      ? 'Change Password'
                      : 'Set Direct Login Password',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  _user.hasPassword
                      ? 'Password authentication is enabled for your account'
                      : 'Add a password alongside Google sign-in for email fallback',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  if (_user.hasPassword) {
                    showChangePasswordDialog(
                      context,
                      entitlement: widget.entitlement,
                      onPasswordUpdated: (updated) {
                        if (mounted) {
                          setState(() => _user = updated);
                        }
                        widget.onUserUpdated(updated);
                      },
                    );
                  } else {
                    showCompleteSetupModal(
                      context,
                      user: _user,
                      onComplete: () {
                        AppSnackbar.showInfo(
                          context,
                          'Direct sign-in setup updated.',
                        );
                      },
                    );
                  }
                },
              ),
              const Divider(height: 1),
              const SettingsDetailParagraph(
                icon: Icons.phonelink_lock_outlined,
                title: 'Device & Token Protection',
                body: 'Access tokens remain encrypted inside platform secure storage and are never exposed in app views or diagnostics. Signing out clears cached credentials and deactivates this device\'s push token.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          const SettingsSectionHeader(title: 'Session Control'),
          SettingsSectionCard(
            children: [
              if (_sessionSummary != null) ...[
                ListTile(
                  leading: Icon(Icons.verified_outlined, color: accent),
                  title: const Text(
                    'Recent Identity Verification',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    _sessionSummary!['recent_reauth_valid'] == true
                        ? 'Verified recently for sensitive account actions'
                        : 'Fresh sign-in or password verification required for deletion',
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: SettingsStatusPill(
                    label: _sessionSummary!['recent_reauth_valid'] == true
                        ? 'Recent'
                        : 'Re-auth',
                    color: _sessionSummary!['recent_reauth_valid'] == true
                        ? AppColors.positive(isDark)
                        : AppColors.warningCol(isDark),
                  ),
                ),
                const Divider(height: 1),
              ],
              ListTile(
                key: const Key('security_revoke_all_sessions_tile'),
                leading: Icon(
                  Icons.phonelink_erase_rounded,
                  color: AppColors.warningCol(isDark),
                ),
                title: const Text(
                  'Sign Out All Sessions',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text(
                  'Invalidates existing tokens and signs out every device',
                  style: TextStyle(fontSize: 12),
                ),
                onTap: () => _confirmRevokeAllSessions(context),
              ),
              const Divider(height: 1),
              ListTile(
                key: const Key('security_sign_out_tile'),
                leading: Icon(
                  Icons.logout_rounded,
                  color: AppColors.negative(isDark),
                ),
                title: Text(
                  'Sign Out from This Device',
                  style: TextStyle(
                    color: AppColors.negative(isDark),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: const Text(
                  'Revokes local session tokens and unregisters push alerts on this device',
                  style: TextStyle(fontSize: 12),
                ),
                onTap: () => _confirmSignOut(context),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRevokeAllSessions(BuildContext context) async {
    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.phonelink_erase_rounded,
      title: 'Sign Out All Sessions?',
      message: 'This immediately invalidates all active tokens on every phone and device signed in to your account. You will need to sign in again.',
      confirmLabel: 'Sign Out Everywhere',
      isDestructive: true,
    );
    if (confirmed != true) return;
    try {
      if (widget.onRevokeAllSessionsRequested != null) {
        await widget.onRevokeAllSessionsRequested!();
      } else {
        await Injection.authRepository.revokeAllSessions();
        await widget.onSignOutRequested();
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Failed to revoke sessions: $e');
      }
    }
  }

  Future<void> _confirmSignOut(BuildContext context) async {
    final confirmed = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.logout_rounded,
      title: 'Sign Out?',
      message: 'Sign out of your EvenBill session on this device?',
      confirmLabel: 'Sign Out',
      isDestructive: true,
    );
    if (confirmed == true) {
      if (mounted) {
        Navigator.of(context).pop();
      }
      await widget.onSignOutRequested();
    }
  }
}
