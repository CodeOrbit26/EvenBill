import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/buttons/social_auth_button.dart';
import '../../core/widgets/inputs/app_text_field.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/logo/evenbill_logo.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/network/api_client.dart';
import '../../core/models/user_model.dart';
import '../../core/di/injection.dart';
import '../../core/services/deep_link_service.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/utils/google_auth_ui_helper.dart';

class SignInScreen extends ConsumerStatefulWidget {
  final VoidCallback onSignInSuccess;
  final VoidCallback onNavigateToRegister;
  final VoidCallback onBack;
  final String? sessionExpiredMessage;

  const SignInScreen({
    super.key,
    required this.onSignInSuccess,
    required this.onNavigateToRegister,
    required this.onBack,
    this.sessionExpiredMessage,
  });

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;
  bool _isSocialLoading = false;
  bool _obscurePassword = true;
  bool _rememberEmail = false;

  @override
  void initState() {
    super.initState();
    _loadRememberedEmail();
  }

  Future<void> _loadRememberedEmail() async {
    try {
      final isRemembered = await Injection.tokenStorage
          .isRememberEmailEnabled();
      if (isRemembered) {
        final lastEmail = await Injection.tokenStorage.getLastEmail();
        if (lastEmail != null && lastEmail.isNotEmpty && mounted) {
          setState(() {
            _rememberEmail = true;
            _emailController.text = lastEmail;
          });
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleSignIn() async {
    if (_isLoading || _isSocialLoading) return;
    final loginIdentifier = _emailController.text.trim();
    final password = _passwordController.text;

    if (loginIdentifier.isEmpty || password.isEmpty) {
      AppSnackbar.showError(
        context,
        'Please enter your email or phone and password',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      UserModel user;
      try {
        user = await ref
            .read(authProvider.notifier)
            .login(email: loginIdentifier, password: password);
      } catch (e) {
        if (e.toString().contains('ProviderScope')) {
          user = await Injection.authRepository.login(
            email: loginIdentifier,
            password: password,
          );
        } else {
          rethrow;
        }
      }
      if (mounted) {
        setState(() => _isLoading = false);
        if (_rememberEmail) {
          await Injection.tokenStorage.setRememberEmailEnabled(true);
          await Injection.tokenStorage.saveLastEmail(loginIdentifier);
        } else {
          await Injection.tokenStorage.setRememberEmailEnabled(false);
          await Injection.tokenStorage.clearLastEmail();
        }
        AppSnackbar.showSuccess(context, 'Welcome back, ${user.fullName}!');
        widget.onSignInSuccess();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        String msg;
        final isUnconfirmedEmail =
            (e is ApiException &&
                (e.details?['code'] == 'email_not_confirmed' ||
                    e.message.toLowerCase().contains('email not confirmed'))) ||
            e.toString().toLowerCase().contains('email not confirmed');
        if (e is ApiException) {
          if (e.isConnectionError) {
            msg = 'Unable to connect to EvenBill server. Please verify backend is running.';
          } else if (isUnconfirmedEmail) {
            msg = 'Your email address is not confirmed yet. Please check your inbox and verify your account before signing in.';
          } else if (e.statusCode == 401) {
            msg = 'Invalid email, phone number, or password. Please try again or create an account.';
          } else {
            msg = e.message;
          }
        } else if (isUnconfirmedEmail) {
          msg = 'Your email address is not confirmed yet. Please check your inbox and verify your account before signing in.';
        } else {
          msg = e.toString();
        }
        AppSnackbar.showError(context, msg);
      }
    }
  }

  Future<void> _handleGoogleSignIn() async {
    if (_isLoading || _isSocialLoading) return;
    setState(() => _isSocialLoading = true);
    try {
      final user = await performGoogleAuthFlow(
        context: context,
        ref: ref,
        welcomePrefix: 'Welcome',
      );
      if (mounted && user != null) {
        widget.onSignInSuccess();
      }
    } finally {
      if (mounted) {
        setState(() => _isSocialLoading = false);
      }
    }
  }

  Future<void> _handleForgotPassword() async {
    final currentInput = _emailController.text.trim();
    String targetEmail = currentInput.contains('@') ? currentInput : '';
    String? inlineError;

    final confirmedEmail = await showEvenBillBottomSheet<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const EvenBillBottomSheetHeader(
              icon: Icons.mark_email_read_outlined,
              title: 'Reset Password',
              subtitle: 'Enter your registered email address to receive password recovery instructions.',
            ),
            const SizedBox(height: 14),
            TextFormField(
              initialValue: targetEmail,
              keyboardType: TextInputType.emailAddress,
              autofocus: targetEmail.isEmpty,
              decoration: InputDecoration(
                labelText: 'Email Address',
                hintText: 'name@example.com',
                errorText: inlineError,
              ),
              onChanged: (val) {
                targetEmail = val.trim();
                if (inlineError != null) {
                  setDialogState(() => inlineError = null);
                }
              },
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('Cancel'),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () {
                        if (targetEmail.isEmpty || !targetEmail.contains('@')) {
                          setDialogState(
                            () => inlineError =
                                'Please enter a valid email address',
                          );
                          return;
                        }
                        Navigator.of(ctx).pop(targetEmail);
                      },
                      child: const Text('Send Reset Link'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    if (confirmedEmail == null || !mounted) return;

    try {
      try {
        await ref
            .read(authProvider.notifier)
            .resetPasswordForEmail(confirmedEmail);
      } catch (e) {
        if (e.toString().contains('ProviderScope')) {
          await Injection.authRepository.resetPasswordForEmail(confirmedEmail);
        } else {
          rethrow;
        }
      }
      if (mounted) {
        AppSnackbar.showInfo(
          context,
          'Password recovery instructions sent to $confirmedEmail if an account exists.',
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = e is ApiException ? e.message : e.toString();
        AppSnackbar.showError(context, 'Password reset failed: $msg');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const EvenBillLogo(size: 40, showWordmark: true),
              const SizedBox(height: AppSpacing.lg),
              Text(
                'Sign In to EvenBill',
                style: AppTypography.displayMedium(isDark),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                'Manage shared expenses with clarity and peace of mind.',
                style: AppTypography.bodyMedium(isDark),
              ),
              const SizedBox(height: AppSpacing.lg),

              ValueListenableBuilder<PendingGroupInvite?>(
                valueListenable: Injection.deepLinkService.pendingInviteNotifier,
                builder: (context, pendingInvite, _) {
                  if (pendingInvite == null) return const SizedBox.shrink();
                  final accent = AppColors.accent(isDark);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    child: Container(
                      key: const Key('pending_group_invite_banner'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.accentSubtle(isDark),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.group_add_rounded, size: 20, color: accent),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Sign in to preview and join group (${pendingInvite.inviteCode}).',
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textPrimaryCol(isDark),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),

              if (widget.sessionExpiredMessage != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warningCol(isDark).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppColors.warningCol(isDark)
                          .withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 20,
                        color: AppColors.warningCol(isDark),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.sessionExpiredMessage!,
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark
                                ? AppColors.warningAmberDark
                                : const Color(0xFFB45309),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
              ],

              // Google Sign-In Button
              GoogleSignInButton(
                onPressed: _handleGoogleSignIn,
                isLoading: _isSocialLoading,
              ),
              const SizedBox(height: AppSpacing.lg),

              // Divider
              Row(
                children: [
                  Expanded(
                    child: Divider(
                      color: isDark
                          ? AppColors.darkBorder
                          : AppColors.lightBorder,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'OR WITH EMAIL OR PHONE',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : AppColors.lightTextSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Divider(
                      color: isDark
                          ? AppColors.darkBorder
                          : AppColors.lightBorder,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),

              AppTextField(
                label: 'Email or Phone Number',
                hintText: 'name@example.com or +1 234 567 8900',
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                prefixIcon: Icons.person_outline_rounded,
              ),
              const SizedBox(height: AppSpacing.md),

              AppTextField(
                label: 'Password',
                hintText: 'Enter your password',
                controller: _passwordController,
                obscureText: _obscurePassword,
                prefixIcon: Icons.lock_outline_rounded,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 20,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),

              // Remember Email & Forgot Password Row
              Row(
                children: [
                  SizedBox(
                    height: 20,
                    width: 20,
                    child: Checkbox(
                      value: _rememberEmail,
                      activeColor: AppColors.accent(isDark),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(4),
                      ),
                      onChanged: (val) {
                        setState(() {
                          _rememberEmail = val ?? false;
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GestureDetector(
                      onTap: () {
                        setState(() {
                          _rememberEmail = !_rememberEmail;
                        });
                      },
                      child: Text(
                        'Remember email on this device',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: isDark
                              ? AppColors.darkTextSecondary
                              : AppColors.lightTextSecondary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _handleForgotPassword,
                    child: Text(
                      'Forgot Password?',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.accent(isDark),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),

              PrimaryButton(
                label: 'Sign In',
                onPressed: _handleSignIn,
                isLoading: _isLoading,
                icon: Icons.login_rounded,
              ),
              const SizedBox(height: AppSpacing.xl),

              Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      "Don't have an account?",
                      style: AppTypography.bodyMedium(isDark),
                    ),
                    TextButton(
                      onPressed: widget.onNavigateToRegister,
                      child: Text(
                        'Sign Up',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.accent(isDark),
                        ),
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
  }
}
