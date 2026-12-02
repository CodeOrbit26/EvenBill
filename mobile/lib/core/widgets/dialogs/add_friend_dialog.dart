import 'package:flutter/material.dart';

import '../../models/friend_model.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';
import '../inputs/app_text_field.dart';

/// Displays a clean, centered, keyboard-safe Add Friend dialog with inline
/// validation, duplicate-submission prevention, and actionable error states.
Future<FriendModel?> showAddFriendDialog({
  required BuildContext context,
  required Future<FriendModel> Function(String email) onSubmit,
}) {
  return showDialog<FriendModel>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AddFriendDialog(onSubmit: onSubmit),
  );
}

class AddFriendDialog extends StatefulWidget {
  final Future<FriendModel> Function(String email) onSubmit;

  const AddFriendDialog({super.key, required this.onSubmit});

  @override
  State<AddFriendDialog> createState() => _AddFriendDialogState();
}

class _AddFriendDialogState extends State<AddFriendDialog> {
  static final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

  late final TextEditingController _emailController = TextEditingController();
  bool _isSubmitting = false;
  String? _fieldError;
  String? _submitError;

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  String? _validateEmail(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Please enter an email address';
    }
    if (!_emailPattern.hasMatch(trimmed)) {
      return 'Enter a valid email address (e.g. alex@example.com)';
    }
    return null;
  }

  String _formatSubmitError(Object error) {
    final raw = error
        .toString()
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .trim();
    if (raw.isEmpty) {
      return 'Could not add friend. Please check the email and try again.';
    }
    return raw;
  }

  Future<void> _handleSubmit() async {
    if (_isSubmitting) return;
    final email = _emailController.text.trim();
    final validationError = _validateEmail(email);
    if (validationError != null) {
      setState(() {
        _fieldError = validationError;
        _submitError = null;
      });
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isSubmitting = true;
      _fieldError = null;
      _submitError = null;
    });

    try {
      final friend = await widget.onSubmit(email);
      if (mounted) {
        Navigator.of(context).pop(friend);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _submitError = _formatSubmitError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final media = MediaQuery.of(context);
    final maxDialogHeight =
        (media.size.height -
                media.viewInsets.bottom -
                media.padding.vertical -
                48)
            .clamp(220.0, 520.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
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
            maxWidth: 420,
            maxHeight: maxDialogHeight,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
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
                      child: Icon(
                        Icons.person_add_outlined,
                        color: accent,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Add Friend',
                        style: AppTypography.titleLarge(
                          isDark,
                        ).copyWith(fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      visualDensity: VisualDensity.compact,
                      onPressed: _isSubmitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: AppColors.textSecondaryCol(isDark),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Enter the verified email address of someone on EvenBill to connect and track shared balances.',
                  style: AppTypography.bodySmall(isDark).copyWith(
                    fontSize: 13,
                    height: 1.4,
                    color: AppColors.textSecondaryCol(isDark),
                  ),
                ),
                const SizedBox(height: 16),
                AppTextField(
                  label: "Friend's Email",
                  hintText: 'alex@example.com',
                  controller: _emailController,
                  prefixIcon: Icons.email_outlined,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.done,
                  autofocus: true,
                  enabled: !_isSubmitting,
                  errorText: _fieldError,
                  onChanged: (_) {
                    if (_fieldError != null || _submitError != null) {
                      setState(() {
                        _fieldError = null;
                        _submitError = null;
                      });
                    }
                  },
                  onSubmitted: (_) => _handleSubmit(),
                ),
                if (_submitError != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.negative(isDark).withValues(alpha: 0.12),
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
                            _submitError!,
                            style: TextStyle(
                              fontSize: 12.5,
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
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: _isSubmitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    ElevatedButton(
                      key: const Key('confirm_add_friend_button'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: AppColors.onAccent(isDark),
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.roundedMd,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                      ),
                      onPressed: _isSubmitting ? null : _handleSubmit,
                      child: _isSubmitting
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppColors.onAccent(isDark),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  'Adding...',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                              ],
                            )
                          : const Text(
                              'Add Friend',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
