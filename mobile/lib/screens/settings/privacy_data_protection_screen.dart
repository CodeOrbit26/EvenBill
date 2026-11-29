import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import 'data_export_sheet.dart';
import 'legal_document_screen.dart';
import 'settings_section_widgets.dart';

class PrivacyDataProtectionScreen extends StatelessWidget {
  const PrivacyDataProtectionScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;

    return SettingsSubpageScaffold(
      title: 'Privacy & Data Protection',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SettingsSectionHeader(title: 'Your Data'),
          const SettingsSectionCard(
            children: [
              SettingsDetailParagraph(
                icon: Icons.person_outline_rounded,
                title: 'Account & Profile Data',
                body:
                    'EvenBill stores your display name, verified email address, optional phone number, avatar reference, and currency/notification preferences so your profile stays synced across sessions.',
              ),
              Divider(height: 1),
              SettingsDetailParagraph(
                icon: Icons.account_balance_wallet_outlined,
                title: 'Groups, Expenses & Settlements',
                body:
                    'Shared groups, itemized splits, receipts metadata, settlement entries, and activity summaries are stored in PostgreSQL and scoped strictly to authorized group and bilateral participants.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          const SettingsSectionHeader(title: 'Data Security'),
          const SettingsSectionCard(
            children: [
              SettingsDetailParagraph(
                icon: Icons.lock_outline_rounded,
                title: 'Authentication & Transport Protection',
                body:
                    'Requests communicate with EvenBill production APIs over HTTPS/TLS. Sessions are authenticated by Supabase Auth JWT verification, and sensitive tokens are kept inside encrypted device storage.',
              ),
              Divider(height: 1),
              SettingsDetailParagraph(
                icon: Icons.policy_outlined,
                title: 'Database Isolation & Audit Integrity',
                body:
                    'PostgreSQL Row-Level Security (RLS) isolates personal records, while FastAPI validates every financial write so unauthorized users cannot alter group balances or settlement ledgers.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          const SettingsSectionHeader(title: 'Voice Privacy'),
          const SettingsSectionCard(
            children: [
              SettingsDetailParagraph(
                icon: Icons.mic_none_rounded,
                title: 'Hold-to-Talk Activation Only',
                body:
                    'EvenBill Voice never records passively in the background. Audio capture opens only while you press and hold (or deliberately start) a voice session with runtime microphone permission.',
              ),
              Divider(height: 1),
              SettingsDetailParagraph(
                icon: Icons.fact_check_outlined,
                title: 'No Automatic Financial Execution',
                body:
                    'Spoken expenses and settlement intents only populate draft suggestions or open review forms. Nothing saves to your ledger until you review and confirm explicitly.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          const SettingsSectionHeader(title: 'Data Control'),
          SettingsSectionCard(
            children: [
              ListTile(
                key: const Key('privacy_export_data_tile'),
                leading: Icon(Icons.file_download_outlined, color: accent),
                title: const Text(
                  'Export Personal Data (JSON / CSV)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Download or inspect your profile, groups, expenses, settlements, and receipts.',
                  style: TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showDataExportSheet(context),
              ),
              const Divider(height: 1),
              const SettingsDetailParagraph(
                icon: Icons.delete_sweep_outlined,
                title: 'Account Erasure & Shared Ledger Invariant',
                body:
                    'When an account is deleted via the GDPR erasure endpoint, personal profile details and active device push tokens are scrubbed and login access is deactivated, while shared mathematical ledger totals remain consistent for remaining group members.',
                iconColor: AppColors.warningAmber,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          const SettingsSectionHeader(title: 'Third-Party Infrastructure'),
          SettingsSectionCard(
            children: [
              const SettingsDetailParagraph(
                icon: Icons.cloud_done_outlined,
                title: 'Core Platform Providers',
                body:
                    '• Supabase: Authentication and managed PostgreSQL storage.\n'
                    '• Render: FastAPI application hosting and Redis coordination.\n'
                    '• OpenAI: Voice session and draft parsing when EvenBill Voice is invoked.\n'
                    '• Google Sign-In / FCM: Optional OAuth login and push notifications (only active when Firebase credentials are configured and permitted).',
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.privacy_tip_outlined),
                title: const Text(
                  'Read Full Privacy Policy',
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
            ],
          ),
        ],
      ),
    );
  }
}
