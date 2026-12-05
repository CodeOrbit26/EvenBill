import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/admin_models.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';

String formatAdminDateTime(DateTime? dt, {bool includeTime = true}) {
  if (dt == null) return '—';
  final utc = dt.toUtc();
  final y = utc.year.toString().padLeft(4, '0');
  final m = utc.month.toString().padLeft(2, '0');
  final d = utc.day.toString().padLeft(2, '0');
  if (!includeTime) return '$y-$m-$d UTC';
  final hh = utc.hour.toString().padLeft(2, '0');
  final mm = utc.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm UTC';
}

String formatEntitlementSourceLabel(String source) {
  switch (source.toUpperCase()) {
    case 'ADMIN_MANUAL':
      return 'Manual Admin Grant';
    case 'PAID_AND_ADMIN':
      return 'Paid + Manual Grant';
    case 'APPLE_APP_STORE':
      return 'Apple App Store';
    case 'GOOGLE_PLAY':
      return 'Google Play';
    case 'REVENUECAT':
      return 'RevenueCat';
    case 'STRIPE':
      return 'Stripe Billing';
    case 'MOCK_TEST_STORE':
      return 'Sandbox Store';
    case 'FREE':
      return 'Free Plan';
    default:
      return source.replaceAll('_', ' ');
  }
}

String formatAuditActionLabel(String action) {
  switch (action.toUpperCase()) {
    case 'PRO_GRANTED':
      return 'Pro Granted';
    case 'PRO_EXTENDED':
      return 'Pro Extended';
    case 'PRO_REVOKED':
      return 'Manual Pro Revoked';
    case 'SUBSCRIPTION_EXPIRATION_CHANGED':
      return 'Expiration Updated';
    case 'PLAN_CONFIG_UPDATED':
      return 'Plan Config Updated';
    case 'USER_SUSPENDED':
      return 'Account Suspended';
    case 'USER_REACTIVATED':
      return 'Account Reactivated';
    case 'ADMIN_FORCED_USER_REMOVAL':
      return 'Forced Account Removal';
    default:
      return action.replaceAll('_', ' ');
  }
}

class AdminStatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const AdminStatusPill({super.key, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.xs),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          color: color,
        ),
      ),
    );
  }
}

class AdminPlanPill extends StatelessWidget {
  final bool isPro;
  final String status;

  const AdminPlanPill({super.key, required this.isPro, required this.status});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (isPro) {
      return AdminStatusPill(label: 'PRO', color: AppColors.positive(isDark));
    }
    final upper = status.toUpperCase();
    if (upper == 'REVOKED' || upper == 'CANCELED') {
      return AdminStatusPill(label: upper, color: AppColors.negative(isDark));
    }
    if (upper == 'EXPIRED') {
      return AdminStatusPill(
        label: 'EXPIRED',
        color: AppColors.warningCol(isDark),
      );
    }
    return AdminStatusPill(
      label: 'FREE',
      color: AppColors.textSecondaryCol(isDark),
    );
  }
}

class AdminKpiTile extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color? accentColor;
  final VoidCallback? onTap;

  const AdminKpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    this.accentColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tone = accentColor ?? AppColors.accent(isDark);
    final child = Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Icon(icon, size: 17, color: tone),
                ),
                const Spacer(),
                if (onTap != null)
                  Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 12,
                    color: AppColors.textMutedCol(isDark),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              value,
              style: AppTypography.numericMedium(isDark).copyWith(fontSize: 22),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: AppTypography.bodySmall(isDark)
                  .copyWith(fontWeight: FontWeight.w500),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
    if (onTap == null) return child;
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.roundedMd,
      child: child,
    );
  }
}

class AdminInfoRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;

  const AdminInfoRow({
    super.key,
    required this.label,
    required this.value,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 126,
            child: Text(
              label,
              style: AppTypography.bodySmall(isDark).copyWith(
                color: AppColors.textMutedCol(isDark),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: AppTypography.bodyMedium(isDark).copyWith(
                color: valueColor ?? AppColors.textPrimaryCol(isDark),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<AdminSubscriptionActionResultModel?> showGrantOrExtendProDialog({
  required BuildContext context,
  required String userId,
  required String userEmail,
  required bool isExtendMode,
  DateTime? currentExpiresAt,
  bool hasActiveManualGrant = false,
  bool hasActivePaidSub = false,
}) {
  return showEvenBillBottomSheet<AdminSubscriptionActionResultModel>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) => _GrantOrExtendProDialog(
      userId: userId,
      userEmail: userEmail,
      isExtendMode: isExtendMode,
      currentExpiresAt: currentExpiresAt,
      hasActiveManualGrant: hasActiveManualGrant,
      hasActivePaidSub: hasActivePaidSub,
    ),
  );
}

class _GrantOrExtendProDialog extends StatefulWidget {
  final String userId;
  final String userEmail;
  final bool isExtendMode;
  final DateTime? currentExpiresAt;
  final bool hasActiveManualGrant;
  final bool hasActivePaidSub;

  const _GrantOrExtendProDialog({
    required this.userId,
    required this.userEmail,
    required this.isExtendMode,
    this.currentExpiresAt,
    required this.hasActiveManualGrant,
    required this.hasActivePaidSub,
  });

  @override
  State<_GrantOrExtendProDialog> createState() =>
      _GrantOrExtendProDialogState();
}

class _GrantOrExtendProDialogState extends State<_GrantOrExtendProDialog> {
  static const List<Map<String, String>> _presets = [
    {'key': '7d', 'label': '7 Days'},
    {'key': '30d', 'label': '30 Days'},
    {'key': '90d', 'label': '90 Days'},
    {'key': '180d', 'label': '180 Days'},
    {'key': '1y', 'label': '1 Year'},
    {'key': 'lifetime', 'label': 'Lifetime'},
    {'key': 'custom', 'label': 'Custom Date'},
  ];

  String _selectedPreset = '30d';
  DateTime? _customUtcExpiry;
  final TextEditingController _reasonCtrl = TextEditingController();
  bool _confirmed = false;
  bool _submitting = false;
  String? _validationError;
  late final String _sessionIdempotencyKey =
      'ui_${widget.isExtendMode ? "ext" : "gnt"}_${widget.userId}_${DateTime.now().microsecondsSinceEpoch}';

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickCustomDateTime() async {
    final now = DateTime.now().toUtc();
    final initial = _customUtcExpiry ?? now.add(const Duration(days: 30));
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now)
          ? initial
          : now.add(const Duration(days: 1)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 3650)),
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
    );
    final hr = pickedTime?.hour ?? 23;
    final min = pickedTime?.minute ?? 59;
    setState(() {
      _customUtcExpiry = DateTime.utc(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        hr,
        min,
      );
      _validationError = null;
    });
  }

  Future<void> _submit() async {
    final reason = _reasonCtrl.text.trim();
    if (reason.length < 3) {
      setState(() {
        _validationError =
            'Enter a clear administrative reason (at least 3 characters).';
      });
      return;
    }
    if (_selectedPreset == 'custom' &&
        (_customUtcExpiry == null ||
            !_customUtcExpiry!.isAfter(DateTime.now().toUtc()))) {
      setState(() {
        _validationError = 'Select a future UTC expiration date and time.';
      });
      return;
    }
    if (!_confirmed) {
      setState(() {
        _validationError = 'Please check confirmation before applying.';
      });
      return;
    }

    setState(() {
      _submitting = true;
      _validationError = null;
    });

    try {
      final isLifetime = _selectedPreset == 'lifetime';
      final isCustom = _selectedPreset == 'custom';
      final AdminSubscriptionActionResultModel result;
      if (widget.isExtendMode) {
        result = await Injection.adminRepository.extendPro(
          userId: widget.userId,
          durationPreset: isCustom ? 'custom' : _selectedPreset,
          expiresAt: isCustom ? _customUtcExpiry : null,
          isLifetime: isLifetime,
          reason: reason,
          idempotencyKey: _sessionIdempotencyKey,
        );
      } else {
        result = await Injection.adminRepository.grantPro(
          userId: widget.userId,
          durationPreset: isCustom ? 'custom' : _selectedPreset,
          expiresAt: isCustom ? _customUtcExpiry : null,
          isLifetime: isLifetime,
          reason: reason,
          idempotencyKey: _sessionIdempotencyKey,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _validationError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _validationError = 'Operation failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final title = widget.isExtendMode
        ? 'Extend Pro Subscription'
        : 'Grant Manual Pro Access';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EvenBillBottomSheetHeader(
          icon: Icons.workspace_premium_rounded,
          title: title,
          busy: _submitting,
        ),
        const SizedBox(height: 10),
        Text(
          'Account: ${widget.userEmail}',
          style: AppTypography.bodySmall(isDark)
              .copyWith(fontWeight: FontWeight.w600),
        ),
        if (widget.isExtendMode && widget.currentExpiresAt != null) ...[
          const SizedBox(height: 4),
          Text(
            'Current expiry: ${formatAdminDateTime(widget.currentExpiresAt)} (remaining days preserved)',
            style: AppTypography.bodySmall(isDark),
          ),
        ],
        if (!widget.isExtendMode && widget.hasActiveManualGrant) ...[
          const SizedBox(height: 6),
          Text(
            'Note: Existing manual Pro grant will be superseded cleanly without altering paid billing.',
            style: AppTypography.bodySmall(isDark)
                .copyWith(color: AppColors.warningCol(isDark)),
          ),
        ],
        if (widget.hasActivePaidSub) ...[
          const SizedBox(height: 6),
          Text(
            'Paid store subscription detected — manual admin grant will coexist without modifying store billing.',
            style: AppTypography.bodySmall(isDark)
                .copyWith(color: AppColors.infoCol(isDark)),
          ),
        ],
        const SizedBox(height: 14),
        Text(
          widget.isExtendMode ? 'Extension / New Horizon' : 'Pro Duration',
          style: AppTypography.labelLarge(isDark),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _presets.map((p) {
            final key = p['key']!;
            final selected = _selectedPreset == key;
            return ChoiceChip(
              label: Text(p['label']!),
              selected: selected,
              onSelected: _submitting
                  ? null
                  : (_) {
                      setState(() {
                        _selectedPreset = key;
                        _validationError = null;
                      });
                    },
            );
          }).toList(),
        ),
        if (_selectedPreset == 'custom') ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _submitting ? null : _pickCustomDateTime,
            icon: const Icon(Icons.event_rounded, size: 18),
            label: Text(
              _customUtcExpiry == null
                  ? 'Choose Expiration (UTC)'
                  : formatAdminDateTime(_customUtcExpiry),
            ),
          ),
        ],
        const SizedBox(height: 14),
        TextField(
          controller: _reasonCtrl,
          enabled: !_submitting,
          maxLength: 300,
          minLines: 2,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Administrative Reason (Required)',
            hintText: 'e.g. Verified beta tester / Support escalation #412',
            border: OutlineInputBorder(),
          ),
          onChanged: (_) {
            if (_validationError != null) {
              setState(() => _validationError = null);
            }
          },
        ),
        const SizedBox(height: 4),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _confirmed,
          onChanged: _submitting
              ? null
              : (v) => setState(() {
                  _confirmed = v ?? false;
                  _validationError = null;
                }),
          title: Text(
            'Confirm ${widget.isExtendMode ? "extension" : "manual Pro grant"} and write immutable audit log entry',
            style: AppTypography.bodySmall(isDark)
                .copyWith(color: AppColors.textPrimaryCol(isDark)),
          ),
        ),
        if (_validationError != null) ...[
          const SizedBox(height: 6),
          Text(
            _validationError!,
            style: AppTypography.bodySmall(isDark).copyWith(
              color: AppColors.negative(isDark),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 46,
                child: OutlinedButton(
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(null),
                  child: const Text('Cancel'),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 46,
                child: ElevatedButton(
                  onPressed: _submitting ? null : _submit,
                  child: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          widget.isExtendMode
                              ? 'Confirm Extension'
                              : 'Grant Pro',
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

Future<AdminSubscriptionActionResultModel?> showRevokeProDialog({
  required BuildContext context,
  required String userId,
  required String userEmail,
  required bool hasActivePaidSub,
}) {
  return showEvenBillBottomSheet<AdminSubscriptionActionResultModel>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) => _RevokeProDialog(
      userId: userId,
      userEmail: userEmail,
      hasActivePaidSub: hasActivePaidSub,
    ),
  );
}

class _RevokeProDialog extends StatefulWidget {
  final String userId;
  final String userEmail;
  final bool hasActivePaidSub;

  const _RevokeProDialog({
    required this.userId,
    required this.userEmail,
    required this.hasActivePaidSub,
  });

  @override
  State<_RevokeProDialog> createState() => _RevokeProDialogState();
}

class _RevokeProDialogState extends State<_RevokeProDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();
  bool _confirmed = false;
  bool _submitting = false;
  String? _validationError;
  late final String _sessionIdempotencyKey =
      'ui_rev_${widget.userId}_${DateTime.now().microsecondsSinceEpoch}';

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reasonCtrl.text.trim();
    if (reason.length < 3) {
      setState(() {
        _validationError = 'Enter a reason for revoking manual Pro access (at least 3 characters).';
      });
      return;
    }
    if (!_confirmed) {
      setState(() {
        _validationError = 'Confirm revocation before proceeding.';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _validationError = null;
    });

    try {
      final result = await Injection.adminRepository.revokePro(
        userId: widget.userId,
        reason: reason,
        idempotencyKey: _sessionIdempotencyKey,
      );
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _validationError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _validationError = 'Failed to revoke Pro: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final neg = AppColors.negative(isDark);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EvenBillBottomSheetHeader(
          icon: Icons.gpp_bad_outlined,
          title: 'Revoke Manual Pro Access?',
          accentColor: neg,
          busy: _submitting,
        ),
        const SizedBox(height: 10),
        Text(
          'Account: ${widget.userEmail}',
          style: AppTypography.bodySmall(isDark)
              .copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: neg.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: neg.withValues(alpha: 0.3)),
          ),
          child: Text(
            widget.hasActivePaidSub
                ? 'Revokes only manual admin Pro grants. Active payment-provider subscriptions remain intact and will NOT be cancelled.'
                : 'Manual Pro entitlement will be removed immediately. Free-plan ₹1,500 daily expense limit applies going forward without deleting historical expenses.',
            style: AppTypography.bodySmall(isDark)
                .copyWith(color: AppColors.textPrimaryCol(isDark)),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _reasonCtrl,
          enabled: !_submitting,
          maxLength: 300,
          minLines: 2,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Revocation Reason (Required)',
            hintText: 'e.g. Promotional trial ended / Abuse check',
            border: OutlineInputBorder(),
          ),
          onChanged: (_) {
            if (_validationError != null) {
              setState(() => _validationError = null);
            }
          },
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _confirmed,
          onChanged: _submitting
              ? null
              : (v) => setState(() {
                  _confirmed = v ?? false;
                  _validationError = null;
                }),
          title: Text(
            'Confirm manual Pro revocation and write audit log entry',
            style: AppTypography.bodySmall(isDark)
                .copyWith(color: AppColors.textPrimaryCol(isDark)),
          ),
        ),
        if (_validationError != null) ...[
          const SizedBox(height: 6),
          Text(
            _validationError!,
            style: AppTypography.bodySmall(isDark)
                .copyWith(color: neg, fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 46,
                child: OutlinedButton(
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(null),
                  child: const Text('Cancel'),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 46,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: neg),
                  onPressed: _submitting ? null : _submit,
                  child: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Revoke Manual Pro',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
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

void showAdminActionOutcome(
  BuildContext context,
  AdminSubscriptionActionResultModel result,
) {
  AppSnackbar.showSuccess(context, result.message);
}

Future<AdminUserAccountActionResultModel?> showSuspendOrReactivateDialog({
  required BuildContext context,
  required String userId,
  required String userEmail,
  required bool isSuspendMode,
}) {
  return showEvenBillBottomSheet<AdminUserAccountActionResultModel>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) => _SuspendOrReactivateDialog(
      userId: userId,
      userEmail: userEmail,
      isSuspendMode: isSuspendMode,
    ),
  );
}

class _SuspendOrReactivateDialog extends StatefulWidget {
  final String userId;
  final String userEmail;
  final bool isSuspendMode;

  const _SuspendOrReactivateDialog({
    required this.userId,
    required this.userEmail,
    required this.isSuspendMode,
  });

  @override
  State<_SuspendOrReactivateDialog> createState() =>
      _SuspendOrReactivateDialogState();
}

class _SuspendOrReactivateDialogState
    extends State<_SuspendOrReactivateDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();
  bool _confirmed = false;
  bool _submitting = false;
  String? _validationError;
  late final String _sessionIdempotencyKey =
      'ui_${widget.isSuspendMode ? 'susp' : 'react'}_${widget.userId}_${DateTime.now().microsecondsSinceEpoch}';

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reasonCtrl.text.trim();
    if (reason.length < 3) {
      setState(() {
        _validationError =
            'Enter an administrative reason (at least 3 characters).';
      });
      return;
    }
    if (widget.isSuspendMode && !_confirmed) {
      setState(() {
        _validationError = 'Confirm suspension before proceeding.';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _validationError = null;
    });
    try {
      final result = widget.isSuspendMode
          ? await Injection.adminRepository.suspendUser(
              userId: widget.userId,
              reason: reason,
              idempotencyKey: _sessionIdempotencyKey,
            )
          : await Injection.adminRepository.reactivateUser(
              userId: widget.userId,
              reason: reason,
              idempotencyKey: _sessionIdempotencyKey,
            );
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _validationError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _validationError = 'Action failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = widget.isSuspendMode
        ? AppColors.negative(isDark)
        : AppColors.positive(isDark);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EvenBillBottomSheetHeader(
          icon: widget.isSuspendMode
              ? Icons.block_rounded
              : Icons.verified_user_outlined,
          accentColor: color,
          title: widget.isSuspendMode
              ? 'Suspend Account'
              : 'Reactivate Account',
          subtitle: widget.userEmail,
          onClose: _submitting ? null : () => Navigator.of(context).pop(null),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: Text(
            widget.isSuspendMode
                ? 'Suspending immediately revokes all active sessions, disables sign-in, and blocks financial writes referencing this account. Existing ledger rows stay intact.'
                : 'Reactivating restores active account status so the user can sign in again.',
            style: AppTypography.bodySmall(isDark).copyWith(
              color: AppColors.textPrimaryCol(isDark),
            ),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('admin_lifecycle_reason_field'),
          controller: _reasonCtrl,
          maxLines: 2,
          minLines: 2,
          decoration: const InputDecoration(
            labelText: 'Audit Reason (Required)',
            hintText: 'Explain why this lifecycle action is being taken...',
          ),
        ),
        if (widget.isSuspendMode) ...[
          const SizedBox(height: 8),
          CheckboxListTile(
            value: _confirmed,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            onChanged: _submitting
                ? null
                : (v) => setState(() => _confirmed = v ?? false),
            title: const Text(
              'Confirm immediate session revocation & account lock',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
        if (_validationError != null) ...[
          const SizedBox(height: 8),
          Text(
            _validationError!,
            style: AppTypography.bodySmall(isDark).copyWith(
              color: AppColors.negative(isDark),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(null),
                child: const Text('Cancel'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                key: const Key('admin_lifecycle_submit_button'),
                style: FilledButton.styleFrom(backgroundColor: color),
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(
                        widget.isSuspendMode ? 'Suspend' : 'Reactivate',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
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

Future<AdminForceRemoveResultModel?> showForceRemoveUserDialog({
  required BuildContext context,
  required String userId,
  required String userEmail,
}) {
  return showEvenBillBottomSheet<AdminForceRemoveResultModel>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) =>
        _ForceRemoveUserDialog(userId: userId, userEmail: userEmail),
  );
}

class _ForceRemoveUserDialog extends StatefulWidget {
  final String userId;
  final String userEmail;

  const _ForceRemoveUserDialog({
    required this.userId,
    required this.userEmail,
  });

  @override
  State<_ForceRemoveUserDialog> createState() => _ForceRemoveUserDialogState();
}

class _ForceRemoveUserDialogState extends State<_ForceRemoveUserDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  AdminForceRemovePreviewModel? _preview;
  bool _loadingPreview = true;
  bool _submitting = false;
  String? _error;
  late final String _sessionIdempotencyKey =
      'ui_frem_${widget.userId}_${DateTime.now().microsecondsSinceEpoch}';

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPreview() async {
    try {
      final preview = await Injection.adminRepository.getForceRemovePreview(
        widget.userId,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _loadingPreview = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loadingPreview = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to inspect removal impact: $e';
        _loadingPreview = false;
      });
    }
  }

  Future<void> _submit() async {
    final reason = _reasonCtrl.text.trim();
    final confirm = _confirmCtrl.text.trim();
    if (reason.length < 3) {
      setState(() => _error = 'Enter an audit reason (at least 3 characters).');
      return;
    }
    if (confirm != 'REMOVE') {
      setState(() => _error = 'Type REMOVE in uppercase to confirm.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final result = await Injection.adminRepository.forceRemoveUser(
        userId: widget.userId,
        confirmationText: confirm,
        reason: reason,
        idempotencyKey: _sessionIdempotencyKey,
      );
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Forced removal failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final neg = AppColors.negative(isDark);
    final warn = AppColors.warningCol(isDark);
    final preview = _preview;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EvenBillBottomSheetHeader(
          icon: Icons.delete_forever_rounded,
          accentColor: neg,
          title: 'Force Remove Account',
          subtitle: widget.userEmail,
          onClose: _submitting ? null : () => Navigator.of(context).pop(null),
        ),
        const SizedBox(height: 10),
        if (_loadingPreview)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (preview != null) ...[
          if (!preview.canForceRemove && preview.blockReason != null)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: neg.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                preview.blockReason!,
                style: AppTypography.bodySmall(isDark).copyWith(color: neg),
              ),
            )
          else ...[
            if (preview.unresolvedBalances.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: warn.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: warn.withValues(alpha: 0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Unresolved Balances (${preview.unresolvedBalances.length})',
                      style: AppTypography.bodySmall(isDark).copyWith(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimaryCol(isDark),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Shared ledger history will be preserved cleanly as "Former Member" so remaining users keep accurate balances.',
                      style: AppTypography.bodySmall(isDark),
                    ),
                    const SizedBox(height: 6),
                    for (final b in preview.unresolvedBalances.take(4))
                      Text(
                        '• ${b.scope == 'GROUP' ? (b.groupName ?? 'Group') : (b.counterpartyName ?? 'Direct')}: ${b.currency} ${b.netBalance.toStringAsFixed(2)}',
                        style: AppTypography.bodySmall(isDark),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (preview.ownedGroups.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.elevatedBg(isDark),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.borderCol(isDark)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Owned Groups Resolution (${preview.ownedGroups.length})',
                      style: AppTypography.bodySmall(isDark).copyWith(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimaryCol(isDark),
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final g in preview.ownedGroups.take(4))
                      Text(
                        g.resolutionAction == 'TRANSFER_OWNERSHIP'
                            ? '• ${g.groupName}: Transfer ownership to ${g.successorEmail ?? g.successorName ?? 'next member'}'
                            : '• ${g.groupName}: Archive/remove solo group',
                        style: AppTypography.bodySmall(isDark),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              key: const Key('admin_force_remove_reason_field'),
              controller: _reasonCtrl,
              maxLines: 2,
              minLines: 2,
              decoration: const InputDecoration(
                labelText: 'Removal Audit Reason (Required)',
                hintText: 'Why is this account being forcibly removed?',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('admin_force_remove_confirm_field'),
              controller: _confirmCtrl,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'Type REMOVE to Confirm',
                hintText: 'REMOVE',
              ),
            ),
          ],
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            _error!,
            style: AppTypography.bodySmall(isDark).copyWith(
              color: neg,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(null),
                child: const Text('Cancel'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                key: const Key('admin_force_remove_submit_button'),
                style: FilledButton.styleFrom(backgroundColor: neg),
                onPressed:
                    (_submitting ||
                        _loadingPreview ||
                        !(preview?.canForceRemove ?? false))
                    ? null
                    : _submit,
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        'Force Remove',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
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
