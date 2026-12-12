import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/entitlement_model.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/group_invitation_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/non_secret_storage.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/repositories/activity_repository.dart';
import 'package:evenbill/core/repositories/expense_repository.dart';
import 'package:evenbill/core/repositories/group_repository.dart';
import 'package:evenbill/core/services/app_data_cache.dart';
import 'package:evenbill/core/services/push_notification_service.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

class _RecordingSecureStorage extends FlutterSecureStorage {
  final Map<String, String> values = <String, String>{};
  bool simulateTimeoutOnRead = false;

  _RecordingSecureStorage();

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (simulateTimeoutOnRead) {
      throw StateError('Simulated slow keychain/keystore');
    }
    return values[key];
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.clear();
  }
}

class _CountingAuthRepo extends MockAuthRepository {
  int getMeCalls = 0;

  @override
  Future<UserModel> getMe() async {
    getMeCalls++;
    return super.getMe();
  }
}

class _CountingSubscriptionRepo extends MockSubscriptionRepository {
  int getEntitlementsCalls = 0;

  @override
  Future<EntitlementModel> getEntitlements() async {
    getEntitlementsCalls++;
    return super.getEntitlements();
  }
}

class _CountingGroupRepo extends MockGroupRepository {
  int listGroupsCalls = 0;
  int listPendingCalls = 0;

  @override
  Future<List<GroupModel>> listGroups() async {
    listGroupsCalls++;
    return super.listGroups();
  }

  @override
  Future<List<GroupInvitationModel>> listMyPendingInvitations() async {
    listPendingCalls++;
    return super.listMyPendingInvitations();
  }
}

class _CountingFriendRepo extends MockFriendRepository {
  int listFriendsCalls = 0;
  int listRequestsCalls = 0;

  @override
  Future<List<FriendModel>> listFriends({
    int limit = 100,
    int offset = 0,
  }) async {
    listFriendsCalls++;
    return super.listFriends(limit: limit, offset: offset);
  }

  @override
  Future<List<FriendRequestModel>> listFriendRequests() async {
    listRequestsCalls++;
    return super.listFriendRequests();
  }
}

class _CountingActivityRepo extends MockActivityRepository {
  final MockGroupRepository backedGroups;
  int overviewCalls = 0;
  bool failOffline = false;

  _CountingActivityRepo(this.backedGroups);

  @override
  Future<ActivityOverviewBundle> getActivityOverview({
    required GroupRepository groupRepository,
    String? currency,
    int limit = 20,
  }) async {
    overviewCalls++;
    if (failOffline) {
      throw ApiException('No internet connection', isConnectionError: true);
    }
    return ActivityOverviewBundle(
      summary: summary,
      activities: activities,
      groups: List.from(backedGroups.groups),
    );
  }
}

class _CountingNotificationRepo extends MockNotificationRepository {
  int unreadCountCalls = 0;
  int preferencesCalls = 0;
  int pushStatusCalls = 0;
  int registerDeviceCalls = 0;

  @override
  Future<int> getUnreadCount() async {
    unreadCountCalls++;
    return super.getUnreadCount();
  }

  @override
  Future<NotificationPreferenceModel> getPreferences() async {
    preferencesCalls++;
    return super.getPreferences();
  }

  @override
  Future<Map<String, dynamic>> getPushStatus() async {
    pushStatusCalls++;
    return super.getPushStatus();
  }

  @override
  Future<Map<String, dynamic>> registerPushDevice({
    required String token,
    required String platform,
    String? deviceId,
    String? appVersion,
  }) async {
    registerDeviceCalls++;
    return super.registerPushDevice(
      token: token,
      platform: platform,
      deviceId: deviceId,
      appVersion: appVersion,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PushNotificationService.resetForTesting();
    await Injection.nonSecretStorage.init();
  });

  tearDown(() {
    PushNotificationService.resetForTesting();
    Injection.reset();
  });

  test(
    'Priority 1: non-secret overview/theme/FCM binding stay in NonSecretStorage while secrets stay in FlutterSecureStorage',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final nonSecret = NonSecretStorage(prefs: prefs);
      await nonSecret.init();
      final secure = _RecordingSecureStorage();
      final storage = TokenStorage(
        storage: secure,
        nonSecretStorage: nonSecret,
      );

      await storage.saveTokens(
        accessToken: 'jwt_access_123',
        refreshToken: 'jwt_refresh_456',
      );
      await storage.saveOverviewSnapshotJson(
        'user_1',
        jsonEncode({'currency': 'INR'}),
      );
      await storage.saveThemeMode('system');
      await storage.saveLastEmail('abhay@evenbill.app');
      await storage.saveRegisteredFcmBinding(
        token: 'fcm_tok_abcdef_1234567890',
        userId: 'user_1',
      );

      // Non-secrets live in NonSecretStorage (never secrets) and can be read synchronously.
      expect(
        nonSecret.getStringSync('evenbill_overview_snapshot_user_1'),
        contains('INR'),
      );
      expect(nonSecret.getStringSync('evenbill_theme_mode'), 'system');
      expect(
        nonSecret.getStringSync('evenbill_last_email'),
        'abhay@evenbill.app',
      );
      expect(
        nonSecret.getStringSync('evenbill_registered_fcm_token'),
        'fcm_tok_abcdef_1234567890',
      );
      expect(nonSecret.getStringSync('evenbill_access_token'), isNull);
      expect(nonSecret.getStringSync('evenbill_refresh_token'), isNull);
      expect(nonSecret.getStringSync('evenbill_cached_user'), isNull);
      expect(
        secure.values.containsKey('evenbill_overview_snapshot_user_1'),
        isFalse,
      );
      expect(secure.values.containsKey('evenbill_theme_mode'), isFalse);

      // Secrets remain retrievable via TokenStorage
      expect(await storage.getAccessToken(), 'jwt_access_123');
      expect(await storage.getRefreshToken(), 'jwt_refresh_456');

      // Synchronous read of persisted cold overview snapshot without touching secure storage
      expect(
        storage.getCachedOverviewSnapshotJsonSync('user_1'),
        contains('INR'),
      );
      final binding = await storage.getRegisteredFcmBinding();
      expect(binding.$1, 'fcm_tok_abcdef_1234567890');
      expect(binding.$2, 'user_1');
    },
  );

  test(
    'Priority 3: AppDataCache stale duration is 50s and repository mutations invalidate immediately',
    () async {
      expect(
        AppDataCache.defaultStaleDuration.inSeconds,
        greaterThanOrEqualTo(45),
      );

      final mockAuth = MockAuthRepository();
      final mockGroup = _CountingGroupRepo();
      final mockExpense = MockExpenseRepository();
      final mockSettlement = MockSettlementRepository();
      final mockFriend = _CountingFriendRepo();
      final mockActivity = _CountingActivityRepo(mockGroup);
      final mockSub = _CountingSubscriptionRepo();
      final mockNotif = _CountingNotificationRepo();

      Injection.setMockRepositories(
        auth: mockAuth,
        group: mockGroup,
        expense: mockExpense,
        settlement: mockSettlement,
        friend: mockFriend,
        activity: mockActivity,
        subscription: mockSub,
        notification: mockNotif,
      );

      Injection.dataCache.bindOwner('user_1');
      Injection.dataCache.setOverviewSnapshot(
        summary: mockActivity.summary,
        activities: mockActivity.activities,
        groups: mockGroup.groups,
        currency: 'USD',
      );
      Injection.dataCache.setFriends(const []);
      Injection.dataCache.setPendingInvitations(const []);

      expect(Injection.dataCache.isOverviewFresh(currency: 'USD'), isTrue);
      expect(Injection.dataCache.isGroupsFresh(), isTrue);
      expect(Injection.dataCache.isFriendsFresh(), isTrue);
      expect(Injection.dataCache.isPendingInvitationsFresh(), isTrue);

      // ExpenseRepository mutation (real repository + fake ApiClient) -> invalidates cache
      final realExpenseRepo = ExpenseRepository(apiClient: _FakeApiClient());
      await realExpenseRepo.deleteExpense('exp_1');
      expect(Injection.dataCache.isOverviewFresh(currency: 'USD'), isFalse);
      expect(Injection.dataCache.isGroupsFresh(), isFalse);
      expect(Injection.dataCache.isFriendsFresh(), isFalse);
      expect(Injection.dataCache.isPendingInvitationsFresh(), isFalse);
    },
  );

  testWidgets(
    'Priority 1 & 3: Cached overview renders offline without crash, startup avoids duplicate /subscriptions/me and /preferences, and Groups/Account tabs reuse fresh cache',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final auth = _CountingAuthRepo();
      final group = _CountingGroupRepo();
      final expense = MockExpenseRepository();
      final settlement = MockSettlementRepository();
      final friend = _CountingFriendRepo();
      final activity = _CountingActivityRepo(group)..failOffline = true;
      final sub = _CountingSubscriptionRepo();
      final notif = _CountingNotificationRepo()
        ..prefs = const NotificationPreferenceModel(
          userId: 'user_1',
          pushConfigured: false,
          pushEnabled: false,
        );

      Injection.setMockRepositories(
        auth: auth,
        group: group,
        expense: expense,
        settlement: settlement,
        friend: friend,
        activity: activity,
        subscription: sub,
        notification: notif,
      );

      Injection.dataCache.bindOwner('user_1');
      Injection.dataCache.setProfile(auth.currentUser);
      Injection.dataCache.setOverviewSnapshot(
        summary: activity.summary,
        activities: activity.activities,
        groups: group.groups,
        currency: 'USD',
      );
      Injection.dataCache.invalidateAfterMutation(notifyOverview: false);

      await tester.pumpWidget(
        MaterialApp(
          home: OverviewScreen(
            onExpenseTap: (_) {},
            onGroupTap: (_) {},
            onSettleUpTap: () {},
            onAddExpenseTap: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Persisted overview content renders cleanly even when offline API call fails.
      expect(find.text('Apartment 404'), findsOneWidget);
      await tester.tap(find.text('Recent Expenses'));
      await tester.pumpAndSettle();
      expect(find.text('Organic Groceries'), findsOneWidget);

      // Now test full live AppNavigationShell startup + tab switches.
      activity.failOffline = false;
      Injection.dataCache.clear();
      Injection.dataCache.bindOwner('user_1');
      Injection.dataCache.setProfile(auth.currentUser);

      await tester.pumpWidget(
        MaterialApp(
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      // Priority 3: Only ONE subscriptions/me call (duplicate removed from background_sync)
      expect(sub.getEntitlementsCalls, 1);
      // Priority 3: Startup sync only checks push-status (not redundant /preferences)
      expect(notif.preferencesCalls, 0);
      expect(notif.pushStatusCalls, 1);
      expect(notif.unreadCountCalls, 1);
      expect(auth.getMeCalls, 0);
      expect(group.listGroupsCalls, 0);

      // Switch to Groups tab: reuses Overview's cachedGroups -> ZERO listGroups() calls!
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('main_bottom_navigation_bar')),
          matching: find.text('Groups'),
        ),
      );
      await tester.pumpAndSettle();
      expect(group.listGroupsCalls, 0);
      expect(friend.listFriendsCalls, 1);
      expect(group.listPendingCalls, 1);

      // Switch to Accounts tab: profile & entitlement are fresh -> ZERO getMe / getEntitlements!
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('main_bottom_navigation_bar')),
          matching: find.text('Accounts'),
        ),
      );
      await tester.pumpAndSettle();
      expect(auth.getMeCalls, 0);
      expect(sub.getEntitlementsCalls, 1);
      expect(notif.preferencesCalls, 1);

      // Switch back Overview -> Groups -> Accounts within 50s stale window -> ZERO extra calls!
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('main_bottom_navigation_bar')),
          matching: find.text('Overview'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('main_bottom_navigation_bar')),
          matching: find.text('Groups'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('main_bottom_navigation_bar')),
          matching: find.text('Accounts'),
        ),
      );
      await tester.pumpAndSettle();

      expect(group.listGroupsCalls, 0);
      expect(friend.listFriendsCalls, 1);
      expect(group.listPendingCalls, 1);
      expect(auth.getMeCalls, 0);
      expect(sub.getEntitlementsCalls, 1);
      expect(notif.preferencesCalls, 1);
      expect(notif.pushStatusCalls, 2);

      // Simulate subsequent cold startup within push sync cooldown -> persisted push metadata skips /push-status
      Injection.dataCache.clear();
      Injection.dataCache.bindOwner('user_1');
      Injection.dataCache.setProfile(auth.currentUser);
      await tester.pumpWidget(
        MaterialApp(
          home: AppNavigationShell(
            key: UniqueKey(),
            currentThemeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(notif.pushStatusCalls, 2);
      expect(notif.preferencesCalls, 1);
    },
  );
}

class _FakeApiClient extends ApiClient {
  @override
  Future<dynamic> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
  }) async {
    return {'deleted': true};
  }
}
