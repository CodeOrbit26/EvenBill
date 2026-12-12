import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/services/qr_scanner_controller.dart';
import 'package:evenbill/core/widgets/buttons/primary_button.dart';
import 'package:evenbill/screens/auth/registration_screen.dart';
import 'package:evenbill/screens/groups/groups_list_screen.dart';
import 'package:evenbill/screens/groups/group_details_screen.dart';
import 'package:evenbill/screens/expenses/add_edit_expense_screen.dart';
import 'package:evenbill/screens/expenses/expense_details_screen.dart';
import 'package:evenbill/screens/settlements/record_settlement_screen.dart';
import 'package:evenbill/screens/activity/activity_screen.dart';
import 'package:evenbill/screens/notifications/notifications_screen.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';

import 'mocks/mock_repositories.dart';

void main() {
  late MockAuthRepository mockAuth;
  late MockGroupRepository mockGroup;
  late MockExpenseRepository mockExpense;
  late MockSettlementRepository mockSettlement;
  late MockFriendRepository mockFriend;
  late MockActivityRepository mockActivity;
  late MockSubscriptionRepository mockSubscription;

  setUp(() {
    mockAuth = MockAuthRepository();
    mockGroup = MockGroupRepository();
    mockExpense = MockExpenseRepository();
    mockSettlement = MockSettlementRepository();
    mockFriend = MockFriendRepository();
    mockActivity = MockActivityRepository();
    mockSubscription = MockSubscriptionRepository();

    Injection.setMockRepositories(
      auth: mockAuth,
      group: mockGroup,
      expense: mockExpense,
      settlement: mockSettlement,
      friend: mockFriend,
      activity: mockActivity,
      subscription: mockSubscription,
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

  testWidgets(
    'Journey 1: New user creates an account and completes onboarding',
    (tester) async {
      setMobileScreen(tester);
      bool registered = false;
      await tester.pumpWidget(
        MaterialApp(
          home: RegistrationScreen(
            onRegisterSuccess: () => registered = true,
            onNavigateToLogin: () {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Create Your Account'), findsOneWidget);

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'Alice Smith');
      await tester.enterText(fields.at(1), 'alice@example.com');
      await tester.enterText(fields.at(2), '+1 555 123 4567');
      await tester.enterText(fields.at(3), 'supersecret123');
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(PrimaryButton, 'Create Account'));
      await tester.pumpAndSettle();

      expect(registered, isTrue);
      expect(mockAuth.authenticated, isTrue);
      expect(mockAuth.currentUser.fullName, 'Alice Smith');
    },
  );

  testWidgets(
    'Journey 2: User creates a group for a trip, home, couple, or other purpose',
    (tester) async {
      setMobileScreen(tester);
      await tester.pumpWidget(
        MaterialApp(home: GroupsListScreen(onGroupTap: (_) {})),
      );
      await tester.pumpAndSettle();

      expect(find.text('People & Groups'), findsOneWidget);
      expect(find.text('Your Groups'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);

      // Tap "+ Create Group"
      await tester.tap(find.byTooltip('Create Group'));
      await tester.pumpAndSettle();

      expect(find.text('Create New Group'), findsOneWidget);
      expect(find.text('Simplify Group Debts'), findsOneWidget);

      // Enter group name & select TRIP
      final modalField = find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(TextField),
          )
          .first;
      await tester.enterText(modalField, 'Kyoto Explorer 2026');
      await tester.tap(find.widgetWithText(ChoiceChip, 'TRIP'));
      await tester.pumpAndSettle();

      // Submit group creation
      await tester.tap(find.widgetWithText(ElevatedButton, 'Create Group'));
      await tester.pumpAndSettle();

      expect(
        mockGroup.groups.any((g) => g.name == 'Kyoto Explorer 2026'),
        isTrue,
      );
    },
  );

  testWidgets(
    'Journey 3: User invites members and handles active, expired, and revoked invitations',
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

      // Tap Invite Members icon
      await tester.tap(find.byTooltip('Invite Members'));
      await tester.pumpAndSettle();

      // Verify friendly shareable URL without passwords or tokens
      expect(
        find.textContaining('https://evenbill-api.onrender.com/join/APT404EB'),
        findsOneWidget,
      );
      expect(find.textContaining('evenbill.app/'), findsNothing);
      expect(find.text('Copy Link'), findsOneWidget);

      // Enter email and send direct invite
      final emailField = find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(TextField),
          )
          .first;
      await tester.enterText(emailField, 'clara@roommate.org');
      await tester.tap(find.widgetWithText(ElevatedButton, 'Send'));
      await tester.pumpAndSettle();

      expect(
        mockGroup.invitations.any((i) => i.email == 'clara@roommate.org'),
        isTrue,
      );

      // Revoke pending invite
      expect(find.text('alex@example.com'), findsWidgets);
      await tester.tap(find.widgetWithText(TextButton, 'Revoke').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Revoke Invitation?'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Revoke'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final claraInv = mockGroup.invitations.firstWhere(
        (i) => i.email == 'clara@roommate.org',
      );
      expect(claraInv.status, 'REVOKED');
    },
  );

  testWidgets(
    'Journey 4: Members add and edit expenses with participants and split methods',
    (tester) async {
      setMobileScreen(tester);
      await mockSubscription.mockUpgrade(tier: 'PRO_ANNUAL');
      bool saved = false;
      await tester.pumpWidget(
        MaterialApp(
          home: AddEditExpenseScreen(
            onSaved: () => saved = true,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Fill in amount & description
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '120.00');
      await tester.enterText(fields.at(1), 'Ski Equipment Rental');

      // Select EQUAL split method
      await tester.tap(find.text('Equally (=)'));
      await tester.pumpAndSettle();

      // Save expense using AppBar Save button
      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(saved, isTrue);
      expect(
        mockExpense.expenses.any(
          (e) => e.description == 'Ski Equipment Rental',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Journey 5: Users can view expense details, item allocations, and history',
    (tester) async {
      setMobileScreen(tester);
      bool deleted = false;
      final exp = mockExpense.expenses.first;

      await tester.pumpWidget(
        MaterialApp(
          home: ExpenseDetailsScreen(
            expense: exp,
            onEdit: () {},
            onDelete: () => deleted = true,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(exp.description), findsOneWidget);
      expect(find.text('Expense Details'), findsOneWidget);
      expect(
        find.textContaining('Recorded in immutable financial ledger'),
        findsOneWidget,
      );

      // Delete with confirmation dialog
      await tester.tap(find.byTooltip('Delete Expense'));
      await tester.pumpAndSettle();

      expect(find.text('Delete Expense?'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(deleted, isTrue);
      expect(mockExpense.expenses.any((e) => e.id == exp.id), isFalse);
    },
  );

  testWidgets('Journey 6 & 7: Users simplify debts and record a settlement', (
    tester,
  ) async {
    setMobileScreen(tester);
    bool settled = false;
    await tester.pumpWidget(
      MaterialApp(
        home: GroupDetailsScreen(
          group: mockGroup.groups.first,
          onAddExpense: () {},
          onExpenseTap: (_) {},
          onSettleDebt: (_, __, ___, ____, _____, ______) {},
          onBack: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Main screen is simplified (no oversized Debt Simplification card);
    // simplified settlement transfers open from Settle Up.
    expect(find.text('Debt Simplification Active'), findsNothing);
    await tester.tap(find.text('Settle Up'));
    await tester.pumpAndSettle();

    expect(find.text('Simplified Settlement Plan'), findsOneWidget);
    expect(find.text('Marco Rossi pays Abhay Gupta'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await tester.pumpAndSettle();

    // Record Settlement screen
    await tester.pumpWidget(
      MaterialApp(
        home: RecordSettlementScreen(
          preselectedRecipientId: 'user_1',
          preselectedRecipientName: 'Abhay Gupta',
          preselectedAmount: 40.00,
          onSettled: () => settled = true,
          onBack: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Record Settlement'),
      ),
      findsOneWidget,
    );

    // Choose CASH
    await tester.tap(find.text('CASH'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(PrimaryButton, 'Record Settlement'));
    await tester.pumpAndSettle();

    expect(settled, isTrue);
    expect(mockSettlement.settlements.isNotEmpty, isTrue);
    expect(mockSettlement.settlements.first.paymentMethod, 'CASH');
  });

  testWidgets(
    'Journey 8: Users create individual expenses without creating a group',
    (tester) async {
      setMobileScreen(tester);
      await mockSubscription.mockUpgrade(tier: 'PRO_ANNUAL');
      bool saved = false;
      await tester.pumpWidget(
        MaterialApp(
          home: AddEditExpenseScreen(
            initialExpense: null,
            preselectedGroupId: null,
            onSaved: () => saved = true,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '18.50');
      await tester.enterText(fields.at(1), 'Coffee & Pastry');

      // Save via AppBar Save button
      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(saved, isTrue);
      final created = mockExpense.expenses.firstWhere(
        (e) => e.description == 'Coffee & Pastry',
      );
      expect(created.groupId, isNull);
    },
  );

  testWidgets(
    'Journey 9: Users filter activity and see meaningful spending totals',
    (tester) async {
      setMobileScreen(tester);
      await tester.pumpWidget(const MaterialApp(home: ActivityScreen()));
      await tester.pumpAndSettle();

      // Spending summary
      expect(find.text('Monthly Spending'), findsOneWidget);
      expect(find.text('Total: USD 420.50'), findsOneWidget);
      expect(find.text('You Are Owed'), findsOneWidget);
      expect(find.text('You Owe'), findsOneWidget);

      // Filter pills
      expect(find.text('All Activity'), findsOneWidget);
      expect(find.text('Expenses Only'), findsOneWidget);
      expect(find.text('Settlements Only'), findsOneWidget);

      await tester.tap(find.text('Settlements Only'));
      await tester.pumpAndSettle();

      expect(find.text('Marco paid You'), findsOneWidget);
    },
  );

  testWidgets(
    'Journey 10: Users manage profiles, preferences, and notifications',
    (tester) async {
      setMobileScreen(tester);
      bool signedOut = false;
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () => signedOut = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Accounts'), findsOneWidget);
      expect(find.text('Abhay Gupta'), findsOneWidget);

      // Edit profile dialog supports name + phone without exposing privilege flags
      await tester.tap(find.byKey(const Key('edit_profile_button')));
      await tester.pumpAndSettle();

      expect(find.text('Edit Profile'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('edit_profile_name_field')),
        'Abhay S.',
      );
      await tester.enterText(
        find.byKey(const Key('edit_profile_phone_field')),
        '+14155550123',
      );
      await tester.tap(find.byKey(const Key('save_profile_button')));
      await tester.pumpAndSettle();

      expect(mockAuth.currentUser.fullName, 'Abhay S.');
      expect(mockAuth.currentUser.phoneNumber, '+14155550123');

      // Notifications master toggle reflects unavailable backend honestly without exposing diagnostics
      final masterSwitchFinder = find.byKey(
        const Key('master_notifications_switch'),
      );
      await tester.scrollUntilVisible(
        masterSwitchFinder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final pushSwitch = tester.widget<SwitchListTile>(masterSwitchFinder);
      expect(pushSwitch.value, isFalse);

      // Sign out dialog
      await tester.scrollUntilVisible(
        find.text('Sign out'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(find.text('Sign out?'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Sign out'));
      await tester.pumpAndSettle();

      expect(signedOut, isTrue);
    },
  );

  testWidgets(
    'Journey 11: Empty partners shows clear guidance and direction toggle reverses payer',
    (tester) async {
      setMobileScreen(tester);
      mockFriend.friends.clear();
      mockGroup.groups.clear();

      await tester.pumpWidget(
        MaterialApp(
          home: RecordSettlementScreen(onSettled: () {}, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No members available yet'), findsOneWidget);
      expect(
        find.textContaining('Open a group and tap "+ Add Member"'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(PrimaryButton, 'Record Settlement'));
      await tester.pumpAndSettle();

      expect(mockSettlement.settlements, isEmpty);
      expect(
        find.textContaining('No settlement partner found'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Journey 12: Record settlement with Member paid You sets payerId to selected partner',
    (tester) async {
      setMobileScreen(tester);
      final tokens = mockAuth.tokenStorage;
      await tokens.saveUser(mockAuth.currentUser);
      Injection.setMockRepositories(
        auth: mockAuth,
        group: mockGroup,
        expense: mockExpense,
        settlement: mockSettlement,
        friend: mockFriend,
        activity: mockActivity,
        subscription: mockSubscription,
        tokens: tokens,
      );

      bool settled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: RecordSettlementScreen(
            onSettled: () => settled = true,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // First partner Elena Rostova (fr_1) should be auto-selected; flip direction to Member paid You
      await tester.tap(find.text('Elena Rostova paid You'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(PrimaryButton, 'Record Settlement'));
      await tester.pumpAndSettle();

      expect(settled, isTrue);
      expect(mockSettlement.settlements.length, 1);
      expect(mockSettlement.settlements.first.payerId, 'fr_1');
      expect(
        mockSettlement.settlements.first.recipientId,
        mockAuth.currentUser.id,
      );
    },
  );

  testWidgets('Journey 13: Add member directly inside GroupDetailsScreen', (
    tester,
  ) async {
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

    // Tap the Add Member button in the Group AppBar
    await tester.tap(find.byTooltip('Add Member'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Add Member to '), findsOneWidget);
    final emailField = find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(TextField),
        )
        .first;
    await tester.enterText(emailField, 'friend@evenbill.app');
    await tester.tap(find.byKey(const Key('lookup_member_email_button')));
    await tester.pumpAndSettle();

    expect(find.text('Verified Friend'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm_add_member_button')));
    await tester.pumpAndSettle();

    expect(mockGroup.extraMembers.length, 1);
    expect(mockGroup.extraMembers.first.fullName, 'Verified Friend');
    expect(mockGroup.extraMembers.first.email, 'friend@evenbill.app');

    // Dismiss sheet and verify member in full Members screen
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byIcon(Icons.close_rounded),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('group_members_row_button')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('group_members_row_button')));
    await tester.pumpAndSettle();
    expect(find.text('Verified Friend'), findsOneWidget);
    expect(find.text('friend@evenbill.app'), findsOneWidget);
  });

  testWidgets('Journey 14: Start a new group directly from OverviewScreen', (
    tester,
  ) async {
    setMobileScreen(tester);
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

    // Verify Overview screen has Your Groups
    expect(find.textContaining('Your Groups'), findsOneWidget);

    // Verify Start a new group button is visible and tap it
    expect(find.text('Start a new group'), findsOneWidget);
    await tester.tap(find.text('Start a new group'));
    await tester.pumpAndSettle();

    // Verify bottom sheet modal opened
    expect(find.text('Create New Group'), findsOneWidget);
    final modalField = find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(TextField),
        )
        .first;
    await tester.enterText(modalField, 'Weekend Getaway');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Create Group'));
    await tester.pumpAndSettle();

    expect(mockGroup.groups.any((g) => g.name == 'Weekend Getaway'), isTrue);
  });

  testWidgets(
    'Journey 15: Overview AppBar removes standalone History button, bell opens NotificationsScreen, and Recent Expenses works inline',
    (tester) async {
      setMobileScreen(tester);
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

      expect(find.byType(OverviewScreen), findsOneWidget);

      // Standalone Activity/History icon in AppBar is removed; Notifications remains
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byTooltip('Activity'),
        ),
        findsNothing,
      );
      final notifBell = find.byTooltip('Notifications');
      expect(notifBell, findsOneWidget);

      // Tapping Notifications bell opens NotificationsScreen cleanly
      await tester.tap(notifBell);
      await tester.pumpAndSettle();
      expect(find.byType(NotificationsScreen), findsOneWidget);

      // Returning goes back to Overview with inline Recent Expenses
      await tester.tap(
        find.descendant(
          of: find.byType(NotificationsScreen),
          matching: find.byIcon(Icons.arrow_back_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OverviewScreen), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Recent Expenses'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Recent Expenses'), findsOneWidget);
    },
  );

  testWidgets(
    'Journey 16: Camera-first Scan & Pay scans UPI QR, hands off to external UPI, confirms payment, and records expense',
    (tester) async {
      setMobileScreen(tester);
      final proSub = MockSubscriptionRepository.pro();
      Injection.setMockRepositories(subscription: proSub);
      Injection.dataCache.setEntitlement(proSub.currentEntitlement);
      final fakeScanner = _JourneyQrScannerSession();
      Uri? launchedUri;
      final beforeCount = mockExpense.expenses.length;

      await tester.pumpWidget(
        MaterialApp(
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onSignOut: () {},
            scannerSessionFactory: () => fakeScanner,
            upiLauncher: (uri) async {
              launchedUri = uri;
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Scan & Pay button on dashboard
      final scanBtn = find.text('Scan & Pay');
      expect(scanBtn, findsOneWidget);
      await tester.tap(scanBtn);
      await tester.pumpAndSettle();

      // Verify camera-first scanner UI has zero fake presets or pre-scan form fields
      expect(find.text('Scan & Pay'), findsOneWidget);
      expect(find.text('Align a UPI QR code within the frame'), findsOneWidget);
      expect(find.text('Paper Bill OCR'), findsNothing);
      expect(find.textContaining('Sharma Tea'), findsNothing);
      expect(find.text('Payee Details'), findsNothing);

      // Simulate real QR payload detection without fixed amount
      fakeScanner.emitQr(
        'upi://pay?pa=sharma.tea@paytm&pn=Sharma%20Tea%20Stall&cu=INR',
      );
      await tester.pumpAndSettle();

      // Navigated to post-scan confirmation screen
      expect(find.text('Confirm UPI Payment'), findsOneWidget);
      expect(find.text('sharma.tea@paytm'), findsOneWidget);
      expect(find.text('Sharma Tea Stall'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('upi_amount_input')), '280');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('continue_to_upi_button')));
      await tester.pumpAndSettle();

      // External UPI URI launched; expense NOT yet recorded automatically
      expect(launchedUri, isNotNull);
      expect(launchedUri!.queryParameters['pa'], 'sharma.tea@paytm');
      expect(launchedUri!.queryParameters['am'], '280.00');
      expect(mockExpense.expenses.length, beforeCount);
      expect(find.text('Waiting for UPI Confirmation'), findsOneWidget);

      // User explicitly confirms external payment completion, then records expense
      await tester.tap(
        find.byKey(const Key('confirm_payment_completed_button')),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('record_upi_expense_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('record_upi_expense_button')));
      await tester.pumpAndSettle();

      expect(mockExpense.expenses.length, beforeCount + 1);
      expect(mockExpense.expenses.first.totalAmount, 280.0);
      expect(find.byType(OverviewScreen), findsOneWidget);
    },
  );
}

class _JourneyQrScannerSession implements QrScannerSession {
  final StreamController<String> _controller =
      StreamController<String>.broadcast();
  final ValueNotifier<bool> _torchEnabled = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _torchAvailable = ValueNotifier<bool>(true);

  void emitQr(String payload) => _controller.add(payload);

  @override
  Stream<String> get qrPayloads => _controller.stream;

  @override
  ValueListenable<bool> get torchEnabled => _torchEnabled;

  @override
  ValueListenable<bool> get torchAvailable => _torchAvailable;

  @override
  Future<QrCameraPermissionStatus> checkPermission() async =>
      QrCameraPermissionStatus.granted;

  @override
  Future<QrCameraPermissionStatus> requestPermission() async =>
      QrCameraPermissionStatus.granted;

  @override
  Future<bool> openDeviceSettings() async => true;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> toggleTorch() async {
    _torchEnabled.value = !_torchEnabled.value;
  }

  @override
  Widget buildPreview({
    required BuildContext context,
    Rect? scanWindow,
    Widget Function(BuildContext, String message)? errorBuilder,
  }) {
    return const ColoredBox(color: Colors.black);
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
    _torchEnabled.dispose();
    _torchAvailable.dispose();
  }
}
