import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/core/constants/api_constants.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/group_invitation_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/services/deep_link_service.dart';
import 'package:evenbill/core/services/push_notification_service.dart';
import 'package:evenbill/screens/auth/sign_in_screen.dart';
import 'package:evenbill/screens/groups/group_details_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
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

  setUp(() async {
    PushNotificationService.resetForTesting();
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
    await Injection.deepLinkService.resetForTesting();
  });

  tearDown(() async {
    PushNotificationService.resetForTesting();
    await Injection.deepLinkService.resetForTesting();
    Injection.reset();
  });

  void setMobileViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  group('Group Invitation Deep Links & Preview Workflows', () {
    test('DeepLinkService parses HTTPS App Links and custom join scheme while ignoring OAuth callbacks', () {
      final httpsInvite = DeepLinkService.parseGroupInviteUri(
        Uri.parse('https://evenbill-api.onrender.com/join/845JACLY'),
      );
      expect(httpsInvite, isNotNull);
      expect(httpsInvite!.inviteCode, '845JACLY');
      expect(httpsInvite.inviteToken, isNull);

      final emailInvite = DeepLinkService.parseGroupInviteUri(
        Uri.parse(
          'https://evenbill-api.onrender.com/join/845jacly?invite=tok_secret_99',
        ),
      );
      expect(emailInvite, isNotNull);
      expect(emailInvite!.inviteCode, '845JACLY');
      expect(emailInvite.inviteToken, 'tok_secret_99');

      expect(
        ApiConstants.groupInviteLink('845jacly'),
        'https://evenbill-api.onrender.com/join/845JACLY',
      );

      final unownedDomainInvite = DeepLinkService.parseGroupInviteUri(
        Uri.parse('https://evenbill.app/join/845JACLY'),
      );
      expect(unownedDomainInvite, isNull);

      final schemeInvite = DeepLinkService.parseGroupInviteUri(
        Uri.parse('com.evenbill.evenbill://join/APT404EB?invite=abc123'),
      );
      expect(schemeInvite, isNotNull);
      expect(schemeInvite!.inviteCode, 'APT404EB');
      expect(schemeInvite.inviteToken, 'abc123');

      final oauthUri = DeepLinkService.parseGroupInviteUri(
        Uri.parse('com.evenbill.evenbill://login-callback?code=pkce_123'),
      );
      expect(oauthUri, isNull);

      final badCode = DeepLinkService.parseGroupInviteUri(
        Uri.parse('https://evenbill-api.onrender.com/join/ab'),
      );
      expect(badCode, isNull);
    });

    testWidgets(
      'Unauthenticated user sees pending invite banner on SignIn, then joins via preview sheet into GroupDetailsScreen',
      (tester) async {
        setMobileViewport(tester);
        final target = mockGroup.groups.first;

        final captured = await Injection.deepLinkService.handleIncomingUri(
          Uri.parse(
            'https://evenbill-api.onrender.com/join/${target.inviteCode}',
          ),
        );
        expect(captured, isTrue);
        expect(
          Injection.deepLinkService.pendingInvite?.inviteCode,
          target.inviteCode,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SignInScreen(
              onSignInSuccess: () {},
              onNavigateToRegister: () {},
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('pending_group_invite_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('preview and join group (${target.inviteCode})'),
          findsOneWidget,
        );

        // User signs in -> AppNavigationShell opens preview sheet automatically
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

        expect(find.text('Group Invitation'), findsOneWidget);
        expect(find.text(target.name), findsWidgets);
        expect(
          find.byKey(const Key('invite_preview_join_button')),
          findsOneWidget,
        );
        expect(find.text('Join Group'), findsOneWidget);

        await tester.tap(find.byKey(const Key('invite_preview_join_button')));
        await tester.pumpAndSettle();

        // Navigates directly into the joined group's dashboard
        expect(find.byType(GroupDetailsScreen), findsOneWidget);
        expect(Injection.deepLinkService.pendingInvite, isNull);
      },
    );

    testWidgets(
      'Expired or revoked invitation preview prevents joining and offers manual code fallback',
      (tester) async {
        setMobileViewport(tester);
        mockGroup.customJoinPreviews['EXPIRED9'] = const GroupJoinPreviewModel(
          groupId: 'grp_1',
          groupName: 'Expired Trip',
          groupType: 'TRIP',
          baseCurrency: 'INR',
          inviteCode: 'EXPIRED9',
          memberCount: 2,
          alreadyMember: false,
          canJoin: false,
          invitationStatus: 'EXPIRED',
          message: 'This invitation has expired.',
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

        await Injection.deepLinkService.handleIncomingUri(
          Uri.parse(
            'https://evenbill-api.onrender.com/join/EXPIRED9?invite=tok_old',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Expired Trip'), findsOneWidget);
        expect(find.text('This invitation has expired.'), findsOneWidget);
        expect(find.text('Join Group'), findsNothing);
        expect(find.text('Enter Code Manually'), findsOneWidget);
      },
    );

    testWidgets(
      'Already-member preview offers Open Group without duplicate joining',
      (tester) async {
        setMobileViewport(tester);
        final target = mockGroup.groups.first;
        mockGroup.customJoinPreviews[target.inviteCode] = GroupJoinPreviewModel(
          groupId: target.id,
          groupName: target.name,
          groupType: target.groupType,
          baseCurrency: target.currency,
          inviteCode: target.inviteCode,
          memberCount: target.memberCount,
          alreadyMember: true,
          canJoin: true,
          invitationStatus: 'ALREADY_MEMBER',
          message: 'You are already a member of ${target.name}.',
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

        await Injection.deepLinkService.handleIncomingUri(
          Uri.parse(
            'https://evenbill-api.onrender.com/join/${target.inviteCode}',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Open Group'), findsOneWidget);
        await tester.tap(find.byKey(const Key('invite_preview_join_button')));
        await tester.pumpAndSettle();
        expect(find.byType(GroupDetailsScreen), findsOneWidget);
      },
    );
  });

  group('Simplified Single-Toggle Notification Settings', () {
    testWidgets(
      'Renders only one master Notifications toggle with zero category switches or technical file paths',
      (tester) async {
        setMobileViewport(tester);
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

        final masterSwitchFinder = find.byKey(
          const Key('master_notifications_switch'),
        );
        await tester.scrollUntilVisible(
          masterSwitchFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('NOTIFICATIONS'), findsOneWidget);
        expect(find.byType(SwitchListTile), findsOneWidget);
        expect(masterSwitchFinder, findsOneWidget);
        expect(find.text('Notifications enabled'), findsOneWidget);

        expect(find.text('Group Activity'), findsNothing);
        expect(find.text('Expense Updates'), findsNothing);
        expect(find.text('Settlement Updates'), findsNothing);
        expect(find.text('Friend Requests'), findsNothing);
        expect(find.text('Weekly Balance Digest'), findsNothing);
        expect(find.text('Device Notification Permission'), findsNothing);
        expect(find.text('Auth inactive'), findsNothing);
        expect(find.text('Not registered'), findsNothing);
        expect(find.text('Push delivery'), findsNothing);
        expect(find.textContaining('FIREBASE_SERVICE_ACCOUNT_PATH'), findsNothing);
        expect(find.textContaining('/etc/secrets'), findsNothing);

        // Disabling notifications calls updatePreferences(pushEnabled: false)
        await tester.tap(masterSwitchFinder);
        await tester.pumpAndSettle();
        expect(mockNotification.prefs.pushEnabled, isFalse);
      },
    );
  });
}
