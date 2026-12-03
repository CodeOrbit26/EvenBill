import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import 'evenbill_bottom_sheet.dart';

/// Shared compact, keyboard-safe bottom-sheet layout shell used across EvenBill action
/// modals (e.g. Add Friend, Join with Invite Code) to maintain consistent
/// visual hierarchy across small Android screens through tablets.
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EvenBillBottomSheetHeader(
          icon: icon,
          title: title,
          subtitle: subtitle,
          busy: busy,
          onClose: onClose,
        ),
        const SizedBox(height: 14),
        child,
        if (errorMessage != null && errorMessage!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.negative(isDark).withValues(alpha: 0.1),
              borderRadius: AppRadius.roundedMd,
              border: Border.all(
                color: AppColors.negative(isDark).withValues(alpha: 0.35),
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
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: actions,
        ),
      ],
    );
  }
}
