import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';
import 'amount_display.dart';

class BalanceSummaryCard extends StatelessWidget {
  final double totalNetBalance;
  final double youAreOwed;
  final double youOwe;
  final String currency;
  final VoidCallback onSettleUp;
  final VoidCallback? onScanReceipt;
  final bool showScanAndPay;
  final VoidCallback? onCurrencyTap;

  const BalanceSummaryCard({
    super.key,
    required this.totalNetBalance,
    required this.youAreOwed,
    required this.youOwe,
    this.currency = 'USD',
    required this.onSettleUp,
    this.onScanReceipt,
    this.showScanAndPay = false,
    this.onCurrencyTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isOwed = totalNetBalance > 0;
    final isSettled = totalNetBalance.abs() < 0.001;

    final headerText = isSettled
        ? 'You are all settled up'
        : (isOwed ? 'Overall, you are owed' : 'Overall, you owe');

    final heroColor = isSettled
        ? AppColors.textSecondaryCol(isDark)
        : (isOwed ? AppColors.positive(isDark) : AppColors.negative(isDark));

    final totalActivity = youAreOwed + youOwe;
    final owedRatio = totalActivity > 0
        ? (youAreOwed / totalActivity).clamp(0.05, 0.95)
        : 0.5;

    return Card(
      elevation: isDark ? 0 : 2,
      color: isDark ? AppColors.darkCard : AppColors.lightSurface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.roundedLg,
        side: BorderSide(
          color: isDark
              ? AppColors.darkBorder
              : AppColors.lightBorder.withValues(alpha: 0.6),
          width: 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top Header Row with Currency Selector
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    headerText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge(isDark).copyWith(
                      color: AppColors.textSecondaryCol(isDark),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (onCurrencyTap != null)
                  InkWell(
                    onTap: onCurrencyTap,
                    borderRadius: BorderRadius.circular(isDark ? 8 : 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.darkElevated
                            : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(isDark ? 8 : 12),
                        border: Border.all(
                          color: isDark
                              ? AppColors.darkBorder
                              : Colors.grey.shade300,
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            AmountDisplay.getCurrencyFlag(currency),
                            style: const TextStyle(fontSize: 12),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            currency,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 11.5,
                              color: AppColors.textPrimaryCol(isDark),
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 14,
                            color: AppColors.textSecondaryCol(isDark),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            // Hero Amount Display
            AmountDisplay(
              amount: totalNetBalance,
              currency: currency,
              showSign: !isSettled,
              isLarge: true,
              overrideColor: heroColor,
            ),
            if (!isSettled && totalActivity > 0) ...[
              const SizedBox(height: 12),
              // Subtle balance distribution indicator
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: Container(
                  height: 3,
                  color: isDark
                      ? AppColors.darkElevated
                      : AppColors.lightCardSubtle,
                  child: Row(
                    children: [
                      if (youAreOwed > 0)
                        Expanded(
                          flex: (owedRatio * 100).toInt(),
                          child: Container(color: AppColors.positive(isDark)),
                        ),
                      if (youOwe > 0)
                        Expanded(
                          flex: ((1 - owedRatio) * 100).toInt(),
                          child: Container(color: AppColors.negative(isDark)),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            // Breakdown row: clean graphite financial summary sections
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.darkSurface
                          : AppColors.positiveGreen.withValues(alpha: 0.06),
                      borderRadius: AppRadius.roundedMd,
                      border: Border.all(
                        color: isDark
                            ? AppColors.darkBorder
                            : AppColors.positiveGreen.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.arrow_upward_rounded,
                              size: 13,
                              color: AppColors.positive(isDark),
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'You are owed',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondaryCol(isDark),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: AmountDisplay(
                            amount: youAreOwed,
                            currency: currency,
                            overrideColor: AppColors.positive(isDark),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.darkSurface
                          : AppColors.negativeRed.withValues(alpha: 0.06),
                      borderRadius: AppRadius.roundedMd,
                      border: Border.all(
                        color: isDark
                            ? AppColors.darkBorder
                            : AppColors.negativeRed.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.arrow_downward_rounded,
                              size: 13,
                              color: AppColors.negative(isDark),
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'You owe',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondaryCol(isDark),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: AmountDisplay(
                            amount: youOwe,
                            currency: currency,
                            overrideColor: AppColors.negative(isDark),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            // Settle up (neutral outlined) & Scan & Pay (primary blue) CTA row
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      backgroundColor: isDark
                          ? AppColors.darkSurface
                          : Colors.transparent,
                      foregroundColor: isDark
                          ? AppColors.darkTextPrimary
                          : AppColors.forestGreen,
                      side: BorderSide(
                        color: isDark
                            ? AppColors.darkBorder
                            : AppColors.forestGreen,
                        width: 1.0,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: AppRadius.roundedMd,
                      ),
                    ),
                    icon: Icon(
                      Icons.handshake_outlined,
                      size: 18,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.forestGreen,
                    ),
                    label: Text(
                      'Settle Up',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: isDark
                            ? AppColors.darkTextPrimary
                            : AppColors.forestGreen,
                      ),
                    ),
                    onPressed: onSettleUp,
                  ),
                ),
                if (showScanAndPay && onScanReceipt != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: ElevatedButton.icon(
                      key: const Key('scan_and_pay_button'),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        backgroundColor: isDark
                            ? AppColors.darkElevated
                            : AppColors.forestGreen,
                        foregroundColor: isDark
                            ? AppColors.darkTextPrimary
                            : Colors.white,
                        elevation: 0,
                        side: isDark
                            ? const BorderSide(
                                color: AppColors.darkBorder,
                                width: 1.0,
                              )
                            : BorderSide.none,
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.roundedMd,
                        ),
                      ),
                      icon: Icon(
                        Icons.qr_code_scanner_rounded,
                        size: 18,
                        color: isDark ? AppColors.darkAccent : Colors.white,
                      ),
                      label: const Text(
                        'Scan & Pay',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      onPressed: onScanReceipt,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
