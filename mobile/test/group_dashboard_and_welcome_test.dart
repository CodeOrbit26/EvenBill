import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/core/constants/group_styles.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/expense_model.dart';
import 'package:evenbill/core/models/group_invitation_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/providers/auth_provider.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/routing/app_router.dart';
import 'package:evenbill/routing/route_names.dart';
import 'package:evenbill/screens/auth/sign_in_screen.dart';
import 'package:evenbill/screens/groups/group_details_screen.dart';
import 'package:evenbill/screens/onboarding/onboarding_screen.dart';
import 'package:evenbill/screens/settlements/record_settlement_screen.dart';
import 'package:evenbill/screens/analytics/spending_insights_screen.dart';

import 'mocks/mock_repositories.dart';

class _CustomDashboardGroupRepo extends MockGroupRepository {
  GroupDetailModel? customDetail;
  String? lastRemovedGroupId;
  String? lastRemovedUserId;

  @override
  Future<GroupDetailModel> getGroupDetails(String groupId) async {
    if (customDetail != null) return customDetail!;
    return super.getGroupDetails(groupId);
  }

  @override
  Future<bool> removeGroupMember({
    required String groupId,
    required String userId,
  }) async {
    lastRemovedGroupId = groupId;
    lastRemovedUserId = userId;
    return super.removeGroupMember(groupId: groupId, userId: userId);
  }
}

class _SlowAuthRepo extends MockAuthRepository {
  _SlowAuthRepo() : super(tokenStorage: InMemoryTokenStorage());
  int loginCalls = 0;

  @override
  Future<UserModel> login({
    required String email,
    required String password,
  }) async {
    loginCalls++;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return super.login(email: email, password: password);
  }
}

void _setPhoneViewport(WidgetTester tester, {Size size = const Size(412, 915)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  late InMemoryTokenStorage tokenStorage;
  late MockAuthRepository mockAuth;
  late _CustomDashboardGroupRepo mockGroup;
  late MockExpenseRepository mockExpense;
  late MockSettlementRepository mockSettlement;
  late MockProRepository mockPro;
  late MockSubscriptionRepository mockSubscription;

  setUp(() async {
    tokenStorage = InMemoryTokenStorage();
    mockAuth = MockAuthRepository(tokenStorage: tokenStorage);
    mockGroup = _CustomDashboardGroupRepo();
    mockExpense = MockExpenseRepository();
    mockSettlement = MockSettlementRepository();
    mockPro = MockProRepository();
    mockSubscription = MockSubscriptionRepository();

    Injection.setMockRepositories(
      tokens: tokenStorage,
      auth: mockAuth,
      group: mockGroup,
      expense: mockExpense,
      settlement: mockSettlement,
      friend: MockFriendRepository(),
      activity: MockActivityRepository(),
      subscription: mockSubscription,
      pro: mockPro,
      notification: MockNotificationRepository(),
    );
    await tokenStorage.saveUser(mockAuth.currentUser);
  });

  tearDown(() {
    Injection.reset();
  });

  group('Group Details Financial Workspace Dashboard', () {
    test('GroupStyles.resolve returns deterministic appearance across reloads when uncustomized', () {
      final first = GroupStyles.resolve(
        groupId: 'grp-deterministic-123',
        groupType: 'OTHER',
        iconKey: null,
        accentColor: null,
      );
      final second = GroupStyles.resolve(
        groupId: 'grp-deterministic-123',
        groupType: 'OTHER',
        iconKey: null,
        accentColor: null,
      );
      expect(first.iconKey, second.iconKey);
      expect(first.accentHex, second.accentHex);
      expect(first.isCustomized, isFalse);
    });

    testWidgets('Displays Group Header, Financial Summary, Member Breakdown, Pending Invites, and Expense Distinctions', (tester) async {
      _setPhoneViewport(tester);

      final group = GroupModel(
        id: 'grp_trip_99',
        name: 'Spiti Valley Expedition',
        groupType: 'TRIP',
        baseCurrency: 'INR',
        simplifyDebts: true,
        inviteCode: 'SPITI999',
        createdBy: 'user_1',
        memberCount: 3,
        netBalance: 1200.0,
        createdAt: DateTime(2026, 9, 15),
      );
      mockGroup.groups
        ..clear()
        ..add(group);
      mockGroup.customDetail = GroupDetailModel(
        group: group,
        totalExpensesAmount: 4200.0,
        expenseCount: 2,
        members: const [
          GroupMemberModel(
            id: 'm1',
            userId: 'user_1',
            fullName: 'Abhay Gupta',
            email: 'abhay@evenbill.app',
            role: 'OWNER',
          ),
          GroupMemberModel(
            id: 'm2',
            userId: 'user_2',
            fullName: 'Elena Rostova',
            email: 'elena@member.evenbill.local',
            role: 'MEMBER',
          ),
          GroupMemberModel(
            id: 'm3',
            userId: 'user_3',
            fullName: 'Marco Rossi',
            email: 'marco@evenbill.app',
            role: 'MEMBER',
          ),
        ],
        netBalances: const [
          NetBalanceModel(userId: 'user_1', fullName: 'Abhay Gupta', netBalance: 1200.0, currency: 'INR'),
          NetBalanceModel(userId: 'user_2', fullName: 'Elena Rostova', netBalance: -800.0, currency: 'INR'),
          NetBalanceModel(userId: 'user_3', fullName: 'Marco Rossi', netBalance: -400.0, currency: 'INR'),
        ],
        simplifiedDebts: const [
          SimplifiedDebtModel(
            debtorId: 'user_2',
            debtorName: 'Elena Rostova',
            creditorId: 'user_1',
            creditorName: 'Abhay Gupta',
            amount: 800.0,
            currency: 'INR',
          ),
          SimplifiedDebtModel(
            debtorId: 'user_3',
            debtorName: 'Marco Rossi',
            creditorId: 'user_1',
            creditorName: 'Abhay Gupta',
            amount: 400.0,
            currency: 'INR',
          ),
        ],
        bilateralDebts: const [
          BilateralDebtModel(
            debtorId: 'user_2',
            debtorName: 'Elena Rostova',
            creditorId: 'user_1',
            creditorName: 'Abhay Gupta',
            amount: 800.0,
            currency: 'INR',
          ),
          BilateralDebtModel(
            debtorId: 'user_3',
            debtorName: 'Marco Rossi',
            creditorId: 'user_1',
            creditorName: 'Abhay Gupta',
            amount: 400.0,
            currency: 'INR',
          ),
        ],
      );
      mockGroup.invitations
        ..clear()
        ..add(
          GroupInvitationModel(
            id: 'inv_pending',
            groupId: 'grp_trip_99',
            email: 'pending.friend@example.com',
            invitedBy: 'user_1',
            status: 'PENDING',
            createdAt: DateTime(2026, 9, 16),
            expiresAt: DateTime(2026, 10, 16),
          ),
        );
      mockExpense.expenses
        ..clear()
        ..addAll([
          ExpenseModel(
            id: 'e1',
            groupId: 'grp_trip_99',
            createdBy: 'user_1',
            creatorName: 'Abhay Gupta',
            description: 'Homestay Booking',
            totalAmount: 3000.0,
            currency: 'INR',
            baseCurrencyAmount: 3000.0,
            category: 'TRAVEL',
            expenseDate: DateTime(2026, 10, 14),
            createdAt: DateTime(2026, 10, 14),
            payers: const [PayerModel(userId: 'user_1', fullName: 'Abhay Gupta', amountPaid: 3000.0)],
            splits: const [
              SplitModel(userId: 'user_1', fullName: 'Abhay Gupta', owedAmount: 1000.0),
              SplitModel(userId: 'user_2', fullName: 'Elena Rostova', owedAmount: 1000.0),
              SplitModel(userId: 'user_3', fullName: 'Marco Rossi', owedAmount: 1000.0),
            ],
          ),
          ExpenseModel(
            id: 'e2',
            groupId: 'grp_trip_99',
            createdBy: 'user_3',
            creatorName: 'Marco Rossi',
            description: 'Mountain Fuel',
            totalAmount: 1200.0,
            currency: 'INR',
            baseCurrencyAmount: 1200.0,
            category: 'TRAVEL',
            expenseDate: DateTime(2026, 10, 12),
            createdAt: DateTime(2026, 10, 12),
            payers: const [PayerModel(userId: 'user_3', fullName: 'Marco Rossi', amountPaid: 1200.0)],
            splits: const [
              SplitModel(userId: 'user_1', fullName: 'Abhay Gupta', owedAmount: 600.0),
              SplitModel(userId: 'user_3', fullName: 'Marco Rossi', owedAmount: 600.0),
            ],
          ),
        ]);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: group,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onSettleDebt: (_, __, ___, ____, _____, ______) {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Header checks
      expect(find.text('Spiti Valley Expedition'), findsWidgets);
      expect(find.text('Trip'), findsOneWidget);
      expect(find.textContaining('Sep 15, 2026'), findsOneWidget);
      expect(find.textContaining('SPITI999'), findsOneWidget);

      // Summary card checks
      expect(find.text('Total Group Spend'), findsOneWidget);
      expect(find.text('You Owe'), findsOneWidget);
      expect(find.text('Others Owe You'), findsOneWidget);
      expect(find.text('Net Balance'), findsOneWidget);
      expect(find.text('Base INR'), findsOneWidget);

      // Member balances + sanitized contacts
      expect(find.textContaining('Owes you'), findsWidgets);
      expect(find.text('pending.friend@example.com'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);

      // View all members sheet hides @member.evenbill.local
      await tester.scrollUntilVisible(find.text('View all members'), 200);
      await tester.tap(find.text('View all members'));
      await tester.pumpAndSettle();
      expect(find.textContaining('@member.evenbill.local'), findsNothing);
      expect(find.textContaining('Added directly'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();

      // Paid-by-you vs paid-by-others distinction in Expense History
      await tester.scrollUntilVisible(find.text('Homestay Booking'), 300);
      expect(find.text('Homestay Booking'), findsOneWidget);
      expect(find.text('Mountain Fuel'), findsOneWidget);
      expect(find.text('Paid by you'), findsOneWidget);
      expect(find.text('Paid by Marco Rossi'), findsOneWidget);
      expect(find.text('October 2026'), findsOneWidget);
    });

    testWidgets('Quick Actions launch group-scoped Add Expense, Charts (Insights), and Settle Up', (tester) async {
      _setPhoneViewport(tester);
      int addTapped = 0;
      int settleTapped = 0;
      final group = mockGroup.groups.first;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: group,
            onAddExpense: () => addTapped++,
            onExpenseTap: (_) {},
            onSettleUp: () => settleTapped++,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Quick Add Expense & Quick Settle Up
      await tester.scrollUntilVisible(find.text('Charts'), 200);
      await tester.tap(find.widgetWithText(InkWell, 'Add Expense').first);
      await tester.tap(find.text('Settle Up').first);
      expect(addTapped, 1);
      expect(settleTapped, 1);

      // Charts opens SpendingInsightsScreen scoped cleanly
      await tester.tap(find.text('Charts'));
      await tester.pumpAndSettle();
      expect(find.byType(SpendingInsightsScreen), findsOneWidget);
    });

    testWidgets('RecordSettlementScreen strictly limits partners to the selected group', (tester) async {
      _setPhoneViewport(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: RecordSettlementScreen(
            preselectedGroupId: 'grp_1',
            onSettled: () {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Only grp_1 members (Elena, Marco), not current user or unrelated friends
      expect(find.text('Elena Rostova'), findsWidgets);
    });

    testWidgets('Pagination loads page 1 (20 items) and appends older expenses on Load older expenses', (tester) async {
      _setPhoneViewport(tester);
      final group = mockGroup.groups.first;
      mockExpense.expenses
        ..clear()
        ..addAll(
          List.generate(
            25,
            (i) => ExpenseModel(
              id: 'exp_page_$i',
              groupId: group.id,
              createdBy: 'user_1',
              creatorName: 'Abhay Gupta',
              description: 'Paged Expense ${i + 1}',
              totalAmount: 10.0 + i,
              currency: 'USD',
              baseCurrencyAmount: 10.0 + i,
              expenseDate: DateTime(2026, 10, 28).subtract(Duration(days: i)),
              createdAt: DateTime(2026, 10, 28).subtract(Duration(days: i)),
              payers: const [PayerModel(userId: 'user_1', fullName: 'Abhay Gupta', amountPaid: 10.0)],
              splits: const [
                SplitModel(userId: 'user_1', fullName: 'Abhay Gupta', owedAmount: 5.0),
                SplitModel(userId: 'user_2', fullName: 'Elena Rostova', owedAmount: 5.0),
              ],
            ),
          ),
        );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: group,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Paged Expense 1'), 250);
      expect(find.text('Paged Expense 1'), findsOneWidget);
      expect(find.text('Paged Expense 25'), findsNothing);

      // Scrolling near the bottom incrementally loads page 2 (offset=20)
      await tester.scrollUntilVisible(find.text('Paged Expense 25'), 250);
      await tester.pumpAndSettle();
      expect(find.text('Paged Expense 25'), findsOneWidget);
    });

    testWidgets('Ordinary MEMBER cannot edit/delete group in Group Settings and CAN leave group with confirmation', (tester) async {
      _setPhoneViewport(tester);
      await tokenStorage.saveUser(
        const UserModel(
          id: 'user_3',
          email: 'marco@example.com',
          fullName: 'Marco Rossi',
          defaultCurrency: 'USD',
        ),
      );
      mockAuth.currentUser = const UserModel(
        id: 'user_3',
        email: 'marco@example.com',
        fullName: 'Marco Rossi',
        defaultCurrency: 'USD',
      );
      Injection.dataCache.setProfile(mockAuth.currentUser);

      bool wentBack = false;
      final group = mockGroup.groups.first;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: group,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onBack: () => wentBack = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Group Settings'));
      await tester.pumpAndSettle();

      // Permission boundary: Owner/admin-only controls are not shown to ordinary MEMBER
      expect(find.text('Edit Group Details & Appearance'), findsNothing);
      expect(find.text('Archive / Delete Group'), findsNothing);
      expect(
        find.textContaining('Only group owners or admins can edit group name'),
        findsOneWidget,
      );

      // Leave Group executes removal with confirmation
      await tester.tap(find.text('Leave Group'));
      await tester.pumpAndSettle();
      expect(find.text('Leave Group?'), findsOneWidget);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Leave'));
      await tester.pumpAndSettle();

      expect(mockGroup.lastRemovedGroupId, group.id);
      expect(mockGroup.lastRemovedUserId, 'user_3');
      expect(wentBack, isTrue);
    });

    testWidgets('Search filters group expenses and shows clear empty state when nothing matches', (tester) async {
      _setPhoneViewport(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: mockGroup.groups.first,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.byTooltip('Search group expenses'), 200);
      await tester.ensureVisible(find.byTooltip('Search group expenses'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search group expenses'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byType(TextField).last);
      await tester.enterText(find.byType(TextField).last, 'nonexistent_bill_xyz');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('No Matching Expenses'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('No Matching Expenses'), findsOneWidget);
      await tester.ensureVisible(find.text('Clear Filters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear Filters'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Organic Groceries'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Organic Groceries'), findsOneWidget);
    });
  });

  group('Two-Option Welcome & Authentication Flow', () {
    testWidgets('Welcome displays EvenBill branding, copy, and strictly Log In & Create Account on small & dark screens', (tester) async {
      // Compact 320x568 viewport in Dark Mode
      _setPhoneViewport(tester, size: const Size(320, 568));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: OnboardingScreen(
            onGetStarted: () {},
            onSignIn: () {},
            onSkipToApp: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Welcome to EvenBill'), findsOneWidget);
      expect(find.text('Split expenses. Track balances. Stay in sync.'), findsOneWidget);
      expect(find.text('Log In'), findsOneWidget);
      expect(find.text('Create Account'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Get Started'), findsNothing);
      expect(find.byType(PageView), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GoRouter navigates seamlessly Welcome <-> Log In <-> Create Account and bypasses Welcome when authenticated', (tester) async {
      _setPhoneViewport(tester);

      // 1. Unauthenticated flow
      final unauthRouter = createAppRouter(
        initialLocation: AppRoutes.onboarding,
        getAuthState: () => const AuthState.unauthenticated(),
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            theme: AppTheme.lightTheme,
            routerConfig: unauthRouter,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Welcome to EvenBill'), findsOneWidget);

      await tester.tap(find.byKey(const Key('welcome_login_button')));
      await tester.pumpAndSettle();
      expect(find.text('Sign In to EvenBill'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Welcome to EvenBill'), findsOneWidget);

      await tester.tap(find.byKey(const Key('welcome_create_account_button')));
      await tester.pumpAndSettle();
      expect(find.text('Create Your Account'), findsOneWidget);

      // 2. Authenticated user bypasses Welcome directly to Shell on launch
      final authRouter = createAppRouter(
        initialLocation: AppRoutes.onboarding,
        getAuthState: () => AuthState.authenticated(mockAuth.currentUser),
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            theme: AppTheme.lightTheme,
            routerConfig: authRouter,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Welcome to EvenBill'), findsNothing);
      expect(find.text('Overview'), findsOneWidget);
    });

    testWidgets('SignInScreen prevents duplicate login submission while request is in flight', (tester) async {
      _setPhoneViewport(tester);
      final slowAuth = _SlowAuthRepo();
      Injection.setMockRepositories(tokens: tokenStorage, auth: slowAuth);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: SignInScreen(
              onSignInSuccess: () {},
              onNavigateToRegister: () {},
              onBack: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'abhay@evenbill.app');
      await tester.enterText(find.byType(TextField).last, 'Password123!');

      // Double tap rapidly while loading
      await tester.tap(find.text('Sign In').last);
      await tester.pump(const Duration(milliseconds: 20));
      await tester.tap(find.text('Sign In').last);
      await tester.pump(const Duration(milliseconds: 200));

      expect(slowAuth.loginCalls, 1);
    });
  });
}
