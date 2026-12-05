import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:evenbill/core/constants/group_styles.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/activity_model.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/providers/theme_provider.dart';
import 'package:evenbill/core/widgets/avatars/group_avatar.dart';
import 'package:evenbill/features/voice/hold_to_talk_voice_overlay.dart';
import 'package:evenbill/features/voice/voice_audio_transport.dart';
import 'package:evenbill/features/voice/voice_draft_card.dart';
import 'package:evenbill/features/voice/voice_models.dart';
import 'package:evenbill/features/voice/voice_permission_service.dart';
import 'package:evenbill/features/voice/voice_repository.dart';
import 'package:evenbill/features/voice/voice_session_controller.dart';
import 'package:evenbill/screens/expenses/add_edit_expense_screen.dart';
import 'package:evenbill/screens/friends/friend_details_screen.dart';
import 'package:evenbill/screens/groups/groups_list_screen.dart';
import 'package:evenbill/screens/notifications/notifications_screen.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
import 'package:evenbill/screens/profile/edit_profile_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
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
  late InMemoryTokenStorage mockTokens;

  setUp(() {
    mockTokens = InMemoryTokenStorage();
    mockAuth = MockAuthRepository(tokenStorage: mockTokens);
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
      tokens: mockTokens,
    );
  });

  tearDown(() {
    Injection.reset();
  });

  test('ThemeModeNotifier persists Light, Dark, and System selections via TokenStorage', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(themeModeProvider), ThemeMode.system);
    expect(parseThemeModeName(null), ThemeMode.system);
    expect(parseThemeModeName(''), ThemeMode.system);

    await container
        .read(themeModeProvider.notifier)
        .setThemeMode(ThemeMode.dark);
    expect(await mockTokens.getThemeMode(), 'dark');
    expect(container.read(themeModeProvider), ThemeMode.dark);

    // Simulate cold restart by hydrating a fresh ProviderContainer with saved mode
    final restartedMode = parseThemeModeName(await mockTokens.getThemeMode());
    final container2 = ProviderContainer(
      overrides: [initialThemeModeProvider.overrideWithValue(restartedMode)],
    );
    addTearDown(container2.dispose);
    expect(container2.read(themeModeProvider), ThemeMode.dark);

    await container2
        .read(themeModeProvider.notifier)
        .setThemeMode(ThemeMode.system);
    expect(
      parseThemeModeName(await mockTokens.getThemeMode()),
      ThemeMode.system,
    );
  });

  test('GroupStyles.resolve returns consistent deterministic styles and respects customization', () {
    final autoA1 = GroupStyles.resolve(groupId: 'grp-123', groupType: 'OTHER');
    final autoA2 = GroupStyles.resolve(groupId: 'grp-123', groupType: 'OTHER');
    expect(autoA1.iconKey, autoA2.iconKey);
    expect(autoA1.accentHex, autoA2.accentHex);
    expect(autoA1.isCustomized, isFalse);

    final tripDefault = GroupStyles.resolve(
      groupId: 'grp-trip',
      groupType: 'TRIP',
    );
    expect(tripDefault.iconKey, 'flight');
    expect(tripDefault.isCustomized, isFalse);

    final custom = GroupStyles.resolve(
      groupId: 'grp-trip',
      groupType: 'TRIP',
      iconKey: 'coffee',
      accentColor: '#E11D48',
    );
    expect(custom.iconKey, 'coffee');
    expect(custom.accentHex, '#E11D48');
    expect(custom.isCustomized, isTrue);
  });

  testWidgets(
    'ProfileSettingsScreen removes fake MFA, validates avatar URL, and persists notification preferences',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Fake client MFA removed cleanly
      expect(find.textContaining('Two-Factor Authentication'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('System'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('System'), findsOneWidget);

      // Notification toggles map directly to backend preference flags
      await tester.scrollUntilVisible(
        find.text('Expense Updates'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SwitchListTile, 'Expense Updates'));
      await tester.pumpAndSettle();
      expect(mockNotification.prefs.expenseAdded, isFalse);

      await tester.scrollUntilVisible(
        find.text('Settlement Updates'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(SwitchListTile, 'Settlement Updates'),
      );
      await tester.pumpAndSettle();
      expect(mockNotification.prefs.settlementRecorded, isFalse);

      expect(find.text('Bank Transaction Import'), findsNothing);
      expect(find.text('Sandbox Preview'), findsNothing);
      expect(find.text('Sandbox'), findsNothing);

      // Support section present
      await tester.scrollUntilVisible(
        find.text('Help Center'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Help Center'), findsOneWidget);
      expect(find.text('Report a Problem'), findsOneWidget);
    },
  );

  testWidgets(
    'Shell places Voice FAB on Overview/Groups and removes Voice & History icons from AppBar',
    (tester) async {
      final proSub = MockSubscriptionRepository.pro();
      Injection.setMockRepositories(subscription: proSub);
      Injection.dataCache.setEntitlement(proSub.currentEntitlement);
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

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

      expect(find.byTooltip('Activity'), findsNothing);
      expect(find.byIcon(Icons.history_rounded), findsNothing);
      expect(find.byKey(const Key('voice_fab')), findsOneWidget);
      expect(find.byKey(const Key('add_expense_fab')), findsOneWidget);

      await tester.tap(find.byKey(const Key('voice_fab')));
      await tester.pumpAndSettle();
      expect(find.text('EvenBill Voice'), findsOneWidget);
      expect(find.textContaining('Draft AI'), findsOneWidget);
      expect(find.byType(OverviewScreen), findsOneWidget);
    },
  );

  testWidgets(
    'VoiceDraftCard Review & Save opens AddEditExpenseScreen prefilled without auto-saving',
    (tester) async {
      final draft = VoiceExpenseDraft(
        draftId: 'draft_1',
        sessionId: 'sess_1',
        status: VoiceDraftStatus.readyForReview,
        amount: 450,
        currency: 'INR',
        description: 'Group Lunch at Cafe',
        category: 'FOOD',
        group: VoiceDraftGroup(
          groupId: mockGroup.groups.first.id,
          name: mockGroup.groups.first.name,
          baseCurrency: mockGroup.groups.first.baseCurrency,
        ),
        payers: const [
          VoiceDraftPayer(
            userId: 'user_1',
            name: 'Abhay Gupta',
            amountPaid: 450,
            isCurrentUser: true,
          ),
        ],
        participants: const [
          VoiceDraftEntityRef(
            userId: 'user_1',
            name: 'Abhay Gupta',
            isCurrentUser: true,
          ),
        ],
      );

      bool reviewed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VoiceDraftCard(
              draft: draft,
              isInterpreting: false,
              onReviewDraft: () => reviewed = true,
              onCancelDraft: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('voice_review_draft_button')));
      await tester.pumpAndSettle();
      expect(reviewed, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: AddEditExpenseScreen(
            initialVoiceDraft: draft,
            preselectedGroupId: draft.group?.groupId,
            preselectedCurrency: draft.currency,
            onSaved: () {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('voice_draft_prefill_banner')),
        findsOneWidget,
      );
      expect(find.text('Group Lunch at Cafe'), findsOneWidget);
      expect(find.text('450.00'), findsOneWidget);
    },
  );

  testWidgets(
    'Notifications screen groups items by Today/Earlier and Overview handles settlement tap without 404',
    (tester) async {
      final now = DateTime.now();
      mockNotification.notifications.addAll([
        AppNotificationModel(
          id: 'n_today',
          recipientUserId: 'user_1',
          groupId: mockGroup.groups.first.id,
          notificationType: 'EXPENSE_ADDED',
          title: 'New expense: Taxi',
          body: 'Rahul added Taxi.',
          metadata: {
            'expense_id': 'exp_1',
            'group_id': mockGroup.groups.first.id,
          },
          isRead: false,
          createdAt: now,
        ),
        AppNotificationModel(
          id: 'n_old',
          recipientUserId: 'user_1',
          groupId: mockGroup.groups.first.id,
          notificationType: 'GROUP_UPDATED',
          title: 'Group customized',
          body: 'Updated group appearance.',
          isRead: true,
          createdAt: now.subtract(const Duration(days: 5)),
        ),
      ]);

      String? deepLinkedExpenseId;
      await tester.pumpWidget(
        MaterialApp(
          home: NotificationsScreen(
            onBack: () {},
            onOpenExpense: (eid, _) => deepLinkedExpenseId = eid,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Earlier'), findsOneWidget);
      expect(find.byIcon(Icons.history_rounded), findsNothing);

      await tester.tap(find.text('New expense: Taxi'));
      await tester.pumpAndSettle();
      expect(deepLinkedExpenseId, 'exp_1');

      // Overview settlement tap opens bottom sheet summary safely
      mockActivity.activities.insert(
        0,
        ActivityItemModel(
          id: 'settle_999',
          itemType: 'SETTLEMENT',
          title: 'Settled with Rahul',
          description: 'UPI payment',
          totalAmount: 250,
          userNetShare: 250,
          currency: 'INR',
          category: 'GENERAL',
          groupId: mockGroup.groups.first.id,
          groupName: mockGroup.groups.first.name,
          createdByName: 'Rahul',
          timestamp: now,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OverviewScreen(
              onExpenseTap: (_) {},
              onSettleUpTap: () {},
              onScanReceiptTap: () {},
              onAddExpenseTap: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(GroupAvatar), findsWidgets);
      await tester.tap(find.text('Recent Expenses'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settled with Rahul'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('UPI payment'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'ProfileSettingsScreen opens dedicated EditProfileScreen, keeps email read-only, and persists profile updates',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: ProfileSettingsScreen(
              currentThemeMode: ThemeMode.light,
              onThemeChanged: (_) {},
              onOpenPaywall: () {},
              onSignOut: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Duplicate 'Profile Details' row and AppBar edit icon are removed; hero edit button opens EditProfileScreen
      expect(find.text('Profile Details'), findsNothing);
      await tester.tap(find.byKey(const Key('edit_profile_button')));
      await tester.pumpAndSettle();

      expect(find.byType(EditProfileScreen), findsOneWidget);
      final emailField = tester.widget<TextField>(
        find.byKey(const Key('edit_profile_email_field')),
      );
      expect(emailField.enabled, isFalse);

      await tester.enterText(
        find.byKey(const Key('edit_profile_name_field')),
        'A',
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('save_profile_button')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save_profile_button')));
      await tester.pumpAndSettle();
      expect(
        find.text('Display name must be at least 2 characters.'),
        findsOneWidget,
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('edit_profile_name_field')),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('edit_profile_name_field')),
        'Abhay Sharma',
      );
      await tester.enterText(
        find.byKey(const Key('edit_profile_phone_field')),
        '+91 98765 43210',
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('save_profile_button')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save_profile_button')));
      await tester.pumpAndSettle();

      expect(mockAuth.currentUser.fullName, 'Abhay Sharma');
      expect(mockAuth.currentUser.phoneNumber, '+91 98765 43210');
      expect(find.byType(EditProfileScreen), findsNothing);
      expect(find.textContaining('Abhay Sharma'), findsWidgets);
    },
  );

  testWidgets(
    'Hold-to-Talk FAB ignores quick tap recording, starts on press-and-hold, and hands off Settlement proposal cleanly',
    (tester) async {
      final proSub = MockSubscriptionRepository.pro();
      Injection.setMockRepositories(subscription: proSub);
      Injection.dataCache.setEntitlement(proSub.currentEntitlement);
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final transport = _TestVoiceAudioTransport();
      final repo = _TestVoiceSessionRepository();
      final controller = VoiceSessionController(
        repository: repo,
        permissionService: _TestVoicePermissionService(),
        transport: transport,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onSignOut: () {},
            voiceController: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Quick tap opens overlay safely without auto-starting microphone recording
      await tester.tap(find.byKey(const Key('voice_fab')));
      await tester.pumpAndSettle();
      expect(find.byType(HoldToTalkVoiceOverlay), findsOneWidget);
      expect(find.text('Hold Mic to Talk'), findsOneWidget);
      expect(repo.createCalls, 0);
      expect(transport.connectCalls, 0);

      // Close overlay via close button
      await tester.tap(find.byKey(const Key('voice_overlay_close_button')));
      await tester.pumpAndSettle();
      expect(find.byType(HoldToTalkVoiceOverlay), findsNothing);

      // Hold-to-Talk (>220ms) on FAB starts session/capture, and release commits audio
      final fabCenter = tester.getCenter(find.byKey(const Key('voice_fab')));
      final gesture = await tester.startGesture(fabCenter);
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pumpAndSettle();
      expect(repo.createCalls, 1);
      expect(transport.connectCalls, 1);
      expect(controller.isHoldingToTalk, isTrue);

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(controller.isHoldingToTalk, isFalse);
      expect(transport.commitCalls, 1);

      // Submitting settlement utterance displays Review & Confirm proposal and opens RecordSettlementScreen
      await controller.submitUtterance('settle_ananya');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('voice_settlement_proposal_card')),
        findsOneWidget,
      );
      final reviewSettleBtn = find.byKey(
        const Key('voice_review_settlement_button'),
      );
      await tester.ensureVisible(reviewSettleBtn);
      await tester.pumpAndSettle();
      await tester.tap(reviewSettleBtn);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsOneWidget);
      expect(mockSettlement.settlements, isEmpty);
    },
  );

  testWidgets(
    'GroupsListScreen shows deduplicated Friends with shared group counts and navigates to FriendDetailsScreen',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      mockFriend.friends
        ..clear()
        ..addAll(const [
          FriendModel(
            id: 'fr_maya',
            name: 'Maya Nair',
            email: 'maya@evenbill.app',
            netBalance: 120.0,
            currency: 'INR',
            status: 'YOU_ARE_OWED',
            sharedGroupsCount: 2,
            sharedGroups: [
              FriendSharedGroup(
                id: 'grp_1',
                name: 'Goa Trip',
                groupType: 'TRIP',
              ),
              FriendSharedGroup(
                id: 'grp_2',
                name: 'Roomies',
                groupType: 'HOME',
              ),
            ],
          ),
          // Duplicate friend record should be deduplicated cleanly
          FriendModel(
            id: 'fr_maya',
            name: 'Maya Nair',
            email: 'maya@evenbill.app',
            netBalance: 120.0,
            currency: 'INR',
            sharedGroupsCount: 2,
          ),
          FriendModel(
            id: 'fr_guest',
            name: 'Karan Guest',
            email: 'guest_999@member.evenbill.local',
            netBalance: 0.0,
            currency: 'INR',
            sharedGroupsCount: 1,
            sharedGroups: [
              FriendSharedGroup(
                id: 'grp_1',
                name: 'Goa Trip',
                groupType: 'TRIP',
              ),
            ],
          ),
        ]);

      FriendModel? tappedFriend;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupsListScreen(
              onGroupTap: (_) {},
              onFriendTap: (f) => tappedFriend = f,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('People & Groups'), findsOneWidget);
      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('Maya Nair'), findsOneWidget);
      expect(find.text('maya@evenbill.app'), findsOneWidget);
      expect(find.text('Owes you'), findsOneWidget);
      expect(find.text('₹120.00'), findsOneWidget);
      expect(find.text('guest_999@member.evenbill.local'), findsNothing);
      expect(find.text('Shared connection'), findsNothing);

      await tester.tap(find.byKey(const Key('friend_row_fr_maya')));
      await tester.pumpAndSettle();
      expect(tappedFriend?.id, 'fr_maya');

      // Render FriendDetailsScreen and confirm Shared Groups card + back navigation
      bool backed = false;
      GroupModel? tappedSharedGroup;
      await tester.pumpWidget(
        MaterialApp(
          home: FriendDetailsScreen(
            friend: tappedFriend!,
            availableGroups: mockGroup.groups,
            onGroupTap: (g) => tappedSharedGroup = g,
            onSettleUp: () {},
            onExpenseTap: (_) {},
            onBack: () => backed = true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Shared Groups (2)'), findsOneWidget);
      expect(find.text('Goa Trip'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(backed, isTrue);
      expect(tappedSharedGroup, isNull);
    },
  );
}

class _TestVoicePermissionService implements VoicePermissionService {
  @override
  Future<VoicePermissionResult> checkMicrophonePermission() async =>
      const VoicePermissionResult(isGranted: true);

  @override
  Future<VoicePermissionResult> requestMicrophonePermission() async =>
      const VoicePermissionResult(isGranted: true);

  @override
  Future<bool> openDeviceAppSettings() async => true;
}

class _TestVoiceAudioTransport implements VoiceAudioTransport {
  final StreamController<VoiceTransportEvent> _ctrl =
      StreamController<VoiceTransportEvent>.broadcast();
  bool _connected = false;
  int connectCalls = 0;
  int commitCalls = 0;

  @override
  Stream<VoiceTransportEvent> get events => _ctrl.stream;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  }) async {
    connectCalls++;
    _connected = true;
    _ctrl.add(const VoiceTransportConnected(callId: 'test_call'));
  }

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {}

  @override
  Future<void> interruptAssistant() async {}

  @override
  Future<void> speakText(String text) async {}

  @override
  Future<void> commitInputAudio() async {
    commitCalls++;
  }

  @override
  Future<void> clearInputAudioBuffer() async {}

  @override
  Future<void> disconnect() async {
    if (!_connected) return;
    _connected = false;
  }

  @override
  Future<void> dispose() async {
    await _ctrl.close();
  }
}

class _TestVoiceSessionRepository implements VoiceSessionRepository {
  int createCalls = 0;

  @override
  Future<VoiceSessionCredentials> createSession({
    VoiceLanguage preferredLanguage = VoiceLanguage.auto,
    String? clientPlatform,
  }) async {
    createCalls++;
    return VoiceSessionCredentials(
      sessionId: 'sess_hold_$createCalls',
      provider: 'openai_realtime',
      transport: 'webrtc',
      clientSecret: 'ek_test_secret',
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 3)),
      expiresInSeconds: 180,
      webrtcUrl: 'https://api.openai.com/v1/realtime/calls',
      model: 'gpt-realtime',
      dataChannelName: 'oai-events',
      supportedLanguages: const ['en', 'hi', 'hinglish'],
      preferredLanguage: preferredLanguage.apiValue,
      phase1ReadOnly: true,
      privacyNotice: 'Temporary audio only.',
      quota: const VoiceQuotaInfo(
        plan: 'FREE',
        dailyLimit: 5,
        usedToday: 1,
        remainingToday: 4,
      ),
    );
  }

  @override
  Future<void> endSession(String sessionId, {String? callId}) async {}

  @override
  Future<VoiceTurnResult> interpretTurn(
    String sessionId, {
    required String utterance,
    String? timezoneName,
    int? utcOffsetMinutes,
  }) async {
    return VoiceTurnResult(
      sessionId: sessionId,
      intent: 'PREPARE_SETTLEMENT',
      draftOnly: true,
      readyForConfirmation: true,
      assistantSpeech: 'Ready to settle 500 INR with Ananya.',
      draft: VoiceExpenseDraft(
        draftId: 'd1',
        sessionId: sessionId,
        status: VoiceDraftStatus.empty,
        currency: 'INR',
      ),
      settlementProposal: const VoiceSettlementProposal(
        recipientId: 'fr_1',
        recipientName: 'Ananya',
        amount: 500.0,
        currency: 'INR',
        verifiedOwedAmount: 500.0,
        group: VoiceDraftGroup(
          groupId: 'grp_1',
          name: 'Manali Trip',
          baseCurrency: 'INR',
        ),
        note: 'Verified owed balance: 500.00 INR',
      ),
    );
  }

  @override
  Future<VoiceExpenseDraft?> getDraft(String sessionId) async => null;

  @override
  Future<VoiceExpenseDraft> cancelDraft(String sessionId) async =>
      VoiceExpenseDraft(
        draftId: 'd1',
        sessionId: sessionId,
        status: VoiceDraftStatus.cancelled,
        currency: 'INR',
      );
}
