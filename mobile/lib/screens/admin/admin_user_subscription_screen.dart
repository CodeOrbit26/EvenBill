import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/admin_models.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import 'admin_ui_helpers.dart';

class AdminUserSubscriptionScreen extends StatefulWidget {
  final String userId;
  final AdminUserSummaryModel? initialSummary;
  final VoidCallback? onEntitlementsMutated;

  const AdminUserSubscriptionScreen({
    super.key,
    required this.userId,
    this.initialSummary,
    this.onEntitlementsMutated,
  });

  @override
  State<AdminUserSubscriptionScreen> createState() =>
      _AdminUserSubscriptionScreenState();
}

class _AdminUserSubscriptionScreenState
    extends State<AdminUserSubscriptionScreen> {
  AdminUserDetailModel? _userDetail;
  AdminSubscriptionDetailModel? _subDetail;
  bool _isLoading = true;
  String? _error;
  bool _didMutate = false;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        Injection.adminRepository.getUserDetail(widget.userId),
        Injection.adminRepository.getUserSubscription(widget.userId),
      ]);
      if (!mounted) return;
      setState(() {
        _userDetail = results[0] as AdminUserDetailModel;
        _subDetail = results[1] as AdminSubscriptionDetailModel;
        _isLoading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to inspect user entitlement: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _onGrantPro() async {
    final sub = _subDetail;
    final user = _userDetail;
    if (sub == null || user == null) return;
    final res = await showGrantOrExtendProDialog(
      context: context,
      userId: widget.userId,
      userEmail: user.email,
      isExtendMode: false,
      hasActiveManualGrant: sub.activeAdminGrant != null,
      hasActivePaidSub: sub.activePaidSubscription != null,
    );
    if (res == null || !mounted) return;
    _didMutate = true;
    widget.onEntitlementsMutated?.call();
    showAdminActionOutcome(context, res);
    await _loadData();
  }

  Future<void> _onExtendPro() async {
    final sub = _subDetail;
    final user = _userDetail;
    if (sub == null || user == null) return;
    final res = await showGrantOrExtendProDialog(
      context: context,
      userId: widget.userId,
      userEmail: user.email,
      isExtendMode: true,
      currentExpiresAt: sub.effectiveExpiresAt,
      hasActiveManualGrant: sub.activeAdminGrant != null,
      hasActivePaidSub: sub.activePaidSubscription != null,
    );
    if (res == null || !mounted) return;
    _didMutate = true;
    widget.onEntitlementsMutated?.call();
    showAdminActionOutcome(context, res);
    await _loadData();
  }

  Future<void> _onRevokePro() async {
    final sub = _subDetail;
    final user = _userDetail;
    if (sub == null || user == null) return;
    final res = await showRevokeProDialog(
      context: context,
      userId: widget.userId,
      userEmail: user.email,
      hasActivePaidSub: sub.activePaidSubscription != null,
    );
    if (res == null || !mounted) return;
    _didMutate = true;
    widget.onEntitlementsMutated?.call();
    showAdminActionOutcome(context, res);
    await _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final user = _userDetail;
    final sub = _subDetail;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_didMutate);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Account & Entitlement'),
          leading: BackButton(
            onPressed: () => Navigator.of(context).pop(_didMutate),
          ),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _isLoading ? null : _loadData,
            ),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _error != null && (user == null || sub == null)
                ? ErrorStateView(
                    title: 'Unable to Load Account',
                    message: _error!,
                    onRetry: _loadData,
                  )
                : RefreshIndicator(
                    onRefresh: _loadData,
                    child: ListView(
                      padding: AppSpacing.screenPadding,
                      children: [
                        // 1. Safe Account Summary
                        Card(
                          child: Padding(
                            padding: AppSpacing.cardPadding,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    UserAvatar(
                                      name: user!.fullName,
                                      imageUrl: user.avatarUrl,
                                      size: 48,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            user.fullName,
                                            style:
                                                AppTypography.titleMedium(isDark),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            user.email,
                                            style:
                                                AppTypography.bodySmall(isDark),
                                          ),
                                        ],
                                      ),
                                    ),
                                    AdminPlanPill(
                                      isPro: sub!.isPro,
                                      status: sub.status,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    AdminStatusPill(
                                      label: user.isActive ? 'Active' : 'Inactive',
                                      color: user.isActive
                                          ? AppColors.positive(isDark)
                                          : AppColors.negative(isDark),
                                    ),
                                    AdminStatusPill(
                                      label: user.isVerified
                                          ? 'Verified Email'
                                          : 'Unverified Email',
                                      color: user.isVerified
                                          ? AppColors.infoCol(isDark)
                                          : AppColors.warningCol(isDark),
                                    ),
                                    if (user.isSuperAdmin)
                                      AdminStatusPill(
                                        label: 'Super Admin',
                                        color: AppColors.accent(isDark),
                                      ),
                                  ],
                                ),
                                const Divider(height: 22),
                                AdminInfoRow(label: 'User ID', value: user.id),
                                AdminInfoRow(
                                  label: 'Currency / TZ',
                                  value:
                                      '${user.defaultCurrency} • ${user.timezone}',
                                ),
                                AdminInfoRow(
                                  label: 'Joined',
                                  value: formatAdminDateTime(user.createdAt),
                                ),
                                AdminInfoRow(
                                  label: 'Daily Expense Cap',
                                  value: user.dailyLimitInr == null
                                      ? 'Unlimited (${sub.isPro ? "Pro Active" : "Unrestricted"})'
                                      : '₹${user.dailyUsedInr.toStringAsFixed(0)} / ₹${user.dailyLimitInr!.toStringAsFixed(0)} INR',
                                  valueColor: sub.isPro
                                      ? AppColors.positive(isDark)
                                      : null,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),

                        // 2. Effective Entitlement Summary & Actions
                        Text(
                          'Effective Subscription Entitlement',
                          style: AppTypography.labelLarge(isDark),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Card(
                          child: Padding(
                            padding: AppSpacing.cardPadding,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                AdminInfoRow(
                                  label: 'Plan Tier',
                                  value: sub.plan,
                                  valueColor: sub.isPro
                                      ? AppColors.positive(isDark)
                                      : null,
                                ),
                                AdminInfoRow(label: 'Status', value: sub.status),
                                AdminInfoRow(
                                  label: 'Entitlement Source',
                                  value: formatEntitlementSourceLabel(
                                    sub.entitlementSource,
                                  ),
                                ),
                                AdminInfoRow(
                                  label: 'Started',
                                  value: formatAdminDateTime(
                                    sub.effectiveStartsAt,
                                  ),
                                ),
                                AdminInfoRow(
                                  label: 'Expiration',
                                  value: sub.isLifetime
                                      ? 'Lifetime (No Expiration)'
                                      : formatAdminDateTime(
                                          sub.effectiveExpiresAt,
                                        ),
                                ),
                                if (sub.latestAdminGrant != null) ...[
                                  const Divider(height: 20),
                                  AdminInfoRow(
                                    label: 'Granted By',
                                    value:
                                        sub.latestAdminGrant!.grantedByEmail,
                                  ),
                                  AdminInfoRow(
                                    label: 'Grant Reason',
                                    value: sub.latestAdminGrant!.grantReason,
                                  ),
                                  if (sub.latestAdminGrant!.revokedAt != null) ...[
                                    AdminInfoRow(
                                      label: 'Revoked At',
                                      value: formatAdminDateTime(
                                        sub.latestAdminGrant!.revokedAt,
                                      ),
                                      valueColor: AppColors.negative(isDark),
                                    ),
                                    AdminInfoRow(
                                      label: 'Revoke Reason',
                                      value: sub.latestAdminGrant!.revokeReason ??
                                          '—',
                                    ),
                                  ],
                                ],
                                const SizedBox(height: 16),
                                if (user.isSuperAdmin &&
                                    (Injection.dataCache.cachedProfile?.id ==
                                            user.id ||
                                        Injection
                                                .dataCache
                                                .cachedProfile
                                                ?.email
                                                .toLowerCase() ==
                                            user.email.toLowerCase())) ...[
                                  Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: AppColors.warningCol(isDark)
                                          .withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.sm,
                                      ),
                                      border: Border.all(
                                        color: AppColors.warningCol(isDark)
                                            .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: Text(
                                      'Self-modification of your own Super Admin entitlements via user management is disabled by security policy.',
                                      style: AppTypography.bodySmall(isDark)
                                          .copyWith(
                                        color: AppColors.textPrimaryCol(isDark),
                                      ),
                                    ),
                                  ),
                                ] else ...[
                                  Row(
                                    children: [
                                      Expanded(
                                        child: ElevatedButton.icon(
                                          onPressed: _onGrantPro,
                                          icon: const Icon(
                                            Icons.workspace_premium_rounded,
                                            size: 18,
                                          ),
                                          label: Text(
                                            sub.activeAdminGrant != null
                                                ? 'Replace Grant'
                                                : 'Grant Pro',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          onPressed:
                                              sub.isPro ? _onExtendPro : null,
                                          icon: const Icon(
                                            Icons.more_time_rounded,
                                            size: 18,
                                          ),
                                          label: const Text('Extend Pro'),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor:
                                            AppColors.negative(isDark),
                                      ),
                                      onPressed: sub.activeAdminGrant != null
                                          ? _onRevokePro
                                          : null,
                                      icon: const Icon(
                                        Icons.cancel_outlined,
                                        size: 18,
                                      ),
                                      label: Text(
                                        sub.activeAdminGrant != null
                                            ? 'Revoke Manual Pro'
                                            : 'No Active Manual Grant to Revoke',
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),

                        // 3. Payment Provider Billing Records
                        if (sub.paidSubscriptions.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            'Payment Provider Subscriptions',
                            style: AppTypography.labelLarge(isDark),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Card(
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < sub.paidSubscriptions.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  ListTile(
                                    leading: Icon(
                                      Icons.receipt_rounded,
                                      color: sub.paidSubscriptions[i].isActive
                                          ? AppColors.positive(isDark)
                                          : AppColors.textMutedCol(isDark),
                                    ),
                                    title: Text(
                                      '${sub.paidSubscriptions[i].tier} • ${sub.paidSubscriptions[i].store ?? "DEFAULT"}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13,
                                      ),
                                    ),
                                    subtitle: Text(
                                      'Status: ${sub.paidSubscriptions[i].status} • Expires: ${formatAdminDateTime(sub.paidSubscriptions[i].expiresAt)}',
                                      style: AppTypography.bodySmall(isDark),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],

                        // 4. Manual Grant History
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          'Manual Grant History',
                          style: AppTypography.labelLarge(isDark),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        if (sub.grantHistory.isEmpty)
                          Card(
                            child: Padding(
                              padding: AppSpacing.cardPadding,
                              child: Text(
                                'No manual Super Admin grants have been issued for this account.',
                                style: AppTypography.bodyMedium(isDark),
                              ),
                            ),
                          )
                        else
                          Card(
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < sub.grantHistory.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _GrantHistoryTile(grant: sub.grantHistory[i]),
                                ],
                              ],
                            ),
                          ),

                        // 5. Recent User Audit Logs
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          'Audit Trail',
                          style: AppTypography.labelLarge(isDark),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        if (user.recentAuditLogs.isEmpty)
                          Card(
                            child: Padding(
                              padding: AppSpacing.cardPadding,
                              child: Text(
                                'No Super Admin audit entries recorded for this account.',
                                style: AppTypography.bodyMedium(isDark),
                              ),
                            ),
                          )
                        else
                          Card(
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < user.recentAuditLogs.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _UserAuditTile(log: user.recentAuditLogs[i]),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
      ),
    );
  }
}

class _GrantHistoryTile extends StatelessWidget {
  final AdminSubscriptionGrantModel grant;

  const _GrantHistoryTile({required this.grant});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = grant.status == 'ACTIVE'
        ? AppColors.positive(isDark)
        : (grant.status == 'REVOKED'
            ? AppColors.negative(isDark)
            : AppColors.warningCol(isDark));
    final horizon = grant.isLifetime
        ? 'Lifetime'
        : formatAdminDateTime(grant.expiresAt);
    return ListTile(
      title: Row(
        children: [
          Expanded(
            child: Text(
              'Granted by ${grant.grantedByEmail}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
          AdminStatusPill(label: grant.status, color: color),
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          'Reason: ${grant.grantReason}\nStarts: ${formatAdminDateTime(grant.startsAt)}\nExpires: $horizon'
          '${grant.revokedAt != null ? '\nRevoked: ${formatAdminDateTime(grant.revokedAt)} (${grant.revokeReason ?? ""})' : ''}',
          style: AppTypography.bodySmall(isDark),
        ),
      ),
      isThreeLine: true,
    );
  }
}

class _UserAuditTile extends StatelessWidget {
  final AdminAuditLogModel log;

  const _UserAuditTile({required this.log});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ListTile(
      title: Text(
        formatAuditActionLabel(log.actionType),
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
      ),
      subtitle: Text(
        'By ${log.actingAdminEmail} • ${formatAdminDateTime(log.createdAt)}\nReason: ${log.reason}',
        style: AppTypography.bodySmall(isDark),
      ),
      isThreeLine: true,
    );
  }
}
