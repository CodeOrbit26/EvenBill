import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../network/api_client.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../inputs/app_text_field.dart';
import 'evenbill_action_dialog.dart';
import 'evenbill_bottom_sheet.dart';

/// Displays a compact, keyboard-safe Join with Invite Code bottom sheet with automatic
/// uppercase formatting, submit-only inline validation, and duplicate prevention.
Future<void> showJoinGroupDialog({
  required BuildContext context,
  required Future<void> Function(String code) onSubmit,
  VoidCallback? onAlreadyMember,
}) {
  return showEvenBillBottomSheet<void>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (_) =>
        JoinGroupDialog(onSubmit: onSubmit, onAlreadyMember: onAlreadyMember),
  );
}

class JoinGroupDialog extends StatefulWidget {
  final Future<void> Function(String code) onSubmit;
  final VoidCallback? onAlreadyMember;

  const JoinGroupDialog({
    super.key,
    required this.onSubmit,
    this.onAlreadyMember,
  });

  @override
  State<JoinGroupDialog> createState() => _JoinGroupDialogState();
}

class _JoinGroupDialogState extends State<JoinGroupDialog> {
  static final RegExp _inviteCodePattern = RegExp(r'^[A-Z0-9]{4,16}$');

  late final TextEditingController _controller = TextEditingController();
  bool _isJoining = false;
  String? _fieldError;
  String? _submitError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? _validateCode(String raw) {
    final code = raw.trim().toUpperCase();
    if (code.isEmpty) {
      return 'Please enter an invite code';
    }
    if (!_inviteCodePattern.hasMatch(code)) {
      return 'Use 4–16 letters or numbers (e.g. APT404EB)';
    }
    return null;
  }

  String _formatSubmitError(Object error) {
    if (error is ApiException) {
      return error.message;
    }
    final clean = error
        .toString()
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .trim();
    return clean.isEmpty
        ? 'Could not join group. Check the code and retry.'
        : clean;
  }

  Future<void> _submit() async {
    if (_isJoining) return;
    final code = _controller.text.trim().toUpperCase();
    final validationError = _validateCode(code);
    if (validationError != null) {
      setState(() {
        _fieldError = validationError;
        _submitError = null;
      });
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isJoining = true;
      _fieldError = null;
      _submitError = null;
    });

    try {
      await widget.onSubmit(code);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.statusCode == 409) {
        Navigator.of(context).pop();
        widget.onAlreadyMember?.call();
        return;
      }
      setState(() {
        _isJoining = false;
        _submitError = _formatSubmitError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);

    return EvenBillActionDialog(
      icon: Icons.vpn_key_outlined,
      title: 'Join with Invite Code',
      subtitle: 'Enter the invite code shared by the group creator.',
      busy: _isJoining,
      errorMessage: _submitError,
      actions: [
        TextButton(
          onPressed: _isJoining ? null : () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            minimumSize: const Size(0, 38),
          ),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('confirm_join_group_button'),
          style: ElevatedButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: AppColors.onAccent(isDark),
            shape: RoundedRectangleBorder(borderRadius: AppRadius.roundedMd),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            minimumSize: const Size(0, 38),
          ),
          onPressed: _isJoining ? null : _submit,
          child: _isJoining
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
                      'Joining...',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ],
                )
              : const Text(
                  'Join Group',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
        ),
      ],
      child: AppTextField(
        key: const Key('join_group_code_input'),
        label: 'Invite Code',
        hintText: 'e.g. APT404EB',
        controller: _controller,
        prefixIcon: Icons.qr_code_2_rounded,
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.done,
        textCapitalization: TextCapitalization.characters,
        autofocus: true,
        enabled: !_isJoining,
        errorText: _fieldError,
        inputFormatters: [
          FilteringTextInputFormatter.deny(RegExp(r'\s')),
          const _UpperCaseTextFormatter(),
          LengthLimitingTextInputFormatter(16),
        ],
        onChanged: (_) {
          if (_fieldError != null || _submitError != null) {
            setState(() {
              _fieldError = null;
              _submitError = null;
            });
          }
        },
        onSubmitted: (_) => _submit(),
      ),
    );
  }
}

class _UpperCaseTextFormatter extends TextInputFormatter {
  const _UpperCaseTextFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    return newValue.copyWith(text: newValue.text.toUpperCase());
  }
}
