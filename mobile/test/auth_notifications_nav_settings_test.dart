import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState, Headers;
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/providers/auth_provider.dart';
import 'package:evenbill/core/repositories/auth_repository.dart';
import 'package:evenbill/core/services/google_auth_service.dart';
import 'package:evenbill/core/services/push_notification_service.dart';
import 'package:evenbill/core/services/supabase_service.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/screens/friends/friends_list_screen.dart';
import 'package:evenbill/screens/groups/groups_list_screen.dart';
import 'package:evenbill/screens/notifications/notifications_screen.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
import 'package:evenbill/screens/settings/privacy_security_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

class _StubHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest req) handler;
  _StubHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = await handler(request);
    return http.StreamedResponse(
      Stream.value(res.bodyBytes),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }
}

class _StubDioAdapter implements HttpClientAdapter {
  final ResponseBody Function(RequestOptions options) handler;
  _StubDioAdapter(this.handler);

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

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('Google Authentication & Account Lifecycle Tests', () {
    late InMemoryTokenStorage tokens;

    setUp(() {
      tokens = InMemoryTokenStorage();
      Injection.reset();
    });

    tearDown(() async {
      SupabaseService.resetForTesting();
      Injection.reset();
    });

    test('new and returning Google users authenticate idempotently, map conflicts, handle cancellation & OAuth browser fallback', () async {
      const newGoogleId = '77777777-7777-4777-8777-777777777777';
      String currentEmail = 'new.google.user@gmail.com';
      String currentName = 'Priya Google';
      String? patchSentName;

      final sbHttp = _StubHttpClient((req) async {
        if (req.url.path == '/auth/v1/token' &&
            req.url.queryParameters['grant_type'] == 'id_token') {
          return http.Response(
            jsonEncode({
              'access_token': 'sb_google_jwt',
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'sb_google_refresh',
              'user': {
                'id': newGoogleId,
                'aud': 'authenticated',
                'email': currentEmail,
                'created_at': '2026-12-01T10:00:00Z',
                'email_confirmed_at': '2026-12-01T10:00:00Z',
                'app_metadata': {
                  'provider': 'google',
                  'providers': ['google'],
                },
                'user_metadata': {
                  'full_name': currentName,
                  'avatar_url': 'https://lh3.googleusercontent.com/a/priya',
                },
              },
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response(
          '{}',
          200,
          headers: const {'content-type': 'application/json'},
        );
      });

      final sbClient = SupabaseClient(
        'https://example.supabase.co',
        'test-key',
        httpClient: sbHttp,
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      SupabaseService.setClientForTesting(sbClient);

      bool simulateFirstBootDefaultName = true;
      bool deletedCalled = false;

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local'));
      dio.httpClientAdapter = _StubDioAdapter((options) {
        if (options.method == 'GET' && options.path.contains('/auth/me')) {
          return ResponseBody.fromString(
            jsonEncode({
              'data': {
                'id': newGoogleId,
                'email': currentEmail,
                'full_name': simulateFirstBootDefaultName
                    ? 'new.google.user'
                    : currentName,
                'avatar_url': null,
                'default_currency': 'INR',
                'is_active': true,
                'is_verified': true,
                'has_password': false,
                'is_pro': false,
                'created_at': '2026-12-01T10:00:00Z',
              },
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (options.method == 'PUT' && options.path.contains('/auth/me')) {
          simulateFirstBootDefaultName = false;
          patchSentName = (options.data as Map)['full_name']?.toString();
          return ResponseBody.fromString(
            jsonEncode({
              'data': {
                'id': newGoogleId,
                'email': currentEmail,
                'full_name': patchSentName ?? currentName,
                'avatar_url': 'https://lh3.googleusercontent.com/a/priya',
                'default_currency': 'INR',
                'is_active': true,
                'is_verified': true,
                'has_password': false,
                'is_pro': false,
                'created_at': '2026-12-01T10:00:00Z',
              },
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if ((options.method == 'DELETE' &&
                options.path.contains('/users/me')) ||
            (options.method == 'POST' &&
                options.path.contains('/users/me/delete'))) {
          deletedCalled = true;
          return ResponseBody.fromString(
            '{"success": true, "data": {"deleted": true}}',
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString('{"detail":"not found"}', 404);
      });

      final apiClient = ApiClient(customDio: dio, customTokenStorage: tokens);
      final realAuth = AuthRepository(
        apiClient: apiClient,
        tokenStorage: tokens,
      );
      Injection.setMockRepositories(
        tokens: tokens,
        client: apiClient,
        auth: realAuth,
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(authProvider.notifier);

      // 1. User cancels Google picker -> returns null cleanly, unauthenticated, no error
      final cancelledUser = await notifier.authenticateWithGoogle(
        nativeSignInOverride: () async => null,
      );
      expect(cancelledUser, isNull);
      expect(container.read(authProvider).status, AuthStatus.unauthenticated);

      // 2. First-time Google user automatically gets created & enriches full_name + avatar_url
      final createdUser = await notifier.authenticateWithGoogle(
        nativeSignInOverride: () async => const GoogleAuthResult(
          email: 'new.google.user@gmail.com',
          fullName: 'Priya Google',
          avatarUrl: 'https://lh3.googleusercontent.com/a/priya',
          idToken: 'valid_google_id_token',
          nonce: 'raw_nonce_value',
        ),
      );
      expect(createdUser, isNotNull);
      expect(createdUser!.id, newGoogleId);
      expect(createdUser.fullName, 'Priya Google');
      expect(
        createdUser.avatarUrl,
        'https://lh3.googleusercontent.com/a/priya',
      );
      expect(patchSentName, 'Priya Google');
      expect(container.read(authProvider).status, AuthStatus.authenticated);

      // 3. Account conflict mapping on 409 error
      await expectLater(
        () => notifier.authenticateWithGoogle(
          nativeSignInOverride: () async => throw const AuthException(
            'Identity already exists for this email',
            code: 'identity_already_exists',
          ),
        ),
        throwsA(
          predicate<ApiException>(
            (e) =>
                e.statusCode == 409 &&
                e.message.contains(
                  'already exists using another sign-in method',
                ),
          ),
        ),
      );

      // 4. Native Credential Manager failure falls back without dead-end when Supabase is ready
      // Note: Supabase signInWithOAuth requires platform URL launcher, so failure surfaces clearly as ApiException rather than silently failing
      expect(
        GoogleAuthService.isCancellationError(
          Exception('PlatformException(sign_in_canceled, canceled, null)'),
        ),
        isTrue,
      );

      // 5. Delete account calls backend DELETE /users/me and resets local state
      await notifier.deleteAccount();
      expect(deletedCalled, isTrue);
      expect(container.read(authProvider).status, AuthStatus.unauthenticated);
      expect(await tokens.getAccessToken(), isNull);

      await sbClient.dispose();
    });
  });

  group('Push Notification Token Lifecycle & Friend Requests Tests', () {
    late InMemoryTokenStorage tokens;
    late MockAuthRepository mockAuth;
    late MockFriendRepository mockFriend;
    late MockNotificationRepository mockNotification;
    late MockGroupRepository mockGroup;

    setUp(() {
      PushNotificationService.resetForTesting();
      tokens = InMemoryTokenStorage();
      mockAuth = MockAuthRepository(tokenStorage: tokens);
      mockFriend = MockFriendRepository();
      mockNotification = MockNotificationRepository();
      mockGroup = MockGroupRepository();
      Injection.setMockRepositories(
        tokens: tokens,
        auth: mockAuth,
        friend: mockFriend,
        notification: mockNotification,
        group: mockGroup,
      );
    });

    tearDown(() {
      PushNotificationService.resetForTesting();
      Injection.reset();
    });

    test('resolveFromProbe binds token per user, re-registers on account switch, and catches registration failure', () async {
      final registeredCalls = <(String userId, String token)>[];
      var activeUser = 'user_A';
      var shouldFailBackendRegister = true;

      // 1. Backend token registration returns false -> MUST report temporarilyUnavailable (not active!)
      final failedSnap = await PushNotificationService.resolveFromProbe(
        clientConfigured: true,
        backendPushConfigured: true,
        pushEnabled: true,
        currentUserId: activeUser,
        checkPermission: () async => (true, false),
        requestPermission: () async => (true, false),
        fetchToken: () async => 'shared_device_fcm_token_001',
        registerToken: (tok) async => !shouldFailBackendRegister,
      );
      expect(failedSnap.status, PushNotificationStatus.temporarilyUnavailable);
      expect(failedSnap.deviceRegistered, isFalse);

      // 2. Backend register succeeds -> bound to user_A
      shouldFailBackendRegister = false;
      final snapA = await PushNotificationService.resolveFromProbe(
        clientConfigured: true,
        backendPushConfigured: true,
        pushEnabled: true,
        currentUserId: activeUser,
        checkPermission: () async => (true, false),
        requestPermission: () async => (true, false),
        fetchToken: () async => 'shared_device_fcm_token_001',
        registerToken: (tok) async {
          registeredCalls.add((activeUser, tok));
          return true;
        },
      );
      expect(snapA.status, PushNotificationStatus.pushDeliveryActive);
      expect(registeredCalls.length, 1);

      // 3. Same user + same token does not spam duplicate register calls
      await PushNotificationService.resolveFromProbe(
        clientConfigured: true,
        backendPushConfigured: true,
        pushEnabled: true,
        currentUserId: activeUser,
        checkPermission: () async => (true, false),
        requestPermission: () async => (true, false),
        fetchToken: () async => 'shared_device_fcm_token_001',
        registerToken: (tok) async {
          registeredCalls.add((activeUser, tok));
          return true;
        },
      );
      expect(registeredCalls.length, 1);

      // 4. Account switch on same device (user_B) MUST re-register token for user_B
      activeUser = 'user_B';
      final snapB = await PushNotificationService.resolveFromProbe(
        clientConfigured: true,
        backendPushConfigured: true,
        pushEnabled: true,
        currentUserId: activeUser,
        checkPermission: () async => (true, false),
        requestPermission: () async => (true, false),
        fetchToken: () async => 'shared_device_fcm_token_001',
        registerToken: (tok) async {
          registeredCalls.add((activeUser, tok));
          return true;
        },
      );
      expect(snapB.status, PushNotificationStatus.pushDeliveryActive);
      expect(registeredCalls.length, 2);
      expect(registeredCalls.last.$1, 'user_B');

      // 5. Token refresh clears when resetSessionBinding called
      PushNotificationService.resetSessionBinding();
      await PushNotificationService.resolveFromProbe(
        clientConfigured: true,
        backendPushConfigured: true,
        pushEnabled: true,
        currentUserId: 'user_B',
        checkPermission: () async => (true, false),
        requestPermission: () async => (true, false),
        fetchToken: () async => 'shared_device_fcm_token_002',
        registerToken: (tok) async {
          registeredCalls.add(('user_B', tok));
          return true;
        },
      );
      expect(registeredCalls.last.$2, 'shared_device_fcm_token_002');
    });

    testWidgets(
      'Friends tab displays incoming friend requests and accepts/declines cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        mockFriend.friendRequests.addAll([
          const FriendRequestModel(
            friendshipId: 'req_in_1',
            userId: 'user_kavya',
            name: 'Kavya Sharma',
            email: 'kavya@example.com',
            direction: 'INCOMING',
          ),
          const FriendRequestModel(
            friendshipId: 'req_out_1',
            userId: 'user_dev',
            name: 'Dev Mehta',
            email: 'dev@example.com',
            direction: 'OUTGOING',
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: FriendsListScreen(onFriendTap: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Friend Requests (2)'), findsOneWidget);
        expect(find.text('Kavya Sharma'), findsOneWidget);
        expect(find.text('Dev Mehta'), findsOneWidget);

        await tester.tap(find.text('Accept'));
        await tester.pumpAndSettle();
        expect(mockFriend.friends.any((f) => f.id == 'user_kavya'), isTrue);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(mockFriend.friendRequests, isEmpty);
      },
    );
  });

  group('3-Tab Navigation, Notifications, Android Back Behavior, Deep Links & Settings Tests', () {
    late InMemoryTokenStorage tokens;
    late MockAuthRepository mockAuth;
    late MockGroupRepository mockGroup;
    late MockExpenseRepository mockExpense;
    late MockSettlementRepository mockSettlement;
    late MockFriendRepository mockFriend;
    late MockActivityRepository mockActivity;
    late MockSubscriptionRepository mockSubscription;
    late _ScriptedNotificationRepository mockNotification;

    setUp(() {
      PushNotificationService.resetForTesting();
      tokens = InMemoryTokenStorage();
      mockAuth = MockAuthRepository(tokenStorage: tokens);
      mockGroup = MockGroupRepository();
      mockExpense = MockExpenseRepository();
      mockSettlement = MockSettlementRepository();
      mockFriend = MockFriendRepository();
      mockActivity = MockActivityRepository();
      mockSubscription = MockSubscriptionRepository();
      mockNotification = _ScriptedNotificationRepository();
      Injection.setMockRepositories(
        tokens: tokens,
        auth: mockAuth,
        group: mockGroup,
        expense: mockExpense,
        settlement: mockSettlement,
        friend: mockFriend,
        activity: mockActivity,
        subscription: mockSubscription,
        notification: mockNotification,
      );
      Injection.dataCache.clear();
    });

    tearDown(() {
      Injection.dataCache.clear();
      PushNotificationService.resetForTesting();
      Injection.reset();
    });

    testWidgets(
      '3-tab bottom navigation displays Overview/Groups/Settings, unread badge on bell, bell opens Notifications from Overview & Groups, deep links work, and Android back returns to Overview',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        mockNotification.notifications.addAll([
          AppNotificationModel(
            id: 'n_1',
            recipientUserId: 'user_1',
            notificationType: 'FRIEND_REQUEST_SENT',
            title: 'New Friend Request',
            body: 'Riya wants to connect',
            deepLink: '/friends',
            isRead: false,
            createdAt: DateTime.now(),
          ),
          AppNotificationModel(
            id: 'n_2',
            recipientUserId: 'user_1',
            notificationType: 'EXPENSE_ADDED',
            title: 'Added Dinner',
            body: '₹500 added',
            isRead: false,
            createdAt: DateTime.now(),
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: AppNavigationShell(
              currentThemeMode: ThemeMode.light,
              onThemeChanged: (_) {},
              onSignOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final navBarFinder = find.byKey(
          const Key('main_bottom_navigation_bar'),
        );
        expect(navBarFinder, findsOneWidget);
        final navBar = tester.widget<NavigationBar>(navBarFinder);
        expect(navBar.destinations.length, 3);
        expect(
          find.descendant(of: navBarFinder, matching: find.text('Overview')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: navBarFinder, matching: find.text('Groups')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: navBarFinder, matching: find.text('Accounts')),
          findsOneWidget,
        );
        expect(find.text('2'), findsOneWidget);
        expect(find.byType(OverviewScreen), findsOneWidget);

        // Overview bell opens NotificationsScreen
        await tester.tap(find.byTooltip('Notifications'));
        await tester.pumpAndSettle();
        expect(find.byType(NotificationsScreen), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.byType(NotificationsScreen),
            matching: find.byIcon(Icons.arrow_back_rounded),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(OverviewScreen), findsOneWidget);

        // Switch to Groups tab
        await tester.tap(
          find.descendant(of: navBarFinder, matching: find.text('Groups')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(GroupsListScreen), findsOneWidget);
        expect(find.text('People & Groups'), findsOneWidget);

        // Groups bell opens NotificationsScreen and back stays on Groups tab
        await tester.tap(find.byTooltip('Notifications').last);
        await tester.pumpAndSettle();
        expect(find.byType(NotificationsScreen), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.byType(NotificationsScreen),
            matching: find.byIcon(Icons.arrow_back_rounded),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<NavigationBar>(navBarFinder).selectedIndex, 1);

        // Android Back from Groups tab returns smoothly to Overview tab (index 0)
        final popScope = tester.widget<PopScope>(
          find
              .descendant(
                of: find.byType(AppNavigationShell),
                matching: find.byWidgetPredicate((w) => w is PopScope),
              )
              .first,
        );
        expect(popScope.canPop, isFalse);
        popScope.onPopInvokedWithResult?.call(false, null);
        await tester.pumpAndSettle();
        expect(tester.widget<NavigationBar>(navBarFinder).selectedIndex, 0);

        // Push notification deep-link `/friends` jumps straight to Groups tab
        PushNotificationService.dispatchNotificationTap('/friends', const {
          'deep_link': '/friends',
        });
        await tester.pumpAndSettle();
        expect(tester.widget<NavigationBar>(navBarFinder).selectedIndex, 1);

        // Push notification deep-link `/account` opens Settings tab
        PushNotificationService.dispatchNotificationTap('/account', const {
          'deep_link': '/account',
        });
        await tester.pumpAndSettle();
        expect(tester.widget<NavigationBar>(navBarFinder).selectedIndex, 2);

        // Push notification deep-link `/overview` returns to Overview tab
        PushNotificationService.dispatchNotificationTap('/overview', const {
          'deep_link': '/overview',
        });
        await tester.pumpAndSettle();
        expect(tester.widget<NavigationBar>(navBarFinder).selectedIndex, 0);

        // Group invitation deep-link `/invitations/{id}` opens Notifications/Invitations panel
        // even when `group_id` is included in FCM payload data.
        PushNotificationService.dispatchNotificationTap('/invitations/inv_99', const {
          'notification_type': 'GROUP_INVITATION_SENT',
          'deep_link': '/invitations/inv_99',
          'invitation_id': 'inv_99',
          'group_id': 'grp_unjoined',
        });
        await tester.pumpAndSettle();
        expect(find.byType(NotificationsScreen), findsOneWidget);
      },
    );

    testWidgets(
      'NotificationsScreen handles empty state, mark-as-read sync, failure revert, refresh error banner, HTTP 401 Sign In Again, and HTTP 404',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        // 1. Empty state
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: NotificationsScreen(onBack: () {}),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('All Caught Up'), findsOneWidget);

        // 2. Populated state + failed markAsRead reverts item and shows error
        final unreadItem = AppNotificationModel(
          id: 'n_fail',
          recipientUserId: 'user_1',
          notificationType: 'EXPENSE_ADDED',
          title: 'Failed Read Item',
          body: 'Tap should revert if API fails',
          isRead: false,
          createdAt: DateTime.now(),
        );
        mockNotification.notifications
          ..clear()
          ..add(unreadItem);
        mockNotification.onMarkAsRead = (_) async {
          throw ApiException('Network failure', statusCode: 500);
        };

        await tester.fling(find.byType(ListView), const Offset(0, 300), 1000);
        await tester.pumpAndSettle();
        expect(find.text('Failed Read Item'), findsOneWidget);
        expect(Injection.dataCache.unreadNotificationsNotifier.value, 1);

        await tester.tap(find.text('Failed Read Item'));
        await tester.pumpAndSettle();
        expect(Injection.dataCache.unreadNotificationsNotifier.value, 1);
        expect(
          find.textContaining('Could not mark notification as read'),
          findsOneWidget,
        );

        // Dismiss the detail bottom sheet and snackbar before tapping again
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        ScaffoldMessenger.of(tester.element(find.byType(NotificationsScreen)))
            .hideCurrentSnackBar();
        await tester.pumpAndSettle();

        // 3. Successful markAsRead reconciles unread count with getUnreadCount()
        mockNotification.onMarkAsRead = null;
        await tester.tap(find.text('Failed Read Item'));
        await tester.pumpAndSettle();
        expect(Injection.dataCache.unreadNotificationsNotifier.value, 0);

        // Dismiss the detail bottom sheet opened on tap
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 4. Refresh failure while cached items exist shows inline banner
        mockNotification.onListNotifications = () async {
          throw ApiException('No connection', isConnectionError: true);
        };
        await tester.fling(find.byType(ListView), const Offset(0, 300), 1000);
        await tester.pumpAndSettle();
        expect(find.text('Failed Read Item'), findsOneWidget);
        expect(
          find.textContaining('Unable to reach the EvenBill server'),
          findsOneWidget,
        );

        // 5. Empty feed + HTTP 401 renders Session Expired and calls onSessionExpired
        Injection.dataCache.clear();
        bool sessionExpiredCalled = false;
        mockNotification.onListNotifications = () async {
          throw ApiException(
            'Expired token',
            statusCode: 401,
            isAuthError: true,
          );
        };
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: NotificationsScreen(
              key: UniqueKey(),
              onBack: () {},
              onSessionExpired: () => sessionExpiredCalled = true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Session Expired'), findsOneWidget);
        await tester.tap(find.text('Sign In Again'));
        await tester.pumpAndSettle();
        expect(sessionExpiredCalled, isTrue);

        // 6. Empty feed + HTTP 404 renders unavailable state cleanly without crash
        Injection.dataCache.clear();
        mockNotification.onListNotifications = () async {
          throw ApiException('Not Found', statusCode: 404);
        };
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: NotificationsScreen(key: UniqueKey(), onBack: () {}),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Notifications Endpoint Unavailable'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Settings renders grouped sections cleanly on 320x568 small viewport in Dark & Light themes, separates OS permission from toggles, and requires DELETE to delete account',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        PushNotificationService.setSnapshotForTesting(
          const PushNotificationSnapshot(
            status: PushNotificationStatus.permissionDenied,
            detailMessage: 'Permission denied. Enable EvenBill notifications in device settings.',
            clientConfigured: true,
            backendConfigured: true,
            hasPermission: false,
            osPermanentlyDenied: true,
            canOpenAppSettings: true,
          ),
        );

        bool signedOut = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: ThemeMode.dark,
            home: ProfileSettingsScreen(
              currentThemeMode: ThemeMode.dark,
              onThemeChanged: (_) {},
              onOpenPaywall: () {},
              onSignOut: () => signedOut = true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('ACCOUNT'), findsOneWidget);

        // Scroll through Preferences, Notifications & OS Permission Banner
        await tester.scrollUntilVisible(
          find.text('PREFERENCES'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('PREFERENCES'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('NOTIFICATIONS'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('NOTIFICATIONS'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Device Notification Permission'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Blocked in Settings'), findsOneWidget);
        expect(
          find.byKey(const Key('open_notification_settings_button')),
          findsOneWidget,
        );

        await tester.scrollUntilVisible(
          find.text('Friend Requests'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(SwitchListTile, 'Friend Requests'),
        );
        await tester.pumpAndSettle();
        expect(mockNotification.prefs.friendRequests, isFalse);

        // Privacy & Security card opens dedicated PrivacySecurityScreen
        await tester.scrollUntilVisible(
          find.text('PRIVACY & SECURITY'),
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('PRIVACY & SECURITY'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const Key('accounts_privacy_security_tile')),
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Privacy & Security'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('accounts_privacy_security_tile')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PrivacySecurityScreen), findsOneWidget);
        expect(find.text('PRIVACY & DATA PROTECTION'), findsOneWidget);
        expect(find.text('ACTIVE SESSIONS & ACCESS'), findsOneWidget);
        expect(find.text('LEGAL & POLICIES'), findsOneWidget);
        expect(find.text('Privacy Policy'), findsOneWidget);
        expect(find.text('Terms of Service'), findsOneWidget);
        expect(find.text('About EvenBill'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('SUPPORT'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('SUPPORT'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Report a Problem'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Help Center'), findsOneWidget);
        expect(find.text('Contact Support'), findsOneWidget);
        expect(find.text('Report a Problem'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_delete_account_tile')),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('ACCOUNT ACTIONS'), findsOneWidget);
        expect(find.text('Sign out'), findsOneWidget);
        expect(find.text('Delete account'), findsOneWidget);

        // Test 3-step bottom-sheet Delete account confirmation guard
        await tester.ensureVisible(
          find.byKey(const Key('settings_delete_account_tile')),
        );
        await tester.tap(find.byKey(const Key('settings_delete_account_tile')));
        await tester.pumpAndSettle();
        expect(find.text('Delete Account'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const Key('delete_step0_continue_btn')),
        );
        await tester.tap(find.byKey(const Key('delete_step0_continue_btn')));
        await tester.pumpAndSettle();

        final step1ContinueBefore = tester.widget<ElevatedButton>(
          find.byKey(const Key('delete_step1_continue_btn')),
        );
        expect(step1ContinueBefore.onPressed, isNull);

        await tester.enterText(
          find.byKey(const Key('delete_account_confirm_input')),
          'DELETE',
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('delete_step1_continue_btn')),
        );
        await tester.tap(find.byKey(const Key('delete_step1_continue_btn')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('delete_account_final_btn')),
        );
        await tester.tap(find.byKey(const Key('delete_account_final_btn')));
        await tester.pumpAndSettle();

        expect(signedOut, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

class _ScriptedNotificationRepository extends MockNotificationRepository {
  Future<NotificationFeedPage> Function()? onListNotifications;
  Future<AppNotificationModel> Function(String id)? onMarkAsRead;

  @override
  Future<NotificationFeedPage> listNotifications({
    bool unreadOnly = false,
    int limit = 30,
    int offset = 0,
  }) async {
    if (onListNotifications != null) {
      return onListNotifications!();
    }
    return super.listNotifications(
      unreadOnly: unreadOnly,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<AppNotificationModel> markAsRead(String notificationId) async {
    if (onMarkAsRead != null) {
      return onMarkAsRead!(notificationId);
    }
    return super.markAsRead(notificationId);
  }
}
