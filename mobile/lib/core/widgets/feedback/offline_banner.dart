import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';

class OfflineBanner extends StatelessWidget {
  final int pendingSyncCount;
  final VoidCallback? onSyncTap;

  const OfflineBanner({super.key, this.pendingSyncCount = 0, this.onSyncTap});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warningColor = AppColors.warningCol(isDark);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: isDark
            ? AppColors.darkSurface
            : AppColors.warningAmber.withValues(alpha: 0.15),
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? warningColor.withValues(alpha: 0.45)
                : AppColors.warningAmber,
            width: 1.0,
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 16, color: warningColor),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              pendingSyncCount > 0
                  ? 'Offline Mode — $pendingSyncCount changes queued for sync'
                  : 'Offline Mode — Showing locally cached balances',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: warningColor,
              ),
            ),
          ),
          if (onSyncTap != null)
            GestureDetector(
              onTap: onSyncTap,
              child: Text(
                'Retry',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  decoration: TextDecoration.underline,
                  color: warningColor,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
