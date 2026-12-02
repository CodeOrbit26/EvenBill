import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/admin_models.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import 'admin_ui_helpers.dart';

class AdminAuditLogsScreen extends StatefulWidget {
  final String? targetUserId;

  const AdminAuditLogsScreen({super.key, this.targetUserId});

  @override
  State<AdminAuditLogsScreen> createState() => _AdminAuditLogsScreenState();
}

class _AdminAuditLogsScreenState extends State<AdminAuditLogsScreen> {
  static const int _pageSize = 25;
  static const List<Map<String, String>> _actions = [
    {'key': 'ALL', 'label': 'All Actions'},
    {'key': 'PRO_GRANTED', 'label': 'Granted'},
    {'key': 'PRO_EXTENDED', 'label': 'Extended'},
    {'key': 'SUBSCRIPTION_EXPIRATION_CHANGED', 'label': 'Expiry Updated'},
    {'key': 'PRO_REVOKED', 'label': 'Revoked'},
    {'key': 'PLAN_CONFIG_UPDATED', 'label': 'Plan Config'},
  ];

  String _selectedAction = 'ALL';
  List<AdminAuditLogModel> _logs = const [];
  int _total = 0;
  bool _hasMore = false;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadLogs(reset: true);
  }

  Future<void> _loadLogs({required bool reset}) async {
    if (reset) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    } else {
      if (_isLoadingMore || !_hasMore) return;
      setState(() => _isLoadingMore = true);
    }

    try {
      final offset = reset ? 0 : _logs.length;
      final page = await Injection.adminRepository.listAuditLogs(
        targetUserId: widget.targetUserId,
        actionType: _selectedAction,
        limit: _pageSize,
        offset: offset,
      );
      if (!mounted) return;
      setState(() {
        _logs = reset ? page.items : [..._logs, ...page.items];
        _total = page.total;
        _hasMore = page.hasMore;
        _isLoading = false;
        _isLoadingMore = false;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _isLoading = false;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load admin audit logs: $e';
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin Audit Logs'),
        actions: [
          IconButton(
            tooltip: 'Refresh log',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _isLoading ? null : () => _loadLogs(reset: true),
          ),
        ],
      ),
      body: Column(
        children: [
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: _actions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                final item = _actions[idx];
                return FilterChip(
                  label: Text(item['label']!),
                  selected: _selectedAction == item['key'],
                  onSelected: (_) {
                    setState(() => _selectedAction = item['key']!);
                    _loadLogs(reset: true);
                  },
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Text(
                  'Showing ${_logs.length} of $_total audit entries',
                  style: AppTypography.bodySmall(isDark).copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null && _logs.isEmpty
                    ? ErrorStateView(
                        title: 'Unable to Load Audit History',
                        message: _error!,
                        onRetry: () => _loadLogs(reset: true),
                      )
                    : _logs.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                'No Super Admin activity entries found.',
                                style: AppTypography.bodyMedium(isDark),
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: () => _loadLogs(reset: true),
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                8,
                                16,
                                24,
                              ),
                              itemCount: _logs.length + (_hasMore ? 1 : 0),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, idx) {
                                if (idx >= _logs.length) {
                                  return Center(
                                    child: OutlinedButton(
                                      onPressed: _isLoadingMore
                                          ? null
                                          : () => _loadLogs(reset: false),
                                      child: _isLoadingMore
                                          ? const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Text('Load More Entries'),
                                    ),
                                  );
                                }
                                final log = _logs[idx];
                                final isRevoke =
                                    log.actionType.toUpperCase() == 'PRO_REVOKED';
                                final prevPlan =
                                    log.previousState?['plan']?.toString() ?? '—';
                                final nextPlan =
                                    log.newState?['plan']?.toString() ?? '—';
                                return Card(
                                  margin: EdgeInsets.zero,
                                  child: Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            AdminStatusPill(
                                              label: formatAuditActionLabel(
                                                log.actionType,
                                              ),
                                              color: isRevoke
                                                  ? AppColors.negative(isDark)
                                                  : AppColors.positive(isDark),
                                            ),
                                            const Spacer(),
                                            Text(
                                              formatAdminDateTime(log.createdAt),
                                              style:
                                                  AppTypography.labelSmall(isDark),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Target: ${log.targetEmailSnapshot}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 14,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Admin: ${log.actingAdminEmail} • Transition: $prevPlan → $nextPlan',
                                          style: AppTypography.bodySmall(isDark),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          'Reason: ${log.reason}',
                                          style: AppTypography.bodyMedium(isDark)
                                              .copyWith(
                                            color: AppColors.textPrimaryCol(
                                              isDark,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}
