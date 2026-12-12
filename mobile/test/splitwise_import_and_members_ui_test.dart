import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/activity_model.dart';
import 'package:evenbill/core/models/expense_model.dart';
import 'package:evenbill/core/models/group_invitation_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/models/settlement_model.dart';
import 'package:evenbill/core/models/splitwise_import_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/repositories/group_repository.dart';
import 'package:evenbill/core/services/app_data_cache.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/screens/groups/group_details_screen.dart';
import 'package:evenbill/screens/groups/group_member_details_screen.dart';
import 'package:evenbill/screens/groups/group_members_screen.dart';
import 'package:evenbill/screens/groups/splitwise_import_screen.dart';
import 'package:evenbill/screens/groups/widgets/group_dashboard_widgets.dart';

import 'mocks/mock_repositories.dart';

class _HistoricalDashboardGroupRepo extends MockGroupRepository {
  GroupDashboardModel? dashboardOverride;

  @override
  Future<GroupDashboardModel> getGroupDashboard(
    String groupId, {
    int expenseLimit = 20,
  }) async {
    if (dashboardOverride != null) return dashboardOverride!;
    return super.getGroupDashboard(groupId, expenseLimit: expenseLimit);
  }
}

class _FakeImportApiClient extends ApiClient {
  SplitwiseImportRequestPayload? lastExecuteBody;

  @override
  Future<dynamic> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? headers,
  }) async {
    if (path.endsWith('/splitwise/execute')) {
      return {
        'batch_id': 'batch_1',
        'batch_key': 'key_1',
        'status': 'COMPLETED',
        'idempotent_replay': false,
        'group_id': 'grp_ghr',
        'group_name': 'Ghr Ka loan!!',
        'currency': 'INR',
        'created_new_group': false,
        'imported_expense_count': 115,
        'imported_adjustment_count': 1,
        'imported_settlement_count': 18,
        'skipped_duplicate_count': 0,
        'total_expense_records_represented': 116,
        'total_payment_records_represented': 18,
        'total_expense_amount': 16968.00,
        'total_payment_amount': 5976.77,
        'reconciliation_passed': true,
        'reconciliation_checks': {
          'all_passed': true,
          'checks': {'all_member_balances_reconciled': true},
          'details': ['all_member_balances_reconciled: PASS'],
        },
        'balance_reconciliation': [],
        'ambiguous_transactions': [],
      };
    }
    throw UnimplementedError('Unexpected POST path $path');
  }
}

void main() {
  const uidAbhay = 'u_abhay';
  const uidSudhanshu = 'u_sudhanshu';
  const uidYash = 'u_yash';
  const uidSomraj = 'u_somraj';

  const groupGhr = GroupModel(
    id: 'grp_ghr',
    name: 'Ghr Ka loan!!',
    groupType: 'HOME',
    baseCurrency: 'INR',
    simplifyDebts: true,
    inviteCode: 'GHR12345',
    createdBy: uidAbhay,
    memberCount: 4,
    netBalance: 30.68,
  );

  final members = <GroupMemberModel>[
    const GroupMemberModel(
      id: 'm1',
      userId: uidAbhay,
      fullName: 'Abhay Gupta',
      email: 'abhay@example.com',
      role: 'OWNER',
    ),
    const GroupMemberModel(
      id: 'm2',
      userId: uidSudhanshu,
      fullName: 'Sudhanshu Patel',
      email: 'sud@other.org',
      role: 'MEMBER',
    ),
    const GroupMemberModel(
      id: 'm3',
      userId: uidYash,
      fullName: 'Yash Kushwah',
      email: 'yash@other.net',
      role: 'MEMBER',
    ),
    const GroupMemberModel(
      id: 'm4',
      userId: uidSomraj,
      fullName: 'Somraj Lodhi',
      email: 'somraj@other.in',
      role: 'MEMBER',
    ),
  ];

  final netBalances = <NetBalanceModel>[
    const NetBalanceModel(
      userId: uidSudhanshu,
      fullName: 'Sudhanshu Patel',
      netBalance: 1132.33,
      currency: 'INR',
    ),
    const NetBalanceModel(
      userId: uidYash,
      fullName: 'Yash Kushwah',
      netBalance: -539.51,
      currency: 'INR',
    ),
    const NetBalanceModel(
      userId: uidAbhay,
      fullName: 'Abhay Gupta',
      netBalance: 30.68,
      currency: 'INR',
    ),
    const NetBalanceModel(
      userId: uidSomraj,
      fullName: 'Somraj Lodhi',
      netBalance: -623.50,
      currency: 'INR',
    ),
  ];

  final bilateralDebts = <BilateralDebtModel>[
    const BilateralDebtModel(
      debtorId: uidYash,
      debtorName: 'Yash Kushwah',
      creditorId: uidAbhay,
      creditorName: 'Abhay Gupta',
      amount: 30.68,
      currency: 'INR',
    ),
  ];

  final simplifiedEdges = <GroupDebtEdge>[
    const GroupDebtEdge(
      debtorId: uidYash,
      debtorName: 'Yash Kushwah',
      creditorId: uidAbhay,
      creditorName: 'Abhay Gupta',
      amount: 30.68,
      currency: 'INR',
    ),
    const GroupDebtEdge(
      debtorId: uidYash,
      debtorName: 'Yash Kushwah',
      creditorId: uidSudhanshu,
      creditorName: 'Sudhanshu Patel',
      amount: 508.83,
      currency: 'INR',
    ),
    const GroupDebtEdge(
      debtorId: uidSomraj,
      debtorName: 'Somraj Lodhi',
      creditorId: uidSudhanshu,
      creditorName: 'Sudhanshu Patel',
      amount: 623.50,
      currency: 'INR',
    ),
  ];

  final historicalExpense = ExpenseModel(
    id: 'exp_milk',
    groupId: 'grp_ghr',
    createdBy: uidAbhay,
    creatorName: 'Sudhanshu Patel',
    description: 'Wifi recharge',
    totalAmount: 400.0,
    currency: 'INR',
    baseCurrencyAmount: 400.0,
    splitType: 'EQUAL',
    category: 'UTILITIES',
    expenseDate: DateTime(2026, 8, 12),
    createdAt: DateTime(2026, 8, 12, 12),
    importBatchId: 'batch_1',
    reconstructionMode: 'EXPENSE_SINGLE_PAYER_EQUAL',
    isHistoricalImport: true,
    payers: const [
      PayerModel(
        userId: uidSudhanshu,
        fullName: 'Sudhanshu Patel',
        amountPaid: 400.0,
      ),
    ],
    splits: const [
      SplitModel(userId: uidAbhay, fullName: 'Abhay Gupta', owedAmount: 200.0),
      SplitModel(
        userId: uidSudhanshu,
        fullName: 'Sudhanshu Patel',
        owedAmount: 200.0,
      ),
    ],
  );

  final instamartAdj = HistoricalAdjustmentModel(
    id: 'adj_61',
    batchId: 'batch_1',
    groupId: 'grp_ghr',
    createdBy: uidAbhay,
    description: 'Instamart',
    category: 'GENERAL',
    originalAmount: 320.0,
    currency: 'INR',
    baseCurrencyAmount: 320.0,
    adjustmentDate: DateTime(2026, 7, 30),
    createdAt: DateTime(2026, 7, 30, 12),
    entries: const [
      HistoricalAdjustmentEntryModel(
        userId: uidSudhanshu,
        fullName: 'Sudhanshu Patel',
        netAmount: -36.67,
      ),
      HistoricalAdjustmentEntryModel(
        userId: uidYash,
        fullName: 'Yash Kushwah',
        netAmount: -106.67,
      ),
      HistoricalAdjustmentEntryModel(
        userId: uidAbhay,
        fullName: 'Abhay Gupta',
        netAmount: 143.34,
      ),
    ],
  );

  final historicalPayment = SettlementModel(
    id: 'stl_1',
    groupId: 'grp_ghr',
    payerId: uidYash,
    payerName: 'Yash Kushwah',
    recipientId: uidSudhanshu,
    recipientName: 'Sudhanshu Patel',
    amount: 100.0,
    currency: 'INR',
    paymentMethod: 'SPLITWISE_IMPORT',
    importBatchId: 'batch_1',
    reconstructionMode: 'DIRECT_PAYMENT',
    isHistoricalImport: true,
    settledAt: DateTime(2026, 9, 5),
  );

  late InMemoryTokenStorage tokenStorage;
  late _HistoricalDashboardGroupRepo mockGroup;

  setUp(() async {
    tokenStorage = InMemoryTokenStorage();
    mockGroup = _HistoricalDashboardGroupRepo();
    final mockAuth = MockAuthRepository(tokenStorage: tokenStorage)
      ..currentUser = const UserModel(
        id: uidAbhay,
        email: 'abhay@example.com',
        fullName: 'Abhay Gupta',
        defaultCurrency: 'INR',
      );
    Injection.setMockRepositories(
      tokens: tokenStorage,
      auth: mockAuth,
      group: mockGroup,
      expense: MockExpenseRepository(),
      settlement: MockSettlementRepository(),
      friend: MockFriendRepository(),
      activity: MockActivityRepository(),
      subscription: MockSubscriptionRepository(),
      pro: MockProRepository(),
      notification: MockNotificationRepository(),
    );
    await tokenStorage.saveUser(mockAuth.currentUser);
    Injection.dataCache.setProfile(mockAuth.currentUser);
  });

  tearDown(() {
    Injection.reset();
  });

  testWidgets(
    'GroupMembersScreen shows exact Gets back/Owes labels and opens bilateral Member Details',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupMembersScreen(
            group: groupGhr,
            initialMembers: members,
            initialNetBalances: netBalances,
            effectiveDebts: simplifiedEdges,
            bilateralDebts: bilateralDebts,
            initialExpenses: [historicalExpense],
            initialSettlements: [historicalPayment],
            initialHistoricalAdjustments: [instamartAdj],
            initialPendingInvitations: const <GroupInvitationModel>[],
            currentUserId: uidAbhay,
            canManageGroup: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Must show real group net balances using Gets back / Owes labels, NEVER Settled
      expect(find.textContaining('Gets back ₹1,132.33'), findsOneWidget);
      expect(find.textContaining('Owes ₹539.51'), findsOneWidget);
      expect(find.textContaining('Gets back ₹30.68'), findsOneWidget);
      expect(find.textContaining('Owes ₹623.50'), findsOneWidget);
      expect(find.text('Settled'), findsNothing);
      expect(
        find.textContaining('Direct with you: Owes you ₹30.68'),
        findsOneWidget,
      );

      // Tap Sudhanshu Patel to open member profile & transaction history
      await tester.tap(find.text('Sudhanshu Patel'));
      await tester.pumpAndSettle();

      expect(find.byType(GroupMemberDetailsScreen), findsOneWidget);
      expect(find.text('Gets back in Ghr Ka loan!!'), findsOneWidget);
      expect(find.text('₹1,132.33'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Wifi recharge'),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Wifi recharge'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Instamart'),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Instamart'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('Yash Kushwah paid Sudhanshu Patel'),
        -150,
        scrollable: find.byType(Scrollable).last,
      );
      expect(
        find.textContaining('Yash Kushwah paid Sudhanshu Patel'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'GroupDetailsScreen displays imported summary, Splitwise badge, Instamart adjustment & Payments tab',
    (WidgetTester tester) async {
      mockGroup.dashboardOverride = GroupDashboardModel(
        detail: GroupDetailModel(
          group: groupGhr,
          members: members,
          netBalances: netBalances,
          simplifiedDebts: const [],
          bilateralDebts: bilateralDebts,
          totalExpensesAmount: 16968.00,
          expenseCount: 116,
        ),
        expenses: [historicalExpense],
        hasMoreExpenses: true,
        pendingInvitations: const [],
        settlements: [historicalPayment],
        historicalAdjustments: [instamartAdj],
        settlementCount: 18,
        totalSettlementsAmount: 5976.77,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupDetailsScreen(
            group: groupGhr,
            onAddExpense: () {},
            onExpenseTap: (_) {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ghr Ka loan!!'), findsWidgets);
      expect(find.text('• INR'), findsOneWidget);
      expect(find.text('• 4 members'), findsOneWidget);
      expect(find.text('Gets back ₹30.68'), findsOneWidget);
      expect(find.text('Expense History (116)'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Instamart'), 150);
      expect(find.text('Splitwise'), findsWidgets);
      expect(find.text('Instamart'), findsOneWidget);
      expect(find.text('Historical Adjustment'), findsOneWidget);

      // Settings shows verified Total Group Spend
      await tester.tap(find.byTooltip('Group Settings'));
      await tester.pumpAndSettle();
      expect(find.textContaining('₹16,968.00'), findsOneWidget);
      Navigator.of(tester.element(find.textContaining('₹16,968.00'))).pop();
      await tester.pumpAndSettle();

      // Switch to Payments tab to inspect historical settlements
      await tester.scrollUntilVisible(find.text('Payments (1)'), -150);
      await tester.tap(find.text('Payments (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Settlement History (1)'), findsOneWidget);
      expect(
        find.text('Yash Kushwah paid Sudhanshu Patel'),
        findsOneWidget,
      );

      // Switch back to All and open Instamart adjustment bottom sheet
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Instamart'), 150);
      await tester.tap(find.text('Instamart'));
      await tester.pumpAndSettle();
      expect(find.text('Member Contributions'), findsOneWidget);
      expect(find.text('+₹143.34'), findsOneWidget);
      expect(find.text('-₹36.67'), findsOneWidget);
    },
  );

  testWidgets(
    'SplitwiseImportScreen previews ambiguous mapping, resolves and completes reconciliation',
    (WidgetTester tester) async {
      var resolveCalls = 0;

      Future<SplitwiseImportPreviewModel> fakePreview(
        SplitwiseImportRequestPayload payload,
      ) async {
        resolveCalls++;
        final resolved = payload.manualMemberMappings['Yash Kushwah'] == uidYash;
        return SplitwiseImportPreviewModel(
          canImport: resolved,
          batchKey: 'batch_key_test',
          sourceFileSha256: 'sha256_test',
          targetGroup: const SplitwiseImportTargetGroupPreviewModel(
            mode: 'EXISTING_GROUP',
            groupId: 'grp_ghr',
            groupName: 'Ghr Ka loan!!',
            currency: 'INR',
            existingMemberCount: 4,
          ),
          currency: 'INR',
          dateStart: DateTime(2026, 1, 21),
          dateEnd: DateTime(2026, 12, 12),
          totalTransactionRows: 134,
          expenseRowsCount: 116,
          paymentRowsCount: 18,
          newRowsToImportCount: 134,
          reconstructedExpenseCount: 115,
          adjustmentExpenseCount: 1,
          alreadyImportedCount: 0,
          totalExpenseAmount: 16968.00,
          totalPaymentAmount: 5976.77,
          summaryRowFound: true,
          memberMappings: [
            const ImportMemberMappingModel(
              csvName: 'Sudhanshu Patel',
              normalizedName: 'sudhanshu patel',
              status: 'MATCHED',
              targetUserId: uidSudhanshu,
              targetFullName: 'Sudhanshu Patel',
              matchReason: 'Matched existing member by normalized full name.',
              matchedViaDifferentEmail: true,
            ),
            ImportMemberMappingModel(
              csvName: 'Yash Kushwah',
              normalizedName: 'yash kushwah',
              status: resolved ? 'MATCHED' : 'AMBIGUOUS',
              targetUserId: resolved ? uidYash : null,
              targetFullName: resolved ? 'Yash Kushwah' : null,
              matchReason: resolved
                  ? 'Manually mapped to verified member account.'
                  : 'Multiple accounts named Yash Kushwah.',
              candidates: const [
                ImportMemberCandidateModel(
                  userId: uidYash,
                  fullName: 'Yash Kushwah',
                  maskedEmail: 'ya***@other.net',
                ),
                ImportMemberCandidateModel(
                  userId: 'u_yash_dup',
                  fullName: 'Yash Kushwah',
                  maskedEmail: 'ya***@dup.net',
                ),
              ],
            ),
            const ImportMemberMappingModel(
              csvName: 'Abhay Gupta',
              normalizedName: 'abhay gupta',
              status: 'MATCHED',
              targetUserId: uidAbhay,
              targetFullName: 'Abhay Gupta',
              matchReason: 'Matched authenticated user by normalized full name.',
            ),
            const ImportMemberMappingModel(
              csvName: 'somraj lodhi',
              normalizedName: 'somraj lodhi',
              status: 'MATCHED',
              targetUserId: uidSomraj,
              targetFullName: 'Somraj Lodhi',
              matchReason: 'Matched existing member by normalized full name.',
            ),
          ],
          ambiguousTransactions: const [
            ImportRowDiagnosticModel(
              lineNumber: 61,
              description: 'Instamart',
              cost: 320.0,
              currency: 'INR',
              issueType: 'AMBIGUOUS',
              reason: 'Preserved as historical balance adjustment.',
            ),
          ],
          balanceReconciliation: const [
            MemberBalanceReconciliationModel(
              csvName: 'Sudhanshu Patel',
              userId: uidSudhanshu,
              fullName: 'Sudhanshu Patel',
              currency: 'INR',
              beforeBalance: 0.0,
              csvDeltaBalance: 1132.33,
              expectedAfterBalance: 1132.33,
            ),
            MemberBalanceReconciliationModel(
              csvName: 'Yash Kushwah',
              userId: uidYash,
              fullName: 'Yash Kushwah',
              currency: 'INR',
              beforeBalance: 0.0,
              csvDeltaBalance: -539.51,
              expectedAfterBalance: -539.51,
            ),
            MemberBalanceReconciliationModel(
              csvName: 'Abhay Gupta',
              userId: uidAbhay,
              fullName: 'Abhay Gupta',
              currency: 'INR',
              beforeBalance: 0.0,
              csvDeltaBalance: 30.68,
              expectedAfterBalance: 30.68,
            ),
            MemberBalanceReconciliationModel(
              csvName: 'somraj lodhi',
              userId: uidSomraj,
              fullName: 'Somraj Lodhi',
              currency: 'INR',
              beforeBalance: 0.0,
              csvDeltaBalance: -623.50,
              expectedAfterBalance: -623.50,
            ),
          ],
        );
      }

      Future<SplitwiseImportExecuteModel> fakeExecute(
        SplitwiseImportRequestPayload payload,
      ) async {
        return const SplitwiseImportExecuteModel(
          batchId: 'batch_1',
          batchKey: 'batch_key_test',
          status: 'COMPLETED',
          groupId: 'grp_ghr',
          groupName: 'Ghr Ka loan!!',
          currency: 'INR',
          importedExpenseCount: 115,
          importedAdjustmentCount: 1,
          importedSettlementCount: 18,
          skippedDuplicateCount: 0,
          totalExpenseRecordsRepresented: 116,
          totalPaymentRecordsRepresented: 18,
          totalExpenseAmount: 16968.00,
          totalPaymentAmount: 5976.77,
          reconciliationPassed: true,
          reconciliationChecks: ReconciliationChecksSummaryModel(
            allPassed: true,
            checks: {'all_member_balances_reconciled': true},
          ),
          balanceReconciliation: [
            MemberBalanceReconciliationModel(
              csvName: 'Sudhanshu Patel',
              userId: uidSudhanshu,
              fullName: 'Sudhanshu Patel',
              currency: 'INR',
              beforeBalance: 0.0,
              csvDeltaBalance: 1132.33,
              expectedAfterBalance: 1132.33,
              actualAfterBalance: 1132.33,
            ),
          ],
        );
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: SplitwiseImportScreen(
            initialGroup: groupGhr,
            initialCsvContent: 'Date,Description,Category,Cost,Currency,A,B',
            onPreviewOverride: fakePreview,
            onExecuteOverride: fakeExecute,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(resolveCalls, 1);
      expect(find.text('AMBIGUOUS'), findsOneWidget);

      // Select unambiguous Yash Kushwah candidate
      final resolveField = find.text('Resolve Yash Kushwah');
      await tester.ensureVisible(resolveField);
      await tester.pumpAndSettle();
      await tester.tap(resolveField);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yash Kushwah (ya***@other.net)').last);
      await tester.pumpAndSettle();

      expect(resolveCalls, 2);
      expect(find.text('+₹1,132.33'), findsOneWidget);
      expect(find.text('-₹539.51'), findsOneWidget);
      expect(find.text('+₹30.68'), findsOneWidget);
      expect(find.text('-₹623.50'), findsOneWidget);

      // Confirm import
      final confirmBtn = find.text('Confirm & Import 134 Transactions');
      await tester.ensureVisible(confirmBtn);
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      expect(find.text('Import Verified & Reconciled'), findsOneWidget);
    },
  );

  test('executeSplitwiseImport invalidates cached offline overview and group dashboard snapshots', () async {
    final fakeRepo = GroupRepository(apiClient: _FakeImportApiClient());

    Injection.dataCache.setOverviewSnapshot(
      summary: ActivitySummaryModel(
        totalNetBalance: 0.0,
        youAreOwedTotal: 0.0,
        youOweTotal: 0.0,
        monthlySpending: 0.0,
        currency: 'INR',
        activeGroupsCount: 1,
        activeFriendsCount: 3,
      ),
      activities: const [],
      groups: const [groupGhr],
      currency: 'INR',
    );
    Injection.dataCache.setGroupDashboard(
      'grp_ghr',
      GroupDashboardSnapshot(
        detail: GroupDetailModel(
          group: groupGhr,
          members: members,
          netBalances: const [],
          simplifiedDebts: const [],
          bilateralDebts: const [],
        ),
        firstPageExpenses: const [],
        pendingInvitations: const [],
        fetchedAt: DateTime.now(),
      ),
    );

    expect(Injection.dataCache.isGroupDashboardFresh('grp_ghr'), isTrue);
    final beforeVersion = Injection.dataCache.overviewVersion.value;

    final result = await fakeRepo.executeSplitwiseImport(
      const SplitwiseImportRequestPayload(
        csvContent: 'Date,Description,Category,Cost,Currency,A,B',
        groupId: 'grp_ghr',
      ),
    );

    expect(result.reconciliationPassed, isTrue);
    expect(Injection.dataCache.isGroupDashboardFresh('grp_ghr'), isFalse);
    expect(Injection.dataCache.overviewVersion.value, greaterThan(beforeVersion));
  });
}
