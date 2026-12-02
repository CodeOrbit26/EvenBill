import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/dialogs/add_friend_dialog.dart';
import '../../core/widgets/financial/debt_indicator_badge.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/di/injection.dart';
import '../../core/models/friend_model.dart';

class FriendsListScreen extends StatefulWidget {
  final Function(FriendModel) onFriendTap;
  final VoidCallback? onAddFriend;
  final VoidCallback? onActivityTap;
  final int unreadNotifications;
  final bool isTabActive;

  const FriendsListScreen({
    super.key,
    required this.onFriendTap,
    this.onAddFriend,
    this.onActivityTap,
    this.unreadNotifications = 0,
    this.isTabActive = true,
  });

  @override
  State<FriendsListScreen> createState() => _FriendsListScreenState();
}

class _FriendsListScreenState extends State<FriendsListScreen> {
  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _hasCachedContent = false;
  String? _errorMessage;
  List<FriendModel> _friends = [];
  List<FriendRequestModel> _friendRequests = [];
  final Set<String> _processingRequestIds = <String>{};

  @override
  void initState() {
    super.initState();
    Injection.dataCache.overviewVersion.addListener(_onCacheInvalidated);
    final cached = Injection.dataCache.cachedFriends;
    if (cached != null) {
      _friends = cached;
      _hasCachedContent = true;
      _isLoading = false;
      if (!Injection.dataCache.isFriendsFresh()) {
        _loadFriends(forceRefresh: false);
      }
    } else {
      _loadFriends();
    }
  }

  @override
  void didUpdateWidget(covariant FriendsListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isTabActive && !oldWidget.isTabActive) {
      _loadFriends(forceRefresh: !Injection.dataCache.isFriendsFresh());
    }
  }

  @override
  void dispose() {
    Injection.dataCache.overviewVersion.removeListener(_onCacheInvalidated);
    super.dispose();
  }

  void _onCacheInvalidated() {
    if (mounted) {
      _loadFriends(forceRefresh: true);
    }
  }

  Future<void> _loadFriends({bool forceRefresh = true}) async {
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
        forceRefresh
            ? Injection.friendRepository.listFriends().timeout(
                const Duration(seconds: 22),
              )
            : Injection.dataCache.deduplicate(
                'friends:list',
                () => Injection.friendRepository.listFriends().timeout(
                  const Duration(seconds: 22),
                ),
              ),
        Injection.friendRepository
            .listFriendRequests()
            .timeout(const Duration(seconds: 18))
            .catchError((_) => <FriendRequestModel>[]),
      ]);
      final friends = results[0] as List<FriendModel>;
      final requests = results[1] as List<FriendRequestModel>;
      Injection.dataCache.setFriends(friends);
      if (mounted) {
        setState(() {
          _friends = friends;
          _friendRequests = requests;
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

  Future<void> _acceptRequest(FriendRequestModel req) async {
    if (_processingRequestIds.contains(req.friendshipId)) return;
    setState(() => _processingRequestIds.add(req.friendshipId));
    try {
      await Injection.friendRepository.acceptFriendRequest(req.friendshipId);
      Injection.dataCache.invalidateNotifications();
      if (!mounted) return;
      AppSnackbar.showSuccess(context, '${req.name} added to your friends');
      await _loadFriends(forceRefresh: true);
    } catch (e) {
      if (!mounted) return;
      AppSnackbar.showError(context, e.toString());
    } finally {
      if (mounted) {
        setState(() => _processingRequestIds.remove(req.friendshipId));
      }
    }
  }

  Future<void> _declineRequest(FriendRequestModel req) async {
    if (_processingRequestIds.contains(req.friendshipId)) return;
    setState(() => _processingRequestIds.add(req.friendshipId));
    try {
      await Injection.friendRepository.declineFriendRequest(req.friendshipId);
      if (!mounted) return;
      AppSnackbar.showInfo(
        context,
        req.isIncoming ? 'Friend request declined' : 'Friend request cancelled',
      );
      await _loadFriends(forceRefresh: true);
    } catch (e) {
      if (!mounted) return;
      AppSnackbar.showError(context, e.toString());
    } finally {
      if (mounted) {
        setState(() => _processingRequestIds.remove(req.friendshipId));
      }
    }
  }

  void _showAddFriendDialog(BuildContext dialogParentContext) {
    showAddFriendDialog(
      context: dialogParentContext,
      onSubmit: (email) async {
        final friend = await Injection.friendRepository
            .addFriend(email)
            .timeout(const Duration(seconds: 25));
        final isPending =
            friend.friendshipStatus.toUpperCase().trim() == 'PENDING';
        if (mounted) {
          AppSnackbar.showSuccess(
            context,
            isPending
                ? 'Friend request sent to ${friend.name}'
                : 'Friend ${friend.name} added!',
          );
          _loadFriends(forceRefresh: true);
        }
        return friend;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Friends'),
        actions: [
          if (widget.onActivityTap != null)
            IconButton(
              tooltip: 'Notifications',
              onPressed: widget.onActivityTap,
              icon: Badge.count(
                count: widget.unreadNotifications,
                isLabelVisible: widget.unreadNotifications > 0,
                child: const Icon(Icons.notifications_outlined),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.person_add_outlined),
            tooltip: 'Add Friend',
            onPressed: () => _showAddFriendDialog(context),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadFriends,
        color: AppColors.accent(isDark),
        child: _buildBody(isDark),
      ),
    );
  }

  Widget _buildBody(bool isDark) {
    if (_isLoading && !_hasCachedContent) {
      return ShimmerScope(
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: AppSpacing.screenPadding,
          children: const [
            SyncingProgressStrip(label: 'Loading friends...'),
            SizedBox(height: AppSpacing.sm),
            LoadingSkeleton(
              width: double.infinity,
              height: 70,
              borderRadius: AppRadius.roundedMd,
            ),
            SizedBox(height: AppSpacing.md),
            LoadingSkeleton(
              width: double.infinity,
              height: 60,
              borderRadius: AppRadius.roundedMd,
            ),
            SizedBox(height: AppSpacing.sm),
            LoadingSkeleton(
              width: double.infinity,
              height: 60,
              borderRadius: AppRadius.roundedMd,
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null && !_hasCachedContent) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: ErrorStateView(
            title: 'Could Not Load Friends',
            message: _errorMessage!,
            onRetry: _loadFriends,
          ),
        ),
      );
    }

    double totalOwedToMe = 0.0;
    double totalIOwe = 0.0;
    String currency = Injection.currencyPreference.current;
    for (final f in _friends) {
      currency = f.currency;
      if (f.netBalance > 0) {
        totalOwedToMe += f.netBalance;
      } else if (f.netBalance < 0) {
        totalIOwe += f.netBalance.abs();
      }
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        120,
      ),
      children: [
        if (_isRefreshing)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.xs),
            child: SyncingProgressStrip(label: 'Refreshing friends...'),
          ),
        if (_friendRequests.isNotEmpty) ...[
          Text(
            'Friend Requests (${_friendRequests.length})',
            style: AppTypography.labelLarge(isDark)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          ..._friendRequests.map((req) {
            final busy = _processingRequestIds.contains(req.friendshipId);
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    UserAvatar(
                      name: req.name,
                      imageUrl: req.avatarUrl,
                      size: 42,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            req.name,
                            style: AppTypography.titleMedium(isDark).copyWith(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                            ),
                          ),
                          if (req.email.isNotEmpty)
                            Text(
                              req.email,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.bodySmall(isDark),
                            ),
                        ],
                      ),
                    ),
                    if (req.isIncoming) ...[
                      TextButton(
                        onPressed: busy ? null : () => _declineRequest(req),
                        child: const Text('Decline'),
                      ),
                      const SizedBox(width: 4),
                      FilledButton(
                        onPressed: busy ? null : () => _acceptRequest(req),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.accent(isDark),
                          foregroundColor: AppColors.onAccent(isDark),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(busy ? '...' : 'Accept'),
                      ),
                    ] else ...[
                      TextButton(
                        onPressed: busy ? null : () => _declineRequest(req),
                        child: Text(busy ? '...' : 'Cancel'),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: AppSpacing.sm),
        ],
        // Top 1-on-1 Balance Summary Card
        if (_friends.isNotEmpty) ...[
          Container(
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
              ),
              boxShadow: [
                if (!isDark)
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 10,
                    offset: const Offset(0, 2),
                  ),
              ],
            ),
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.arrow_downward_rounded,
                            size: 14,
                            color: isDark
                                ? AppColors.positiveGreenDark
                                : AppColors.positiveGreen,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'Friends owe you',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.lightTextMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      AmountDisplay(
                        amount: totalOwedToMe,
                        currency: currency,
                        overrideColor: isDark
                            ? AppColors.positiveGreenDark
                            : AppColors.positiveGreen,
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 1,
                  height: 38,
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.arrow_upward_rounded,
                            size: 14,
                            color: isDark
                                ? AppColors.negativeRedDark
                                : AppColors.negativeRed,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'You owe friends',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.lightTextMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      AmountDisplay(
                        amount: totalIOwe,
                        currency: currency,
                        overrideColor: isDark
                            ? AppColors.negativeRedDark
                            : AppColors.negativeRed,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],

        Row(
          children: [
            Expanded(
              child: Text(
                'All Friends (${_friends.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.labelLarge(isDark),
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              icon: const Icon(Icons.person_add_alt_1, size: 16),
              style: TextButton.styleFrom(
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
              label: const Text(
                'Add Friend',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              onPressed: () => _showAddFriendDialog(context),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),

        if (_friends.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 36.0),
            child: EmptyStateView(
              icon: Icons.people_outline_rounded,
              title: 'No Friends Added Yet',
              description: 'Add friends by email to split non-group expenses and track 1-on-1 debts.',
              buttonLabel: 'Add a Friend',
              onButtonPressed: () => _showAddFriendDialog(context),
            ),
          )
        else
          ..._friends.map(
            (fr) => Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
                boxShadow: [
                  if (!isDark)
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => widget.onFriendTap(fr),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        UserAvatar(name: fr.name, size: 46),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                fr.name,
                                style: AppTypography.titleMedium(isDark)
                                    .copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15,
                                    ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                fr.safeEmail.isNotEmpty
                                    ? fr.safeEmail
                                    : (fr.sharedGroupsCount > 0
                                          ? '${fr.sharedGroupsCount} shared group${fr.sharedGroupsCount == 1 ? '' : 's'}'
                                          : 'Connected friend'),
                                style: AppTypography.bodyMedium(isDark)
                                    .copyWith(
                                      fontSize: 12,
                                      color: isDark
                                          ? AppColors.darkTextMuted
                                          : AppColors.lightTextMuted,
                                    ),
                              ),
                            ],
                          ),
                        ),
                        DebtIndicatorBadge(
                          netAmount: fr.netBalance,
                          currency: fr.currency,
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: isDark
                              ? AppColors.darkTextMuted
                              : AppColors.lightTextMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
