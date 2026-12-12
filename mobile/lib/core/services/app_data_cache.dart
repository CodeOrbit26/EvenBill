import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/activity_model.dart';
import '../models/entitlement_model.dart';
import '../models/expense_model.dart';
import '../models/friend_model.dart';
import '../models/group_invitation_model.dart';
import '../models/group_model.dart';
import '../models/notification_model.dart';
import '../models/settlement_model.dart';
import '../models/user_model.dart';
import '../network/token_storage.dart';

class GroupDashboardSnapshot {
  final GroupDetailModel detail;
  final List<ExpenseModel> firstPageExpenses;
  final bool hasMoreExpenses;
  final List<GroupInvitationModel> pendingInvitations;
  final List<SettlementModel> settlements;
  final List<HistoricalAdjustmentModel> historicalAdjustments;
  final DateTime fetchedAt;

  const GroupDashboardSnapshot({
    required this.detail,
    required this.firstPageExpenses,
    bool? hasMoreExpenses,
    required this.pendingInvitations,
    this.settlements = const [],
    this.historicalAdjustments = const [],
    required this.fetchedAt,
  }) : hasMoreExpenses = hasMoreExpenses ?? (firstPageExpenses.length >= 20);
}

/// Lifecycle states for loading group availability without confusing loading/errors with 0 groups.
enum GroupLoadStatus { loading, loadedEmpty, loadedHasGroups, error }

class OverviewCacheSnapshot {
  final ActivitySummaryModel summary;
  final List<ActivityItemModel> activities;
  final List<GroupModel> groups;
  final DateTime fetchedAt;
  final String currency;
  final bool isPersistedColdSnapshot;

  const OverviewCacheSnapshot({
    required this.summary,
    required this.activities,
    required this.groups,
    required this.fetchedAt,
    required this.currency,
    this.isPersistedColdSnapshot = false,
  });
}

/// Shared user-scoped cache and in-flight request deduplicator for mobile UI tabs.
class AppDataCache {
  static const Duration defaultStaleDuration = Duration(seconds: 50);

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

  final Map<String, List<FriendModel>> _settlementPartnersByScope =
      <String, List<FriendModel>>{};
  final Map<String, DateTime> _settlementPartnersFetchedAt =
      <String, DateTime>{};

  List<GroupInvitationModel>? _pendingInvitations;
  DateTime? _pendingInvitationsFetchedAt;

  NotificationPreferenceModel? _notificationPreferences;
  DateTime? _notificationPreferencesFetchedAt;
  NotificationFeedPage? _notificationsFeed;

  final Map<String, GroupDashboardSnapshot> _groupDashboards =
      <String, GroupDashboardSnapshot>{};

  final ValueNotifier<GroupLoadStatus> groupStatusNotifier =
      ValueNotifier<GroupLoadStatus>(GroupLoadStatus.loading);
  final ValueNotifier<int> overviewVersion = ValueNotifier<int>(0);
  final ValueNotifier<bool> initialOverviewSettledNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<int> unreadNotificationsNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> notificationsVersion = ValueNotifier<int>(0);
  final ValueNotifier<UserModel?> profileNotifier = ValueNotifier<UserModel?>(
    null,
  );
  final ValueNotifier<EntitlementModel?> entitlementNotifier =
      ValueNotifier<EntitlementModel?>(null);

  final Map<String, Future<dynamic>> _inFlight = <String, Future<dynamic>>{};

  bool get hasInitialOverviewSettled => initialOverviewSettledNotifier.value;

  void markInitialOverviewSettled() {
    if (!initialOverviewSettledNotifier.value) {
      initialOverviewSettledNotifier.value = true;
    }
  }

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

  String? get ownerKey => _ownerKey;
  OverviewCacheSnapshot? get overviewSnapshot => _overview;
  List<GroupModel>? get cachedGroups => _groups;
  bool get hasResolvedGroups => _groupsResolved;
  bool get hasGroupsError => _groupsHasError;
  UserModel? get cachedProfile => _profile;
  EntitlementModel? get cachedEntitlement => _entitlement;
  DateTime? get profileFetchedAt => _profileFetchedAt;
  List<FriendModel>? get cachedFriends => _friends;
  List<GroupInvitationModel>? get cachedPendingInvitations =>
      _pendingInvitations;
  NotificationPreferenceModel? get cachedNotificationPreferences =>
      _notificationPreferences;
  NotificationFeedPage? get cachedNotificationsFeed => _notificationsFeed;
  int get unreadNotificationsCount => unreadNotificationsNotifier.value;

  List<GroupModel> get activeGroups =>
      (_groups ?? const <GroupModel>[]).where((g) => !g.isArchived).toList();

  bool get hasValidActiveGroup =>
      _groupsResolved && !_groupsHasError && activeGroups.isNotEmpty;

  GroupLoadStatus get groupLoadStatus => groupStatusNotifier.value;

  bool isOverviewFresh({String? currency}) {
    final ov = _overview;
    if (ov == null || ov.isPersistedColdSnapshot) return false;
    if (currency != null &&
        currency.trim().isNotEmpty &&
        ov.currency.toUpperCase() != currency.trim().toUpperCase()) {
      return false;
    }
    return DateTime.now().difference(ov.fetchedAt) <= defaultStaleDuration;
  }

  OverviewCacheSnapshot? _decodePersistedOverview(String? raw, String uid) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['owner_id']?.toString() != uid) return null;
      final summaryJson = decoded['summary'] as Map<String, dynamic>?;
      if (summaryJson == null) return null;
      final groupsJson = decoded['groups'] as List<dynamic>? ?? const [];
      final activitiesJson =
          decoded['activities'] as List<dynamic>? ?? const [];
      final summary = ActivitySummaryModel.fromJson(summaryJson);
      final groups = groupsJson
          .whereType<Map<String, dynamic>>()
          .map(GroupModel.fromJson)
          .toList();
      final activities = activitiesJson
          .whereType<Map<String, dynamic>>()
          .map(ActivityItemModel.fromJson)
          .toList();
      final currency = (decoded['currency']?.toString() ?? summary.currency)
          .toUpperCase();
      final snap = OverviewCacheSnapshot(
        summary: summary,
        activities: List.unmodifiable(activities),
        groups: List.unmodifiable(groups),
        fetchedAt:
            DateTime.tryParse(decoded['fetched_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        currency: currency,
        isPersistedColdSnapshot: true,
      );
      _overview = snap;
      _groups = List.unmodifiable(groups);
      _groupsResolved = true;
      _groupsHasError = false;
      _syncGroupStatus();
      return snap;
    } catch (_) {
      return null;
    }
  }

  /// Restores a previously persisted snapshot synchronously from already-loaded
  /// SharedPreferences so cached dashboards render immediately with zero wait.
  OverviewCacheSnapshot? restorePersistedOverviewSync(
    TokenStorage storage,
    String? userId,
  ) {
    final uid = userId?.trim() ?? '';
    if (uid.isEmpty) return null;
    bindOwner(uid);
    if (_overview != null) return _overview;
    return _decodePersistedOverview(
      storage.getCachedOverviewSnapshotJsonSync(uid),
      uid,
    );
  }

  /// Restores a previously persisted user-scoped Overview snapshot so cold starts
  /// render balances and groups immediately before background sync finishes.
  Future<OverviewCacheSnapshot?> restorePersistedOverview(
    TokenStorage storage,
    String? userId,
  ) async {
    final uid = userId?.trim() ?? '';
    if (uid.isEmpty) return null;
    bindOwner(uid);
    if (_overview != null) return _overview;
    try {
      final raw = await storage.getOverviewSnapshotJson(uid);
      return _decodePersistedOverview(raw, uid);
    } catch (_) {
      return null;
    }
  }

  Future<void> persistOverviewSnapshot(
    TokenStorage storage,
    String? userId,
    OverviewCacheSnapshot snapshot,
  ) async {
    final uid = userId?.trim() ?? '';
    if (uid.isEmpty || _ownerKey != uid) return;
    try {
      final payload = jsonEncode({
        'owner_id': uid,
        'currency': snapshot.currency,
        'fetched_at': snapshot.fetchedAt.toIso8601String(),
        'summary': snapshot.summary.toJson(),
        'groups': snapshot.groups.map((g) => g.toJson()).toList(),
        'activities': snapshot.activities
            .take(20)
            .map((a) => a.toJson())
            .toList(),
      });
      await storage.saveOverviewSnapshotJson(uid, payload);
    } catch (_) {}
  }

  bool isGroupsFresh() {
    if (!_groupsResolved || _groupsFetchedAt == null) return false;
    return DateTime.now().difference(_groupsFetchedAt!) <= defaultStaleDuration;
  }

  bool isProfileFresh() {
    if (_profile == null || _profileFetchedAt == null) return false;
    return DateTime.now().difference(_profileFetchedAt!) <=
        defaultStaleDuration;
  }

  bool isFriendsFresh() {
    if (_friends == null || _friendsFetchedAt == null) return false;
    return DateTime.now().difference(_friendsFetchedAt!) <=
        defaultStaleDuration;
  }

  bool isPendingInvitationsFresh() {
    if (_pendingInvitations == null || _pendingInvitationsFetchedAt == null)
      return false;
    return DateTime.now().difference(_pendingInvitationsFetchedAt!) <=
        defaultStaleDuration;
  }

  bool isNotificationPreferencesFresh() {
    if (_notificationPreferences == null ||
        _notificationPreferencesFetchedAt == null)
      return false;
    return DateTime.now().difference(_notificationPreferencesFetchedAt!) <=
        const Duration(seconds: 30);
  }

  void setFriends(List<FriendModel> friends) {
    _friends = List.unmodifiable(friends);
    _friendsFetchedAt = DateTime.now();
  }

  List<FriendModel>? cachedSettlementPartners({String? groupId}) {
    final key = (groupId == null || groupId.trim().isEmpty)
        ? 'all'
        : groupId.trim();
    return _settlementPartnersByScope[key];
  }

  bool isSettlementPartnersFresh({String? groupId}) {
    final key = (groupId == null || groupId.trim().isEmpty)
        ? 'all'
        : groupId.trim();
    final fetched = _settlementPartnersFetchedAt[key];
    if (!_settlementPartnersByScope.containsKey(key) || fetched == null) {
      return false;
    }
    return DateTime.now().difference(fetched) <= const Duration(seconds: 15);
  }

  void setSettlementPartners(List<FriendModel> partners, {String? groupId}) {
    final key = (groupId == null || groupId.trim().isEmpty)
        ? 'all'
        : groupId.trim();
    _settlementPartnersByScope[key] = List.unmodifiable(partners);
    _settlementPartnersFetchedAt[key] = DateTime.now();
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
    _groupDashboards.remove(groupId);
    if (_groups == null) return;
    final updated = _groups!.where((g) => g.id != groupId).toList();
    setGroups(updated);
    invalidateAfterMutation();
  }

  GroupDashboardSnapshot? cachedGroupDashboard(String groupId) =>
      _groupDashboards[groupId];

  bool isGroupDashboardFresh(String groupId) {
    final snap = _groupDashboards[groupId];
    if (snap == null) return false;
    return DateTime.now().difference(snap.fetchedAt) <= defaultStaleDuration;
  }

  void setGroupDashboard(String groupId, GroupDashboardSnapshot snapshot) {
    _groupDashboards[groupId] = snapshot;
    if (_groups != null) {
      final idx = _groups!.indexWhere((g) => g.id == groupId);
      if (idx >= 0) {
        final next = List<GroupModel>.from(_groups!);
        next[idx] = snapshot.detail.group;
        _groups = List.unmodifiable(next);
      }
    }
  }

  void setEntitlement(EntitlementModel entitlement) {
    _entitlement = entitlement;
    if (entitlementNotifier.value != entitlement) {
      entitlementNotifier.value = entitlement;
    }
  }

  void setProfile(UserModel user, {EntitlementModel? entitlement}) {
    _profile = user;
    profileNotifier.value = user;
    if (entitlement != null) {
      _entitlement = entitlement;
      entitlementNotifier.value = entitlement;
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
    _settlementPartnersFetchedAt.clear();
    _pendingInvitationsFetchedAt = null;
    _groupDashboards.updateAll(
      (_, snap) => GroupDashboardSnapshot(
        detail: snap.detail,
        firstPageExpenses: snap.firstPageExpenses,
        hasMoreExpenses: snap.hasMoreExpenses,
        pendingInvitations: snap.pendingInvitations,
        settlements: snap.settlements,
        historicalAdjustments: snap.historicalAdjustments,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
      ),
    );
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
      groupStatusNotifier.value = _groupsHasError
          ? GroupLoadStatus.error
          : GroupLoadStatus.loading;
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
    profileNotifier.value = null;
    _entitlement = null;
    entitlementNotifier.value = null;
    _profileFetchedAt = null;
    _friends = null;
    _friendsFetchedAt = null;
    _settlementPartnersByScope.clear();
    _settlementPartnersFetchedAt.clear();
    _pendingInvitations = null;
    _pendingInvitationsFetchedAt = null;
    _notificationPreferences = null;
    _notificationPreferencesFetchedAt = null;
    _notificationsFeed = null;
    _groupDashboards.clear();
    _inFlight.clear();
    groupStatusNotifier.value = GroupLoadStatus.loading;
    initialOverviewSettledNotifier.value = false;
    unreadNotificationsNotifier.value = 0;
    overviewVersion.value = 0;
    notificationsVersion.value = 0;
  }
}
