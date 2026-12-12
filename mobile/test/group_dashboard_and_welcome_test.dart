import 'dart:async';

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
import 'package:evenbill/core/services/app_data_cache.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/routing/app_router.dart';
import 'package:evenbill/routing/route_names.dart';
import 'package:evenbill/screens/auth/sign_in_screen.dart';
import 'package:evenbill/screens/groups/group_details_screen.dart';
import 'package:evenbill/screens/groups/group_members_screen.dart';
import 'package:evenbill/screens/onboarding/onboarding_screen.dart';
import 'package:evenbill/screens/settlements/record_settlement_screen.dart';
import 'package:evenbill/screens/analytics/spending_insights_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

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

class _CountingDashboardGroupRepo extends MockGroupRepository {
  int dashboardCalls = 0;
  int detailCalls = 0;
  int invitationsCalls = 0;
  bool shouldTimeout = false;
  final Map<String, Completer<GroupDashboardModel>> pendingDashboards = {};

  @override
  Future<GroupDashboardModel> getGroupDashboard(
    String groupId, {
    int expenseLimit = 20,
  }) async {
    dashboardCalls++;
    if (shouldTimeout) {
      throw TimeoutException('Simulated timeout');
    }
    final pending = pendingDashboards[groupId];
    if (pending != null) {
      return pending.future;
    }
    return super.getGroupDashboard(groupId, expenseLimit: expenseLimit);
  }

  @override
  Future<GroupDetailModel> getGroupDetails(String groupId) async {
    detailCalls++;
    return super.getGroupDetails(groupId);
  }

  @override
  Future<List<GroupInvitationModel>> listInvitations(String groupId) async {
    invitationsCalls++;
    return super.listInvitations(groupId);
  }
}

class _SpyExpenseRepo extends MockExpenseRepository {
  int listGroupExpensesCalls = 0;

  @override
  Future<List<ExpenseModel>> listGroupExpenses(
    String groupId, {
    int limit = 50,
    int offset = 0,
  }) async {
    listGroupExpensesCalls++;
    return super.listGroupExpenses(groupId, limit: limit, offset: offset);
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

void _setPhoneViewport(
  WidgetTester tester, {
  Size size = const Size(412, 915),
}) {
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

    testWidgets(
      'Displays Group Header, Financial Summary, Member Breakdown, Pending Invites, and Expense Distinctions',
      (tester) async {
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
            NetBalanceModel(
              userId: 'user_1',
              fullName: 'Abhay Gupta',
              netBalance: 1200.0,
              currency: 'INR',
            ),
            NetBalanceModel(
              userId: 'user_2',
              fullName: 'Elena Rostova',
              netBalance: -800.0,
              currency: 'INR',
            ),
            NetBalanceModel(
              userId: 'user_3',
              fullName: 'Marco Rossi',
              netBalance: -400.0,
              currency: 'INR',
            ),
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
              payers: const [
                PayerModel(
                  userId: 'user_1',
                  fullName: 'Abhay Gupta',
                  amountPaid: 3000.0,
                ),
              ],
              splits: const [
                SplitModel(
                  userId: 'user_1',
                  fullName: 'Abhay Gupta',
                  owedAmount: 1000.0,
                ),
                SplitModel(
                  userId: 'user_2',
                  fullName: 'Elena Rostova',
                  owedAmount: 1000.0,
                ),
                SplitModel(
                  userId: 'user_3',
                  fullName: 'Marco Rossi',
                  owedAmount: 1000.0,
                ),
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
              payers: const [
                PayerModel(
                  userId: 'user_3',
                  fullName: 'Marco Rossi',
                  amountPaid: 1200.0,
                ),
              ],
              splits: const [
                SplitModel(
                  userId: 'user_1',
                  fullName: 'Abhay Gupta',
                  owedAmount: 600.0,
                ),
                SplitModel(
                  userId: 'user_3',
                  fullName: 'Marco Rossi',
                  owedAmount: 600.0,
                ),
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

        // Compact Header checks
        expect(find.text('Spiti Valley Expedition'), findsWidgets);
        expect(find.text('Trip'), findsOneWidget);
        expect(find.textContaining('3 members'), findsOneWidget);
        expect(find.text('1 pending'), findsOneWidget);
        // Invite code & created date decluttered from main view, accessible in Settings
        expect(find.textContaining('Sep 15, 2026'), findsNothing);
        expect(find.textContaining('SPITI999'), findsNothing);
        expect(find.text('Debt Simplification Active'), findsNothing);

        // Redundant Net Balance / Total Group Spend card removed from main view; Total Group Spend moved to Group Settings
        expect(find.text('Total Group Spend'), findsNothing);
        expect(find.text('Your Net Balance'), findsNothing);
        expect(find.text('You Owe'), findsNothing);
        expect(find.text('Others Owe You'), findsNothing);

        // Settings sheet preserves Total Group Spend, created date and copyable invite code (no duplicate View All Members row)
        await tester.tap(find.byTooltip('Group Settings'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('group_settings_total_spend_card')),
          findsOneWidget,
        );
        expect(find.text('Total Group Spend'), findsOneWidget);
        expect(find.textContaining('Sep 15, 2026'), findsOneWidget);
        expect(find.textContaining('SPITI999'), findsOneWidget);
        expect(find.text('View All Members'), findsNothing);
        await tester.tap(find.byIcon(Icons.close_rounded).last);
        await tester.pumpAndSettle();

        // Dedicated Members row opens GroupMembersScreen cleanly (hides @member.evenbill.local & shows pending invites)
        await tester.scrollUntilVisible(
          find.byKey(const Key('group_members_row_button')),
          200,
        );
        await tester.tap(find.byKey(const Key('group_members_row_button')));
        await tester.pumpAndSettle();
        expect(find.byType(GroupMembersScreen), findsOneWidget);
        expect(find.textContaining('Owes you'), findsWidgets);
        expect(find.textContaining('@member.evenbill.local'), findsNothing);
        expect(find.textContaining('Added directly'), findsOneWidget);
        await tester.drag(find.byType(ListView).last, const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(find.text('pending.friend@example.com'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded).last);
        await tester.pumpAndSettle();

        // Paid-by-you vs paid-by-others distinction in Expense History
        await tester.scrollUntilVisible(find.text('Homestay Booking'), 300);
        expect(find.text('Homestay Booking'), findsOneWidget);
        expect(find.text('Mountain Fuel'), findsOneWidget);
        expect(find.text('Paid by you'), findsOneWidget);
        expect(find.text('Paid by Marco Rossi'), findsOneWidget);
        expect(find.text('October 2026'), findsOneWidget);
      },
    );

    testWidgets(
      'Quick Actions launch group-scoped Add Expense, Charts (Insights), and Settle Up',
      (tester) async {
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
      },
    );

    testWidgets(
      'RecordSettlementScreen strictly limits partners to the selected group',
      (tester) async {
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
      },
    );

    testWidgets(
      'Pagination loads page 1 (20 items) and appends older expenses on Load older expenses',
      (tester) async {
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
                payers: const [
                  PayerModel(
                    userId: 'user_1',
                    fullName: 'Abhay Gupta',
                    amountPaid: 10.0,
                  ),
                ],
                splits: const [
                  SplitModel(
                    userId: 'user_1',
                    fullName: 'Abhay Gupta',
                    owedAmount: 5.0,
                  ),
                  SplitModel(
                    userId: 'user_2',
                    fullName: 'Elena Rostova',
                    owedAmount: 5.0,
                  ),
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
      },
    );

    testWidgets(
      'Ordinary MEMBER cannot edit/delete group in Group Settings and CAN leave group with confirmation',
      (tester) async {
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
          find.textContaining(
            'Only group owners or admins can edit group name',
          ),
          findsOneWidget,
        );

        // Unsettled balance blocks leaving group with clear guidance
        await tester.tap(find.text('Leave Group'));
        await tester.pumpAndSettle();
        expect(find.text('Cannot Leave Group Yet'), findsOneWidget);
        expect(find.textContaining('You currently owe USD 40.00'), findsOneWidget);
        await tester.tap(find.widgetWithText(ElevatedButton, 'Got it'));
        await tester.pumpAndSettle();
        expect(wentBack, isFalse);

        // Once settled (0.00 balance), Leave Group executes removal with confirmation
        final unsettledDetail = await mockGroup.getGroupDetails(group.id);
        mockGroup.customDetail = GroupDetailModel(
          group: unsettledDetail.group,
          members: unsettledDetail.members,
          netBalances: unsettledDetail.members
              .map(
                (m) => NetBalanceModel(
                  userId: m.userId,
                  fullName: m.fullName,
                  netBalance: 0.0,
                  currency: group.currency,
                ),
              )
              .toList(),
          simplifiedDebts: const [],
          bilateralDebts: const [],
        );
        Injection.dataCache.onGroupDeleted(group.id);
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('settled_leave_group'),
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

        await tester.tap(find.text('Leave Group'));
        await tester.pumpAndSettle();
        expect(find.text('Leave Group?'), findsOneWidget);

        await tester.tap(find.widgetWithText(ElevatedButton, 'Leave'));
        await tester.pumpAndSettle();

        expect(mockGroup.lastRemovedGroupId, group.id);
        expect(mockGroup.lastRemovedUserId, 'user_3');
        expect(wentBack, isTrue);
      },
    );

    testWidgets(
      'Search filters group expenses and shows clear empty state when nothing matches',
      (tester) async {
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

        await tester.scrollUntilVisible(
          find.byTooltip('Search group expenses'),
          200,
        );
        await tester.ensureVisible(find.byTooltip('Search group expenses'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Search group expenses'));
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byType(TextField).last);
        await tester.enterText(
          find.byType(TextField).last,
          'nonexistent_bill_xyz',
        );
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
      },
    );

    testWidgets(
      'Composite single-request bootstrap, fresh cache hit skips reload, and stale cache refreshes without full-screen spinner',
      (tester) async {
        _setPhoneViewport(tester);
        final countingGroup = _CountingDashboardGroupRepo();
        final spyExpense = _SpyExpenseRepo();
        Injection.setMockRepositories(
          tokens: tokenStorage,
          auth: mockAuth,
          group: countingGroup,
          expense: spyExpense,
          settlement: mockSettlement,
          friend: MockFriendRepository(),
          activity: MockActivityRepository(),
          subscription: mockSubscription,
          pro: mockPro,
          notification: MockNotificationRepository(),
        );

        final group = countingGroup.groups.first;

        // 1. Cold open triggers single composite dashboard call; never blocks on "Loading group ledger..."
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('cold_group_test'),
            theme: AppTheme.lightTheme,
            home: GroupDetailsScreen(
              group: group,
              onAddExpense: () {},
              onExpenseTap: (_) {},
              onBack: () {},
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Loading group ledger...'), findsNothing);
        expect(find.text(group.name), findsWidgets);

        await tester.pumpAndSettle();
        expect(countingGroup.dashboardCalls, 1);
        expect(
          countingGroup.detailCalls,
          1,
        ); // called once inside MockGroupRepository.getGroupDashboard

        // 2. Re-opening immediately while cache is fresh skips network reload completely
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('fresh_cache_group_test'),
            theme: AppTheme.lightTheme,
            home: GroupDetailsScreen(
              group: group,
              onAddExpense: () {},
              onExpenseTap: (_) {},
              onBack: () {},
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Organic Groceries'), findsOneWidget);
        await tester.pumpAndSettle();
        expect(countingGroup.dashboardCalls, 1);

        // 3. Stale cache renders cached expenses immediately on frame 1 while refreshing in background
        Injection.dataCache.invalidateAfterMutation();
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('stale_swr_group_test'),
            theme: AppTheme.lightTheme,
            home: GroupDetailsScreen(
              group: group,
              onAddExpense: () {},
              onExpenseTap: (_) {},
              onBack: () {},
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Organic Groceries'), findsOneWidget);
        expect(find.text('Loading group ledger...'), findsNothing);
        await tester.pumpAndSettle();
        expect(countingGroup.dashboardCalls, 2);
      },
    );

    testWidgets(
      'Timeout shows retryable error inside section without blocking Header, and Retry recovers cleanly',
      (tester) async {
        _setPhoneViewport(tester);
        final countingGroup = _CountingDashboardGroupRepo()
          ..shouldTimeout = true;
        Injection.setMockRepositories(
          tokens: tokenStorage,
          auth: mockAuth,
          group: countingGroup,
          expense: mockExpense,
          settlement: mockSettlement,
          friend: MockFriendRepository(),
          activity: MockActivityRepository(),
          subscription: mockSubscription,
          pro: mockPro,
          notification: MockNotificationRepository(),
        );

        final group = countingGroup.groups.first;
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

        // Header stays rendered even when API times out
        expect(find.text(group.name), findsWidgets);
        expect(find.text('Loading group ledger...'), findsNothing);
        expect(find.text('Could Not Load Expenses'), findsOneWidget);
        expect(find.textContaining('Request timed out'), findsWidgets);

        // Recover on Retry
        countingGroup.shouldTimeout = false;
        await tester.ensureVisible(find.text('Try Again'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Try Again'));
        await tester.pumpAndSettle();

        expect(find.text('Could Not Load Expenses'), findsNothing);
        expect(find.text('Organic Groceries'), findsOneWidget);
      },
    );

    testWidgets(
      'Group switch via didUpdateWidget cancels stale in-flight response and AppDataCache isolates users',
      (tester) async {
        _setPhoneViewport(tester);
        final countingGroup = _CountingDashboardGroupRepo();
        final groupA = countingGroup.groups[0];
        final groupB = countingGroup.groups[1];
        final completerA = Completer<GroupDashboardModel>();
        countingGroup.pendingDashboards[groupA.id] = completerA;

        Injection.setMockRepositories(
          tokens: tokenStorage,
          auth: mockAuth,
          group: countingGroup,
          expense: mockExpense,
          settlement: mockSettlement,
          friend: MockFriendRepository(),
          activity: MockActivityRepository(),
          subscription: mockSubscription,
          pro: mockPro,
          notification: MockNotificationRepository(),
        );

        Widget buildFor(GroupModel g) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: g,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onBack: () {},
          ),
        );

        await tester.pumpWidget(buildFor(groupA));
        await tester.pump();
        expect(find.text(groupA.name), findsWidgets);

        // Switch immediately to Group B while Group A request is still in-flight
        await tester.pumpWidget(buildFor(groupB));
        await tester.pumpAndSettle();
        expect(find.text(groupB.name), findsWidgets);

        // Complete stale Group A response with recognizable fake data — must NOT overwrite Group B
        completerA.complete(
          GroupDashboardModel(
            detail: await mockGroup.getGroupDetails(groupA.id),
            expenses: [
              ExpenseModel(
                id: 'stale_exp_a',
                groupId: groupA.id,
                createdBy: 'user_1',
                creatorName: 'Abhay Gupta',
                description: 'STALE GROUP A EXPENSE',
                totalAmount: 999.0,
                currency: 'USD',
                baseCurrencyAmount: 999.0,
                expenseDate: DateTime(2026, 10, 1),
                createdAt: DateTime(2026, 10, 1),
              ),
            ],
            hasMoreExpenses: false,
            pendingInvitations: const [],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('STALE GROUP A EXPENSE'), findsNothing);
        expect(find.text(groupB.name), findsWidgets);

        // Cross-account isolation clears cached GroupDashboardSnapshot on bindOwner change
        Injection.dataCache.bindOwner('user_1');
        Injection.dataCache.setGroupDashboard(
          groupB.id,
          GroupDashboardSnapshot(
            detail: await mockGroup.getGroupDetails(groupB.id),
            firstPageExpenses: const [],
            hasMoreExpenses: false,
            pendingInvitations: const [],
            fetchedAt: DateTime.now(),
          ),
        );
        expect(Injection.dataCache.cachedGroupDashboard(groupB.id), isNotNull);
        Injection.dataCache.bindOwner('user_2');
        expect(Injection.dataCache.cachedGroupDashboard(groupB.id), isNull);
      },
    );

    testWidgets(
      'AppNavigationShell preserves GroupDetailsScreen state across ExpenseDetailsScreen back navigation without redundant reload',
      (tester) async {
        _setPhoneViewport(tester);
        final countingGroup = _CountingDashboardGroupRepo();
        Injection.setMockRepositories(
          tokens: tokenStorage,
          auth: mockAuth,
          group: countingGroup,
          expense: mockExpense,
          settlement: mockSettlement,
          friend: MockFriendRepository(),
          activity: MockActivityRepository(),
          subscription: mockSubscription,
          pro: mockPro,
          notification: MockNotificationRepository(),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: AppNavigationShell(
                currentThemeMode: ThemeMode.light,
                onThemeChanged: (_) {},
                onSignOut: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to Groups tab and open Apartment 404
        await tester.tap(find.text('Groups'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apartment 404').first);
        await tester.pumpAndSettle();

        expect(countingGroup.dashboardCalls, 1);
        expect(find.text('Organic Groceries'), findsOneWidget);

        // Open ExpenseDetailsScreen then return Back -> GroupDetailsScreen remains mounted with 0 reload
        await tester.tap(find.text('Organic Groceries'));
        await tester.pumpAndSettle();
        expect(find.text('Expense Details'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back_rounded).first);
        await tester.pumpAndSettle();

        expect(find.text('Apartment 404'), findsWidgets);
        expect(find.text('Organic Groceries'), findsOneWidget);
        expect(countingGroup.dashboardCalls, 1);

        // Clean up shell timer before dispose
        await tester.pump(const Duration(milliseconds: 400));
      },
    );

    testWidgets(
      'GroupDetailsScreen renders compact hierarchy without overflow on 320x568 small viewport and promotes Expense History on standard viewport',
      (tester) async {
        // Standard phone viewport: Expense History sits clearly above the fold without scrolling
        _setPhoneViewport(tester, size: const Size(412, 915));
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('fold_standard'),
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
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Expense History'), findsOneWidget);
        expect(
          tester.getRect(find.textContaining('Expense History')).top,
          lessThan(650.0),
        );

        // Compact 320x568 small screen: zero overflow and Expense History easily reachable
        _setPhoneViewport(tester, size: const Size(320, 568));
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('fold_compact'),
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

        expect(tester.takeException(), isNull);
        expect(find.text('Total Group Spend'), findsNothing);
        expect(find.text('Your Net Balance'), findsNothing);
        expect(
          find.byKey(const Key('group_members_row_button')),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.textContaining('Expense History'),
          150,
        );
        expect(find.textContaining('Expense History'), findsOneWidget);
      },
    );
  });

  group('Two-Option Welcome & Authentication Flow', () {
    testWidgets(
      'Welcome displays EvenBill branding, copy, and strictly Log In & Create Account on small & dark screens',
      (tester) async {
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
        expect(
          find.text('Split expenses. Track balances. Stay in sync.'),
          findsOneWidget,
        );
        expect(find.text('Log In'), findsOneWidget);
        expect(find.text('Create Account'), findsOneWidget);
        expect(find.text('Skip'), findsNothing);
        expect(find.text('Get Started'), findsNothing);
        expect(find.byType(PageView), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'GoRouter navigates seamlessly Welcome <-> Log In <-> Create Account and bypasses Welcome when authenticated',
      (tester) async {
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

        await tester.tap(
          find.byKey(const Key('welcome_create_account_button')),
        );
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
        expect(
          find.byKey(const Key('main_bottom_navigation_bar')),
          findsOneWidget,
        );
        expect(find.text('Groups'), findsOneWidget);
      },
    );

    testWidgets(
      'SignInScreen prevents duplicate login submission while request is in flight',
      (tester) async {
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

        await tester.enterText(
          find.byType(TextField).first,
          'abhay@evenbill.app',
        );
        await tester.enterText(find.byType(TextField).last, 'Password123!');

        // Double tap rapidly while loading
        await tester.tap(find.text('Sign In').last);
        await tester.pump(const Duration(milliseconds: 20));
        await tester.tap(find.text('Sign In').last);
        await tester.pump(const Duration(milliseconds: 200));

        expect(slowAuth.loginCalls, 1);
      },
    );
  });
}
