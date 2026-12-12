import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/activity_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/repositories/activity_repository.dart';
import 'package:evenbill/core/repositories/group_repository.dart';
import 'package:evenbill/core/services/app_data_cache.dart';
import 'package:evenbill/core/services/supabase_service.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' hide Headers;

import 'mocks/mock_repositories.dart';

class _ControlledOverviewActivityRepository extends MockActivityRepository {
  Future<ActivityOverviewBundle> Function() handler;
  CancelToken? lastCancelToken;

  _ControlledOverviewActivityRepository(this.handler);

  @override
  Future<ActivityOverviewBundle> fetchActivityOverview({
    required GroupRepository groupRepository,
    String? currency,
    int limit = 20,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
  }) {
    lastCancelToken = cancelToken;
    return super.fetchActivityOverview(
      groupRepository: groupRepository,
      currency: currency,
      limit: limit,
      cancelToken: cancelToken,
      receiveTimeout: receiveTimeout,
    );
  }

  @override
  Future<ActivityOverviewBundle> getActivityOverview({
    required GroupRepository groupRepository,
    String? currency,
    int limit = 20,
  }) {
    return handler();
  }
}

class _FakeSupabaseHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request request) handler;

  _FakeSupabaseHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bodyBytes = await request.finalize().toBytes();
    final buffered = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = bodyBytes;
    final response = await handler(buffered);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      request: request,
      reasonPhrase: response.reasonPhrase,
    );
  }
}

class _MockHttpAdapter implements HttpClientAdapter {
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  _MockHttpAdapter(this.handler);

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

String _jwtWithExp(int expEpochSeconds) {
  final header = base64Url
      .encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'))
      .replaceAll('=', '');
  final payload = base64Url
      .encode(
        utf8.encode(
          jsonEncode({
            'sub': '11111111-1111-4111-8111-111111111111',
            'email': 'abhay@evenbill.app',
            'exp': expEpochSeconds,
          }),
        ),
      )
      .replaceAll('=', '');
  return '$header.$payload.sig';
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  tearDown(() {
    SupabaseService.resetForTesting();
    Injection.reset();
  });

  testWidgets(
    'OverviewScreen displays persisted cold snapshot while waking server and clears banner once fresh sync succeeds',
    (tester) async {
      const uid = '11111111-1111-4111-8111-111111111111';
      final tokenStorage = InMemoryTokenStorage();
      final authRepo = MockAuthRepository(tokenStorage: tokenStorage);
      final cachedUser = UserModel(
        id: uid,
        email: 'abhay@evenbill.app',
        fullName: 'Abhay',
        defaultCurrency: 'INR',
      );
      authRepo.currentUser = cachedUser;
      await tokenStorage.saveUser(cachedUser);

      final completer = Completer<ActivityOverviewBundle>();
      final repo = _ControlledOverviewActivityRepository(
        () => completer.future,
      );
      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: authRepo,
        activity: repo,
        group: MockGroupRepository(),
      );

      Injection.dataCache.bindOwner(uid);
      await Injection.dataCache.persistOverviewSnapshot(
        tokenStorage,
        uid,
        OverviewCacheSnapshot(
          summary: ActivitySummaryModel(
            totalNetBalance: 150,
            youAreOwedTotal: 150,
            youOweTotal: 0,
            monthlySpending: 300,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 1,
          ),
          activities: const [],
          groups: [
            GroupModel(
              id: 'g1',
              name: 'Goa Trip',
              groupType: 'TRIP',
              baseCurrency: 'INR',
              inviteCode: 'GOA123',
              createdBy: uid,
              memberCount: 2,
              netBalance: 150,
            ),
          ],
          fetchedAt: DateTime.now().subtract(const Duration(minutes: 10)),
          currency: 'INR',
        ),
      );
      await Injection.dataCache.restorePersistedOverview(tokenStorage, uid);
      expect(Injection.dataCache.hasInitialOverviewSettled, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: OverviewScreen(
            onExpenseTap: (_) {},
            onSettleUpTap: () {},
            onScanReceiptTap: () {},
            onAddExpenseTap: () {},
          ),
        ),
      );
      await tester.pump();

      expect(
        find.text('Showing saved view • Waking server & syncing...'),
        findsOneWidget,
      );
      expect(
        find.text('Could not refresh latest balances. Showing saved view.'),
        findsNothing,
      );

      completer.complete(
        ActivityOverviewBundle(
          summary: ActivitySummaryModel(
            totalNetBalance: 250,
            youAreOwedTotal: 250,
            youOweTotal: 0,
            monthlySpending: 500,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 2,
          ),
          groups: [
            GroupModel(
              id: 'g1',
              name: 'Goa Trip',
              groupType: 'TRIP',
              baseCurrency: 'INR',
              inviteCode: 'GOA123',
              createdBy: uid,
              memberCount: 3,
              netBalance: 250,
            ),
          ],
          activities: const [],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Showing saved view • Waking server & syncing...'),
        findsNothing,
      );
      expect(
        find.text('Could not refresh latest balances. Showing saved view.'),
        findsNothing,
      );
      expect(Injection.dataCache.hasInitialOverviewSettled, isTrue);
    },
  );

  testWidgets(
    'OverviewScreen shows saved-view fallback banner cleanly when connection retry fails and settles startup gate',
    (tester) async {
      const uid = '11111111-1111-4111-8111-111111111111';
      final tokenStorage = InMemoryTokenStorage();
      final authRepo = MockAuthRepository(tokenStorage: tokenStorage);
      final cachedUser = UserModel(
        id: uid,
        email: 'abhay@evenbill.app',
        fullName: 'Abhay',
        defaultCurrency: 'INR',
      );
      authRepo.currentUser = cachedUser;
      await tokenStorage.saveUser(cachedUser);

      var attempts = 0;
      final repo = _ControlledOverviewActivityRepository(() async {
        attempts++;
        throw ApiException('Server unreachable', isConnectionError: true);
      });
      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: authRepo,
        activity: repo,
        group: MockGroupRepository(),
      );

      Injection.dataCache.bindOwner(uid);
      await Injection.dataCache.persistOverviewSnapshot(
        tokenStorage,
        uid,
        OverviewCacheSnapshot(
          summary: const ActivitySummaryModel(
            totalNetBalance: 0,
            youAreOwedTotal: 0,
            youOweTotal: 0,
            monthlySpending: 0,
            currency: 'INR',
            activeGroupsCount: 0,
            activeFriendsCount: 0,
          ),
          activities: const [],
          groups: const [],
          fetchedAt: DateTime.now().subtract(const Duration(minutes: 10)),
          currency: 'INR',
        ),
      );
      await Injection.dataCache.restorePersistedOverview(tokenStorage, uid);

      await tester.pumpWidget(
        MaterialApp(
          home: OverviewScreen(
            onExpenseTap: (_) {},
            onSettleUpTap: () {},
            onScanReceiptTap: () {},
            onAddExpenseTap: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(
        find.text('Could not refresh latest balances. Showing saved view.'),
        findsOneWidget,
      );
      expect(Injection.dataCache.hasInitialOverviewSettled, isTrue);
    },
  );

  test('ApiClient proactively refreshes expired Supabase session once before sending protected requests', () async {
    final tokenStorage = InMemoryTokenStorage();
    final expiredJwt = _jwtWithExp(
      DateTime.now()
              .subtract(const Duration(hours: 1))
              .millisecondsSinceEpoch ~/
          1000,
    );
    final freshJwt = _jwtWithExp(
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
          1000,
    );

    int supabaseRefreshCalls = 0;
    final fakeSupabaseHttp = _FakeSupabaseHttpClient((request) async {
      if (request.url.path == '/auth/v1/token' &&
          request.url.queryParameters['grant_type'] == 'id_token') {
        return http.Response(
          jsonEncode({
            'access_token': expiredJwt,
            'token_type': 'bearer',
            'expires_in': -10,
            'refresh_token': 'sb_refresh_1',
            'user': {
              'id': '11111111-1111-4111-8111-111111111111',
              'aud': 'authenticated',
              'email': 'abhay@evenbill.app',
              'created_at': '2026-11-25T10:00:00Z',
            },
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/auth/v1/token' &&
          request.url.queryParameters['grant_type'] == 'refresh_token') {
        supabaseRefreshCalls++;
        return http.Response(
          jsonEncode({
            'access_token': freshJwt,
            'token_type': 'bearer',
            'expires_in': 3600,
            'refresh_token': 'sb_refresh_2',
            'user': {
              'id': '11111111-1111-4111-8111-111111111111',
              'aud': 'authenticated',
              'email': 'abhay@evenbill.app',
              'created_at': '2026-11-25T10:00:00Z',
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
      httpClient: fakeSupabaseHttp,
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    SupabaseService.setClientForTesting(sbClient);
    await sbClient.auth.signInWithIdToken(
      provider: OAuthProvider.google,
      idToken: 'id-tok',
    );
    await tokenStorage.saveTokens(
      accessToken: expiredJwt,
      refreshToken: 'sb_refresh_1',
    );

    final seenAuthHeaders = <String?>[];
    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _MockHttpAdapter((options) {
      seenAuthHeaders.add(options.headers['Authorization']?.toString());
      return ResponseBody.fromString(
        jsonEncode({
          'data': {'ok': true},
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final apiClient = ApiClient(
      customDio: dio,
      customTokenStorage: tokenStorage,
    );
    await apiClient.warmUpBackend();
    final res = await apiClient.get('/activity/overview');

    expect(res, {'ok': true});
    expect(supabaseRefreshCalls, 1);
    expect(seenAuthHeaders, ['Bearer $freshJwt']);
  });

  testWidgets(
    'Dashboard remains interactive while waking, auto-recovers when backend becomes reachable, and cancels obsolete in-flight requests on explicit refresh',
    (tester) async {
      const uid = '11111111-1111-4111-8111-111111111111';
      final tokenStorage = InMemoryTokenStorage();
      final authRepo = MockAuthRepository(tokenStorage: tokenStorage);
      final cachedUser = UserModel(
        id: uid,
        email: 'abhay@evenbill.app',
        fullName: 'Abhay',
        defaultCurrency: 'INR',
      );
      authRepo.currentUser = cachedUser;
      await tokenStorage.saveUser(cachedUser);

      var failFirst = true;
      Completer<ActivityOverviewBundle>? pendingSecond;
      late _ControlledOverviewActivityRepository repo;
      var callCount = 0;
      repo = _ControlledOverviewActivityRepository(() async {
        callCount++;
        if (failFirst) {
          throw ApiException('Offline temporarily', isConnectionError: true);
        }
        final pending = pendingSecond;
        if (pending != null && !pending.isCompleted) {
          return pending.future;
        }
        return ActivityOverviewBundle(
          summary: ActivitySummaryModel(
            totalNetBalance: 420,
            youAreOwedTotal: 420,
            youOweTotal: 0,
            monthlySpending: 800,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 2,
          ),
          groups: [
            GroupModel(
              id: 'g1',
              name: 'Goa Trip Live',
              groupType: 'TRIP',
              baseCurrency: 'INR',
              inviteCode: 'GOA123',
              createdBy: uid,
              memberCount: 3,
              netBalance: 420,
            ),
          ],
          activities: const [],
        );
      });

      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: authRepo,
        activity: repo,
        group: MockGroupRepository(),
      );
      Injection.dataCache.bindOwner(uid);
      await Injection.dataCache.persistOverviewSnapshot(
        tokenStorage,
        uid,
        OverviewCacheSnapshot(
          summary: const ActivitySummaryModel(
            totalNetBalance: 150,
            youAreOwedTotal: 150,
            youOweTotal: 0,
            monthlySpending: 300,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 1,
          ),
          activities: const [],
          groups: [
            GroupModel(
              id: 'g1',
              name: 'Goa Trip',
              groupType: 'TRIP',
              baseCurrency: 'INR',
              inviteCode: 'GOA123',
              createdBy: uid,
              memberCount: 2,
              netBalance: 150,
            ),
          ],
          fetchedAt: DateTime.now().subtract(const Duration(minutes: 10)),
          currency: 'INR',
        ),
      );
      await Injection.dataCache.restorePersistedOverview(tokenStorage, uid);

      await tester.pumpWidget(
        MaterialApp(
          home: OverviewScreen(
            onExpenseTap: (_) {},
            onSettleUpTap: () {},
            onScanReceiptTap: () {},
            onAddExpenseTap: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cached balance & group remain usable when offline failure occurs (never cleared to zero)
      expect(find.text('Goa Trip'), findsOneWidget);
      expect(find.textContaining('420'), findsNothing);
      expect(
        find.text('Could not refresh latest balances. Showing saved view.'),
        findsOneWidget,
      );

      // Interaction remains non-blocking: user can switch to Recent Expenses pill cleanly
      await tester.tap(find.text('Recent Expenses'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Your Groups'));
      await tester.pumpAndSettle();

      // When backend becomes reachable, OverviewScreen auto-retries cleanly
      failFirst = false;
      pendingSecond = Completer<ActivityOverviewBundle>();
      Injection.apiClient.markBackendReachable(path: '/health/live');
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final firstWakeCancelToken = repo.lastCancelToken;
      expect(firstWakeCancelToken, isNotNull);
      expect(firstWakeCancelToken!.isCancelled, isFalse);

      // Rapid app resumes while request is already running do NOT spawn duplicate fetches
      final countWhileRunning = callCount;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(callCount, countWhileRunning);

      // Manual retry supersedes and cancels the stale CancelToken, settling cleanly on the new response
      pendingSecond = null;
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, 350),
      );
      await tester.pumpAndSettle();

      expect(firstWakeCancelToken.isCancelled, isTrue);
      expect(find.text('Goa Trip Live'), findsOneWidget);
      expect(
        find.text('Could not refresh latest balances. Showing saved view.'),
        findsNothing,
      );
      expect(
        find.text('Showing saved view • Waking server & syncing...'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'OverviewScreen retries transient HTTP 503 during Render wake and clears loading indicator',
    (tester) async {
      const uid = '11111111-1111-4111-8111-111111111111';
      final tokenStorage = InMemoryTokenStorage();
      final authRepo = MockAuthRepository(tokenStorage: tokenStorage);
      final cachedUser = UserModel(
        id: uid,
        email: 'abhay@evenbill.app',
        fullName: 'Abhay',
        defaultCurrency: 'INR',
      );
      authRepo.currentUser = cachedUser;
      await tokenStorage.saveUser(cachedUser);

      var attempts = 0;
      final repo = _ControlledOverviewActivityRepository(() async {
        attempts++;
        if (attempts == 1) {
          throw ApiException('Service temporarily waking', statusCode: 503);
        }
        return ActivityOverviewBundle(
          summary: const ActivitySummaryModel(
            totalNetBalance: 99,
            youAreOwedTotal: 99,
            youOweTotal: 0,
            monthlySpending: 99,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 1,
          ),
          groups: [
            GroupModel(
              id: 'g1',
              name: 'Recovered Group',
              groupType: 'HOME',
              baseCurrency: 'INR',
              inviteCode: 'REC503',
              createdBy: uid,
              memberCount: 2,
              netBalance: 99,
            ),
          ],
          activities: const [],
        );
      });

      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: authRepo,
        activity: repo,
        group: MockGroupRepository(),
      );
      Injection.dataCache.bindOwner(uid);
      await Injection.dataCache.persistOverviewSnapshot(
        tokenStorage,
        uid,
        OverviewCacheSnapshot(
          summary: const ActivitySummaryModel(
            totalNetBalance: 10,
            youAreOwedTotal: 10,
            youOweTotal: 0,
            monthlySpending: 10,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 1,
          ),
          activities: const [],
          groups: const [],
          fetchedAt: DateTime.now().subtract(const Duration(minutes: 5)),
          currency: 'INR',
        ),
      );
      await Injection.dataCache.restorePersistedOverview(tokenStorage, uid);

      await tester.pumpWidget(
        MaterialApp(
          home: OverviewScreen(
            onExpenseTap: (_) {},
            onSettleUpTap: () {},
            onScanReceiptTap: () {},
            onAddExpenseTap: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Recovered Group'), findsOneWidget);
      expect(
        find.text('Showing saved view • Waking server & syncing...'),
        findsNothing,
      );
    },
  );

  test(
    'Expired access token offline never clears valid cached session',
    () async {
      final tokenStorage = InMemoryTokenStorage();
      var sessionExpiredCalled = false;
      final expiredJwt = _jwtWithExp(
        DateTime.now()
                .subtract(const Duration(hours: 2))
                .millisecondsSinceEpoch ~/
            1000,
      );
      await tokenStorage.saveTokens(
        accessToken: expiredJwt,
        refreshToken: 'valid_offline_refresh',
      );
      await tokenStorage.saveUser(
        UserModel(
          id: '11111111-1111-4111-8111-111111111111',
          email: 'offline@evenbill.app',
          fullName: 'Offline User',
          defaultCurrency: 'INR',
        ),
      );

      final fakeSupabaseHttp = _FakeSupabaseHttpClient((request) async {
        throw const HttpException('Simulated offline device');
      });
      final sbClient = SupabaseClient(
        'https://example.supabase.co',
        'test-key',
        httpClient: fakeSupabaseHttp,
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      SupabaseService.setClientForTesting(sbClient);

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockHttpAdapter((options) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        );
      });

      final apiClient = ApiClient(
        customDio: dio,
        customTokenStorage: tokenStorage,
        onSessionExpired: (_) => sessionExpiredCalled = true,
      );

      await expectLater(
        apiClient.get('/activity/overview'),
        throwsA(isA<ApiException>()),
      );
      expect(sessionExpiredCalled, isFalse);
      expect(await tokenStorage.getAccessToken(), expiredJwt);
      expect(await tokenStorage.getRefreshToken(), 'valid_offline_refresh');
      expect(await tokenStorage.getCachedUser(), isNotNull);
    },
  );

  testWidgets(
    'OverviewScreen exits waking state cleanly when 95s cold-start timeout timer expires',
    (tester) async {
      const uid = '11111111-1111-4111-8111-111111111111';
      final tokenStorage = InMemoryTokenStorage();
      final authRepo = MockAuthRepository(tokenStorage: tokenStorage);
      final cachedUser = UserModel(
        id: uid,
        email: 'abhay@evenbill.app',
        fullName: 'Abhay',
        defaultCurrency: 'INR',
      );
      authRepo.currentUser = cachedUser;
      await tokenStorage.saveUser(cachedUser);

      final neverResolves = Completer<ActivityOverviewBundle>();
      final repo = _ControlledOverviewActivityRepository(() => neverResolves.future);

      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: authRepo,
        activity: repo,
        group: MockGroupRepository(),
      );
      Injection.dataCache.bindOwner(uid);
      await Injection.dataCache.persistOverviewSnapshot(
        tokenStorage,
        uid,
        OverviewCacheSnapshot(
          summary: const ActivitySummaryModel(
            totalNetBalance: 250,
            youAreOwedTotal: 250,
            youOweTotal: 0,
            monthlySpending: 500,
            currency: 'INR',
            activeGroupsCount: 1,
            activeFriendsCount: 1,
          ),
          activities: const [],
          groups: [
            GroupModel(
              id: 'g1',
              name: 'Saved Group',
              groupType: 'TRIP',
              baseCurrency: 'INR',
              inviteCode: 'SAV95S',
              createdBy: uid,
              memberCount: 2,
              netBalance: 250,
            ),
          ],
          fetchedAt: DateTime.now().subtract(const Duration(minutes: 10)),
          currency: 'INR',
        ),
      );
      await Injection.dataCache.restorePersistedOverview(tokenStorage, uid);

      await tester.pumpWidget(
        MaterialApp(
          home: OverviewScreen(
            onExpenseTap: (_) {},
            onSettleUpTap: () {},
            onScanReceiptTap: () {},
            onAddExpenseTap: () {},
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text('Showing saved view • Waking server & syncing...'),
        findsOneWidget,
      );

      // Pump past the 95s cold-start watchdog timer and let widgets rebuild.
      await tester.pump(const Duration(seconds: 96));
      await tester.pumpAndSettle();

      // Waking banner MUST clear cleanly, never silently swallow its own timeout
      expect(
        find.text('Showing saved view • Waking server & syncing...'),
        findsNothing,
      );
      expect(
        find.text('Could not refresh latest balances. Showing saved view.'),
        findsOneWidget,
      );
      expect(find.text('Saved Group'), findsOneWidget);
      expect(repo.lastCancelToken?.isCancelled, isTrue);
    },
  );
}
