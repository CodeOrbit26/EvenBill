import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/admin_models.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import 'admin_ui_helpers.dart';
import 'admin_user_subscription_screen.dart';

class AdminUsersScreen extends StatefulWidget {
  final String initialFilter;
  final String title;
  final VoidCallback? onEntitlementsMutated;

  const AdminUsersScreen({
    super.key,
    this.initialFilter = 'ALL',
    this.title = 'User Management',
    this.onEntitlementsMutated,
  });

  @override
  State<AdminUsersScreen> createState() => _AdminUsersScreenState();
}

class _AdminUsersScreenState extends State<AdminUsersScreen> {
  static const int _pageSize = 25;
  static const List<Map<String, String>> _filters = [
    {'key': 'ALL', 'label': 'All'},
    {'key': 'PRO', 'label': 'Pro'},
    {'key': 'FREE', 'label': 'Free'},
    {'key': 'ADMIN_GRANT', 'label': 'Manual Grant'},
    {'key': 'PAID', 'label': 'Paid Billing'},
    {'key': 'REVOKED', 'label': 'Revoked'},
    {'key': 'EXPIRED', 'label': 'Expired'},
  ];

  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;

  late String _selectedFilter = widget.initialFilter;
  List<AdminUserSummaryModel> _users = const [];
  int _total = 0;
  bool _hasMore = false;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _error;
  bool _anyMutation = false;

  @override
  void initState() {
    super.initState();
    _loadUsers(reset: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      _loadUsers(reset: true);
    });
  }

  Future<void> _loadUsers({required bool reset}) async {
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
      final offset = reset ? 0 : _users.length;
      final page = await Injection.adminRepository.listUsers(
        search: _searchCtrl.text,
        plan: _selectedFilter,
        limit: _pageSize,
        offset: offset,
      );
      if (!mounted) return;
      setState(() {
        _users = reset ? page.items : [..._users, ...page.items];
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
        _error = 'Unable to load users: $e';
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  Future<void> _openUserSubscription(AdminUserSummaryModel user) async {
    final mutated = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AdminUserSubscriptionScreen(
          userId: user.id,
          initialSummary: user,
          onEntitlementsMutated: widget.onEntitlementsMutated,
        ),
      ),
    );
    if (mutated == true) {
      _anyMutation = true;
      widget.onEntitlementsMutated?.call();
      _loadUsers(reset: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_anyMutation);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          leading: BackButton(
            onPressed: () => Navigator.of(context).pop(_anyMutation),
          ),
          actions: [
            IconButton(
              tooltip: 'Refresh list',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _isLoading ? null : () => _loadUsers(reset: true),
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                controller: _searchCtrl,
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _loadUsers(reset: true),
                decoration: InputDecoration(
                  hintText: 'Search email, full name, or user ID',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _searchCtrl.clear();
                            _loadUsers(reset: true);
                          },
                        )
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: AppRadius.roundedMd,
                  ),
                ),
              ),
            ),
            SizedBox(
              height: 44,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                scrollDirection: Axis.horizontal,
                itemCount: _filters.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final filter = _filters[index];
                  final selected = _selectedFilter == filter['key'];
                  return FilterChip(
                    label: Text(filter['label']!),
                    selected: selected,
                    onSelected: (_) {
                      setState(() => _selectedFilter = filter['key']!);
                      _loadUsers(reset: true);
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
                    'Showing ${_users.length} of $_total users',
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
                  : _error != null && _users.isEmpty
                      ? ErrorStateView(
                          title: 'Unable to Load Users',
                          message: _error!,
                          onRetry: () => _loadUsers(reset: true),
                        )
                      : _users.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'No matching user accounts found.',
                                  style: AppTypography.bodyMedium(isDark),
                                ),
                              ),
                            )
                          : RefreshIndicator(
                              onRefresh: () => _loadUsers(reset: true),
                              child: ListView.separated(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  8,
                                  16,
                                  24,
                                ),
                                itemCount: _users.length + (_hasMore ? 1 : 0),
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (context, index) {
                                  if (index >= _users.length) {
                                    return Center(
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 12,
                                        ),
                                        child: OutlinedButton(
                                          onPressed: _isLoadingMore
                                              ? null
                                              : () => _loadUsers(reset: false),
                                          child: _isLoadingMore
                                              ? const SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  ),
                                                )
                                              : const Text('Load More Users'),
                                        ),
                                      ),
                                    );
                                  }

                                  final u = _users[index];
                                  final expLabel = u.isLifetime
                                      ? 'Lifetime'
                                      : (u.expiresAt != null
                                          ? 'Exp ${formatAdminDateTime(u.expiresAt, includeTime: false)}'
                                          : 'No expiry');
                                  return Card(
                                    margin: EdgeInsets.zero,
                                    child: ListTile(
                                      leading: UserAvatar(
                                        name: u.fullName,
                                        size: 40,
                                      ),
                                      title: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              u.fullName,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          AdminPlanPill(
                                            isPro: u.isPro,
                                            status: u.subscriptionStatus,
                                          ),
                                        ],
                                      ),
                                      subtitle: Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          '${u.email}\n${formatEntitlementSourceLabel(u.entitlementSource)} • $expLabel',
                                          style: AppTypography.bodySmall(isDark),
                                        ),
                                      ),
                                      isThreeLine: true,
                                      trailing: const Icon(
                                        Icons.chevron_right_rounded,
                                      ),
                                      onTap: () => _openUserSubscription(u),
                                    ),
                                  );
                                },
                              ),
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
