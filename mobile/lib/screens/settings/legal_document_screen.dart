import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import 'settings_section_widgets.dart';

enum LegalDocumentType {
  termsOfService,
  privacyPolicy,
}

class LegalDocumentScreen extends StatelessWidget {
  final LegalDocumentType documentType;

  const LegalDocumentScreen({
    super.key,
    required this.documentType,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isTerms = documentType == LegalDocumentType.termsOfService;
    final title = isTerms ? 'Terms of Service' : 'Privacy Policy';

    return SettingsSubpageScaffold(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.warningCol(isDark).withValues(alpha: 0.12),
              borderRadius: AppRadius.roundedMd,
              border: Border.all(
                color: AppColors.warningCol(isDark).withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.gavel_outlined,
                  size: 18,
                  color: AppColors.warningCol(isDark),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isTerms
                        ? 'Draft Terms of Service — reflects current EvenBill application behavior and requires formal legal review prior to commercial publication.'
                        : 'Draft Privacy Policy — documents current EvenBill application data handling accurately and requires formal legal review prior to commercial publication.',
                    style: const TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          if (isTerms) ..._buildTermsSections() else ..._buildPrivacySections(),
        ],
      ),
    );
  }

  List<Widget> _buildTermsSections() {
    return const [
      SettingsSectionHeader(title: '1. Scope of EvenBill'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.calculate_outlined,
            title: 'Expense Tracking & Ledger Tool Only',
            body:
                'EvenBill helps groups and friends record shared bills, track multi-currency balances, and calculate settlement amounts. EvenBill is not a bank, digital wallet, escrow agent, payment transmitter, or financial institution.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '2. Accounts & Eligibility'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.badge_outlined,
            title: 'Accurate Membership Identity',
            body:
                'You are responsible for maintaining accurate email and profile details associated with your authenticated Supabase account and keeping your login credentials and devices secure.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '3. Shared Balances & External Settlements'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.handshake_outlined,
            title: 'Manual Settlement Recording',
            body:
                'Recording a settlement in EvenBill updates your shared group or bilateral balance ledger based on entries confirmed by participating members. Transfers completed via UPI, cash, bank transfer, or third-party payment apps occur directly between members outside EvenBill.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '4. EvenBill Voice & Draft Suggestions'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.record_voice_over_outlined,
            title: 'User Review Required',
            body:
                'EvenBill Voice parses spoken amounts, descriptions, and split intent into draft entries for convenience. You must verify all prefilled amounts, participants, currencies, and settlement partners before saving.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '5. Acceptable Use & Availability'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.shield_outlined,
            title: 'Permitted Conduct & Service Modifications',
            body:
                'Do not attempt unauthorized access, automated abuse, or tampering with other users\' groups or ledgers. Service features, API quotas, and Pro entitlements may evolve over time.',
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildPrivacySections() {
    return const [
      SettingsSectionHeader(title: '1. Data EvenBill Collects'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.folder_shared_outlined,
            title: 'Account & Shared Ledger Records',
            body:
                'We process your authenticated account identifier, email address, display name, optional phone number, avatar URL, preferred currency, groups, expenses, splits, receipts metadata, settlement entries, and notification preferences.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '2. Microphone & Voice Processing'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.mic_outlined,
            title: 'User-Initiated Voice Sessions',
            body:
                'Microphone access is requested only when you actively engage Hold-to-Talk voice features. Temporary voice audio and turn transcripts are processed to construct editable drafts and are not used to create unconfirmed ledger writes.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '3. Notifications & Push Tokens'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.notifications_none_rounded,
            title: 'In-App & Push Delivery Preferences',
            body:
                'In-app notifications stay scoped to your account and honor your category toggles. When Firebase Cloud Messaging (FCM) is configured and you grant device notification permission, your device registration token is stored while signed in and deactivated upon sign-out.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '4. Service Providers'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.dns_outlined,
            title: 'Infrastructure & Processors',
            body:
                'EvenBill relies on Supabase (authentication & PostgreSQL database), Render (backend API & Redis caching), OpenAI (optional voice session and receipt/draft parsing), and Google/Apple push/OAuth services when enabled.',
          ),
        ],
      ),
      SizedBox(height: AppSpacing.md),
      SettingsSectionHeader(title: '5. Portability & Erasure'),
      SettingsSectionCard(
        children: [
          SettingsDetailParagraph(
            icon: Icons.download_done_rounded,
            title: 'Export & Account Deletion',
            body:
                'You can export your authorized account ledger in JSON or CSV formats from Settings. Account deletion scrubs your personal profile fields and deactivates login and push device tokens while retaining anonymized transaction integrity for remaining group members.',
          ),
        ],
      ),
    ];
  }
}
