import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';

/// Shared, compact, keyboard-safe modal dialog shell used across EvenBill action
/// dialogs (e.g. Add Friend, Join with Invite Code) to maintain consistent
/// visual hierarchy across 320px–tablet screen sizes.
class EvenBillActionDialog extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;
  final String? errorMessage;
  final List<Widget> actions;
  final bool busy;
  final VoidCallback? onClose;
  final double maxWidth;

  const EvenBillActionDialog({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
    this.errorMessage,
    required this.actions,
    this.busy = false,
    this.onClose,
    this.maxWidth = 396,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final media = MediaQuery.of(context);
    final availableHeight =
        media.size.height - media.viewInsets.bottom - media.padding.vertical;
    final maxDialogHeight = (availableHeight - 40).clamp(200.0, 520.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      backgroundColor: AppColors.cardBg(isDark),
      surfaceTintColor: Colors.transparent,
      elevation: isDark ? 0 : 6,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.roundedLg,
        side: BorderSide(color: AppColors.borderCol(isDark), width: 1),
      ),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            maxHeight: maxDialogHeight,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.accentSubtle(isDark),
                        borderRadius: AppRadius.roundedMd,
                        border: isDark
                            ? Border.all(color: accent.withValues(alpha: 0.25))
                            : null,
                      ),
                      child: Icon(icon, color: accent, size: 19),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.titleLarge(
                          isDark,
                        ).copyWith(fontSize: 17, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 34,
                      ),
                      onPressed: busy
                          ? null
                          : (onClose ?? () => Navigator.of(context).pop()),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 19,
                        color: AppColors.textSecondaryCol(isDark),
                      ),
                    ),
                  ],
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    subtitle!,
                    style: AppTypography.bodySmall(isDark).copyWith(
                      fontSize: 12.5,
                      height: 1.4,
                      color: AppColors.textSecondaryCol(isDark),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                child,
                if (errorMessage != null && errorMessage!.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.negative(isDark).withValues(alpha: 0.1),
                      borderRadius: AppRadius.roundedMd,
                      border: Border.all(
                        color: AppColors.negative(isDark)
                            .withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: AppColors.negative(isDark),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            errorMessage!,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              fontWeight: FontWeight.w500,
                              color: AppColors.negative(isDark),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: actions,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
