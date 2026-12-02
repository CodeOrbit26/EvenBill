import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/admin_models.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import 'admin_audit_logs_screen.dart';
import 'admin_plan_config_screen.dart';
import 'admin_ui_helpers.dart';
import 'admin_user_subscription_screen.dart';
import 'admin_users_screen.dart';

class SuperAdminDashboardScreen extends StatefulWidget {
  final VoidCallback? onEntitlementsMutated;

  const SuperAdminDashboardScreen({super.key, this.onEntitlementsMutated});

  @override
  State<SuperAdminDashboardScreen> createState() =>
      _SuperAdminDashboardScreenState();
}

class _SuperAdminDashboardScreenState extends State<SuperAdminDashboardScreen> {
  AdminOverviewModel? _overview;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadOverview();
  }

  Future<void> _loadOverview() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final overview = await Injection.adminRepository.getOverview();
      if (!mounted) return;
      setState(() {
        _overview = overview;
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
        _error = 'Unable to load Super Admin overview: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _openUsers({String initialFilter = 'ALL', String? title}) async {
    final mutated = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AdminUsersScreen(
          initialFilter: initialFilter,
          title: title ?? 'User Management',
          onEntitlementsMutated: widget.onEntitlementsMutated,
        ),
      ),
    );
    if (mutated == true) {
      widget.onEntitlementsMutated?.call();
      _loadOverview();
    }
  }

  Future<void> _openUserDetail(String userId) async {
    final mutated = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AdminUserSubscriptionScreen(
          userId: userId,
          onEntitlementsMutated: widget.onEntitlementsMutated,
        ),
      ),
    );
    if (mutated == true) {
      widget.onEntitlementsMutated?.call();
      _loadOverview();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final overview = _overview;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Super Admin Panel'),
        actions: [
          IconButton(
            tooltip: 'Refresh overview',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _isLoading ? null : _loadOverview,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && overview == null
              ? ErrorStateView(
                  title: 'Super Admin Access Unavailable',
                  message: _error!,
                  onRetry: _loadOverview,
                )
              : RefreshIndicator(
                  onRefresh: _loadOverview,
                  child: ListView(
                    padding: AppSpacing.screenPadding,
                    children: [
                      // Verified Admin Banner
                      Card(
                        child: Padding(
                          padding: AppSpacing.cardPadding,
                          child: Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: AppColors.accentSubtle(isDark),
                                  borderRadius: BorderRadius.circular(AppRadius.md),
                                ),
                                child: Icon(
                                  Icons.admin_panel_settings_rounded,
                                  color: AppColors.accent(isDark),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Server-Verified Super Admin',
                                      style: AppTypography.titleSmall(isDark),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Authoritative entitlement controls & immutable audit ledger',
                                      style: AppTypography.bodySmall(isDark),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),

                      // Metrics Grid
                      if (overview != null) ...[
                        Text(
                          'Live System Metrics',
                          style: AppTypography.labelLarge(isDark),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        GridView.count(
                          crossAxisCount: 2,
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: 1.38,
                          children: [
                            AdminKpiTile(
                              label: 'Total Users',
                              value: '${overview.totalUsers}',
                              icon: Icons.people_outline_rounded,
                              onTap: () => _openUsers(initialFilter: 'ALL'),
                            ),
                            AdminKpiTile(
                              label: 'Active Pro Users',
                              value: '${overview.activeProUsers}',
                              icon: Icons.workspace_premium_rounded,
                              accentColor: AppColors.positive(isDark),
                              onTap: () => _openUsers(initialFilter: 'PRO'),
                            ),
                            AdminKpiTile(
                              label: 'Free Tier Users',
                              value: '${overview.freeUsers}',
                              icon: Icons.person_outline_rounded,
                              accentColor: AppColors.textSecondaryCol(isDark),
                              onTap: () => _openUsers(initialFilter: 'FREE'),
                            ),
                            AdminKpiTile(
                              label: 'Expired Subscriptions',
                              value: '${overview.expiredSubscriptions}',
                              icon: Icons.event_busy_rounded,
                              accentColor: AppColors.warningCol(isDark),
                              onTap: () => _openUsers(
                                initialFilter: 'EXPIRED',
                                title: 'Expired Subscriptions',
                              ),
                            ),
                            AdminKpiTile(
                              label: 'Manual Pro Grants',
                              value: '${overview.manualProGrants}',
                              icon: Icons.verified_user_outlined,
                              accentColor: AppColors.accent(isDark),
                              onTap: () => _openUsers(
                                initialFilter: 'ADMIN_GRANT',
                                title: 'Manual Pro Grants',
                              ),
                            ),
                            AdminKpiTile(
                              label: 'Paid Subscriptions',
                              value: '${overview.paidProUsers}',
                              icon: Icons.credit_card_rounded,
                              accentColor: AppColors.infoCol(isDark),
                              onTap: () => _openUsers(initialFilter: 'PAID'),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],

                      // Console Actions
                      Text(
                        'Administration Tools',
                        style: AppTypography.labelLarge(isDark),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Card(
                        child: Column(
                          children: [
                            ListTile(
                              leading: const Icon(Icons.manage_accounts_rounded),
                              title: const Text(
                                'User Management',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Search by email, name or user ID & inspect plans',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => _openUsers(initialFilter: 'ALL'),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.workspace_premium_outlined),
                              title: const Text(
                                'Subscription Management',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Review Pro users & manage manual grants',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => _openUsers(
                                initialFilter: 'PRO',
                                title: 'Subscription Management',
                              ),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.tune_rounded),
                              title: const Text(
                                'Subscription Configuration',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Configure Free/Pro caps, features & durations',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () async {
                                await Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => AdminPlanConfigScreen(
                                      onConfigUpdated: () {
                                        widget.onEntitlementsMutated?.call();
                                        _loadOverview();
                                      },
                                    ),
                                  ),
                                );
                              },
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.receipt_long_outlined),
                              title: const Text(
                                'Admin Audit Logs',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Audit ledger of every grant, revocation & config change',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const AdminAuditLogsScreen(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),

                      // Recently Created Accounts
                      if (overview != null) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Recently Created Accounts',
                              style: AppTypography.labelLarge(isDark),
                            ),
                            TextButton(
                              onPressed: () => _openUsers(initialFilter: 'ALL'),
                              child: const Text('All Users'),
                            ),
                          ],
                        ),
                        if (overview.recentCreatedUsers.isEmpty)
                          Card(
                            child: Padding(
                              padding: AppSpacing.cardPadding,
                              child: Text(
                                'No registered user accounts yet.',
                                style: AppTypography.bodyMedium(isDark),
                              ),
                            ),
                          )
                        else
                          Card(
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < overview.recentCreatedUsers.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _RecentUserTile(
                                    user: overview.recentCreatedUsers[i],
                                    onTap: () => _openUserDetail(
                                      overview.recentCreatedUsers[i].id,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: AppSpacing.md),

                        // Recently Upgraded Pro Users
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Recently Upgraded Pro Users',
                              style: AppTypography.labelLarge(isDark),
                            ),
                            TextButton(
                              onPressed: () => _openUsers(initialFilter: 'PRO'),
                              child: const Text('See All'),
                            ),
                          ],
                        ),
                        if (overview.recentUpgradedUsers.isEmpty)
                          Card(
                            child: Padding(
                              padding: AppSpacing.cardPadding,
                              child: Text(
                                'No active Pro accounts found yet.',
                                style: AppTypography.bodyMedium(isDark),
                              ),
                            ),
                          )
                        else
                          Card(
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < overview.recentUpgradedUsers.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _RecentUserTile(
                                    user: overview.recentUpgradedUsers[i],
                                    onTap: () => _openUserDetail(
                                      overview.recentUpgradedUsers[i].id,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: AppSpacing.md),

                        // Recent Subscription Changes / Admin Actions
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Recent Subscription Changes',
                              style: AppTypography.labelLarge(isDark),
                            ),
                            TextButton(
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const AdminAuditLogsScreen(),
                                ),
                              ),
                              child: const Text('Full Log'),
                            ),
                          ],
                        ),
                        if (overview.recentAuditLogs.isEmpty)
                          Card(
                            child: Padding(
                              padding: AppSpacing.cardPadding,
                              child: Text(
                                'No manual subscription actions recorded yet.',
                                style: AppTypography.bodyMedium(isDark),
                              ),
                            ),
                          )
                        else
                          Card(
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < overview.recentAuditLogs.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _RecentAuditTile(
                                    log: overview.recentAuditLogs[i],
                                  ),
                                ],
                              ],
                            ),
                          ),
                      ],
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
    );
  }
}

class _RecentUserTile extends StatelessWidget {
  final AdminUserSummaryModel user;
  final VoidCallback onTap;

  const _RecentUserTile({required this.user, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final expText = user.isLifetime
        ? 'Lifetime'
        : (user.expiresAt != null
            ? formatAdminDateTime(user.expiresAt, includeTime: false)
            : 'Active');
    return ListTile(
      leading: UserAvatar(name: user.fullName, size: 38),
      title: Text(
        user.fullName,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        '${user.email}\n${formatEntitlementSourceLabel(user.entitlementSource)} • $expText',
        style: AppTypography.bodySmall(isDark),
      ),
      isThreeLine: true,
      trailing: AdminPlanPill(
        isPro: user.isPro,
        status: user.subscriptionStatus,
      ),
      onTap: onTap,
    );
  }
}

class _RecentAuditTile extends StatelessWidget {
  final AdminAuditLogModel log;

  const _RecentAuditTile({required this.log});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRevoke = log.actionType.toUpperCase() == 'PRO_REVOKED';
    return ListTile(
      leading: Icon(
        isRevoke ? Icons.remove_circle_outline : Icons.verified_outlined,
        color: isRevoke ? AppColors.negative(isDark) : AppColors.positive(isDark),
      ),
      title: Text(
        '${formatAuditActionLabel(log.actionType)} • ${log.targetEmailSnapshot}',
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
      ),
      subtitle: Text(
        '${log.reason}\n${formatAdminDateTime(log.createdAt)}',
        style: AppTypography.bodySmall(isDark),
      ),
      isThreeLine: true,
    );
  }
}
