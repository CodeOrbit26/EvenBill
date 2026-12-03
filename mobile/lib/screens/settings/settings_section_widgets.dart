import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/user_model.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';

/// Shared scaffold shell for Settings detail pages matching EvenBill's light/dark design.
class SettingsSubpageScaffold extends StatelessWidget {
  final String title;
  final Widget child;
  final List<Widget>? actions;

  const SettingsSubpageScaffold({
    super.key,
    required this.title,
    required this.child,
    this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          child: child,
        ),
      ),
    );
  }
}

class SettingsSectionHeader extends StatelessWidget {
  final String title;

  const SettingsSectionHeader({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs, left: 2),
      child: Text(
        title,
        style: AppTypography.labelLarge(isDark)
            .copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }
}

class SettingsSectionCard extends StatelessWidget {
  final List<Widget> children;

  const SettingsSectionCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark ? AppColors.darkCard : AppColors.lightSurface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.roundedLg,
        side: BorderSide(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class SettingsDetailParagraph extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final Color? iconColor;

  const SettingsDetailParagraph({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = iconColor ?? AppColors.accent(isDark);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.titleLarge(isDark)
                      .copyWith(fontSize: 14.5),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: AppTypography.bodyMedium(isDark)
                      .copyWith(fontSize: 13, height: 1.45),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsStatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const SettingsStatusPill({
    super.key,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkElevated : color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(isDark ? 6 : 20),
        border: isDark ? Border.all(color: AppColors.darkBorder) : null,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

/// Shared password update bottom sheet reused across Settings and Account Security.
Future<void> showChangePasswordDialog(
  BuildContext context, {
  EntitlementModel? entitlement,
  ValueChanged<UserModel>? onPasswordUpdated,
}) async {
  final pwdController = TextEditingController();
  final confirmController = TextEditingController();
  bool obscure = true;
  bool saving = false;
  String? errorMsg;

  await showEvenBillBottomSheet<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (dCtx, setDState) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EvenBillBottomSheetHeader(
            icon: Icons.lock_reset_rounded,
            title: 'Change Password',
            subtitle:
                'Use at least 8 characters including letters and numbers.',
            busy: saving,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: pwdController,
            obscureText: obscure,
            decoration: InputDecoration(
              labelText: 'New Password',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                icon: Icon(
                  obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => setDState(() => obscure = !obscure),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: confirmController,
            obscureText: obscure,
            decoration: const InputDecoration(
              labelText: 'Confirm Password',
              prefixIcon: Icon(Icons.lock_reset_rounded),
            ),
          ),
          if (errorMsg != null) ...[
            const SizedBox(height: 10),
            Text(
              errorMsg!,
              style: TextStyle(
                color: AppColors.negative(
                  Theme.of(ctx).brightness == Brightness.dark,
                ),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: OutlinedButton(
                    onPressed: saving ? null : () => Navigator.pop(ctx),
                    child: const Text('Cancel'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: ElevatedButton(
                    onPressed: saving
                        ? null
                        : () async {
                            final pwd = pwdController.text;
                            final confirm = confirmController.text;
                            final hasAlpha = RegExp(r'[A-Za-z]').hasMatch(pwd);
                            final hasNum = RegExp(r'[0-9]').hasMatch(pwd);
                            if (pwd.length < 8 || !hasAlpha || !hasNum) {
                              setDState(
                                () => errorMsg = 'Password must be 8+ chars with letters and numbers.',
                              );
                              return;
                            }
                            if (pwd != confirm) {
                              setDState(
                                () => errorMsg = 'Passwords do not match.',
                              );
                              return;
                            }
                            setDState(() {
                              saving = true;
                              errorMsg = null;
                            });
                            try {
                              final updated = await Injection.authRepository
                                  .setPassword(password: pwd)
                                  .timeout(const Duration(seconds: 20));
                              Injection.dataCache.setProfile(
                                updated,
                                entitlement: entitlement,
                              );
                              if (ctx.mounted) Navigator.pop(ctx);
                              onPasswordUpdated?.call(updated);
                              if (context.mounted) {
                                AppSnackbar.showSuccess(
                                  context,
                                  'Password updated cleanly!',
                                );
                              }
                            } catch (e) {
                              setDState(() {
                                saving = false;
                                errorMsg = e.toString();
                              });
                            }
                          },
                    child: Text(saving ? 'Updating...' : 'Update Password'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  pwdController.dispose();
  confirmController.dispose();
}
