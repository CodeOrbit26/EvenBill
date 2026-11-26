import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/activity_model.dart';
import '../models/entitlement_model.dart';
import '../models/friend_model.dart';
import '../models/group_invitation_model.dart';
import '../models/group_model.dart';
import '../models/notification_model.dart';
import '../models/user_model.dart';

/// Lifecycle states for loading group availability without confusing loading/errors with 0 groups.
enum GroupLoadStatus {
  loading,
  loadedEmpty,
  loadedHasGroups,
  error,
}

class OverviewCacheSnapshot {
  final ActivitySummaryModel summary;
  final List<ActivityItemModel> activities;
  final List<GroupModel> groups;
  final DateTime fetchedAt;
  final String currency;

  const OverviewCacheSnapshot({
    required this.summary,
    required this.activities,
    required this.groups,
    required this.fetchedAt,
    required this.currency,
  });
}

/// Shared user-scoped cache and in-flight request deduplicator for mobile UI tabs.
class AppDataCache {
  static const Duration defaultStaleDuration = Duration(seconds: 4);

  String? _ownerKey;

  OverviewCacheSnapshot? _overview;
  List<GroupModel>? _groups;
  bool _groupsResolved = false;
  bool _groupsHasError = false;
  DateTime? _groupsFetchedAt;

  UserModel? _profile;
  EntitlementModel? _entitlement;
  DateTime? _profileFetchedAt;

  List<FriendModel>? _friends;
  DateTime? _friendsFetchedAt;

  List<GroupInvitationModel>? _pendingInvitations;
  DateTime? _pendingInvitationsFetchedAt;

  NotificationPreferenceModel? _notificationPreferences;
  DateTime? _notificationPreferencesFetchedAt;
  NotificationFeedPage? _notificationsFeed;

  final ValueNotifier<GroupLoadStatus> groupStatusNotifier =
      ValueNotifier<GroupLoadStatus>(GroupLoadStatus.loading);
  final ValueNotifier<int> overviewVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> unreadNotificationsNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> notificationsVersion = ValueNotifier<int>(0);

  final Map<String, Future<dynamic>> _inFlight = <String, Future<dynamic>>{};

  /// Ensures cache state is strictly isolated to the active user session.
  void bindOwner(String? userId) {
    final normalized = (userId == null || userId.trim().isEmpty)
        ? '__anonymous__'
        : userId.trim();
    if (_ownerKey != null && _ownerKey != normalized) {
      clear();
    }
    _ownerKey = normalized;
  }

  OverviewCacheSnapshot? get overviewSnapshot => _overview;
  List<GroupModel>? get cachedGroups => _groups;
  bool get hasResolvedGroups => _groupsResolved;
  bool get hasGroupsError => _groupsHasError;
  UserModel? get cachedProfile => _profile;
  EntitlementModel? get cachedEntitlement => _entitlement;
  DateTime? get profileFetchedAt => _profileFetchedAt;
  List<FriendModel>? get cachedFriends => _friends;
  List<GroupInvitationModel>? get cachedPendingInvitations => _pendingInvitations;
  NotificationPreferenceModel? get cachedNotificationPreferences => _notificationPreferences;
  NotificationFeedPage? get cachedNotificationsFeed => _notificationsFeed;
  int get unreadNotificationsCount => unreadNotificationsNotifier.value;

  List<GroupModel> get activeGroups =>
      (_groups ?? const <GroupModel>[]).where((g) => !g.isArchived).toList();

  bool get hasValidActiveGroup =>
      _groupsResolved && !_groupsHasError && activeGroups.isNotEmpty;

  GroupLoadStatus get groupLoadStatus => groupStatusNotifier.value;

  bool isOverviewFresh({String? currency}) {
    final ov = _overview;
    if (ov == null) return false;
    if (currency != null &&
        currency.trim().isNotEmpty &&
        ov.currency.toUpperCase() != currency.trim().toUpperCase()) {
      return false;
    }
    return DateTime.now().difference(ov.fetchedAt) <= defaultStaleDuration;
  }

  bool isGroupsFresh() {
    if (!_groupsResolved || _groupsFetchedAt == null) return false;
    return DateTime.now().difference(_groupsFetchedAt!) <= defaultStaleDuration;
  }

  bool isProfileFresh() {
    if (_profile == null || _profileFetchedAt == null) return false;
    return DateTime.now().difference(_profileFetchedAt!) <= defaultStaleDuration;
  }

  bool isFriendsFresh() {
    if (_friends == null || _friendsFetchedAt == null) return false;
    return DateTime.now().difference(_friendsFetchedAt!) <= defaultStaleDuration;
  }

  bool isPendingInvitationsFresh() {
    if (_pendingInvitations == null || _pendingInvitationsFetchedAt == null) return false;
    return DateTime.now().difference(_pendingInvitationsFetchedAt!) <= defaultStaleDuration;
  }

  bool isNotificationPreferencesFresh() {
    if (_notificationPreferences == null || _notificationPreferencesFetchedAt == null) return false;
    return DateTime.now().difference(_notificationPreferencesFetchedAt!) <= const Duration(seconds: 30);
  }

  void setFriends(List<FriendModel> friends) {
    _friends = List.unmodifiable(friends);
    _friendsFetchedAt = DateTime.now();
  }

  void setPendingInvitations(List<GroupInvitationModel> invitations) {
    _pendingInvitations = List.unmodifiable(invitations);
    _pendingInvitationsFetchedAt = DateTime.now();
  }

  void setNotificationPreferences(NotificationPreferenceModel prefs) {
    _notificationPreferences = prefs;
    _notificationPreferencesFetchedAt = DateTime.now();
  }

  void setNotificationsFeed(NotificationFeedPage page) {
    _notificationsFeed = page;
    setUnreadNotificationsCount(page.unreadCount);
  }

  void setUnreadNotificationsCount(int count) {
    final safe = count < 0 ? 0 : count;
    if (unreadNotificationsNotifier.value != safe) {
      unreadNotificationsNotifier.value = safe;
    }
  }

  /// Coalesces identical concurrent network futures under [key].
  Future<T> deduplicate<T>(String key, Future<T> Function() loader) {
    final existing = _inFlight[key];
    if (existing != null) {
      return existing as Future<T>;
    }
    final future = loader().whenComplete(() {
      if (identical(_inFlight[key], null) == false) {
        _inFlight.remove(key);
      }
    });
    _inFlight[key] = future;
    return future;
  }

  void setOverviewSnapshot({
    required ActivitySummaryModel summary,
    required List<ActivityItemModel> activities,
    required List<GroupModel> groups,
    required String currency,
  }) {
    _overview = OverviewCacheSnapshot(
      summary: summary,
      activities: List.unmodifiable(activities),
      groups: List.unmodifiable(groups),
      fetchedAt: DateTime.now(),
      currency: currency.toUpperCase(),
    );
    setGroups(groups);
  }

  void setGroups(List<GroupModel> groups) {
    _groups = List.unmodifiable(groups);
    _groupsResolved = true;
    _groupsHasError = false;
    _groupsFetchedAt = DateTime.now();
    _syncGroupStatus();
  }

  void markGroupsLoading() {
    if (!_groupsResolved) {
      _groupsHasError = false;
      groupStatusNotifier.value = GroupLoadStatus.loading;
    }
  }

  void markGroupsError() {
    if (!_groupsResolved || activeGroups.isEmpty) {
      _groupsHasError = true;
      groupStatusNotifier.value = GroupLoadStatus.error;
    }
  }

  void onGroupCreated(GroupModel group) {
    final updated = <GroupModel>[...(_groups ?? const <GroupModel>[])];
    if (!updated.any((g) => g.id == group.id)) {
      updated.add(group);
    }
    setGroups(updated);
    if (_overview != null) {
      final ov = _overview!;
      _overview = OverviewCacheSnapshot(
        summary: ActivitySummaryModel(
          totalNetBalance: ov.summary.totalNetBalance,
          youAreOwedTotal: ov.summary.youAreOwedTotal,
          youOweTotal: ov.summary.youOweTotal,
          monthlySpending: ov.summary.monthlySpending,
          currency: ov.summary.currency,
          activeGroupsCount: updated.where((g) => !g.isArchived).length,
          activeFriendsCount: ov.summary.activeFriendsCount,
        ),
        activities: ov.activities,
        groups: List.unmodifiable(updated),
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
        currency: ov.currency,
      );
    }
    overviewVersion.value++;
  }

  void onGroupDeleted(String groupId) {
    if (_groups == null) return;
    final updated = _groups!.where((g) => g.id != groupId).toList();
    setGroups(updated);
    invalidateAfterMutation();
  }

  void setProfile(UserModel user, {EntitlementModel? entitlement}) {
    _profile = user;
    if (entitlement != null) {
      _entitlement = entitlement;
    }
    _profileFetchedAt = DateTime.now();
  }

  void invalidateAfterMutation({bool notifyOverview = true}) {
    if (_overview != null) {
      final ov = _overview!;
      _overview = OverviewCacheSnapshot(
        summary: ov.summary,
        activities: ov.activities,
        groups: ov.groups,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
        currency: ov.currency,
      );
    }
    _groupsFetchedAt = null;
    _friendsFetchedAt = null;
    _pendingInvitationsFetchedAt = null;
    notificationsVersion.value++;
    if (notifyOverview) {
      overviewVersion.value++;
    }
  }

  void invalidateNotifications() {
    _notificationsFeed = null;
    _pendingInvitationsFetchedAt = null;
    notificationsVersion.value++;
  }

  void invalidateProfile() {
    _profileFetchedAt = null;
    _notificationPreferencesFetchedAt = null;
  }

  void _syncGroupStatus() {
    if (!_groupsResolved) {
      groupStatusNotifier.value =
          _groupsHasError ? GroupLoadStatus.error : GroupLoadStatus.loading;
      return;
    }
    groupStatusNotifier.value = activeGroups.isEmpty
        ? GroupLoadStatus.loadedEmpty
        : GroupLoadStatus.loadedHasGroups;
  }

  void clear() {
    _ownerKey = null;
    _overview = null;
    _groups = null;
    _groupsResolved = false;
    _groupsHasError = false;
    _groupsFetchedAt = null;
    _profile = null;
    _entitlement = null;
    _profileFetchedAt = null;
    _friends = null;
    _friendsFetchedAt = null;
    _pendingInvitations = null;
    _pendingInvitationsFetchedAt = null;
    _notificationPreferences = null;
    _notificationPreferencesFetchedAt = null;
    _notificationsFeed = null;
    _inFlight.clear();
    groupStatusNotifier.value = GroupLoadStatus.loading;
    unreadNotificationsNotifier.value = 0;
    overviewVersion.value = 0;
    notificationsVersion.value = 0;
  }
}
