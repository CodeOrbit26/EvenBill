import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/di/injection.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/models/notification_model.dart';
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
  final VoidCallback? onOpenActivity;

  const NotificationsScreen({
    super.key,
    required this.onBack,
    this.onOpenGroup,
    this.onOpenActivity,
  });

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  static const Duration _timeout = Duration(seconds: 18);

  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _hasCachedContent = false;
  bool _unreadOnly = false;
  bool _pushConfigured = false;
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
        _errorMessage = null;
      }
    });

    try {
      final results = await Future.wait([
        Injection.notificationRepository
            .listNotifications(unreadOnly: _unreadOnly, limit: 40)
            .timeout(_timeout),
        Injection.groupRepository
            .listMyPendingInvitations()
            .timeout(_timeout)
            .catchError((_) => <GroupInvitationModel>[]),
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
          _pushConfigured = feed.pushConfigured;
          _pendingInvitations = pending;
          _hasCachedContent = true;
          _isLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
          if (!_hasCachedContent) {
            _errorMessage = e.toString();
          }
        });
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
            .map((item) => item.id == notif.id
                ? item.copyWith(isRead: true, readAt: DateTime.now())
                : item)
            .toList();
      });
      try {
        await Injection.notificationRepository.markAsRead(notif.id).timeout(_timeout);
        final nextUnread = _items.where((n) => !n.isRead).length;
        Injection.dataCache.setUnreadNotificationsCount(nextUnread);
      } catch (_) {}
    }

    final gid = notif.groupId ?? notif.metadata['group_id']?.toString();
    if (gid != null && gid.isNotEmpty && widget.onOpenGroup != null) {
      widget.onOpenGroup!(gid);
    }
  }

  Future<void> _acceptInvitation(GroupInvitationModel inv) async {
    setState(() => _processingInvIds.add(inv.id));
    try {
      await Injection.groupRepository.acceptInvitation(inv.id).timeout(_timeout);
      Injection.dataCache.invalidateAfterMutation();
      Injection.dataCache.invalidateNotifications();
      if (mounted) {
        AppSnackbar.showSuccess(
          context,
          'Joined ${inv.groupName ?? 'group'}!',
        );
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
      await Injection.groupRepository.declineInvitation(inv.id).timeout(_timeout);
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
        return Icons.group_add_rounded;
      case 'GROUP_INVITATION_SENT':
        return Icons.mail_outline_rounded;
      case 'GROUP_INVITATION_ACCEPTED':
        return Icons.how_to_reg_rounded;
      default:
        return Icons.notifications_none_rounded;
    }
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
          if (widget.onOpenActivity != null)
            IconButton(
              icon: const Icon(Icons.history_rounded),
              tooltip: 'Activity',
              onPressed: widget.onOpenActivity,
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
        child: _buildBody(isDark),
      ),
    );
  }

  Widget _buildBody(bool isDark) {
    if (_isLoading && !_hasCachedContent) {
      return const GroupsListSkeleton();
    }

    if (_errorMessage != null && !_hasCachedContent) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            padding: const EdgeInsets.all(24.0),
            child: ErrorStateView(
              title: 'Unable to Load Notifications',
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
                  color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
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
            style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700),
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
                          backgroundColor: (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                              .withValues(alpha: 0.14),
                          child: Icon(
                            Icons.group_add_rounded,
                            color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                inv.groupName ?? 'Group Invitation',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                              ),
                              Text(
                                'Invited by ${inv.inviterName ?? 'Group Admin'}',
                                style: const TextStyle(fontSize: 12, color: Colors.grey),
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
                          onPressed: busy ? null : () => _declineInvitation(inv),
                          child: const Text('Decline'),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: busy ? null : () => _acceptInvitation(inv),
                          child: busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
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
              style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700),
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
            description: 'Group membership additions and invitation updates will appear here.',
          )
        else
          ..._items.map((notif) {
            final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
            return Card(
              margin: const EdgeInsets.only(bottom: AppSpacing.xs),
              color: notif.isRead
                  ? null
                  : accent.withValues(alpha: isDark ? 0.1 : 0.05),
              child: ListTile(
                onTap: () => _onTapNotification(notif),
                leading: CircleAvatar(
                  backgroundColor: accent.withValues(alpha: 0.14),
                  child: Icon(_iconForType(notif.notificationType), color: accent, size: 20),
                ),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        notif.title,
                        style: TextStyle(
                          fontWeight: notif.isRead ? FontWeight.w600 : FontWeight.w800,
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
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
                trailing: (notif.groupId != null || notif.invitationId != null)
                    ? const Icon(Icons.chevron_right_rounded, size: 18)
                    : null,
              ),
            );
          }),
      ],
    );
  }
}
