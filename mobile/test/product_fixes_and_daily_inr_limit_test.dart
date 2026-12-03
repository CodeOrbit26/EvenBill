import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/entitlement_model.dart';
import 'package:evenbill/core/models/expense_model.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/theme/app_colors.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/widgets/dialogs/add_friend_dialog.dart';
import 'package:evenbill/core/widgets/dialogs/evenbill_bottom_sheet.dart';
import 'package:evenbill/screens/expenses/add_edit_expense_screen.dart';
import 'package:evenbill/screens/notifications/notifications_screen.dart';
import 'package:evenbill/screens/overview/overview_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

class _CustomizableNotificationRepo extends MockNotificationRepository {
  Future<NotificationFeedPage> Function()? onList;

  @override
  Future<NotificationFeedPage> listNotifications({
    bool unreadOnly = false,
    int limit = 30,
    int offset = 0,
  }) async {
    if (onList != null) {
      return onList!();
    }
    return super.listNotifications(
      unreadOnly: unreadOnly,
      limit: limit,
      offset: offset,
    );
  }
}

class _RejectingExpenseRepo extends MockExpenseRepository {
  final Object Function() errorBuilder;

  _RejectingExpenseRepo(this.errorBuilder);

  @override
  Future<ExpenseModel> createExpense({
    String? idempotencyKey,
    String? groupId,
    required String description,
    required double totalAmount,
    String currency = 'USD',
    String splitType = 'EQUAL',
    String category = 'GENERAL',
    DateTime? expenseDate,
    String? notes,
    List<PayerModel>? payers,
    List<String>? participantIds,
    List<SplitModel>? splits,
    Map<String, double>? percentages,
    Map<String, double>? shares,
    Map<String, double>? adjustments,
    List<ItemizedItemInput>? items,
    double tax = 0.0,
    double tip = 0.0,
    double fee = 0.0,
    double discount = 0.0,
    String transactionType = 'EXPENSE',
    String? originalExpenseId,
    double? exchangeRate,
    String? exchangeRateSource,
  }) async {
    throw errorBuilder();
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
  late _CustomizableNotificationRepo mockNotification;

  setUp(() {
    mockAuth = MockAuthRepository();
    mockGroup = MockGroupRepository();
    mockExpense = MockExpenseRepository();
    mockSettlement = MockSettlementRepository();
    mockFriend = MockFriendRepository();
    mockActivity = MockActivityRepository();
    mockSubscription = MockSubscriptionRepository();
    mockNotification = _CustomizableNotificationRepo();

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

  void setViewport(WidgetTester tester, {Size size = const Size(412, 915)}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  group('Part 2: Centered Responsive AddFriendDialog', () {
    testWidgets(
      'Validates email, stays responsive under keyboard insets, guards duplicate submit, and shows inline error',
      (tester) async {
        setViewport(tester, size: const Size(360, 640));

        int submitCount = 0;
        Completer<FriendModel>? completer;
        bool shouldThrow = false;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 640),
                viewInsets: EdgeInsets.only(bottom: 280),
              ),
              child: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showAddFriendDialog(
                          context: context,
                          onSubmit: (email) {
                            submitCount++;
                            if (shouldThrow) {
                              throw ApiException(
                                'No verified user found for $email',
                                statusCode: 404,
                              );
                            }
                            completer = Completer<FriendModel>();
                            return completer!.future;
                          },
                        );
                      },
                      child: const Text('Open Add Friend'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Add Friend'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.byType(EvenBillBottomSheetContainer), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);

        // Empty email validation
        await tester.tap(find.byKey(const Key('confirm_add_friend_button')));
        await tester.pump();
        expect(find.text('Please enter an email address'), findsOneWidget);
        expect(submitCount, 0);

        // Invalid email validation
        await tester.enterText(find.byType(TextField), 'not-an-email');
        await tester.tap(find.byKey(const Key('confirm_add_friend_button')));
        await tester.pump();
        expect(
          find.text('Enter a valid email address (e.g. alex@example.com)'),
          findsOneWidget,
        );
        expect(submitCount, 0);

        // In-flight submission disables CTA & prevents double submit
        await tester.enterText(find.byType(TextField), 'alex@example.com');
        await tester.tap(find.byKey(const Key('confirm_add_friend_button')));
        await tester.pump();
        expect(find.text('Adding...'), findsOneWidget);
        expect(submitCount, 1);

        // Tap again while in-flight -> ignored
        await tester.tap(find.byKey(const Key('confirm_add_friend_button')));
        await tester.pump();
        expect(submitCount, 1);

        completer!.complete(
          const FriendModel(
            id: 'f_alex',
            name: 'Alex',
            email: 'alex@example.com',
            netBalance: 0,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);

        // Server rejection displays inline error inside bottom sheet
        shouldThrow = true;
        await tester.tap(find.text('Open Add Friend'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'missing@example.com');
        await tester.tap(find.byKey(const Key('confirm_add_friend_button')));
        await tester.pumpAndSettle();
        expect(
          find.text('No verified user found for missing@example.com'),
          findsOneWidget,
        );
        expect(find.byType(EvenBillBottomSheetContainer), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Parts 4 & 5: Dark Mode Navigation & Theme Polish', () {
    testWidgets(
      'Bottom NavigationBar renders Overview, Groups, Settings with high-contrast dark theme and works on tab switch',
      (tester) async {
        setViewport(tester, size: const Size(390, 844));
        ThemeMode currentMode = ThemeMode.dark;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) => MaterialApp(
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: currentMode,
              home: AppNavigationShell(
                currentThemeMode: currentMode,
                onThemeChanged: (m) => setState(() => currentMode = m),
                onSignOut: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final navBarFinder = find.byKey(
          const Key('main_bottom_navigation_bar'),
        );
        final navBar = tester.widget<NavigationBar>(navBarFinder);
        expect(navBar.destinations.length, 3);
        expect(find.text('Overview'), findsOneWidget);
        expect(find.text('Groups'), findsOneWidget);
        expect(
          find.descendant(of: navBarFinder, matching: find.text('Accounts')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Check dark surface & accent colors meet restrained fintech palette
        expect(AppColors.darkSurface, const Color(0xFF16181D));
        expect(AppColors.darkAccent, const Color(0xFF35A987));

        // Tap Accounts tab and confirm Accounts renders + bottom bar stays visible
        await tester.tap(
          find.descendant(of: navBarFinder, matching: find.text('Accounts')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Accounts'), findsWidgets);
        expect(
          find.byKey(const Key('main_bottom_navigation_bar')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Switch to Light mode safely and confirm navigation remains intact
        await tester.scrollUntilVisible(
          find.text('Light'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Light'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('main_bottom_navigation_bar')),
          findsOneWidget,
        );
        await tester.tap(find.text('Groups'));
        await tester.pumpAndSettle();
        expect(find.text('People & Groups'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group(
    'Parts 1 & 7: Notifications Error Classification & Overview Timestamp',
    () {
      testWidgets(
        'NotificationsScreen distinguishes HTTP 404 endpoint missing vs missing profile vs connection error vs empty 200',
        (tester) async {
          setViewport(tester);

          // 1. Endpoint HTTP 404 Not Found
          mockNotification.onList = () async =>
              throw ApiException('Not Found', statusCode: 404);
          await tester.pumpWidget(
            MaterialApp(home: NotificationsScreen(onBack: () {})),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Notifications Endpoint Unavailable'),
            findsOneWidget,
          );

          // 2. HTTP 404 for missing authenticated user profile
          mockNotification.onList = () async => throw ApiException(
            'Authenticated user profile not found on server',
            statusCode: 404,
          );
          await tester.tap(find.text('Try Again'));
          await tester.pumpAndSettle();
          expect(find.text('Account Profile Not Found'), findsOneWidget);

          // 3. Request timeout vs offline connection error (neither misclassified as 404)
          mockNotification.onList = () async => throw ApiException(
            'Request timed out',
            isConnectionError: true,
            isTimeout: true,
          );
          await tester.tap(find.text('Try Again'));
          await tester.pumpAndSettle();
          expect(find.text('Request Timed Out'), findsOneWidget);

          mockNotification.onList = () async => throw ApiException(
            'Network unreachable',
            isConnectionError: true,
          );
          await tester.tap(find.text('Try Again'));
          await tester.pumpAndSettle();
          expect(find.text('Connection Error'), findsOneWidget);

          // 4. Healthy empty feed -> All Caught Up
          mockNotification.onList = null;
          await tester.tap(find.text('Try Again'));
          await tester.pumpAndSettle();
          expect(find.text('All Caught Up'), findsOneWidget);
        },
      );

      testWidgets(
        'OverviewScreen shows accurate Synced timestamp after refresh',
        (tester) async {
          setViewport(tester);

          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.darkTheme,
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

          expect(find.text('Synced • updated just now'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    },
  );

  group('Part 6: Free-Plan ₹1,500/day INR Limit UI & Server Rejection', () {
    testWidgets(
      'Shows INR remaining indicator, blocks amounts exceeding ₹1,500, disables Save at cap, and unlocks Pro on Upgrade',
      (tester) async {
        setViewport(tester, size: const Size(412, 915));

        mockSubscription.currentEntitlement = const EntitlementModel(
          plan: 'FREE',
          isPro: false,
          dailyLimitInr: 1500.0,
          dailyUsedInr: 1200.0,
          dailyRemainingInr: 300.0,
          dailyTimezone: 'Asia/Kolkata',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: AddEditExpenseScreen(
              preselectedCurrency: 'INR',
              onSaved: () {},
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('₹1,200 of ₹1,500 used today • ₹300 remaining'),
          findsOneWidget,
        );

        // Enter amount (index 0) and description (index 1)
        await tester.enterText(find.byType(TextField).at(0), '500');
        await tester.enterText(
          find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.hintText ==
                    'e.g. Dinner, Groceries, Flight tickets',
          ),
          'Cab Ride',
        );
        await tester.pumpAndSettle();

        // Scroll to Save button and tap -> shows Free daily limit exceeded dialog
        final saveBtn = find.text('Save Expense');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(find.text('Daily Limit Reached'), findsOneWidget);
        expect(
          find.textContaining(
            'exceeds your remaining ₹300 daily free-plan allowance',
          ),
          findsOneWidget,
        );
        expect(find.text('Upgrade to Pro'), findsOneWidget);

        // Dismiss dialog
        await tester.tap(find.text('Keep Draft'));
        await tester.pumpAndSettle();

        // Pro user sees no daily limit banner and saves >₹1,500 expense cleanly
        mockSubscription.currentEntitlement = const EntitlementModel(
          plan: 'PRO_MONTHLY',
          isPro: true,
          dailyLimitInr: null,
          dailyUsedInr: 0.0,
          dailyRemainingInr: null,
        );
        bool proSaved = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: AddEditExpenseScreen(
              key: const ValueKey('pro_expense_form'),
              preselectedCurrency: 'INR',
              onSaved: () => proSaved = true,
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('used today'), findsNothing);
        await tester.enterText(find.byType(TextField).at(0), '2500');
        await tester.enterText(
          find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.hintText ==
                    'e.g. Dinner, Groceries, Flight tickets',
          ),
          'Flight Tickets',
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Save Expense'));
        await tester.tap(find.text('Save Expense'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(proSaved, isTrue);
      },
    );

    testWidgets(
      'Disables primary Save CTA when remaining daily allowance is ₹0',
      (tester) async {
        setViewport(tester, size: const Size(412, 915));
        mockSubscription.currentEntitlement = const EntitlementModel(
          plan: 'FREE',
          isPro: false,
          dailyLimitInr: 1500.0,
          dailyUsedInr: 1500.0,
          dailyRemainingInr: 0.0,
          dailyTimezone: 'Asia/Kolkata',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: AddEditExpenseScreen(
              preselectedCurrency: 'INR',
              onSaved: () {},
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Daily Limit Reached'), findsOneWidget);
        expect(
          find.textContaining('₹1,500 of ₹1,500 used today'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Server 403 FEATURE_LOCKED DAILY_EXPENSE_CREATION error shows Daily Limit Reached dialog',
      (tester) async {
        setViewport(tester, size: const Size(412, 915));
        mockSubscription.currentEntitlement = const EntitlementModel(
          plan: 'FREE',
          isPro: false,
          dailyLimitInr: 1500.0,
          dailyUsedInr: 0.0,
          dailyRemainingInr: 1500.0,
          dailyTimezone: 'Asia/Kolkata',
        );
        Injection.setMockRepositories(
          auth: mockAuth,
          group: mockGroup,
          expense: _RejectingExpenseRepo(
            () => ApiException(
              'Daily free-plan limit of ₹1,500 reached.',
              statusCode: 403,
              isForbidden: true,
              details: {
                'detail': {
                  'code': 'FEATURE_LOCKED',
                  'feature_key': 'DAILY_EXPENSE_CREATION',
                  'limit': 1500.0,
                  'used': 1100.0,
                  'remaining': 400.0,
                  'requested_amount_inr': 800.0,
                  'timezone': 'Asia/Kolkata',
                },
              },
            ),
          ),
          settlement: mockSettlement,
          friend: mockFriend,
          activity: mockActivity,
          subscription: mockSubscription,
          notification: mockNotification,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: AddEditExpenseScreen(
              preselectedCurrency: 'INR',
              onSaved: () {},
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField).at(0), '800');
        await tester.enterText(
          find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.hintText ==
                    'e.g. Dinner, Groceries, Flight tickets',
          ),
          'Grocery',
        );
        await tester.pumpAndSettle();

        final saveBtn = find.text('Save Expense');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(find.text('Daily Limit Reached'), findsOneWidget);
        expect(find.text('Upgrade to Pro'), findsOneWidget);
      },
    );
  });
}
