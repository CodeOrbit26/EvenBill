import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:evenbill/core/constants/api_constants.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/activity_model.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/group_invitation_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/providers/auth_provider.dart';
import 'package:evenbill/core/repositories/notification_repository.dart';
import 'package:evenbill/screens/groups/group_details_screen.dart';
import 'package:evenbill/screens/groups/groups_list_screen.dart';
import 'package:evenbill/screens/notifications/notifications_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

class _CountingGroupRepo extends MockGroupRepository {
  int listGroupsCalls = 0;

  @override
  Future<List<GroupModel>> listGroups() async {
    listGroupsCalls++;
    return super.listGroups();
  }
}

void main() {
  late MockAuthRepository mockAuth;
  late MockGroupRepository mockGroup;
  late MockExpenseRepository mockExpense;
  late MockSettlementRepository mockSettlement;
  late MockFriendRepository mockFriend;
  late MockActivityRepository mockActivity;
  late MockSubscriptionRepository mockSubscription;
  late MockNotificationRepository mockNotification;

  setUp(() {
    mockAuth = MockAuthRepository();
    mockGroup = MockGroupRepository();
    mockExpense = MockExpenseRepository();
    mockSettlement = MockSettlementRepository();
    mockFriend = MockFriendRepository();
    mockActivity = MockActivityRepository();
    mockSubscription = MockSubscriptionRepository();
    mockNotification = MockNotificationRepository();

    Injection.setMockRepositories(
      auth: mockAuth,
      group: mockGroup,
      expense: mockExpense,
      settlement: mockSettlement,
      friend: mockFriend,
      activity: mockActivity,
      subscription: mockSubscription,
      notification: mockNotification,
    );
  });

  tearDown(() {
    Injection.reset();
  });

  void setMobileScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  test('Account switching and session expiry strictly isolate AppDataCache and currency', () async {
    final cache = Injection.dataCache;
    cache.bindOwner('user_a');
    cache.setGroups(mockGroup.groups);
    cache.setFriends(const [
      FriendModel(
        id: 'f1',
        name: 'Friend A',
        email: 'fa@example.com',
        netBalance: 50.0,
        currency: 'INR',
      ),
    ]);
    cache.setOverviewSnapshot(
      summary: const ActivitySummaryModel(
        totalNetBalance: 50.0,
        youAreOwedTotal: 50.0,
        youOweTotal: 0.0,
        monthlySpending: 100.0,
        currency: 'INR',
        activeGroupsCount: 1,
        activeFriendsCount: 1,
      ),
      activities: const [],
      groups: mockGroup.groups,
      currency: 'INR',
    );
    cache.setUnreadNotificationsCount(3);
    await Injection.currencyPreference.setCurrency('EUR', persist: false);

    expect(cache.cachedGroups, isNotEmpty);
    expect(cache.cachedFriends, isNotEmpty);
    expect(cache.unreadNotificationsCount, 3);
    expect(Injection.currencyPreference.current, 'EUR');

    // Switching to Account B clears all previous user's cached state
    cache.bindOwner('user_b');
    expect(cache.cachedGroups, isNull);
    expect(cache.overviewSnapshot, isNull);
    expect(cache.cachedFriends, isNull);
    expect(cache.cachedPendingInvitations, isNull);
    expect(cache.unreadNotificationsCount, 0);

    // Session expiry via AuthNotifier also purges cached user data and resets currency default
    cache.setGroups(mockGroup.groups);
    await Injection.currencyPreference.setCurrency('GBP', persist: false);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(authProvider.notifier).markExpired('Session expired');
    expect(cache.cachedGroups, isNull);
    expect(Injection.currencyPreference.current, 'INR');

    // Scoped default currency per user in InMemoryTokenStorage
    final tokens = InMemoryTokenStorage();
    await tokens.saveUser(
      const UserModel(
        id: 'user_a',
        email: 'a@example.com',
        fullName: 'A',
        defaultCurrency: 'INR',
      ),
    );
    await tokens.saveUser(
      const UserModel(
        id: 'user_b',
        email: 'b@example.com',
        fullName: 'B',
        defaultCurrency: 'EUR',
      ),
    );
    expect(await tokens.getDefaultCurrency(userId: 'user_a'), 'INR');
    expect(await tokens.getDefaultCurrency(userId: 'user_b'), 'EUR');
  });

  testWidgets(
    'Email-based Add Member sheet resolves registered users and creates pending invites for unregistered emails',
    (tester) async {
      setMobileScreen(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: GroupDetailsScreen(
            group: mockGroup.groups.first,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Add Member'));
      await tester.pumpAndSettle();

      // Email-only lookup: manual Member Name input is removed
      expect(find.text('Member Email'), findsOneWidget);
      expect(find.textContaining('Member Name'), findsNothing);

      // 1. Registered verified user -> Step 1 lookup previews real profile name -> Step 2 confirm add
      final sheetFields = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      await tester.enterText(sheetFields.first, 'friend@evenbill.app');
      await tester.tap(find.byKey(const Key('lookup_member_email_button')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('add_member_resolve_preview')),
        findsOneWidget,
      );
      expect(find.text('Verified Friend'), findsOneWidget);

      await tester.tap(find.byKey(const Key('confirm_add_member_button')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Added Verified Friend'), findsWidgets);

      // 2. Unregistered email -> Step 1 lookup previews pending invite -> Step 2 send invitation
      await tester.enterText(
        sheetFields.first,
        'unregistered.guest@example.com',
      );
      await tester.tap(find.byKey(const Key('lookup_member_email_button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('confirm_add_member_button')));
      await tester.pumpAndSettle();

      expect(find.text('Invitation Sent'), findsOneWidget);
      expect(
        mockGroup.invitations.any(
          (i) => i.email == 'unregistered.guest@example.com',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Notifications screen handles unread badge, mark-read, deep links, pending invites, and Settings preferences',
    (tester) async {
      setMobileScreen(tester);
      final targetGroupId = mockGroup.groups.first.id;
      mockNotification.notifications.add(
        AppNotificationModel(
          id: 'notif_1',
          recipientUserId: 'user_1',
          actorUserId: 'user_2',
          groupId: targetGroupId,
          notificationType: 'GROUP_MEMBER_ADDED',
          title: 'Added to Goa Villa',
          body: 'Rahul added you to Goa Villa.',
          deepLink: '/groups/$targetGroupId',
          isRead: false,
          createdAt: DateTime.now(),
        ),
      );
      mockGroup.invitations.add(
        GroupInvitationModel(
          id: 'inv_pending_1',
          groupId: targetGroupId,
          email: 'test.user@evenbill.app',
          invitedBy: 'user_2',
          inviterName: 'Rahul',
          groupName: 'Goa Villa',
          status: 'PENDING',
          createdAt: DateTime.now(),
          expiresAt: DateTime.now().add(const Duration(days: 5)),
        ),
      );

      String? openedGroupId;
      await tester.pumpWidget(
        MaterialApp(
          home: NotificationsScreen(
            onBack: () {},
            onOpenGroup: (gid) => openedGroupId = gid,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Added to Goa Villa'), findsOneWidget);
      expect(find.text('Pending Group Invitations (1)'), findsOneWidget);
      expect(Injection.dataCache.unreadNotificationsCount, 1);

      // Tap notification -> marks read and deep links to target group
      await tester.tap(find.text('Added to Goa Villa'));
      await tester.pumpAndSettle();
      expect(mockNotification.notifications.first.isRead, isTrue);
      expect(openedGroupId, targetGroupId);

      // Settings persists notification preferences cleanly & shows push status honestly
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Group & Invite Alerts'), findsOneWidget);
      expect(find.text('Not configured'), findsOneWidget);
      final groupSwitch = find.widgetWithText(
        SwitchListTile,
        'Group & Invite Alerts',
      );
      await tester.scrollUntilVisible(
        groupSwitch,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(groupSwitch);
      await tester.pumpAndSettle();
      expect(mockNotification.prefs.groupInvitations, isFalse);
    },
  );

  testWidgets(
    'Tab navigation preserves state via IndexedStack without redundant group fetches',
    (tester) async {
      setMobileScreen(tester);
      final countingGroupRepo = _CountingGroupRepo();
      Injection.setMockRepositories(
        auth: mockAuth,
        group: countingGroupRepo,
        expense: mockExpense,
        settlement: mockSettlement,
        friend: mockFriend,
        activity: mockActivity,
        subscription: mockSubscription,
        notification: mockNotification,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialCalls = countingGroupRepo.listGroupsCalls;
      // Switch across tabs Overview -> Groups -> Settings -> Overview -> Groups
      await tester.tap(find.text('Groups'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Overview'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Groups'));
      await tester.pumpAndSettle();

      // IndexedStack keeps tabs mounted -> no redundant full-tab reload bursts
      expect(
        countingGroupRepo.listGroupsCalls,
        lessThanOrEqualTo(initialCalls + 1),
      );

      // Also verify Groups tab displays pending invitations cleanly
      countingGroupRepo.invitations.add(
        GroupInvitationModel(
          id: 'inv_banner_1',
          groupId: countingGroupRepo.groups.first.id,
          email: 'test.user@evenbill.app',
          invitedBy: 'user_2',
          inviterName: 'Priya',
          groupName: 'Shimla Cabin',
          status: 'PENDING',
          createdAt: DateTime.now(),
          expiresAt: DateTime.now().add(const Duration(days: 5)),
        ),
      );
      Injection.dataCache.invalidateNotifications();
      await tester.pumpWidget(
        MaterialApp(home: GroupsListScreen(onGroupTap: (_) {})),
      );
      await tester.pumpAndSettle();
      expect(find.text('Shimla Cabin'), findsOneWidget);
      expect(find.widgetWithText(ElevatedButton, 'Accept'), findsOneWidget);
    },
  );

  group('Notifications Repository & Error Differentiation Regression', () {
    testWidgets(
      'NotificationRepository sends authenticated GET /notifications/ and NotificationsScreen shows empty state cleanly',
      (tester) async {
        final tokens = InMemoryTokenStorage();
        await tokens.saveTokens(
          accessToken: 'sb_jwt_test_token',
          refreshToken: 'sb_refresh_token',
        );

        RequestOptions? capturedReq;
        final dio = Dio(BaseOptions(baseUrl: ApiConstants.baseUrl));
        dio.httpClientAdapter = _NotifTestAdapter((options) {
          if (options.path == ApiConstants.notifications) {
            capturedReq = options;
            return ResponseBody.fromString(
              '{"success":true,"data":{"items":[],"unread_count":0,"total_count":0,"has_more":false,"push_configured":false}}',
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          return ResponseBody.fromString(
            '{"detail":"Unexpected path"}',
            500,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });

        final client = ApiClient(customDio: dio, customTokenStorage: tokens);
        final realRepo = NotificationRepository(apiClient: client);

        Injection.setMockRepositories(
          tokens: tokens,
          client: client,
          auth: mockAuth,
          group: mockGroup,
          notification: realRepo,
        );
        mockGroup.invitations.clear();

        await tester.pumpWidget(
          MaterialApp(home: NotificationsScreen(onBack: () {})),
        );
        await tester.pumpAndSettle();

        expect(capturedReq, isNotNull);
        expect(capturedReq!.method, 'GET');
        expect(
          capturedReq!.uri.toString(),
          startsWith('${ApiConstants.baseUrl}/notifications/'),
        );
        expect(
          capturedReq!.headers['Authorization'],
          'Bearer sb_jwt_test_token',
        );
        expect(capturedReq!.queryParameters['unread_only'], isFalse);
        expect(capturedReq!.queryParameters['limit'], 30);
        expect(capturedReq!.queryParameters['offset'], 0);

        expect(find.text('All Caught Up'), findsOneWidget);
        expect(find.text('Unable to Load Notifications'), findsNothing);
        expect(find.text('Not Found'), findsNothing);
      },
    );

    testWidgets(
      'NotificationsScreen distinguishes HTTP 404, 401, 403, 500, timeout, and network errors',
      (tester) async {
        final tokens = InMemoryTokenStorage();
        await tokens.saveTokens(accessToken: 'jwt_tok', refreshToken: '');

        late FutureOr<ResponseBody> Function(RequestOptions) adapterHandler;
        final dio = Dio(BaseOptions(baseUrl: ApiConstants.baseUrl));
        dio.httpClientAdapter = _NotifTestAdapter((opt) => adapterHandler(opt));
        final client = ApiClient(customDio: dio, customTokenStorage: tokens);
        final realRepo = NotificationRepository(apiClient: client);

        Future<void> pumpErrorScenario(
          FutureOr<ResponseBody> Function(RequestOptions) handler,
        ) async {
          Injection.dataCache.clear();
          Injection.setMockRepositories(
            tokens: tokens,
            client: client,
            auth: mockAuth,
            group: mockGroup,
            notification: realRepo,
          );
          adapterHandler = handler;
          await tester.pumpWidget(
            MaterialApp(
              key: UniqueKey(),
              home: NotificationsScreen(onBack: () {}),
            ),
          );
          await tester.pumpAndSettle();
        }

        // 1. HTTP 404 from unmounted route
        await pumpErrorScenario(
          (_) => ResponseBody.fromString(
            '{"detail":"Not Found"}',
            404,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          ),
        );
        expect(find.text('Notifications Endpoint Unavailable'), findsOneWidget);
        expect(find.textContaining('HTTP 404'), findsOneWidget);

        // 2. HTTP 401 unauthorized
        await pumpErrorScenario(
          (_) => ResponseBody.fromString(
            '{"detail":"Not authenticated"}',
            401,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          ),
        );
        expect(find.text('Session Expired'), findsOneWidget);
        expect(find.textContaining('HTTP 401'), findsOneWidget);

        // 3. HTTP 403 forbidden
        await pumpErrorScenario(
          (_) => ResponseBody.fromString(
            '{"detail":"Access denied"}',
            403,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          ),
        );
        expect(find.text('Access Denied'), findsOneWidget);
        expect(find.textContaining('HTTP 403'), findsOneWidget);

        // 4. HTTP 500 / proxy HTML error page (must NOT say "Not Found")
        await pumpErrorScenario(
          (_) => ResponseBody.fromString(
            '<html><body>500 Internal Server Error</body></html>',
            500,
            headers: {
              Headers.contentTypeHeader: ['text/html'],
            },
          ),
        );
        expect(find.text('Server Error'), findsOneWidget);
        expect(find.textContaining('HTTP 500'), findsOneWidget);
        expect(
          find.textContaining('500 Internal Server Error</body>'),
          findsNothing,
        );

        // 5. Timeout error
        await pumpErrorScenario((opt) {
          throw DioException(
            requestOptions: opt,
            type: DioExceptionType.receiveTimeout,
          );
        });
        expect(find.text('Request Timed Out'), findsOneWidget);

        // 6. Network / connection error
        await pumpErrorScenario((opt) {
          throw DioException(
            requestOptions: opt,
            type: DioExceptionType.connectionError,
          );
        });
        expect(find.text('Connection Error'), findsOneWidget);
      },
    );
  });
}

class _NotifTestAdapter implements HttpClientAdapter {
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  _NotifTestAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}
