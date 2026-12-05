import 'package:flutter/material.dart';

import '../../core/config/app_config.dart';
import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/user_model.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import 'about_evenbill_screen.dart';
import 'account_security_screen.dart';
import 'legal_document_screen.dart';
import 'privacy_data_protection_screen.dart';
import 'settings_section_widgets.dart';

class PrivacySecurityScreen extends StatefulWidget {
  final UserModel? user;
  final EntitlementModel? entitlement;
  final String appVersion;
  final ValueChanged<UserModel>? onUserUpdated;
  final Future<void> Function() onSignOutRequested;
  final Future<void> Function()? onRevokeAllSessionsRequested;

  const PrivacySecurityScreen({
    super.key,
    this.user,
    this.entitlement,
    this.appVersion = '1.0.0',
    this.onUserUpdated,
    required this.onSignOutRequested,
    this.onRevokeAllSessionsRequested,
  });

  @override
  State<PrivacySecurityScreen> createState() => _PrivacySecurityScreenState();
}

class _PrivacySecurityScreenState extends State<PrivacySecurityScreen> {
  UserModel? _user;

  @override
  void initState() {
    super.initState();
    _user = widget.user ?? Injection.dataCache.cachedProfile;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final activeUser = _user;

    return SettingsSubpageScaffold(
      title: 'Privacy & Security',
      child: ListTileTheme.merge(
        dense: true,
        visualDensity: VisualDensity.compact,
        minVerticalPadding: 6,
        horizontalTitleGap: 12,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: 'PRIVACY & DATA PROTECTION'),
            SettingsSectionCard(
              children: [
                ListTile(
                  key: const Key('accounts_privacy_data_tile'),
                  leading: Icon(Icons.shield_outlined, color: accent),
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
                      builder: (_) => const PrivacyDataProtectionScreen(),
                    ),
                  ),
                ),
              ],
            ),
            if (activeUser != null) ...[
              const SizedBox(height: AppSpacing.md),
              const SettingsSectionHeader(title: 'ACTIVE SESSIONS & ACCESS'),
              SettingsSectionCard(
                children: [
                  ListTile(
                    key: const Key('accounts_permissions_sessions_tile'),
                    leading: Icon(Icons.lock_person_outlined, color: accent),
                    title: const Text(
                      'Account Permissions & Sessions',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${activeUser.email} • Active authentication & sign-in controls',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => AccountSecurityScreen(
                          user: activeUser,
                          entitlement: widget.entitlement,
                          onUserUpdated: (updated) {
                            if (mounted) {
                              setState(() => _user = updated);
                            }
                            widget.onUserUpdated?.call(updated);
                          },
                          onSignOutRequested: widget.onSignOutRequested,
                          onRevokeAllSessionsRequested:
                              widget.onRevokeAllSessionsRequested,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            const SettingsSectionHeader(title: 'LEGAL & POLICIES'),
            SettingsSectionCard(
              children: [
                ListTile(
                  key: const Key('privacy_security_privacy_policy_tile'),
                  leading: const Icon(Icons.privacy_tip_outlined),
                  title: const Text(
                    'Privacy Policy',
                    style: TextStyle(fontWeight: FontWeight.w600),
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
                  key: const Key('privacy_security_terms_tile'),
                  leading: const Icon(Icons.description_outlined),
                  title: const Text(
                    'Terms of Service',
                    style: TextStyle(fontWeight: FontWeight.w600),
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
                  key: const Key('privacy_security_about_tile'),
                  leading: const Icon(Icons.info_outline_rounded),
                  title: const Text(
                    'About EvenBill',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Version ${widget.appVersion.split('+').first} • ${AppConfig.environmentName.toUpperCase()}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => AboutEvenBillScreen(
                        fallbackVersion: widget.appVersion,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
