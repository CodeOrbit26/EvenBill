import 'package:flutter/material.dart';

import '../../constants/currency_constants.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_typography.dart';

class AmountDisplay extends StatelessWidget {
  final double amount;
  final String currency;
  final bool showSign;
  final bool isLarge;
  final Color? overrideColor;

  const AmountDisplay({
    super.key,
    required this.amount,
    this.currency = 'USD',
    this.showSign = false,
    this.isLarge = false,
    this.overrideColor,
  });

  static String format(
    double amount,
    String currency, {
    bool showSign = false,
  }) {
    return CurrencyConstants.formatAmount(amount, currency, showSign: showSign);
  }

  String _formatAmount() => format(amount, currency, showSign: showSign);

  static String getCurrencySymbol(String code) =>
      CurrencyConstants.symbolFor(code);

  static String getCurrencyFlag(String code) => CurrencyConstants.flagFor(code);

  Color _resolveColor(bool isDark) {
    if (overrideColor != null) return overrideColor!;
    if (amount > 0)
      return isDark ? AppColors.positiveGreenDark : AppColors.positiveGreen;
    if (amount < 0)
      return isDark ? AppColors.negativeRedDark : AppColors.negativeRed;
    return isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = _resolveColor(isDark);
    final formatted = _formatAmount();

    return Text(
      formatted,
      style: isLarge
          ? AppTypography.numericLarge(isDark, color: color)
          : AppTypography.numericMedium(isDark, color: color),
    );
  }
}
