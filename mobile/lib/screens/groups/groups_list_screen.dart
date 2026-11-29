import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/group_avatar.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/financial/debt_indicator_badge.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/di/injection.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/models/group_model.dart';
import '../../core/network/api_client.dart';
import '../friends/friend_details_screen.dart';
import 'create_group_bottom_sheet.dart';

class GroupsListScreen extends StatefulWidget {
  final Function(GroupModel) onGroupTap;
  final ValueChanged<FriendModel>? onFriendTap;
  final VoidCallback? onCreateGroup;
  final String? defaultCurrency;
  final VoidCallback? onActivityTap;
  final bool isTabActive;

  const GroupsListScreen({
    super.key,
    required this.onGroupTap,
    this.onFriendTap,
    this.onCreateGroup,
    this.defaultCurrency,
    this.onActivityTap,
    this.isTabActive = true,
  });

  @override
  State<GroupsListScreen> createState() => _GroupsListScreenState();
}

class _GroupsListScreenState extends State<GroupsListScreen> {
  static const Duration _loadTimeout = Duration(seconds: 22);

  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _hasCachedContent = false;
  String? _errorMessage;
  String? _refreshErrorMessage;
  List<GroupModel> _groups = [];
  List<GroupInvitationModel> _pendingInvitations = [];
  List<FriendModel> _friends = [];
  String? _currentUserId;
  bool _showAllFriends = false;
  final Set<String> _processingInvites = <String>{};

  List<FriendModel> _dedupeFriends(
    List<FriendModel>? source, {
    String? currentUserId,
  }) {
    if (source == null || source.isEmpty) return const <FriendModel>[];
    final seenIds = <String>{};
    final result = <FriendModel>[];
    for (final f in source) {
      if (f.id.isEmpty) continue;
      if (currentUserId != null && f.id == currentUserId) continue;
      if (seenIds.add(f.id)) {
        result.add(f);
      }
    }
    return result;
  }

  void _openFriend(FriendModel friend) {
    if (widget.onFriendTap != null) {
      widget.onFriendTap!(friend);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (navCtx) => FriendDetailsScreen(
          friend: friend,
          availableGroups: _groups,
          onGroupTap: (grp) {
            Navigator.of(navCtx).pop();
            widget.onGroupTap(grp);
          },
          onSettleUp: () => Navigator.of(navCtx).pop(),
          onExpenseTap: (_) {},
          onBack: () => Navigator.of(navCtx).pop(),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _isLoading = widget.isTabActive;
    Injection.dataCache.overviewVersion.addListener(_onCacheInvalidated);
    Injection.dataCache.notificationsVersion.addListener(_onCacheInvalidated);
    if (widget.isTabActive) {
      _restoreFromCacheAndLoad();
    }
  }

  @override
  void didUpdateWidget(covariant GroupsListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isTabActive && !oldWidget.isTabActive) {
      _restoreFromCacheAndLoad();
    }
  }

  @override
  void dispose() {
    Injection.dataCache.overviewVersion.removeListener(_onCacheInvalidated);
    Injection.dataCache.notificationsVersion.removeListener(_onCacheInvalidated);
    super.dispose();
  }

  void _onCacheInvalidated() {
    if (mounted && widget.isTabActive) {
      _loadGroups(forceRefresh: true);
    }
  }

  Future<void> _restoreFromCacheAndLoad() async {
    try {
      final cachedUser = Injection.dataCache.cachedProfile ??
          await Injection.authRepository.getCachedUser();
      _currentUserId = cachedUser?.id;
      Injection.dataCache.bindOwner(cachedUser?.id);
    } catch (_) {}

    if (Injection.dataCache.hasResolvedGroups &&
        Injection.dataCache.cachedGroups != null &&
        mounted) {
      setState(() {
        _groups = Injection.dataCache.cachedGroups!;
        _pendingInvitations = Injection.dataCache.cachedPendingInvitations ?? const [];
        _friends = _dedupeFriends(
          Injection.dataCache.cachedFriends,
          currentUserId: _currentUserId,
        );
        _hasCachedContent = true;
        _isLoading = false;
      });
    } else {
      Injection.dataCache.markGroupsLoading();
    }

    if (!Injection.dataCache.isGroupsFresh() ||
        !Injection.dataCache.isPendingInvitationsFresh() ||
        !Injection.dataCache.isFriendsFresh()) {
      await _loadGroups(forceRefresh: !_hasCachedContent);
    }
  }

  Future<void> _loadGroups({bool forceRefresh = false}) async {
    if (!mounted) return;
    final hasData = _hasCachedContent;

    setState(() {
      if (hasData) {
        _isRefreshing = true;
        _refreshErrorMessage = null;
      } else {
        _isLoading = true;
        _errorMessage = null;
      }
    });

    if (!hasData) {
      Injection.dataCache.markGroupsLoading();
    }

    try {
      final groupsFuture = forceRefresh
          ? Injection.groupRepository.listGroups().timeout(_loadTimeout)
          : Injection.dataCache
              .deduplicate('list_groups', () => Injection.groupRepository.listGroups())
              .timeout(_loadTimeout);
      final pendingFuture = Injection.dataCache
          .deduplicate(
            'pending_invitations',
            () => Injection.groupRepository.listMyPendingInvitations(),
          )
          .timeout(_loadTimeout)
          .catchError((_) => <GroupInvitationModel>[]);
      final friendsFuture = forceRefresh
          ? Injection.friendRepository
              .listFriends()
              .timeout(_loadTimeout)
              .catchError((_) => _friends)
          : Injection.dataCache
              .deduplicate('list_friends', () => Injection.friendRepository.listFriends())
              .timeout(_loadTimeout)
              .catchError((_) => _friends);

      final results = await Future.wait([groupsFuture, pendingFuture, friendsFuture]);
      final groups = results[0] as List<GroupModel>;
      final pending = results[1] as List<GroupInvitationModel>;
      final friends = _dedupeFriends(
        results[2] as List<FriendModel>,
        currentUserId: _currentUserId,
      );
      Injection.dataCache.setGroups(groups);
      Injection.dataCache.setPendingInvitations(pending);
      Injection.dataCache.setFriends(friends);
      if (mounted) {
        setState(() {
          _groups = groups;
          _pendingInvitations = pending;
          _friends = friends;
          _hasCachedContent = true;
          _isLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
          _refreshErrorMessage = null;
        });
      }
    } on TimeoutException {
      _handleGroupsFailure('Request timed out while loading groups. Tap Retry to try again.');
    } catch (e) {
      _handleGroupsFailure(e.toString());
    }
  }

  Future<void> _acceptPendingInvitation(GroupInvitationModel inv) async {
    setState(() => _processingInvites.add(inv.id));
    try {
      await Injection.groupRepository.acceptInvitation(inv.id).timeout(_loadTimeout);
      Injection.dataCache.invalidateAfterMutation();
      Injection.dataCache.invalidateNotifications();
      await _loadGroups(forceRefresh: true);
      if (mounted) {
        AppSnackbar.showSuccess(
          context,
          'Joined ${inv.groupName ?? 'group'}!',
        );
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Could not accept invitation: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _processingInvites.remove(inv.id));
      }
    }
  }

  Future<void> _declinePendingInvitation(GroupInvitationModel inv) async {
    setState(() => _processingInvites.add(inv.id));
    try {
      await Injection.groupRepository.declineInvitation(inv.id).timeout(_loadTimeout);
      Injection.dataCache.invalidateNotifications();
      await _loadGroups(forceRefresh: true);
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Could not decline invitation: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _processingInvites.remove(inv.id));
      }
    }
  }

  void _handleGroupsFailure(String message) {
    Injection.dataCache.markGroupsError();
    if (!mounted) return;
    if (_hasCachedContent) {
      setState(() {
        _isLoading = false;
        _isRefreshing = false;
        _refreshErrorMessage = 'Could not refresh groups. Showing saved list.';
      });
    } else {
      setState(() {
        _errorMessage = message;
        _isLoading = false;
        _isRefreshing = false;
      });
    }
  }

  void _showCreateGroupModal(BuildContext context) {
    if (widget.onCreateGroup != null) {
      widget.onCreateGroup!();
      return;
    }
    showCreateGroupModal(
      context: context,
      defaultCurrency: widget.defaultCurrency ?? Injection.currencyPreference.current,
      onGroupCreated: (newGroup) {
        _loadGroups(forceRefresh: true);
        widget.onGroupTap(newGroup);
      },
    );
  }

  void _showJoinGroupDialog(BuildContext context) {
    final controller = TextEditingController();
    bool isJoining = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Row(
            children: [
              Icon(Icons.vpn_key_rounded, size: 22),
              SizedBox(width: 8),
              Text('Join with Invite Code'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Enter the 8-character invite code shared by the group creator.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: controller,
                textCapitalization: TextCapitalization.characters,
                style: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1.5, fontSize: 16),
                decoration: InputDecoration(
                  hintText: 'e.g. APT404EB',
                  prefixIcon: const Icon(Icons.qr_code_2_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: isJoining
                  ? null
                  : () async {
                      final code = controller.text.trim();
                      if (code.isEmpty) {
                        AppSnackbar.showError(ctx, 'Please enter an invite code');
                        return;
                      }

                      setDialogState(() => isJoining = true);
                      try {
                        final group = await Injection.groupRepository
                            .joinGroupByCode(code)
                            .timeout(_loadTimeout);
                        Injection.dataCache.onGroupCreated(group);
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          AppSnackbar.showSuccess(context, 'Successfully joined ${group.name}!');
                          _loadGroups(forceRefresh: true);
                          widget.onGroupTap(group);
                        }
                      } catch (e) {
                        setDialogState(() => isJoining = false);
                        if (e is ApiException && e.statusCode == 409) {
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            AppSnackbar.showWarning(
                              context,
                              'You are already a member or this invite code was already claimed. Refreshing groups...',
                            );
                            _loadGroups(forceRefresh: true);
                          }
                        } else {
                          if (ctx.mounted) {
                            AppSnackbar.showError(ctx, 'Failed to join group: $e');
                          }
                        }
                      }
                    },
              child: isJoining
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Join Group'),
            ),
          ],
        ),
      ),
    );
  }

  void _copyInviteCode(String code) {
    Clipboard.setData(ClipboardData(text: code));
    HapticFeedback.lightImpact();
    AppSnackbar.showSuccess(context, 'Invite code $code copied to clipboard!');
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Groups'),
        actions: [
          if (widget.onActivityTap != null)
            ValueListenableBuilder<int>(
              valueListenable: Injection.dataCache.unreadNotificationsNotifier,
              builder: (_, unread, _) => IconButton(
                icon: Badge(
                  isLabelVisible: unread > 0,
                  label: Text(
                    unread > 99 ? '99+' : '$unread',
                    style: const TextStyle(fontSize: 10),
                  ),
                  child: const Icon(Icons.notifications_outlined),
                ),
                tooltip: 'Notifications',
                onPressed: widget.onActivityTap,
              ),
            ),
          IconButton(
            icon: const Icon(Icons.group_add_outlined),
            tooltip: 'Create Group',
            onPressed: () => _showCreateGroupModal(context),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadGroups(forceRefresh: true),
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
              title: 'Could Not Load Groups',
              message: _errorMessage!,
              onRetry: () => _loadGroups(forceRefresh: true),
            ),
          ),
        ],
      );
    }

    final activeGroups = _groups.where((g) => !g.isArchived).toList();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: AppSpacing.screenPadding,
      children: [
        if (_isRefreshing)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.xs),
            child: SyncingProgressStrip(label: 'Refreshing groups...'),
          ),
        if (_refreshErrorMessage != null && !_isRefreshing)
          InlineRefreshErrorBanner(
            message: _refreshErrorMessage!,
            onRetry: () => _loadGroups(forceRefresh: true),
          ),

        if (_pendingInvitations.isNotEmpty) ...[
          Text(
            'Pending Invitations (${_pendingInvitations.length})',
            style: AppTypography.labelLarge(isDark).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          ..._pendingInvitations.map((inv) {
            final busy = _processingInvites.contains(inv.id);
            return Card(
              margin: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.mail_outline_rounded,
                          color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                        ),
                        const SizedBox(width: 8),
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
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: busy ? null : () => _declinePendingInvitation(inv),
                          child: const Text('Decline'),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: busy ? null : () => _acceptPendingInvitation(inv),
                          child: busy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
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
          const SizedBox(height: AppSpacing.sm),
        ],

        // Frosted Info banner for invite code
        Container(
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkCard : AppColors.lightCardSubtle,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.qr_code_2_rounded,
                    color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                    size: 24,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm + 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Have an invite code?',
                        style: AppTypography.titleMedium(isDark).copyWith(fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Join an existing group with friends',
                        style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 12),
                      ),
                    ],
                  ),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    side: BorderSide(
                      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                    ),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => _showJoinGroupDialog(context),
                  child: Text(
                    'Join',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),

        _buildFriendsSection(isDark),
        const SizedBox(height: AppSpacing.md),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Active Groups (${activeGroups.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.labelLarge(isDark),
              ),
            ),
            TextButton.icon(
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('New Group', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              onPressed: () => _showCreateGroupModal(context),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),

        if (activeGroups.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 24.0),
            child: EmptyStateView(
              icon: Icons.group_work_outlined,
              title: 'No Groups Yet',
              description:
                  'Create a group before adding shared expenses for a trip, shared apartment, or event.',
              buttonLabel: 'Create Group',
              onButtonPressed: () => _showCreateGroupModal(context),
            ),
          )
        else ...[
          ...activeGroups.map(
            (grp) => Container(
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => widget.onGroupTap(grp),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            GroupAvatar.fromGroup(grp, size: 48),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    grp.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.titleMedium(isDark).copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.1),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          grp.type,
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '• ${grp.memberCount} ${grp.memberCount == 1 ? "member" : "members"}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 11),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            DebtIndicatorBadge(
                              netAmount: grp.netBalance,
                              currency: grp.currency,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        const Divider(height: 1),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            InkWell(
                              onTap: () => _copyInviteCode(grp.inviteCode),
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: isDark ? AppColors.darkCardSubtle : Colors.grey.shade100,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.copy_rounded,
                                      size: 13,
                                      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      'Code: ${grp.inviteCode}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.5,
                                        color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Row(
                              children: [
                                Text(
                                  'Base: ${grp.currency}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 16,
                                  color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _showCreateGroupModal(context),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkCard.withOpacity(0.6) : Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isDark
                        ? AppColors.mintAccent.withOpacity(0.35)
                        : AppColors.forestGreen.withOpacity(0.25),
                    width: 1.5,
                  ),
                  boxShadow: [
                    if (!isDark)
                      BoxShadow(
                        color: Colors.black.withOpacity(0.03),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: (isDark ? AppColors.mintAccent : AppColors.forestGreen).withOpacity(0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.group_add_rounded,
                        size: 18,
                        color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Start a new group',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 144),
        ],
      ],
    );
  }

  Widget _buildFriendsSection(bool isDark) {
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Friends (${_friends.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.labelLarge(isDark),
              ),
            ),
            if (_friends.isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => setState(() => _showAllFriends = !_showAllFriends),
                child: Text(
                  _showAllFriends ? 'Compact' : 'List View',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        if (_friends.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.people_outline_rounded, size: 19, color: accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'People who share active groups with you will appear here.',
                    style: AppTypography.bodySmall(isDark),
                  ),
                ),
              ],
            ),
          )
        else if (_showAllFriends)
          Container(
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
              ),
            ),
            child: Column(
              children: [
                for (int i = 0; i < _friends.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 66,
                      color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                    ),
                  _buildFriendRow(_friends[i], isDark),
                ],
              ],
            ),
          )
        else
          SizedBox(
            height: 132,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _friends.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) => _buildFriendCard(
                _friends[index],
                isDark,
                accent,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildFriendCard(FriendModel friend, bool isDark, Color accent) {
    final sharedCount = friend.sharedGroupsCount > 0
        ? friend.sharedGroupsCount
        : friend.sharedGroups.length;
    final groupPreview = friend.sharedGroups.take(2).map((g) => g.name).join(', ');
    final overflowCount =
        friend.sharedGroups.length > 2 ? friend.sharedGroups.length - 2 : 0;
    final sharedLabel = sharedCount > 0
        ? '$sharedCount shared ${sharedCount == 1 ? 'group' : 'groups'}'
            '${groupPreview.isNotEmpty ? ' • $groupPreview' : ''}'
            '${overflowCount > 0 ? ' +$overflowCount' : ''}'
        : 'Shared connection';

    return Material(
      color: isDark ? AppColors.darkCard : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('friend_row_${friend.id}'),
        onTap: () => _openFriend(friend),
        child: Container(
          width: 188,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  UserAvatar(
                    name: friend.name,
                    imageUrl: friend.avatarUrl,
                    size: 34,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          friend.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.titleSmall(isDark).copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                        if (friend.safeEmail.isNotEmpty)
                          Text(
                            friend.safeEmail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.bodySmall(isDark).copyWith(
                              fontSize: 10.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                sharedLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (!friend.isSettled)
                    Flexible(
                      child: DebtIndicatorBadge(
                        netAmount: friend.netBalance,
                        currency: friend.currency,
                      ),
                    )
                  else
                    Text(
                      'Settled',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                      ),
                    ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFriendRow(FriendModel friend, bool isDark) {
    final sharedCount = friend.sharedGroupsCount > 0
        ? friend.sharedGroupsCount
        : friend.sharedGroups.length;
    final groupPreview = friend.sharedGroups.take(2).map((g) => g.name).join(', ');
    final overflowCount =
        friend.sharedGroups.length > 2 ? friend.sharedGroups.length - 2 : 0;
    final sharedLabel = sharedCount > 0
        ? '$sharedCount shared ${sharedCount == 1 ? 'group' : 'groups'}'
            '${groupPreview.isNotEmpty ? ' • $groupPreview' : ''}'
            '${overflowCount > 0 ? ' +$overflowCount' : ''}'
        : 'Shared connection';

    return InkWell(
      key: Key('friend_list_row_${friend.id}'),
      borderRadius: BorderRadius.circular(16),
      onTap: () => _openFriend(friend),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            UserAvatar(
              name: friend.name,
              imageUrl: friend.avatarUrl,
              size: 40,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    friend.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.titleSmall(isDark).copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (friend.safeEmail.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      friend.safeEmail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall(isDark).copyWith(fontSize: 11),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    sharedLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                    ),
                  ),
                ],
              ),
            ),
            if (!friend.isSettled) ...[
              const SizedBox(width: 8),
              DebtIndicatorBadge(
                netAmount: friend.netBalance,
                currency: friend.currency,
              ),
            ],
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
            ),
          ],
        ),
      ),
    );
  }
}
