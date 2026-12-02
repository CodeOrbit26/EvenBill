import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/di/injection.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/group_invitation_model.dart';
import '../../core/models/group_model.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/dialogs/add_friend_dialog.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../friends/friend_details_screen.dart';
import 'create_group_bottom_sheet.dart';
import 'widgets/people_groups_widgets.dart';

class GroupsListScreen extends StatefulWidget {
  final Function(GroupModel) onGroupTap;
  final ValueChanged<FriendModel>? onFriendTap;
  final VoidCallback? onCreateGroup;
  final VoidCallback? onAddFriend;
  final String? defaultCurrency;
  final VoidCallback? onActivityTap;
  final bool isTabActive;

  const GroupsListScreen({
    super.key,
    required this.onGroupTap,
    this.onFriendTap,
    this.onCreateGroup,
    this.onAddFriend,
    this.defaultCurrency,
    this.onActivityTap,
    this.isTabActive = true,
  });

  @override
  State<GroupsListScreen> createState() => _GroupsListScreenState();
}

class _GroupsListScreenState extends State<GroupsListScreen> {
  static const Duration _loadTimeout = Duration(seconds: 32);

  bool _isLoading = true;
  bool _isFriendsLoading = false;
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
  Future<void>? _activeLoadFuture;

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
    Injection.dataCache.notificationsVersion.removeListener(
      _onCacheInvalidated,
    );
    super.dispose();
  }

  void _onCacheInvalidated() {
    if (!mounted || !widget.isTabActive) return;
    if (Injection.dataCache.isGroupsFresh() &&
        Injection.dataCache.isFriendsFresh() &&
        Injection.dataCache.isPendingInvitationsFresh()) {
      return;
    }
    _loadGroups(forceRefresh: true);
  }

  Future<void> _restoreFromCacheAndLoad() async {
    try {
      final cachedUser =
          Injection.dataCache.cachedProfile ??
          await Injection.authRepository.getCachedUser();
      _currentUserId = cachedUser?.id;
      Injection.dataCache.bindOwner(cachedUser?.id);
    } catch (_) {}

    final hasCachedGroups =
        Injection.dataCache.hasResolvedGroups &&
        Injection.dataCache.cachedGroups != null;
    final hasCachedFriends = Injection.dataCache.cachedFriends != null;

    if ((hasCachedGroups || hasCachedFriends) && mounted) {
      setState(() {
        if (hasCachedGroups) {
          _groups = Injection.dataCache.cachedGroups!;
        }
        if (hasCachedFriends) {
          _friends = _dedupeFriends(
            Injection.dataCache.cachedFriends,
            currentUserId: _currentUserId,
          );
        }
        _pendingInvitations =
            Injection.dataCache.cachedPendingInvitations ?? const [];
        _hasCachedContent = hasCachedGroups;
        _isFriendsLoading = !hasCachedFriends;
        _isLoading = !hasCachedGroups;
      });
    } else {
      Injection.dataCache.markGroupsLoading();
      if (mounted) {
        setState(() {
          _isFriendsLoading = true;
          _isLoading = true;
        });
      }
    }

    if (!Injection.dataCache.isGroupsFresh() ||
        !Injection.dataCache.isPendingInvitationsFresh() ||
        !Injection.dataCache.isFriendsFresh()) {
      await _loadGroups(forceRefresh: !_hasCachedContent);
    }
  }

  Future<void> _loadGroups({bool forceRefresh = false}) {
    final inFlight = _activeLoadFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _executeLoadGroups(forceRefresh: forceRefresh)
        .whenComplete(() {
          _activeLoadFuture = null;
        });
    _activeLoadFuture = future;
    return future;
  }

  Future<void> _executeLoadGroups({required bool forceRefresh}) async {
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
      if (Injection.dataCache.cachedFriends == null && _friends.isEmpty) {
        _isFriendsLoading = true;
      }
    });

    if (!hasData) {
      Injection.dataCache.markGroupsLoading();
    }

    try {
      final groupsFuture = forceRefresh
          ? Injection.groupRepository.listGroups().timeout(_loadTimeout)
          : Injection.dataCache
                .deduplicate(
                  'list_groups',
                  () => Injection.groupRepository.listGroups(),
                )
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
                .deduplicate(
                  'list_friends',
                  () => Injection.friendRepository.listFriends(),
                )
                .timeout(_loadTimeout)
                .catchError((_) => _friends);

      final results = await Future.wait([
        groupsFuture,
        pendingFuture,
        friendsFuture,
      ]);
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
          _isFriendsLoading = false;
          _isRefreshing = false;
          _errorMessage = null;
          _refreshErrorMessage = null;
        });
      }
    } on TimeoutException {
      _handleGroupsFailure(
        'Request timed out while loading groups. Tap Retry to try again.',
      );
    } catch (e) {
      _handleGroupsFailure(e.toString());
    }
  }

  Future<void> _acceptPendingInvitation(GroupInvitationModel inv) async {
    setState(() => _processingInvites.add(inv.id));
    try {
      await Injection.groupRepository
          .acceptInvitation(inv.id)
          .timeout(_loadTimeout);
      Injection.dataCache.invalidateAfterMutation();
      Injection.dataCache.invalidateNotifications();
      await _loadGroups(forceRefresh: true);
      if (mounted) {
        AppSnackbar.showSuccess(context, 'Joined ${inv.groupName ?? 'group'}!');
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
      await Injection.groupRepository
          .declineInvitation(inv.id)
          .timeout(_loadTimeout);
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
        _isFriendsLoading = false;
        _isRefreshing = false;
        _refreshErrorMessage = 'Could not refresh groups. Showing saved list.';
      });
    } else {
      setState(() {
        _errorMessage = message;
        _isLoading = false;
        _isFriendsLoading = false;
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
      defaultCurrency:
          widget.defaultCurrency ?? Injection.currencyPreference.current,
      onGroupCreated: (newGroup) {
        _loadGroups(forceRefresh: true);
        widget.onGroupTap(newGroup);
      },
    );
  }

  void _showAddFriendDialog(BuildContext screenContext) {
    if (widget.onAddFriend != null) {
      widget.onAddFriend!();
      return;
    }
    showAddFriendDialog(
      context: screenContext,
      onSubmit: (email) async {
        final added = await Injection.friendRepository
            .addFriend(email)
            .timeout(_loadTimeout);
        final updated = _dedupeFriends([
          added,
          ..._friends,
        ], currentUserId: _currentUserId);
        Injection.dataCache.setFriends(updated);
        Injection.dataCache.invalidateAfterMutation();
        if (mounted) {
          setState(() {
            _friends = updated;
            _isFriendsLoading = false;
          });
          AppSnackbar.showSuccess(context, 'Added ${added.name} to Friends!');
          await _loadGroups(forceRefresh: true);
        }
        return added;
      },
    );
  }

  void _showJoinGroupDialog(BuildContext screenContext) {
    showDialog<void>(
      context: screenContext,
      builder: (_) => _JoinGroupDialog(
        onSubmit: (code) async {
          final group = await Injection.groupRepository
              .joinGroupByCode(code)
              .timeout(_loadTimeout);
          Injection.dataCache.onGroupCreated(group);
          if (!mounted) return;
          AppSnackbar.showSuccess(
            context,
            'Successfully joined ${group.name}!',
          );
          await _loadGroups(forceRefresh: true);
          widget.onGroupTap(group);
        },
        onAlreadyMember: () {
          if (!mounted) return;
          AppSnackbar.showWarning(
            context,
            'You are already a member or this invite code was already claimed. Refreshing groups...',
          );
          _loadGroups(forceRefresh: true);
        },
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
    final scaffoldBg = isDark
        ? AppColors.darkBackground
        : AppColors.warmBackground;
    final headingColor = isDark
        ? AppColors.darkTextPrimary
        : AppColors.forestGreen;
    final accent = AppColors.accent(isDark);

    return Scaffold(
      backgroundColor: scaffoldBg,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        backgroundColor: scaffoldBg,
        surfaceTintColor: Colors.transparent,
        toolbarHeight: 64,
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'People & Groups',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.headlineSmall(isDark).copyWith(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: headingColor,
              ),
            ),
            Text(
              'Manage connections & shared expenses',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodySmall(isDark).copyWith(fontSize: 11.5),
            ),
          ],
        ),
        actions: [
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
              onPressed: widget.onActivityTap ?? () {},
            ),
          ),
          IconButton(
            icon: const Icon(Icons.person_add_outlined),
            tooltip: 'Add Friend',
            onPressed: () => _showAddFriendDialog(context),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadGroups(forceRefresh: true),
        color: accent,
        child: _buildBody(context, isDark),
      ),
    );
  }

  Widget _buildBody(BuildContext context, bool isDark) {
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
              title: 'Could Not Load People & Groups',
              message: _errorMessage!,
              onRetry: () => _loadGroups(forceRefresh: true),
            ),
          ),
        ],
      );
    }

    final activeGroups = _groups.where((g) => !g.isArchived).toList();
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final accent = AppColors.accent(isDark);

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 10, 16, bottomInset + 148),
      children: [
        if (_isRefreshing)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.xs),
            child: SyncingProgressStrip(label: 'Refreshing people & groups...'),
          ),
        if (_refreshErrorMessage != null && !_isRefreshing)
          InlineRefreshErrorBanner(
            message: _refreshErrorMessage!,
            onRetry: () => _loadGroups(forceRefresh: true),
          ),

        // Section 1: Compact Friends / Connections list
        FriendsConnectionsSection(
          friends: _friends,
          isLoading: _isFriendsLoading,
          showAll: _showAllFriends,
          onToggleShowAll: () =>
              setState(() => _showAllFriends = !_showAllFriends),
          onFriendTap: _openFriend,
          onAddFriend: () => _showAddFriendDialog(context),
        ),
        const SizedBox(height: AppSpacing.lg),

        if (_pendingInvitations.isNotEmpty) ...[
          PeopleGroupsSectionHeader(
            title: 'Pending Invitations',
            count: _pendingInvitations.length,
          ),
          const SizedBox(height: AppSpacing.xs),
          ..._pendingInvitations.map(
            (inv) => PendingInvitationCard(
              invitation: inv,
              busy: _processingInvites.contains(inv.id),
              onAccept: () => _acceptPendingInvitation(inv),
              onDecline: () => _declinePendingInvitation(inv),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],

        // Section 2: Your Groups with single clear New Group action beside heading
        PeopleGroupsSectionHeader(
          title: 'Your Groups',
          count: activeGroups.length,
          actionLabel: 'New Group',
          actionIcon: Icons.add_rounded,
          actionTooltip: 'Create Group',
          onActionPressed: () => _showCreateGroupModal(context),
        ),
        const SizedBox(height: AppSpacing.xs),

        if (activeGroups.isEmpty)
          PeopleGroupsSurfaceCard(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
            child: Column(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.16 : 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.group_work_outlined,
                    size: 26,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'No groups yet',
                  style: AppTypography.titleMedium(isDark)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  'Create a group to split expenses for a trip, shared home, or event.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium(isDark),
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: () => _showCreateGroupModal(context),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Create Group'),
                ),
              ],
            ),
          )
        else
          ...activeGroups.map(
            (grp) => CompactGroupCard(
              group: grp,
              onTap: () => widget.onGroupTap(grp),
              onCopyInviteCode: grp.inviteCode.isNotEmpty
                  ? _copyInviteCode
                  : null,
            ),
          ),

        const SizedBox(height: 4),
        InlineInviteCodeBar(onJoinTap: () => _showJoinGroupDialog(context)),
      ],
    );
  }
}

class _JoinGroupDialog extends StatefulWidget {
  final Future<void> Function(String code) onSubmit;
  final VoidCallback onAlreadyMember;

  const _JoinGroupDialog({
    required this.onSubmit,
    required this.onAlreadyMember,
  });

  @override
  State<_JoinGroupDialog> createState() => _JoinGroupDialogState();
}

class _JoinGroupDialogState extends State<_JoinGroupDialog> {
  late final TextEditingController _controller = TextEditingController();
  bool _isJoining = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _controller.text.trim();
    if (code.isEmpty) {
      AppSnackbar.showError(context, 'Please enter an invite code');
      return;
    }

    setState(() => _isJoining = true);
    try {
      await widget.onSubmit(code);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isJoining = false);
      if (e is ApiException && e.statusCode == 409) {
        Navigator.pop(context);
        widget.onAlreadyMember();
      } else {
        AppSnackbar.showError(context, 'Failed to join group: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.roundedXl),
      title: const Row(
        children: [
          Icon(Icons.vpn_key_outlined, size: 22),
          SizedBox(width: 8),
          Expanded(child: Text('Join with Invite Code')),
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
            controller: _controller,
            textCapitalization: TextCapitalization.characters,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              letterSpacing: 1.5,
              fontSize: 16,
            ),
            decoration: InputDecoration(
              hintText: 'e.g. APT404EB',
              prefixIcon: const Icon(Icons.qr_code_2_rounded),
              border: OutlineInputBorder(borderRadius: AppRadius.roundedMd),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isJoining ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isJoining ? null : _submit,
          child: _isJoining
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Join Group'),
        ),
      ],
    );
  }
}
