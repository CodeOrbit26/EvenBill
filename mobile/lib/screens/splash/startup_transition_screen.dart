import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

/// Minimal theme-matched transition surface shown only while essential
/// local session initialization completes on cold start.
class StartupTransitionScreen extends StatelessWidget {
  const StartupTransitionScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: AppColors.bg(isDark),
      body: Center(
        child: Semantics(
          label: 'Loading EvenBill',
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: AppColors.accent(isDark),
            ),
          ),
        ),
      ),
    );
  }
}
