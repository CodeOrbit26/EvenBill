import 'package:flutter/material.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import 'voice_models.dart';

/// Displays the live Phase 2 read-only expense draft, split breakdown,
/// clarification questions / ambiguous candidate pills, and Cancel Draft action.
class VoiceDraftCard extends StatelessWidget {
  final VoiceExpenseDraft draft;
  final bool isInterpreting;
  final ValueChanged<String>? onClarifyWithText;
  final VoidCallback? onReviewDraft;
  final VoidCallback onCancelDraft;

  const VoiceDraftCard({
    super.key,
    required this.draft,
    required this.isInterpreting,
    this.onClarifyWithText,
    this.onReviewDraft,
    required this.onCancelDraft,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final warnCol = AppColors.warningCol(isDark);
    final formattedAmount = draft.amount != null
        ? CurrencyConstants.formatAmount(draft.amount!, draft.currency)
        : 'Amount needed';

    return Container(
      key: const Key('voice_expense_draft_card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: AppRadius.roundedLg,
        border: Border.all(
          color: draft.isReadyForReview
              ? accent.withValues(alpha: 0.55)
              : warnCol.withValues(alpha: 0.55),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                draft.isReadyForReview
                    ? Icons.receipt_long_rounded
                    : Icons.auto_awesome_rounded,
                size: 18,
                color: draft.isReadyForReview ? accent : warnCol,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Expense Draft',
                  style: AppTypography.labelLarge(isDark),
                ),
              ),
              Container(
                key: const Key('voice_draft_readonly_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (draft.isReadyForReview ? accent : warnCol).withValues(
                    alpha: 0.14,
                  ),
                  borderRadius: isDark
                      ? AppRadius.roundedSm
                      : AppRadius.roundedPill,
                ),
                child: Text(
                  draft.isReadyForReview
                      ? 'Ready to Review · Not Saved'
                      : 'Draft Only · Not Saved',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: draft.isReadyForReview ? accent : warnCol,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  draft.description?.isNotEmpty == true
                      ? draft.description!
                      : 'Untitled expense',
                  style: AppTypography.titleLarge(isDark)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formattedAmount,
                key: const Key('voice_draft_amount'),
                style: AppTypography.titleLarge(isDark).copyWith(
                  color: draft.amount != null
                      ? accent
                      : (isDark
                            ? AppColors.darkTextSecondary
                            : AppColors.lightTextSecondary),
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _InfoChip(
                icon: Icons.currency_exchange_rounded,
                label: draft.currency,
                isDark: isDark,
              ),
              _InfoChip(
                icon: draft.group != null
                    ? Icons.group_rounded
                    : Icons.person_outline_rounded,
                label: draft.group?.name ?? 'Direct / Personal',
                isDark: isDark,
              ),
              if (draft.expenseDate != null)
                _InfoChip(
                  icon: Icons.calendar_today_rounded,
                  label: draft.expenseDate!,
                  isDark: isDark,
                ),
              _InfoChip(
                icon: Icons.pie_chart_outline_rounded,
                label: draft.splitMethod.displayLabel,
                isDark: isDark,
              ),
            ],
          ),
          if (draft.notes != null && draft.notes!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Note: ${draft.notes!}',
              style: AppTypography.bodySmall(isDark),
            ),
          ],
          const Divider(height: 18),
          _buildRow(
            title: 'Paid by',
            value: draft.payers.isEmpty
                ? 'Needs clarification'
                : draft.payers
                      .map(
                        (p) =>
                            '${p.name} (${CurrencyConstants.formatAmount(p.amountPaid, draft.currency)})',
                      )
                      .join(', '),
            isDark: isDark,
            highlightWarning: draft.payers.isEmpty,
          ),
          const SizedBox(height: 6),
          _buildRow(
            title: 'Participants',
            value: draft.participants.isEmpty
                ? 'Needs clarification'
                : draft.participants.map((p) => p.name).join(', '),
            isDark: isDark,
            highlightWarning: draft.participants.isEmpty,
          ),
          if (draft.splits.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Split breakdown (${draft.splitMethod.displayLabel})',
              style: AppTypography.bodySmall(isDark)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            ...draft.splits.map((s) {
              final suffix = s.percentage != null
                  ? ' (${s.percentage!.toStringAsFixed(s.percentage! % 1 == 0 ? 0 : 1)}%)'
                  : (s.shareQuantity != null
                        ? ' (${s.shareQuantity!.toStringAsFixed(s.shareQuantity! % 1 == 0 ? 0 : 1)}x)'
                        : '');
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${s.name}$suffix',
                      style: AppTypography.bodyMedium(isDark)
                          .copyWith(fontSize: 12.5),
                    ),
                    Text(
                      CurrencyConstants.formatAmount(
                        s.owedAmount,
                        draft.currency,
                      ),
                      style: AppTypography.bodyMedium(
                        isDark,
                      ).copyWith(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (draft.ambiguities.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Choose matching ${draft.ambiguities.first.role}:',
              style: AppTypography.bodySmall(isDark).copyWith(
                fontWeight: FontWeight.w700,
                color: AppColors.warningAmber,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: draft.ambiguities.first.candidates
                  .map(
                    (cand) => ActionChip(
                      label: Text(cand.displayName),
                      onPressed: onClarifyWithText != null && !isInterpreting
                          ? () => onClarifyWithText!(cand.displayName)
                          : null,
                    ),
                  )
                  .toList(),
            ),
          ],
          if (draft.validationErrors.isNotEmpty ||
              draft.clarificationQuestion != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color:
                    (draft.validationErrors.isNotEmpty
                            ? AppColors.negativeRed
                            : AppColors.warningAmber)
                        .withValues(alpha: isDark ? 0.16 : 0.1),
                borderRadius: AppRadius.roundedMd,
              ),
              child: Text(
                draft.validationErrors.isNotEmpty
                    ? draft.validationErrors.first
                    : draft.clarificationQuestion!,
                style: AppTypography.bodySmall(isDark).copyWith(
                  fontWeight: FontWeight.w600,
                  color: isDark
                      ? AppColors.darkTextPrimary
                      : AppColors.primaryText,
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              if (onReviewDraft != null && !isInterpreting)
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('voice_review_draft_button'),
                    onPressed: onReviewDraft,
                    icon: const Icon(Icons.edit_note_rounded, size: 18),
                    label: Text(
                      draft.isReadyForReview
                          ? 'Review & Save Expense'
                          : 'Finish in Form',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppColors.onAccent(isDark),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                )
              else if (isInterpreting)
                Expanded(
                  child: Text(
                    'Updating draft...',
                    style: AppTypography.bodySmall(isDark),
                  ),
                )
              else
                const Spacer(),
              const SizedBox(width: 8),
              TextButton.icon(
                key: const Key('voice_cancel_draft_button'),
                onPressed: isInterpreting ? null : onCancelDraft,
                icon: const Icon(Icons.close_rounded, size: 17),
                label: const Text('Cancel'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.negative(isDark),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRow({
    required String title,
    required String value,
    required bool isDark,
    bool highlightWarning = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 84,
          child: Text(
            title,
            style: AppTypography.bodySmall(isDark)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: AppTypography.bodyMedium(isDark).copyWith(
              fontSize: 12.5,
              color: highlightWarning
                  ? AppColors.warningAmber
                  : (isDark
                        ? AppColors.darkTextPrimary
                        : AppColors.primaryText),
              fontWeight: highlightWarning ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isDark;

  const _InfoChip({
    required this.icon,
    required this.label,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCardSubtle : AppColors.lightCardSubtle,
        borderRadius: isDark ? AppRadius.roundedSm : AppRadius.roundedPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 12,
            color: isDark
                ? AppColors.darkTextSecondary
                : AppColors.lightTextSecondary,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: AppTypography.bodySmall(isDark)
                .copyWith(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
