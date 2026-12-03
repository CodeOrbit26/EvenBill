import 'package:flutter/material.dart';

import '../../models/friend_model.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../inputs/app_text_field.dart';
import 'evenbill_action_dialog.dart';
import 'evenbill_bottom_sheet.dart';

/// Displays a clean, keyboard-safe Add Friend bottom sheet with inline
/// validation, duplicate-submission prevention, and actionable error states.
Future<FriendModel?> showAddFriendDialog({
  required BuildContext context,
  required Future<FriendModel> Function(String email) onSubmit,
}) {
  return showEvenBillBottomSheet<FriendModel>(
    context: context,
    isDismissible: false,
    enableDrag: false,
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

    return EvenBillActionDialog(
      icon: Icons.person_add_outlined,
      title: 'Add Friend',
      subtitle: 'Enter the verified email address of someone on EvenBill to connect and track shared bills.',
      busy: _isSubmitting,
      errorMessage: _submitError,
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            minimumSize: const Size(0, 38),
          ),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('confirm_add_friend_button'),
          style: ElevatedButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: AppColors.onAccent(isDark),
            shape: RoundedRectangleBorder(borderRadius: AppRadius.roundedMd),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            minimumSize: const Size(0, 38),
          ),
          onPressed: _isSubmitting ? null : _handleSubmit,
          child: _isSubmitting
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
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
      child: AppTextField(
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
    );
  }
}
