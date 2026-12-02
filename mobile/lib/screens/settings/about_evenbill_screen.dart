import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../core/config/app_config.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/logo/evenbill_logo.dart';
import 'legal_document_screen.dart';
import 'settings_section_widgets.dart';

class AboutEvenBillScreen extends StatefulWidget {
  final String? fallbackVersion;

  const AboutEvenBillScreen({super.key, this.fallbackVersion});

  @override
  State<AboutEvenBillScreen> createState() => _AboutEvenBillScreenState();
}

class _AboutEvenBillScreenState extends State<AboutEvenBillScreen> {
  String _versionLabel = '1.0.0';
  String _buildNumber = '1';

  @override
  void initState() {
    super.initState();
    if (widget.fallbackVersion != null &&
        widget.fallbackVersion!.contains('+')) {
      final parts = widget.fallbackVersion!.split('+');
      _versionLabel = parts.first;
      _buildNumber = parts.last;
    }
    _loadPackageInfo();
  }

  Future<void> _loadPackageInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      if (info.version.isNotEmpty) {
        setState(() {
          _versionLabel = info.version;
          _buildNumber = info.buildNumber.isNotEmpty ? info.buildNumber : '1';
        });
      }
    } catch (_) {
      // Widget test environment without platform MethodChannel falls back cleanly.
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final envLabel = AppConfig.isProduction
        ? 'Production Build'
        : 'Development Build';

    return SettingsSubpageScaffold(
      title: 'About EvenBill',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SettingsSectionCard(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 24,
                ),
                child: Column(
                  children: [
                    const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: EvenBillLogo(
                        size: 52,
                        showWordmark: true,
                        isVertical: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Shared expense clarity with transparent group ledgers and instant settlements.',
                      textAlign: TextAlign.center,
                      style: AppTypography.bodyMedium(isDark)
                          .copyWith(fontSize: 13.5, height: 1.45),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        SettingsStatusPill(
                          label: 'Version $_versionLabel (Build $_buildNumber)',
                          color: accent,
                        ),
                        SettingsStatusPill(
                          label: envLabel,
                          color: isDark
                              ? AppColors.darkTextSecondary
                              : AppColors.positive(isDark),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: const SettingsSectionHeader(title: 'Legal & Documentation'),
          ),
          SettingsSectionCard(
            children: [
              ListTile(
                key: const Key('about_terms_tile'),
                leading: const Icon(Icons.description_outlined),
                title: const Text(
                  'Terms of Service',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Product scope, ledger accuracy & voice draft review',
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
                key: const Key('about_privacy_tile'),
                leading: const Icon(Icons.privacy_tip_outlined),
                title: const Text(
                  'Privacy Policy',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Account storage, voice handling & export rights',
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
            ],
          ),
          const SizedBox(height: 28),
          Text(
            'Made with care by Abhay',
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium(isDark).copyWith(
              fontWeight: FontWeight.w600,
              color: isDark
                  ? AppColors.darkTextMuted
                  : AppColors.lightTextMuted,
            ),
          ),
        ],
      ),
    );
  }
}
