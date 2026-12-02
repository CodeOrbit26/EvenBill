import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';

class ActionPill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool isSelected;
  final VoidCallback onTap;
  final Color? activeColor;

  const ActionPill({
    super.key,
    required this.label,
    this.icon,
    this.isSelected = false,
    required this.onTap,
    this.activeColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryAccent = activeColor ?? AppColors.accent(isDark);

    final bg = isSelected
        ? (isDark
              ? AppColors.darkElevated
              : (activeColor ?? AppColors.accent(isDark)).withValues(
                  alpha: 0.12,
                ))
        : (isDark ? AppColors.darkSurface : AppColors.lightCardSubtle);

    final border = isSelected
        ? (isDark
              ? primaryAccent.withValues(alpha: 0.65)
              : primaryAccent.withValues(alpha: 0.9))
        : AppColors.borderCol(isDark);

    final textCol = isSelected
        ? (isDark ? AppColors.darkTextPrimary : primaryAccent)
        : AppColors.textSecondaryCol(isDark);

    final iconCol = isSelected
        ? primaryAccent
        : AppColors.textSecondaryCol(isDark);

    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.roundedMd,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: AppRadius.roundedMd,
          border: Border.all(color: border, width: 1.0),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: iconCol),
              const SizedBox(width: AppSpacing.xxs),
            ],
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
                style: AppTypography.labelSmall(isDark).copyWith(
                  color: textCol,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
