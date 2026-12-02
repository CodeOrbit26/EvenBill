import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';

class AppSnackbar {
  static void showSuccess(BuildContext context, String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    _show(
      context,
      message: message,
      icon: Icons.check_circle_rounded,
      bgColor: isDark ? AppColors.darkElevated : AppColors.positiveGreen,
      iconColor: isDark ? AppColors.positiveGreenDark : Colors.white,
      textColor: isDark ? AppColors.darkTextPrimary : Colors.white,
      borderColor: isDark ? AppColors.darkBorder : null,
    );
  }

  static void showError(BuildContext context, String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    _show(
      context,
      message: message,
      icon: Icons.error_rounded,
      bgColor: isDark ? AppColors.darkElevated : AppColors.negativeRed,
      iconColor: isDark ? AppColors.negativeRedDark : Colors.white,
      textColor: isDark ? AppColors.darkTextPrimary : Colors.white,
      borderColor: isDark ? AppColors.darkBorder : null,
    );
  }

  static void showWarning(BuildContext context, String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    _show(
      context,
      message: message,
      icon: Icons.warning_amber_rounded,
      bgColor: isDark ? AppColors.darkElevated : AppColors.warningAmber,
      iconColor: isDark ? AppColors.warningAmberDark : Colors.white,
      textColor: isDark ? AppColors.darkTextPrimary : Colors.white,
      borderColor: isDark ? AppColors.darkBorder : null,
    );
  }

  static void showInfo(BuildContext context, String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    _show(
      context,
      message: message,
      icon: Icons.info_rounded,
      bgColor: isDark ? AppColors.darkElevated : AppColors.forestGreen,
      iconColor: isDark ? AppColors.darkAccent : Colors.white,
      textColor: isDark ? AppColors.darkTextPrimary : Colors.white,
      borderColor: isDark ? AppColors.darkBorder : null,
    );
  }

  static void _show(
    BuildContext context, {
    required String message,
    required IconData icon,
    required Color bgColor,
    Color iconColor = Colors.white,
    Color textColor = Colors.white,
    Color? borderColor,
  }) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: bgColor,
        elevation: 0,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.roundedMd,
          side: borderColor != null
              ? BorderSide(color: borderColor, width: 1.0)
              : BorderSide.none,
        ),
        content: Row(
          children: [
            Icon(icon, color: iconColor, size: 20),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: textColor,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
