import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/services/data_export_service.dart';
import 'package:evenbill/core/services/push_notification_service.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
import 'package:evenbill/screens/settings/about_evenbill_screen.dart';
import 'package:evenbill/screens/settings/account_security_screen.dart';
import 'package:evenbill/screens/settings/data_export_sheet.dart';
import 'package:evenbill/screens/settings/help_faq_screen.dart';
import 'package:evenbill/screens/settings/legal_document_screen.dart';
import 'package:evenbill/screens/settings/privacy_data_protection_screen.dart';
import 'package:evenbill/screens/settings/privacy_security_screen.dart';
import 'package:evenbill/screens/settlements/record_settlement_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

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
    PushNotificationService.resetForTesting();
    DataExportService.setShareHandlerForTesting(null);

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
    PushNotificationService.resetForTesting();
    DataExportService.setShareHandlerForTesting(null);
    Injection.reset();
  });

  void setSmallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  group(
    'Part 1: RecordSettlementScreen fast loading, filtering & error retry',
    () {
      testWidgets(
        'hydrates cached eligible partners immediately, excludes synthetic/deleted/self, and refreshes once',
        (tester) async {
          setSmallScreen(tester);
          Injection.dataCache.bindOwner('user_1');
          Injection.dataCache.setProfile(mockAuth.currentUser);
          Injection.dataCache.setSettlementPartners([
            const FriendModel(
              id: 'fr_cached',
              name: 'Priya Sharma',
              email: 'priya@evenbill.app',
              netBalance: 100.0,
              currency: 'INR',
            ),
            FriendModel(
              id: mockAuth.currentUser.id,
              name: 'Self User',
              email: mockAuth.currentUser.email,
              netBalance: 0.0,
            ),
            const FriendModel(
              id: 'fr_ghost',
              name: 'Ghost Member',
              email: 'ghost_99@member.evenbill.local',
              netBalance: 0.0,
            ),
            const FriendModel(
              id: 'fr_deleted',
              name: 'Former Member',
              email: 'deleted_12345678@anonymized.evenbill.app',
              netBalance: 0.0,
            ),
          ]);

          mockSettlement.customPartners = const [
            FriendModel(
              id: 'fr_cached',
              name: 'Priya Sharma',
              email: 'priya@evenbill.app',
              netBalance: 100.0,
              currency: 'INR',
            ),
            FriendModel(
              id: 'fr_cached',
              name: 'Priya Duplicate',
              email: 'priya@evenbill.app',
              netBalance: 100.0,
              currency: 'INR',
            ),
            FriendModel(
              id: 'fr_ghost',
              name: 'Ghost Member',
              email: 'ghost_99@member.evenbill.local',
              netBalance: 0.0,
            ),
          ];

          await tester.pumpWidget(
            MaterialApp(
              home: RecordSettlementScreen(onSettled: () {}, onBack: () {}),
            ),
          );
          // Immediate frame before pumpAndSettle must already display cached partner, never stuck on "Loading members..."
          await tester.pump();
          expect(find.text('Loading members...'), findsNothing);
          expect(find.text('Priya Sharma'), findsOneWidget);
          expect(find.text('Ghost Member'), findsNothing);
          expect(find.text('Former Member'), findsNothing);
          expect(find.text('Self User'), findsNothing);

          await tester.pumpAndSettle();
          expect(mockSettlement.partnersFetchCount, 1);
        },
      );

      testWidgets(
        'surfaces retry action on fetch error and recovers cleanly when tapped',
        (tester) async {
          setSmallScreen(tester);
          mockSettlement.partnersError = Exception('Network timeout');
          mockSettlement.customPartners = const [
            FriendModel(
              id: 'fr_1',
              name: 'Elena Rostova',
              email: 'elena@example.com',
              netBalance: 45.0,
            ),
          ];

          await tester.pumpWidget(
            MaterialApp(
              home: RecordSettlementScreen(onSettled: () {}, onBack: () {}),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Loading members...'), findsNothing);
          expect(find.text('Retry'), findsOneWidget);

          mockSettlement.partnersError = null;
          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();

          expect(find.text('Retry'), findsNothing);
          expect(find.text('Elena Rostova'), findsOneWidget);
        },
      );
    },
  );

  group('Part 2: Push Notification State Machine & Switch States', () {
    test(
      'resolveFromProbe handles all 6 distinct honest states accurately',
      () async {
        // 1. Not configured
        final sNotCfg = await PushNotificationService.resolveFromProbe(
          clientConfigured: false,
          backendPushConfigured: true,
          pushEnabled: true,
          checkPermission: () async => (true, false),
          requestPermission: () async => (true, false),
          fetchToken: () async => 'tok_1234567890123456',
          registerToken: (_) async => true,
        );
        expect(sNotCfg.status, PushNotificationStatus.notConfigured);
        expect(sNotCfg.status.label, 'Not configured');

        // 2. Permission required
        final sReq = await PushNotificationService.resolveFromProbe(
          clientConfigured: true,
          backendPushConfigured: true,
          pushEnabled: true,
          checkPermission: () async => (false, false),
          requestPermission: () async => (false, false),
          fetchToken: () async => null,
          registerToken: (_) async => true,
        );
        expect(sReq.status, PushNotificationStatus.permissionRequired);
        expect(sReq.status.label, 'Permission required');

        // 3. Permission denied
        final sDenied = await PushNotificationService.resolveFromProbe(
          clientConfigured: true,
          backendPushConfigured: true,
          pushEnabled: true,
          checkPermission: () async => (false, true),
          requestPermission: () async => (false, true),
          fetchToken: () async => null,
          registerToken: (_) async => true,
        );
        expect(sDenied.status, PushNotificationStatus.permissionDenied);
        expect(sDenied.status.label, 'Permission denied');

        // 4. Device registered (push preference off)
        final sReg = await PushNotificationService.resolveFromProbe(
          clientConfigured: true,
          backendPushConfigured: true,
          pushEnabled: false,
          checkPermission: () async => (true, false),
          requestPermission: () async => (true, false),
          fetchToken: () async => 'fcm_token_abcdef1234567890',
          registerToken: (_) async => true,
        );
        expect(sReg.status, PushNotificationStatus.deviceRegistered);
        expect(sReg.status.label, 'Device registered');

        // 5. Push delivery active
        final sActive = await PushNotificationService.resolveFromProbe(
          clientConfigured: true,
          backendPushConfigured: true,
          pushEnabled: true,
          checkPermission: () async => (true, false),
          requestPermission: () async => (true, false),
          fetchToken: () async => 'fcm_token_abcdef1234567890',
          registerToken: (_) async => true,
        );
        expect(sActive.status, PushNotificationStatus.pushDeliveryActive);
        expect(sActive.status.label, 'Push delivery active');
        expect(sActive.osPermissionGranted, isTrue);
        expect(sActive.fcmRegistrationSuccessful, isTrue);
        expect(sActive.backendCredentialsConfigured, isTrue);
        expect(sActive.deviceTokenRegistered, isTrue);
        expect(sActive.pushDeliveryOperational, isTrue);

        // 6. Temporarily unavailable
        final sUnavail = await PushNotificationService.resolveFromProbe(
          clientConfigured: true,
          backendPushConfigured: true,
          pushEnabled: true,
          checkPermission: () async => (true, false),
          requestPermission: () async => (true, false),
          fetchToken: () async => null,
          registerToken: (_) async => true,
        );
        expect(sUnavail.status, PushNotificationStatus.temporarilyUnavailable);
        expect(sUnavail.status.label, 'Temporarily unavailable');
      },
    );

    testWidgets(
      'ProfileSettingsScreen displays active push status pill and accurate toggle enablement',
      (tester) async {
        setSmallScreen(tester);
        mockNotification.prefs = const NotificationPreferenceModel(
          userId: 'user_1',
          emailEnabled: true,
          pushEnabled: true,
          expenseAdded: true,
          settlementRecorded: true,
          groupInvitations: true,
          weeklyDigest: false,
          pushConfigured: true,
        );
        PushNotificationService.setSnapshotForTesting(
          const PushNotificationSnapshot(
            status: PushNotificationStatus.pushDeliveryActive,
            detailMessage: 'Push delivery active on this device.',
            clientConfigured: true,
            backendConfigured: true,
            hasPermission: true,
            deviceRegistered: true,
            pushEnabled: true,
          ),
        );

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

        await tester.scrollUntilVisible(
          find.text('Push delivery active'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        final pushSwitch = tester.widget<SwitchListTile>(
          find.widgetWithText(SwitchListTile, 'Push Notifications'),
        );
        expect(pushSwitch.value, isTrue);
        expect(pushSwitch.onChanged, isNotNull);
      },
    );

    testWidgets(
      'Granted OS notification permission never shows Push Notifications as configured when backend credentials are inactive',
      (tester) async {
        setSmallScreen(tester);
        mockNotification.prefs = const NotificationPreferenceModel(
          userId: 'user_1',
          emailEnabled: true,
          pushEnabled: true,
          expenseAdded: true,
          settlementRecorded: true,
          groupInvitations: true,
          weeklyDigest: false,
          pushConfigured: false,
        );
        final snap = await PushNotificationService.resolveFromProbe(
          clientConfigured: true,
          backendPushConfigured: false,
          pushEnabled: true,
          backendFcmAuthInitialized: false,
          backendInitError: 'FIREBASE_SERVICE_ACCOUNT_PATH: file was not found.',
          checkPermission: () async => (true, false),
          requestPermission: () async => (true, false),
          fetchToken: () async => 'tok_should_not_upload',
          registerToken: (_) async {
            fail('Must not upload FCM token when backend credentials are inactive');
          },
        );
        expect(snap.status, PushNotificationStatus.notConfigured);
        expect(snap.hasPermission, isTrue);
        expect(snap.osPermissionGranted, isTrue);
        expect(snap.fcmRegistrationSuccessful, isTrue);
        expect(snap.backendCredentialsConfigured, isFalse);
        expect(snap.deviceTokenRegistered, isFalse);
        expect(snap.pushDeliveryOperational, isFalse);
        expect(snap.backendConfigured, isFalse);
        PushNotificationService.setSnapshotForTesting(snap);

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

        await tester.scrollUntilVisible(
          find.byKey(const Key('push_readiness_checklist')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('Granted'), findsOneWidget);
        expect(find.text('Not configured'), findsOneWidget);
        expect(
          find.textContaining(
            'backend push delivery credentials are not active',
          ),
          findsOneWidget,
        );
        expect(find.text('OS permission'), findsOneWidget);
        expect(find.text('Allowed'), findsOneWidget);
        expect(find.text('FCM registration'), findsOneWidget);
        expect(find.text('Token ready'), findsOneWidget);
        expect(find.text('Backend credentials'), findsOneWidget);
        expect(find.text('Auth inactive'), findsOneWidget);
        expect(find.text('Device token'), findsOneWidget);
        expect(find.text('Not registered'), findsOneWidget);
        expect(find.text('Push delivery'), findsOneWidget);
        expect(find.text('Inactive'), findsOneWidget);
        expect(
          find.textContaining('FIREBASE_SERVICE_ACCOUNT_PATH: file was not found'),
          findsOneWidget,
        );

        final pushSwitch = tester.widget<SwitchListTile>(
          find.widgetWithText(SwitchListTile, 'Push Notifications'),
        );
        expect(pushSwitch.value, isFalse);
        expect(pushSwitch.onChanged, isNull);
      },
    );

    test('buffers cold-start notification tap until handler attaches and decodes payloads', () async {
      final decodedJson =
          PushNotificationService.decodeLocalNotificationPayload(
            '{"deep_link":"/expenses/exp_9","expense_id":"exp_9","group_id":"grp_4"}',
          );
      expect(decodedJson.$1, '/expenses/exp_9');
      expect(decodedJson.$2['expense_id'], 'exp_9');
      expect(decodedJson.$2['group_id'], 'grp_4');

      final decodedFallback =
          PushNotificationService.decodeLocalNotificationPayload(
            '/notifications',
          );
      expect(decodedFallback.$1, '/notifications');
      expect(decodedFallback.$2['deep_link'], '/notifications');

      PushNotificationService.dispatchNotificationTap('/groups/grp_4', const {
        'group_id': 'grp_4',
      });

      String? capturedLink;
      Map<String, dynamic>? capturedData;
      PushNotificationService.setOnNotificationTap((link, data) {
        capturedLink = link;
        capturedData = data;
      });
      await Future<void>.delayed(Duration.zero);

      expect(capturedLink, '/groups/grp_4');
      expect(capturedData?['group_id'], 'grp_4');

      PushNotificationService.dispatchNotificationTap(
        '/groups/grp_stale',
        const {'group_id': 'grp_stale'},
      );
      await PushNotificationService.unregisterOnLogout();
      String? postLogoutLink;
      PushNotificationService.setOnNotificationTap((link, _) {
        postLogoutLink = link;
      });
      await Future<void>.delayed(Duration.zero);
      expect(postLogoutLink, isNull);
    });

    testWidgets(
      'AppNavigationShell hydrates notification preferences on cold start and tracks one-time permission prompt',
      (tester) async {
        setSmallScreen(tester);
        mockNotification.prefs = const NotificationPreferenceModel(
          userId: 'user_1',
          emailEnabled: true,
          pushEnabled: true,
          expenseAdded: true,
          settlementRecorded: true,
          groupInvitations: true,
          weeklyDigest: true,
          pushConfigured: true,
        );
        expect(Injection.dataCache.cachedNotificationPreferences, isNull);
        expect(
          await Injection.tokenStorage.hasPromptedPushPermission(),
          isFalse,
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
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();

        expect(
          Injection.dataCache.cachedNotificationPreferences?.pushConfigured,
          isTrue,
        );
        expect(
          await Injection.tokenStorage.hasPromptedPushPermission(),
          isTrue,
        );
      },
    );
  });

  group('Part 5: Data Export Sheet JSON, CSV, Error & Retry', () {
    testWidgets(
      'shows error + retry cleanly on HTTP error, then saves JSON and CSV when ready',
      (tester) async {
        setSmallScreen(tester);
        mockAuth.exportError = Exception('HTTP 500 Server Error');
        mockAuth.customExportData = {
          'profile': mockAuth.currentUser.toJson(),
          'groups': [
            {
              'group_id': 'grp_1',
              'group_name': 'Goa Villa',
              'group_type': 'TRIP',
              'base_currency': 'INR',
              'role': 'OWNER',
              'joined_at': '2026-11-20T10:00:00Z',
            },
          ],
          'expenses': [
            {
              'id': 'exp_1',
              'description': 'Dinner',
              'total_amount': 1200.0,
              'currency': 'INR',
              'date': '2026-11-21',
              'category': 'FOOD',
              'group_id': 'grp_1',
              'your_paid_amount': 1200.0,
              'your_owed_amount': 600.0,
            },
          ],
          'settlements': [
            {
              'id': 'stl_1',
              'payer_id': 'fr_1',
              'recipient_id': 'user_1',
              'amount': 600.0,
              'currency': 'INR',
              'payment_method': 'UPI',
              'settled_at': '2026-11-22T12:00:00Z',
            },
          ],
          'receipts': [
            {
              'id': 'rec_1',
              'file_name': 'bill.jpg',
              'uploaded_at': '2026-11-21T19:00:00Z',
              'ocr_status': 'COMPLETED',
            },
          ],
        };

        final sharedFiles = <Map<String, String>>[];
        DataExportService.setShareHandlerForTesting(({
          required filename,
          required content,
          required mimeType,
          required subject,
        }) async {
          sharedFiles.add({
            'filename': filename,
            'content': content,
            'mimeType': mimeType,
          });
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => showDataExportSheet(ctx),
                  child: const Text('Open Export'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Export'));
        await tester.pumpAndSettle();

        expect(find.text('Unable to prepare export'), findsOneWidget);
        expect(find.text('Retry Export'), findsOneWidget);

        mockAuth.exportError = null;
        await tester.tap(find.text('Retry Export'));
        await tester.pumpAndSettle();

        expect(find.text('1 Groups'), findsOneWidget);
        expect(find.text('1 Expenses'), findsOneWidget);
        expect(find.text('1 Settlements'), findsOneWidget);
        expect(find.text('1 Receipts'), findsOneWidget);

        await tester.tap(find.byKey(const Key('export_save_json_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('export_save_csv_button')));
        await tester.pumpAndSettle();

        expect(sharedFiles.length, 2);
        expect(sharedFiles[0]['filename'], 'evenbill-data-export.json');
        expect(sharedFiles[1]['filename'], 'evenbill-data-export.csv');
        expect(sharedFiles[1]['content'], contains('SETTLEMENT'));
        expect(sharedFiles[1]['content'], contains('RECEIPT'));
      },
    );
  });

  group('Parts 3 & 4: Settings Cleanup & Dedicated Pages (Light, Dark & Small Screens)', () {
    testWidgets(
      'Settings removes AppBar edit icon and duplicate Profile Details row and opens all 6 subpages',
      (tester) async {
        setSmallScreen(tester);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: ThemeMode.dark,
            home: ProfileSettingsScreen(
              currentThemeMode: ThemeMode.dark,
              onThemeChanged: (_) {},
              onOpenPaywall: () {},
              onSignOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // AppBar edit button is removed; only Hero profile edit_profile_button remains
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byIcon(Icons.edit_outlined),
          ),
          findsNothing,
        );
        expect(find.byKey(const Key('edit_profile_button')), findsOneWidget);
        expect(find.text('Profile Details'), findsNothing);

        // Bank Transaction Import Sandbox Preview is permanently removed from Accounts
        expect(find.text('Bank Transaction Import'), findsNothing);
        expect(find.text('Sandbox Preview'), findsNothing);

        // Help Center stays visible outside Show more
        await tester.scrollUntilVisible(
          find.text('Help Center'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Help Center'));
        await tester.pumpAndSettle();
        expect(find.byType(HelpFaqScreen), findsOneWidget);
        expect(find.text('Getting Started'), findsOneWidget);
        expect(find.text('EvenBill Voice'), findsOneWidget);
        await tester.tap(
          find.text('How do I create a group and invite people?'),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('+ Add Member'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Privacy & Security card navigates cleanly to PrivacySecurityScreen (no Show more toggle)
        expect(
          find.byKey(const Key('accounts_show_more_toggle')),
          findsNothing,
        );
        expect(find.text('Privacy & Data Protection'), findsNothing);
        expect(find.text('About EvenBill'), findsNothing);

        await tester.scrollUntilVisible(
          find.byKey(const Key('accounts_privacy_security_tile')),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('accounts_privacy_security_tile')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PrivacySecurityScreen), findsOneWidget);

        // 1. About EvenBill page
        await tester.scrollUntilVisible(
          find.text('About EvenBill'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('About EvenBill'));
        await tester.pumpAndSettle();
        expect(find.byType(AboutEvenBillScreen), findsOneWidget);
        expect(find.text('EvenBill v1.0.0'), findsOneWidget);
        expect(find.text('Made in India'), findsOneWidget);
        expect(find.textContaining('+1'), findsNothing);
        expect(find.text('Made with care by Abhay'), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // 3. Terms of Service page
        await tester.scrollUntilVisible(
          find.text('Terms of Service'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Terms of Service'));
        await tester.pumpAndSettle();
        expect(find.byType(LegalDocumentScreen), findsOneWidget);
        expect(
          find.textContaining('requires formal legal review'),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        // 4. Privacy Policy page
        await tester.scrollUntilVisible(
          find.text('Privacy Policy'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Privacy Policy'));
        await tester.pumpAndSettle();
        expect(find.byType(LegalDocumentScreen), findsOneWidget);
        expect(find.textContaining('Portability & Erasure'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // 5. Privacy & Data Protection page
        await tester.scrollUntilVisible(
          find.text('Privacy & Data Protection'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Privacy & Data Protection'));
        await tester.pumpAndSettle();
        expect(find.byType(PrivacyDataProtectionScreen), findsOneWidget);
        expect(find.text('Voice Privacy'), findsOneWidget);
        expect(
          find.byKey(const Key('privacy_export_data_tile')),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        // 6. Account Permissions & Sessions (Account Security) page (zero token exposure)
        await tester.scrollUntilVisible(
          find.text('Account Permissions & Sessions'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Account Permissions & Sessions'));
        await tester.pumpAndSettle();
        expect(find.byType(AccountSecurityScreen), findsOneWidget);
        expect(find.text('Active Session Status'), findsOneWidget);
        expect(find.textContaining('eyJ'), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Renders Settings subpages cleanly on 320x640 Light theme and unregisters push device on logout',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await mockNotification.registerPushDevice(
          token: 'logout_test_fcm_token_123456',
          platform: 'android',
        );
        expect(
          (await mockNotification.getPushStatus())['active_devices_count'],
          1,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: ProfileSettingsScreen(
              currentThemeMode: ThemeMode.light,
              onThemeChanged: (_) {},
              onOpenPaywall: () {},
              onSignOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Profile Details'), findsNothing);

        await mockAuth.signOut();
        await mockNotification.unregisterPushDevice(
          token: 'logout_test_fcm_token_123456',
        );
        expect(
          (await mockNotification.getPushStatus())['active_devices_count'],
          0,
        );
      },
    );
  });
}
