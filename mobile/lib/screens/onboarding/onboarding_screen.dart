import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/buttons/secondary_button.dart';
import '../../core/widgets/logo/evenbill_logo.dart';

class OnboardingScreen extends StatelessWidget {
  final VoidCallback onGetStarted;
  final VoidCallback onSignIn;
  final VoidCallback onSkipToApp;

  const OnboardingScreen({
    super.key,
    required this.onGetStarted,
    required this.onSignIn,
    required this.onSkipToApp,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
    final cardSurface = isDark ? AppColors.darkCard : Colors.white;
    final borderColor = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: (constraints.maxHeight - AppSpacing.md * 2)
                      .clamp(0.0, double.infinity),
                ),
                child: IntrinsicHeight(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: AppSpacing.sm),

                      // Centered brand identity & value statement
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: cardSurface,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: borderColor,
                                width: 1.2,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: accent.withValues(
                                    alpha: isDark ? 0.14 : 0.08,
                                  ),
                                  blurRadius: 24,
                                  offset: const Offset(0, 8),
                                ),
                              ],
                            ),
                            child: const EvenBillLogo(
                              size: 64,
                              showWordmark: false,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          const EvenBillLogo(
                            size: 38,
                            showWordmark: true,
                          ),
                          const SizedBox(height: AppSpacing.xl),
                          Text(
                            'Welcome to EvenBill',
                            textAlign: TextAlign.center,
                            style: AppTypography.displayMedium(isDark).copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            'Split expenses. Track balances. Stay in sync.',
                            textAlign: TextAlign.center,
                            style: AppTypography.titleMedium(isDark).copyWith(
                              color: accent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 320),
                            child: Text(
                              'Keep shared bills, group settlements, and personal balances organized in real time.',
                              textAlign: TextAlign.center,
                              style: AppTypography.bodyMedium(isDark).copyWith(
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Strictly two clear entry options: Log In and Create Account
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.xl),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            PrimaryButton(
                              key: const Key('welcome_login_button'),
                              label: 'Log In',
                              icon: Icons.login_rounded,
                              onPressed: onSignIn,
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            SecondaryButton(
                              key: const Key('welcome_create_account_button'),
                              label: 'Create Account',
                              icon: Icons.person_add_alt_1_rounded,
                              isSubtle: false,
                              onPressed: onGetStarted,
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text(
                              'Sign in to an existing account or create one to start sharing bills.',
                              textAlign: TextAlign.center,
                              style: AppTypography.labelSmall(isDark).copyWith(
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.lightTextMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
