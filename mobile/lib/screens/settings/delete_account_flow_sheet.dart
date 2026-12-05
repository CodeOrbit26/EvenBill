import 'package:flutter/material.dart';

import '../../core/models/user_model.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';

/// Launches a multi-step bottom sheet guiding the user cleanly through
/// consequences review, explicit DELETE typing confirmation, identity
/// re-authentication, and irreversible server-side account erasure.
Future<bool> showDeleteAccountFlowSheet({
  required BuildContext context,
  required UserModel user,
  required Future<void> Function({
    required String confirmationText,
    String? password,
    String? reason,
  })
  onConfirmDelete,
  Future<Map<String, dynamic>> Function()? onCheckEligibility,
  VoidCallback? onExportDataRequested,
  Future<bool> Function()? onReauthenticateRequested,
}) async {
  final deleted = await showEvenBillBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) => _DeleteAccountFlowSheetContent(
      user: user,
      onConfirmDelete: onConfirmDelete,
      onCheckEligibility: onCheckEligibility,
      onExportDataRequested: onExportDataRequested,
      onReauthenticateRequested: onReauthenticateRequested,
    ),
  );
  return deleted == true;
}

class _DeleteAccountFlowSheetContent extends StatefulWidget {
  final UserModel user;
  final Future<void> Function({
    required String confirmationText,
    String? password,
    String? reason,
  })
  onConfirmDelete;
  final Future<Map<String, dynamic>> Function()? onCheckEligibility;
  final VoidCallback? onExportDataRequested;
  final Future<bool> Function()? onReauthenticateRequested;

  const _DeleteAccountFlowSheetContent({
    required this.user,
    required this.onConfirmDelete,
    this.onCheckEligibility,
    this.onExportDataRequested,
    this.onReauthenticateRequested,
  });

  @override
  State<_DeleteAccountFlowSheetContent> createState() =>
      _DeleteAccountFlowSheetContentState();
}

class _DeleteAccountFlowSheetContentState
    extends State<_DeleteAccountFlowSheetContent> {
  final TextEditingController _confirmController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _reasonController = TextEditingController();

  int _step = 0; // 0: Consequences, 1: Type DELETE, 2: Re-auth & Execute
  bool _obscurePassword = true;
  bool _isDeleting = false;
  bool _needsFreshReauth = false;
  bool _checkingEligibility = false;
  bool _isEligible = true;
  List<Map<String, dynamic>> _blockers = const [];
  String? _eligibilitySummary;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _loadEligibility();
  }

  Future<void> _loadEligibility() async {
    if (widget.onCheckEligibility == null) return;
    setState(() => _checkingEligibility = true);
    try {
      final res = await widget.onCheckEligibility!();
      if (!mounted) return;
      final rawBlockers = res['blockers'];
      final parsed = rawBlockers is List
          ? rawBlockers
                .whereType<Map>()
                .map((b) => Map<String, dynamic>.from(b))
                .toList()
          : const <Map<String, dynamic>>[];
      setState(() {
        _checkingEligibility = false;
        _isEligible = res['eligible'] as bool? ?? parsed.isEmpty;
        _blockers = parsed;
        _eligibilitySummary = res['summary_message']?.toString();
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _checkingEligibility = false);
    }
  }

  @override
  void dispose() {
    _confirmController.dispose();
    _passwordController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  Future<void> _executeDeletion() async {
    if (_isDeleting) return;
    if (_confirmController.text.trim() != 'DELETE') {
      setState(() => _errorMsg = 'Please type DELETE in uppercase.');
      return;
    }
    if (widget.user.hasPassword && _passwordController.text.trim().isEmpty) {
      setState(() => _errorMsg = 'Please enter your current password.');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isDeleting = true;
      _errorMsg = null;
      _needsFreshReauth = false;
    });

    try {
      await widget.onConfirmDelete(
        confirmationText: _confirmController.text.trim(),
        password: _passwordController.text.trim().isEmpty
            ? null
            : _passwordController.text.trim(),
        reason: _reasonController.text.trim().isEmpty
            ? null
            : _reasonController.text.trim(),
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      final details = e.details;
      final rawDetail = details is Map && details['detail'] is Map
          ? details['detail'] as Map
          : details;
      final detailCode = rawDetail is Map
          ? rawDetail['code']?.toString()
          : null;
      final rawBlockers = rawDetail is Map ? rawDetail['blockers'] : null;
      if (rawBlockers is List && rawBlockers.isNotEmpty) {
        final parsed = rawBlockers
            .whereType<Map>()
            .map((b) => Map<String, dynamic>.from(b))
            .toList();
        setState(() {
          _isDeleting = false;
          _step = 0;
          _isEligible = false;
          _blockers = parsed;
          _eligibilitySummary = e.message;
          _errorMsg = null;
        });
        return;
      }
      setState(() {
        _isDeleting = false;
        _needsFreshReauth = detailCode == 'REAUTHENTICATION_REQUIRED';
        _errorMsg = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDeleting = false;
        _errorMsg = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _handleOAuthReauth() async {
    if (widget.onReauthenticateRequested == null || _isDeleting) return;
    setState(() {
      _isDeleting = true;
      _errorMsg = null;
    });
    try {
      final ok = await widget.onReauthenticateRequested!();
      if (!mounted) return;
      setState(() {
        _isDeleting = false;
        _needsFreshReauth = !ok;
        if (!ok) {
          _errorMsg = 'Session refresh did not complete. Please retry.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDeleting = false;
        _errorMsg = 'Re-authentication failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final neg = AppColors.negative(isDark);
    final accent = AppColors.accent(isDark);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EvenBillBottomSheetHeader(
          icon: Icons.delete_forever_rounded,
          title: 'Delete Account',
          subtitle: 'Step ${_step + 1} of 3 • Permanent Action',
          accentColor: neg,
          busy: _isDeleting,
          onClose: () => Navigator.of(context).pop(false),
        ),
        const SizedBox(height: 12),

        // Progress dots
        Row(
          children: List.generate(3, (idx) {
            final active = idx <= _step;
            return Expanded(
              child: Container(
                height: 4,
                margin: EdgeInsets.only(right: idx < 2 ? 6 : 0),
                decoration: BoxDecoration(
                  color: active ? neg : AppColors.borderCol(isDark),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 16),

        if (_step == 0) _buildConsequencesStep(isDark, neg, accent),
        if (_step == 1) _buildTypeDeleteStep(isDark, neg),
        if (_step == 2) _buildReauthAndConfirmStep(isDark, neg, accent),
      ],
    );
  }

  Widget _buildConsequencesStep(bool isDark, Color neg, Color accent) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: neg.withValues(alpha: 0.08),
            borderRadius: AppRadius.roundedMd,
            border: Border.all(color: neg.withValues(alpha: 0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'What will be permanently deleted:',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                  color: neg,
                ),
              ),
              const SizedBox(height: 8),
              const _ConsequenceLine(
                'Your profile, email, phone number & uploaded photos',
              ),
              const _ConsequenceLine(
                'Friends list, notifications, preferences & device push tokens',
              ),
              const _ConsequenceLine(
                'Problem reports, attachments & active Pro grants/sessions',
              ),
              const _ConsequenceLine(
                'Empty groups you created with no shared balances',
              ),
              const SizedBox(height: 10),
              Text(
                'Ledger protection: Shared expenses in multi-member groups are preserved under anonymized "Former Member" so balances remain exact.',
                style: AppTypography.bodySmall(isDark).copyWith(height: 1.4),
              ),
            ],
          ),
        ),
        if (_checkingEligibility) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 6),
          Text(
            'Checking unsettled balances & group ownership...',
            style: AppTypography.bodySmall(isDark),
          ),
        ] else if (!_isEligible && _blockers.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            key: const Key('delete_eligibility_blockers_card'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.warningCol(isDark).withValues(alpha: 0.12),
              borderRadius: AppRadius.roundedMd,
              border: Border.all(
                color: AppColors.warningCol(isDark).withValues(alpha: 0.4),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _eligibilitySummary ??
                      'Resolve the following items before deleting your account:',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: AppColors.textPrimaryCol(isDark),
                  ),
                ),
                const SizedBox(height: 8),
                for (final b in _blockers)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '• ${b['title'] ?? 'Action required'}',
                          style: AppTypography.bodySmall(isDark).copyWith(
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimaryCol(isDark),
                          ),
                        ),
                        if (b['detail'] != null)
                          Text(
                            '  ${b['detail']}',
                            style: AppTypography.bodySmall(isDark),
                          ),
                        if (b['action_required'] != null)
                          Text(
                            '  Next: ${b['action_required']}',
                            style: AppTypography.bodySmall(isDark).copyWith(
                              color: accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (widget.onExportDataRequested != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).pop(false);
              widget.onExportDataRequested!();
            },
            icon: Icon(Icons.download_rounded, size: 18, color: accent),
            label: Text(
              'Export My Data First',
              style: TextStyle(color: accent, fontWeight: FontWeight.w700),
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
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 46,
                child: ElevatedButton(
                  key: const Key('delete_step0_continue_btn'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: neg,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (_checkingEligibility || !_isEligible)
                      ? null
                      : () => setState(() => _step = 1),
                  child: const Text('Continue'),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTypeDeleteStep(bool isDark, Color neg) {
    final matches = _confirmController.text.trim() == 'DELETE';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Type DELETE in uppercase below to confirm you understand this cannot be undone.',
          style: AppTypography.bodyMedium(isDark).copyWith(height: 1.45),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('delete_account_confirm_input'),
          controller: _confirmController,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          onChanged: (_) => setState(() => _errorMsg = null),
          decoration: const InputDecoration(
            labelText: 'Confirmation Text',
            hintText: 'DELETE',
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _reasonController,
          maxLength: 300,
          decoration: const InputDecoration(
            labelText: 'Optional Feedback (Why are you leaving?)',
            hintText: 'Optional',
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 46,
                child: OutlinedButton(
                  onPressed: () => setState(() {
                    _step = 0;
                    _errorMsg = null;
                  }),
                  child: const Text('Back'),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 46,
                child: ElevatedButton(
                  key: const Key('delete_step1_continue_btn'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: neg,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: matches
                      ? () => setState(() {
                          _step = 2;
                          _errorMsg = null;
                        })
                      : null,
                  child: const Text('Next'),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildReauthAndConfirmStep(bool isDark, Color neg, Color accent) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.user.hasPassword
              ? 'Verify your current password to permanently delete ${widget.user.email}.'
              : 'Verify your identity to permanently delete ${widget.user.email}.',
          style: AppTypography.bodyMedium(isDark).copyWith(height: 1.45),
        ),
        const SizedBox(height: 12),
        if (widget.user.hasPassword)
          TextField(
            key: const Key('delete_account_password_input'),
            controller: _passwordController,
            enabled: !_isDeleting,
            obscureText: _obscurePassword,
            onChanged: (_) {
              if (_errorMsg != null) setState(() => _errorMsg = null);
            },
            decoration: InputDecoration(
              labelText: 'Current Password *',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.elevatedBg(isDark),
              borderRadius: AppRadius.roundedMd,
              border: Border.all(color: AppColors.borderCol(isDark)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Signed in with Google (${widget.user.email}). Recent session authentication is verified server-side.',
                  style: AppTypography.bodySmall(isDark).copyWith(height: 1.4),
                ),
                if (_needsFreshReauth &&
                    widget.onReauthenticateRequested != null) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _isDeleting ? null : _handleOAuthReauth,
                    icon: Icon(Icons.refresh_rounded, color: accent, size: 18),
                    label: Text(
                      'Re-authenticate Session',
                      style: TextStyle(color: accent),
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (_errorMsg != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: neg.withValues(alpha: 0.1),
              borderRadius: AppRadius.roundedSm,
            ),
            child: Text(
              _errorMsg!,
              style: TextStyle(
                color: neg,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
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
                  onPressed: _isDeleting
                      ? null
                      : () => setState(() {
                          _step = 1;
                          _errorMsg = null;
                        }),
                  child: const Text('Back'),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 46,
                child: ElevatedButton(
                  key: const Key('delete_account_final_btn'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: neg,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _isDeleting ? null : _executeDeletion,
                  child: _isDeleting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Permanently Delete',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ConsequenceLine extends StatelessWidget {
  final String text;

  const _ConsequenceLine(this.text);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Icon(
              Icons.circle,
              size: 6,
              color: AppColors.negative(isDark),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: AppTypography.bodySmall(
                isDark,
              ).copyWith(color: AppColors.textPrimaryCol(isDark), height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}
