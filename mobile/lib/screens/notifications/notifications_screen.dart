import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/models/notification_model.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';

class NotificationsScreen extends StatefulWidget {
  final VoidCallback onBack;
  final Function(String groupId)? onOpenGroup;
  final Function(String expenseId, String? groupId)? onOpenExpense;
  final VoidCallback? onOpenActivity;

  const NotificationsScreen({
    super.key,
    required this.onBack,
    this.onOpenGroup,
    this.onOpenExpense,
    this.onOpenActivity,
  });

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  static const Duration _timeout = Duration(seconds: 18);
  static const int _pageSize = 30;

  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  bool _hasCachedContent = false;
  bool _unreadOnly = false;
  bool _pushConfigured = false;
  String _errorTitle = 'Unable to Load Notifications';
  String? _errorMessage;
  List<AppNotificationModel> _items = [];
  List<GroupInvitationModel> _pendingInvitations = [];
  final Set<String> _processingInvIds = <String>{};

  @override
  void initState() {
    super.initState();
    final cachedFeed = Injection.dataCache.cachedNotificationsFeed;
    final cachedInvites = Injection.dataCache.cachedPendingInvitations;
    if (cachedFeed != null) {
      _items = cachedFeed.items;
      _hasMore = cachedFeed.hasMore;
      _pushConfigured = cachedFeed.pushConfigured;
      _pendingInvitations = cachedInvites ?? const [];
      _hasCachedContent = true;
      _isLoading = false;
    }
    _loadData();
  }

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() {
      if (_hasCachedContent) {
        _isRefreshing = true;
      } else {
        _isLoading = true;
        _errorTitle = 'Unable to Load Notifications';
        _errorMessage = null;
      }
    });

    try {
      final useFreshInvites =
          Injection.dataCache.isPendingInvitationsFresh() &&
          Injection.dataCache.cachedPendingInvitations != null;
      final Future<List<GroupInvitationModel>> pendingFuture = useFreshInvites
          ? Future<List<GroupInvitationModel>>.value(
              Injection.dataCache.cachedPendingInvitations!,
            )
          : Injection.dataCache
                .deduplicate(
                  'pending_invitations',
                  () => Injection.groupRepository.listMyPendingInvitations(),
                )
                .timeout(_timeout)
                .catchError((_) => <GroupInvitationModel>[]);

      final results = await Future.wait([
        Injection.notificationRepository
            .listNotifications(
              unreadOnly: _unreadOnly,
              limit: _pageSize,
              offset: 0,
            )
            .timeout(_timeout),
        pendingFuture,
      ]);

      final feed = results[0] as NotificationFeedPage;
      final pending = results[1] as List<GroupInvitationModel>;

      if (!_unreadOnly) {
        Injection.dataCache.setNotificationsFeed(feed);
      } else {
        Injection.dataCache.setUnreadNotificationsCount(feed.unreadCount);
      }
      Injection.dataCache.setPendingInvitations(pending);

      if (mounted) {
        setState(() {
          _items = feed.items;
          _hasMore = feed.hasMore;
          _pushConfigured = feed.pushConfigured;
          _pendingInvitations = pending;
          _hasCachedContent = true;
          _isLoading = false;
          _isRefreshing = false;
          _errorTitle = 'Unable to Load Notifications';
          _errorMessage = null;
        });
      }
    } catch (e) {
      final (title, detail) = _classifyLoadError(e);
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
          if (!_hasCachedContent) {
            _errorTitle = title;
            _errorMessage = detail;
          }
        });
      }
    }
  }

  static (String title, String message) _classifyLoadError(Object error) {
    if (error is TimeoutException) {
      return (
        'Request Timed Out',
        'The server took too long to respond. Tap Try Again in a few seconds.',
      );
    }
    if (error is ApiException) {
      final status = error.statusCode;
      if (error.isAuthError || status == 401) {
        return (
          'Session Expired',
          'Your session expired or requires authentication (HTTP 401). Please sign in again.',
        );
      }
      if (error.isForbidden || status == 403) {
        return (
          'Access Denied',
          'You do not have permission to view notifications (HTTP 403).',
        );
      }
      if (error.isNotFound || status == 404) {
        final raw = error.message.trim();
        final lower = raw.toLowerCase();
        if (lower.contains('account does not exist') ||
            lower.contains('user profile') ||
            lower.contains('user account') ||
            lower.contains('profile not found')) {
          return (
            'Account Profile Not Found',
            'Your authenticated user profile was not found on the server (HTTP 404). Please complete account setup or sign in again.',
          );
        }
        if (lower == 'notification not found') {
          return ('Notification Not Found', raw);
        }
        final detail = (lower == 'not found' || lower.isEmpty)
            ? 'The server returned HTTP 404 (Not Found) for the notifications endpoint. Ensure the latest backend routes are deployed.'
            : raw;
        return ('Notifications Endpoint Unavailable', detail);
      }
      if (error.isServerError || (status != null && status >= 500)) {
        return (
          'Server Error',
          'EvenBill server encountered an internal error (HTTP ${status ?? 500}). Please try again shortly.',
        );
      }
      if (error.isTimeout) {
        return (
          'Request Timed Out',
          'The server took too long to respond. Tap Try Again in a few seconds.',
        );
      }
      if (error.isConnectionError) {
        return (
          'Connection Error',
          'Unable to reach the EvenBill server. Check your internet connection and try again.',
        );
      }
      return ('Unable to Load Notifications', error.message);
    }
    final text = error.toString();
    if (text.contains('SocketException') ||
        text.contains('Connection refused')) {
      return (
        'Connection Error',
        'Unable to reach the EvenBill server. Check your internet connection and try again.',
      );
    }
    return (
      'Unable to Load Notifications',
      text.replaceFirst(RegExp(r'^Exception:\s*'), ''),
    );
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);
    try {
      final feed = await Injection.notificationRepository
          .listNotifications(
            unreadOnly: _unreadOnly,
            limit: _pageSize,
            offset: _items.length,
          )
          .timeout(_timeout);
      if (mounted) {
        final seen = _items.map((n) => n.id).toSet();
        final next = [..._items, ...feed.items.where((n) => seen.add(n.id))];
        setState(() {
          _items = next;
          _hasMore = feed.hasMore;
          _isLoadingMore = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingMore = false);
        AppSnackbar.showError(
          context,
          'Could not load older notifications: $e',
        );
      }
    }
  }

  Future<void> _markAllRead() async {
    try {
      await Injection.notificationRepository.markAllAsRead().timeout(_timeout);
      Injection.dataCache.setUnreadNotificationsCount(0);
      Injection.dataCache.invalidateNotifications();
      await _loadData();
      if (mounted) {
        AppSnackbar.showSuccess(context, 'All notifications marked as read');
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Failed to mark all as read: $e');
      }
    }
  }

  Future<void> _onTapNotification(AppNotificationModel notif) async {
    if (!notif.isRead) {
      setState(() {
        _items = _items
            .map(
              (item) => item.id == notif.id
                  ? item.copyWith(isRead: true, readAt: DateTime.now())
                  : item,
            )
            .toList();
      });
      try {
        await Injection.notificationRepository
            .markAsRead(notif.id)
            .timeout(_timeout);
        final nextUnread = _items.where((n) => !n.isRead).length;
        Injection.dataCache.setUnreadNotificationsCount(nextUnread);
      } catch (_) {}
    }

    final gid = notif.groupId ?? notif.metadata['group_id']?.toString();
    final eid = notif.metadata['expense_id']?.toString();
    final isRemovedFromGroup =
        notif.notificationType == 'GROUP_MEMBER_REMOVED' ||
        (notif.notificationType == 'GROUP_MEMBERSHIP_CHANGED' &&
            notif.metadata['change']?.toString() == 'REMOVED');
    final matchingPendingInvite =
        notif.notificationType == 'GROUP_INVITATION_SENT'
        ? _pendingInvitations.where((inv) {
            if (notif.invitationId != null && notif.invitationId!.isNotEmpty) {
              return inv.id == notif.invitationId;
            }
            return gid != null && inv.groupId == gid;
          }).firstOrNull
        : null;

    if (matchingPendingInvite != null) {
      if (mounted) {
        _showNotificationDetailsSheet(
          notif,
          pendingInvite: matchingPendingInvite,
        );
      }
      return;
    }

    if (isRemovedFromGroup || notif.notificationType == 'EXPENSE_DELETED') {
      if (mounted) {
        _showNotificationDetailsSheet(notif);
      }
      return;
    }

    if (eid != null && eid.isNotEmpty && widget.onOpenExpense != null) {
      widget.onOpenExpense!(eid, gid);
      return;
    }
    if (gid != null && gid.isNotEmpty && widget.onOpenGroup != null) {
      widget.onOpenGroup!(gid);
      return;
    }
    if (mounted) {
      _showNotificationDetailsSheet(notif);
    }
  }

  void _showNotificationDetailsSheet(
    AppNotificationModel notif, {
    GroupInvitationModel? pendingInvite,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: accent.withValues(alpha: 0.14),
                  child: Icon(
                    _iconForType(notif.notificationType),
                    color: accent,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    notif.title,
                    style: AppTypography.titleMedium(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(notif.body, style: AppTypography.bodyMedium(isDark)),
            const SizedBox(height: 8),
            Text(
              notif.createdAt.toLocal().toString().substring(0, 16),
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            if (pendingInvite != null)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _declineInvitation(pendingInvite);
                      },
                      child: const Text('Decline'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _acceptInvitation(pendingInvite);
                      },
                      child: const Text('Accept & Join'),
                    ),
                  ),
                ],
              )
            else
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _acceptInvitation(GroupInvitationModel inv) async {
    setState(() => _processingInvIds.add(inv.id));
    try {
      await Injection.groupRepository
          .acceptInvitation(inv.id)
          .timeout(_timeout);
      Injection.dataCache.invalidateAfterMutation();
      Injection.dataCache.invalidateNotifications();
      if (mounted) {
        AppSnackbar.showSuccess(context, 'Joined ${inv.groupName ?? 'group'}!');
        await _loadData();
        if (widget.onOpenGroup != null) {
          widget.onOpenGroup!(inv.groupId);
        }
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Failed to accept invitation: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _processingInvIds.remove(inv.id));
      }
    }
  }

  Future<void> _declineInvitation(GroupInvitationModel inv) async {
    setState(() => _processingInvIds.add(inv.id));
    try {
      await Injection.groupRepository
          .declineInvitation(inv.id)
          .timeout(_timeout);
      Injection.dataCache.invalidateNotifications();
      if (mounted) {
        AppSnackbar.showInfo(context, 'Invitation declined');
        await _loadData();
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Failed to decline invitation: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _processingInvIds.remove(inv.id));
      }
    }
  }

  IconData _iconForType(String type) {
    switch (type) {
      case 'GROUP_MEMBER_ADDED':
      case 'GROUP_MEMBERSHIP_CHANGED':
        return Icons.group_add_rounded;
      case 'GROUP_MEMBER_REMOVED':
        return Icons.person_remove_outlined;
      case 'GROUP_UPDATED':
        return Icons.edit_note_rounded;
      case 'GROUP_INVITATION_SENT':
        return Icons.mail_outline_rounded;
      case 'GROUP_INVITATION_ACCEPTED':
        return Icons.how_to_reg_rounded;
      case 'EXPENSE_ADDED':
      case 'EXPENSE_UPDATED':
      case 'EXPENSE_DELETED':
        return Icons.receipt_long_rounded;
      case 'SETTLEMENT_RECORDED':
        return Icons.handshake_rounded;
      default:
        return Icons.notifications_none_rounded;
    }
  }

  String _sectionLabelFor(DateTime dt) {
    final local = dt.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(local.year, local.month, local.day);
    final diff = today.difference(date).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return 'Earlier';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasUnread = _items.any((n) => !n.isRead);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
        title: const Text('Notifications'),
        actions: [
          if (hasUnread)
            TextButton(
              onPressed: _markAllRead,
              child: const Text('Mark all read'),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        color: AppColors.accent(isDark),
        child: _buildBody(isDark),
      ),
    );
  }

  Widget _buildBody(bool isDark) {
    if (_isLoading && !_hasCachedContent) {
      return const GroupsListSkeleton(syncLabel: 'Loading notifications...');
    }

    if (_errorMessage != null && !_hasCachedContent) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            padding: const EdgeInsets.all(24.0),
            child: ErrorStateView(
              title: _errorTitle,
              message: _errorMessage!,
              onRetry: _loadData,
            ),
          ),
        ],
      );
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: AppSpacing.screenPadding,
      children: [
        if (_isRefreshing)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.xs),
            child: SyncingProgressStrip(label: 'Refreshing notifications...'),
          ),
        if (!_pushConfigured)
          Container(
            margin: const EdgeInsets.only(bottom: AppSpacing.sm),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : AppColors.lightCardSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: AppColors.accent(isDark),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'In-app notifications are active. Push notifications require server push configuration.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        if (_pendingInvitations.isNotEmpty) ...[
          Text(
            'Pending Group Invitations (${_pendingInvitations.length})',
            style: AppTypography.labelLarge(isDark)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          ..._pendingInvitations.map((inv) {
            final busy = _processingInvIds.contains(inv.id);
            return Card(
              margin: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: AppColors.accentSubtle(isDark),
                          child: Icon(
                            Icons.group_add_rounded,
                            color: AppColors.accent(isDark),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                inv.groupName ?? 'Group Invitation',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                'Invited by ${inv.inviterName ?? 'Group Admin'}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _declineInvitation(inv),
                          child: const Text('Decline'),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: busy ? null : () => _acceptInvitation(inv),
                          child: busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text('Accept'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: AppSpacing.md),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Notification History',
              style: AppTypography.labelLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            ChoiceChip(
              label: Text(_unreadOnly ? 'Unread Only' : 'All'),
              selected: _unreadOnly,
              onSelected: (selected) {
                setState(() => _unreadOnly = selected);
                _loadData();
              },
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        if (_items.isEmpty)
          EmptyStateView(
            icon: Icons.notifications_none_rounded,
            title: _unreadOnly ? 'No Unread Notifications' : 'All Caught Up',
            description: 'Expenses, settlements, group updates, and invitations will appear here.',
          )
        else ...[
          ...() {
            final widgets = <Widget>[];
            String? currentSection;
            final accent = AppColors.accent(isDark);
            for (final notif in _items) {
              final section = _sectionLabelFor(notif.createdAt);
              if (section != currentSection) {
                currentSection = section;
                widgets.add(
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 6),
                    child: Text(
                      section,
                      style: AppTypography.labelLarge(isDark).copyWith(
                        fontSize: 12,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : AppColors.lightTextSecondary,
                      ),
                    ),
                  ),
                );
              }
              final isRemovedOrDeleted =
                  notif.notificationType == 'GROUP_MEMBER_REMOVED' ||
                  (notif.notificationType == 'GROUP_MEMBERSHIP_CHANGED' &&
                      notif.metadata['change']?.toString() == 'REMOVED') ||
                  notif.notificationType == 'EXPENSE_DELETED';
              final canOpen =
                  !isRemovedOrDeleted &&
                  (notif.groupId != null ||
                      notif.invitationId != null ||
                      notif.metadata['expense_id']?.toString().isNotEmpty ==
                          true);
              widgets.add(
                Card(
                  margin: const EdgeInsets.only(bottom: AppSpacing.xs),
                  color: notif.isRead
                      ? null
                      : accent.withValues(alpha: isDark ? 0.1 : 0.05),
                  child: ListTile(
                    onTap: () => _onTapNotification(notif),
                    leading: CircleAvatar(
                      backgroundColor: accent.withValues(alpha: 0.14),
                      child: Icon(
                        _iconForType(notif.notificationType),
                        color: accent,
                        size: 20,
                      ),
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            notif.title,
                            style: TextStyle(
                              fontWeight: notif.isRead
                                  ? FontWeight.w600
                                  : FontWeight.w800,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        if (!notif.isRead)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(left: 6),
                            decoration: BoxDecoration(
                              color: accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 2),
                        Text(notif.body, style: const TextStyle(fontSize: 12)),
                        const SizedBox(height: 4),
                        Text(
                          notif.createdAt.toLocal().toString().substring(0, 16),
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.grey,
                          ),
                        ),
                      ],
                    ),
                    trailing: Icon(
                      canOpen
                          ? Icons.chevron_right_rounded
                          : Icons.info_outline_rounded,
                      size: 18,
                    ),
                  ),
                ),
              );
            }
            return widgets;
          }(),
          if (_hasMore)
            Padding(
              padding: const EdgeInsets.only(
                top: AppSpacing.sm,
                bottom: AppSpacing.md,
              ),
              child: OutlinedButton.icon(
                onPressed: _isLoadingMore ? null : _loadMore,
                icon: _isLoadingMore
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more_rounded),
                label: Text(
                  _isLoadingMore ? 'Loading...' : 'Load Older Notifications',
                ),
              ),
            ),
        ],
      ],
    );
  }
}
