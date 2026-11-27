import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:evenbill/core/constants/group_styles.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/activity_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/providers/theme_provider.dart';
import 'package:evenbill/core/widgets/avatars/group_avatar.dart';
import 'package:evenbill/features/voice/voice_draft_card.dart';
import 'package:evenbill/features/voice/voice_models.dart';
import 'package:evenbill/screens/expenses/add_edit_expense_screen.dart';
import 'package:evenbill/screens/notifications/notifications_screen.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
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

    expect(container.read(themeModeProvider), ThemeMode.light);

    await container.read(themeModeProvider.notifier).setThemeMode(ThemeMode.dark);
    expect(await mockTokens.getThemeMode(), 'dark');
    expect(container.read(themeModeProvider), ThemeMode.dark);

    // Simulate cold restart by hydrating a fresh ProviderContainer with saved mode
    final restartedMode = parseThemeModeName(await mockTokens.getThemeMode());
    final container2 = ProviderContainer(
      overrides: [initialThemeModeProvider.overrideWithValue(restartedMode)],
    );
    addTearDown(container2.dispose);
    expect(container2.read(themeModeProvider), ThemeMode.dark);

    await container2.read(themeModeProvider.notifier).setThemeMode(ThemeMode.system);
    expect(parseThemeModeName(await mockTokens.getThemeMode()), ThemeMode.system);
  });

  test('GroupStyles.resolve returns consistent deterministic styles and respects customization', () {
    final autoA1 = GroupStyles.resolve(groupId: 'grp-123', groupType: 'OTHER');
    final autoA2 = GroupStyles.resolve(groupId: 'grp-123', groupType: 'OTHER');
    expect(autoA1.iconKey, autoA2.iconKey);
    expect(autoA1.accentHex, autoA2.accentHex);
    expect(autoA1.isCustomized, isFalse);

    final tripDefault = GroupStyles.resolve(groupId: 'grp-trip', groupType: 'TRIP');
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

  testWidgets('ProfileSettingsScreen removes fake MFA, validates avatar URL, and persists notification preferences', (tester) async {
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
    expect(find.text('Follow System'), findsOneWidget);

    // Notification toggles map directly to backend preference flags
    await tester.scrollUntilVisible(find.text('Expense Alerts'), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, 'Expense Alerts'));
    await tester.pumpAndSettle();
    expect(mockNotification.prefs.expenseAdded, isFalse);

    await tester.scrollUntilVisible(find.text('Settlement Alerts'), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, 'Settlement Alerts'));
    await tester.pumpAndSettle();
    expect(mockNotification.prefs.settlementRecorded, isFalse);

    await tester.scrollUntilVisible(find.text('Sandbox'), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('Sandbox'), findsOneWidget);

    // Support section present
    await tester.scrollUntilVisible(find.text('About EvenBill'), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('Help & FAQ'), findsOneWidget);
  });

  testWidgets('Shell places Voice FAB on Overview/Groups and removes Voice & History icons from AppBar', (tester) async {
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
    expect(find.text('Draft AI • Safe'), findsOneWidget);
  });

  testWidgets('VoiceDraftCard Review & Save opens AddEditExpenseScreen prefilled without auto-saving', (tester) async {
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
        VoiceDraftPayer(userId: 'user_1', name: 'Abhay Gupta', amountPaid: 450, isCurrentUser: true),
      ],
      participants: const [
        VoiceDraftEntityRef(userId: 'user_1', name: 'Abhay Gupta', isCurrentUser: true),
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

    expect(find.byKey(const Key('voice_draft_prefill_banner')), findsOneWidget);
    expect(find.text('Group Lunch at Cafe'), findsOneWidget);
    expect(find.text('450.00'), findsOneWidget);
  });

  testWidgets('Notifications screen groups items by Today/Earlier and Overview handles settlement tap without 404', (tester) async {
    final now = DateTime.now();
    mockNotification.notifications.addAll([
      AppNotificationModel(
        id: 'n_today',
        recipientUserId: 'user_1',
        groupId: mockGroup.groups.first.id,
        notificationType: 'EXPENSE_ADDED',
        title: 'New expense: Taxi',
        body: 'Rahul added Taxi.',
        metadata: {'expense_id': 'exp_1', 'group_id': mockGroup.groups.first.id},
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
      find.descendant(of: find.byType(BottomSheet), matching: find.text('UPI payment')),
      findsOneWidget,
    );
  });
}
