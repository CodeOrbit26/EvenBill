import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import 'settings_section_widgets.dart';

class HelpFaqScreen extends StatelessWidget {
  const HelpFaqScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sections = <_FaqCategory>[
      const _FaqCategory(
        title: 'Getting Started',
        icon: Icons.rocket_launch_outlined,
        items: [
          _FaqItem(
            question: 'How do I create a group and invite people?',
            answer:
                'Open the Groups tab, tap Create Group, choose a category, icon, and base currency, then open the group and tap "+ Add Member" to add a registered EvenBill user by email or send a pending invite link/code.',
          ),
          _FaqItem(
            question: 'How does Default Currency work?',
            answer:
                'Setting your Default Currency updates dashboard summaries and prefills new entries. Previously recorded expenses and settlements preserve their original transaction currency and frozen conversion snapshot.',
          ),
        ],
      ),
      const _FaqCategory(
        title: 'Expenses',
        icon: Icons.receipt_long_outlined,
        items: [
          _FaqItem(
            question: 'Which split types are supported?',
            answer:
                'EvenBill supports Equal, Exact Amounts, Percentages, Shares, Adjustments, and Itemized splitting, along with both group expenses and 1-on-1 personal expenses.',
          ),
          _FaqItem(
            question: 'Can I edit or delete an expense later?',
            answer:
                'Yes. Open any expense to inspect its audit split breakdown, modify details, or delete it. Group balances recalculate immediately from remaining active records.',
          ),
        ],
      ),
      const _FaqCategory(
        title: 'Settlements',
        icon: Icons.handshake_outlined,
        items: [
          _FaqItem(
            question: 'Who appears in the Settlement Partner dropdown?',
            answer:
                'Eligible active members from the selected group, shared active groups, accepted friendships, or bilateral expense history appear cleanly without duplicate or inactive placeholder records.',
          ),
          _FaqItem(
            question: 'How do I record when someone paid me back?',
            answer:
                'Open Record Settlement, switch the top toggle to "[Partner] paid You", enter the amount paid via UPI, Cash, or Bank Transfer, and save to update net balances.',
          ),
        ],
      ),
      const _FaqCategory(
        title: 'EvenBill Voice',
        icon: Icons.mic_none_rounded,
        items: [
          _FaqItem(
            question: 'How do I use Hold-to-Talk Voice?',
            answer:
                'Press and hold the microphone button in the main shell, speak naturally (for example, "Dinner 850 split with Maya" or "Paid Rahul 400"), then release. Review the draft summary and tap through to confirm.',
          ),
          _FaqItem(
            question: 'Does Voice save expenses automatically without my confirmation?',
            answer:
                'No. Voice drafts are strictly review-first suggestions. You always verify amounts, participants, and payment direction before submitting.',
          ),
        ],
      ),
      const _FaqCategory(
        title: 'Notifications',
        icon: Icons.notifications_none_rounded,
        items: [
          _FaqItem(
            question: 'Why does Push Notifications show "Not configured" or "Permission required"?',
            answer:
                'In-app notifications are always active on your bell icon. Remote device push notifications activate only when Firebase configuration credentials are provisioned and OS notification permission is granted.',
          ),
          _FaqItem(
            question: 'Can I mute expense or settlement alerts separately?',
            answer:
                'Yes. Toggle Expense Alerts, Settlement Alerts, Group & Invite Alerts, and Weekly Balance Digest independently under Preferences -> Notifications.',
          ),
        ],
      ),
      const _FaqCategory(
        title: 'Account',
        icon: Icons.manage_accounts_outlined,
        items: [
          _FaqItem(
            question: 'How do I export my ledger data?',
            answer:
                'Go to Settings -> Security & Privacy -> Export Personal Data (or Privacy & Data Protection -> Export Data) to generate a complete JSON or CSV archive you can download or share.',
          ),
          _FaqItem(
            question: 'Why is my account email read-only in Edit Profile?',
            answer:
                'Your email is tied to your verified Supabase Auth identity so shared group invitations and security tokens remain consistent.',
          ),
        ],
      ),
    ];

    return SettingsSubpageScaffold(
      title: 'Help & FAQ',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int i = 0; i < sections.length; i++) ...[
            SettingsSectionHeader(title: sections[i].title),
            SettingsSectionCard(
              children: [
                for (int j = 0; j < sections[i].items.length; j++) ...[
                  if (j > 0) const Divider(height: 1),
                  Theme(
                    data: Theme.of(context).copyWith(
                      dividerColor: Colors.transparent,
                    ),
                    child: ExpansionTile(
                      leading: Icon(
                        sections[i].icon,
                        size: 20,
                        color: isDark
                            ? AppColors.mintAccent
                            : AppColors.forestGreen,
                      ),
                      title: Text(
                        sections[i].items[j].question,
                        style: AppTypography.bodyLarge(isDark).copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            sections[i].items[j].answer,
                            style: AppTypography.bodyMedium(isDark).copyWith(
                              fontSize: 13,
                              height: 1.45,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            if (i < sections.length - 1) const SizedBox(height: AppSpacing.md),
          ],
        ],
      ),
    );
  }
}

class _FaqCategory {
  final String title;
  final IconData icon;
  final List<_FaqItem> items;

  const _FaqCategory({
    required this.title,
    required this.icon,
    required this.items,
  });
}

class _FaqItem {
  final String question;
  final String answer;

  const _FaqItem({
    required this.question,
    required this.answer,
  });
}
