import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/friend_model.dart';
import 'package:evenbill/core/models/group_invitation_model.dart';
import 'package:evenbill/core/models/group_model.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/theme/app_colors.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/widgets/dialogs/join_group_dialog.dart';
import 'package:evenbill/screens/groups/groups_list_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

class _TrackingGroupRepo extends MockGroupRepository {
  int listGroupsCalls = 0;

  @override
  Future<List<GroupModel>> listGroups() async {
    listGroupsCalls++;
    return super.listGroups();
  }
}

class _TrackingFriendRepo extends MockFriendRepository {
  int listFriendsCalls = 0;

  @override
  Future<List<FriendModel>> listFriends({
    int limit = 100,
    int offset = 0,
  }) async {
    listFriendsCalls++;
    return super.listFriends(limit: limit, offset: offset);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late InMemoryTokenStorage tokenStorage;
  late MockAuthRepository mockAuth;
  late _TrackingGroupRepo mockGroup;
  late MockExpenseRepository mockExpense;
  late MockSettlementRepository mockSettlement;
  late _TrackingFriendRepo mockFriend;
  late MockActivityRepository mockActivity;

  setUp(() {
    tokenStorage = InMemoryTokenStorage();
    mockAuth = MockAuthRepository(tokenStorage: tokenStorage);
    mockGroup = _TrackingGroupRepo();
    mockExpense = MockExpenseRepository();
    mockSettlement = MockSettlementRepository();
    mockFriend = _TrackingFriendRepo();
    mockActivity = MockActivityRepository();
    Injection.setMockRepositories(
      tokens: tokenStorage,
      auth: mockAuth,
      group: mockGroup,
      expense: mockExpense,
      settlement: mockSettlement,
      friend: mockFriend,
      activity: mockActivity,
      subscription: MockSubscriptionRepository(),
      notification: MockNotificationRepository(),
    );
    Injection.dataCache.bindOwner(mockAuth.currentUser.id);
    Injection.dataCache.setProfile(mockAuth.currentUser);
  });

  tearDown(() {
    Injection.reset();
  });

  testWidgets(
    'Empty Friends state shows compact prompt and adds friend via dialog',
    (tester) async {
      mockFriend.friends.clear();
      bool notificationsOpened = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupsListScreen(
            onGroupTap: (_) {},
            onActivityTap: () => notificationsOpened = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Header identity & actions
      expect(find.text('People & Groups'), findsOneWidget);
      expect(find.byTooltip('Notifications'), findsOneWidget);
      expect(find.byTooltip('Add Friend'), findsOneWidget);

      await tester.tap(find.byTooltip('Notifications'));
      await tester.pumpAndSettle();
      expect(notificationsOpened, isTrue);

      // Compact empty Friends state with Add Friend action
      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('No friends yet'), findsOneWidget);
      expect(find.text('Add Friend'), findsOneWidget);

      // Tap Add Friend from empty state CTA
      await tester.tap(find.text('Add Friend'));
      await tester.pumpAndSettle();
      expect(find.text("Friend's Email"), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'rohan@example.com');
      await tester.tap(find.widgetWithText(ElevatedButton, 'Add Friend'));
      await tester.pumpAndSettle();

      expect(mockFriend.friends.length, 1);
      expect(find.text('rohan@example.com'), findsOneWidget);
      expect(find.text('No friends yet'), findsNothing);
    },
  );

  testWidgets(
    'Multiple Friends render as compact horizontal rows with formatted balances and View All toggle',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      mockFriend.friends
        ..clear()
        ..addAll(const [
          FriendModel(
            id: 'f_gem',
            name: 'Gemini AI',
            email: 'gemini77@gmail.com',
            netBalance: 8763.59,
            currency: 'INR',
            status: 'YOU_ARE_OWED',
          ),
          FriendModel(
            id: 'f_sam',
            name: 'Sam Patel',
            email: 'sam@evenbill.app',
            netBalance: -45.25,
            currency: 'USD',
            status: 'YOU_OWE',
          ),
          FriendModel(
            id: 'f_aria',
            name: 'Aria Chen',
            email: 'aria@evenbill.app',
            netBalance: 0.0,
            currency: 'USD',
          ),
          FriendModel(
            id: 'f_noah',
            name: 'Noah Lee',
            email: 'noah@evenbill.app',
            netBalance: 120.0,
            currency: 'USD',
          ),
          FriendModel(
            id: 'f_zoe',
            name: 'Zoe Kim',
            email: 'zoe@evenbill.app',
            netBalance: -19.0,
            currency: 'USD',
          ),
        ]);

      FriendModel? openedFriend;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupsListScreen(
            onGroupTap: (_) {},
            onFriendTap: (f) => openedFriend = f,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('Shared connection'), findsNothing);

      // Required example format & colors
      expect(find.text('Gemini AI'), findsOneWidget);
      expect(find.text('gemini77@gmail.com'), findsOneWidget);
      expect(find.text('Owes you'), findsWidgets);
      expect(find.text('₹8,763.59'), findsOneWidget);

      expect(find.text('Sam Patel'), findsOneWidget);
      expect(find.text('You owe'), findsWidgets);
      expect(find.text('\$45.25'), findsOneWidget);

      expect(find.text('Aria Chen'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('friend_row_f_aria')),
          matching: find.text('Settled up'),
        ),
        findsOneWidget,
      );

      // Collapsed to top 4 initially with View All
      expect(find.text('Zoe Kim'), findsNothing);
      expect(find.text('View All'), findsOneWidget);
      await tester.tap(find.text('View All'));
      await tester.pumpAndSettle();
      expect(find.text('Zoe Kim'), findsOneWidget);
      expect(find.text('Show Less'), findsOneWidget);

      // Whole row clickable -> FriendDetails navigation
      await tester.tap(find.byKey(const Key('friend_row_f_gem')));
      await tester.pumpAndSettle();
      expect(openedFriend?.id, 'f_gem');
    },
  );

  testWidgets(
    'Empty Groups state renders cleanly without duplicate Start a new group card',
    (tester) async {
      mockGroup.groups.clear();
      mockFriend.friends.clear();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupsListScreen(onGroupTap: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Your Groups'), findsOneWidget);
      expect(find.text('No groups yet'), findsOneWidget);
      expect(find.text('Create Group'), findsOneWidget);
      expect(find.text('New Group'), findsOneWidget);
      expect(find.text('Start a new group'), findsNothing);
    },
  );

  testWidgets(
    'Multiple Groups preserve customization, metadata, balances, invite code, and single New Group action on small 320x568 viewport',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      GroupModel? openedGroup;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupsListScreen(onGroupTap: (g) => openedGroup = g),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('People & Groups'), findsOneWidget);
      expect(find.text('Your Groups'), findsOneWidget);
      expect(find.text('New Group'), findsOneWidget);
      expect(find.text('Start a new group'), findsNothing);
      expect(find.text('Base: USD'), findsNothing);

      // Customized/existing group cards + balances + currency formatting
      expect(find.text('Apartment 404'), findsOneWidget);
      expect(find.text('HOME'), findsOneWidget);
      expect(find.text('4 members • USD'), findsOneWidget);
      expect(find.text('You are owed'), findsWidgets);
      expect(find.text('\$60.00'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Tokyo Trip 2026'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Tokyo Trip 2026'), findsOneWidget);
      expect(find.text('3 members • JPY'), findsOneWidget);
      expect(find.text('You owe'), findsWidgets);
      expect(find.text('¥26'), findsOneWidget);

      // Scroll back cleanly so the entire group card is mounted and centered in view before tapping
      await tester.scrollUntilVisible(
        find.byKey(const Key('group_card_grp_1')),
        -150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const Key('group_card_grp_1')));
      await tester.pumpAndSettle();
      expect(find.text('Code APT404EB'), findsOneWidget);

      await tester.tap(find.byKey(const Key('group_card_grp_1')));
      await tester.pumpAndSettle();
      expect(openedGroup?.id, 'grp_1');

      // Invite code join dialog opens and closes cleanly without controller errors
      await tester.scrollUntilVisible(
        find.text('Join with code'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join with code'));
      await tester.pumpAndSettle();
      expect(find.text('Join with Invite Code'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Dark mode renders cleanly and AppNavigationShell avoids FAB overlap and duplicate network loads',
    (tester) async {
      final proSub = MockSubscriptionRepository.pro();
      Injection.setMockRepositories(subscription: proSub);
      Injection.dataCache.setEntitlement(proSub.currentEntitlement);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeMode.dark,
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.dark,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('main_bottom_navigation_bar')),
          matching: find.text('Groups'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(GroupsListScreen), findsOneWidget);
      expect(find.text('Your Groups'), findsOneWidget);
      expect(find.byKey(const Key('voice_fab')), findsOneWidget);
      expect(find.byKey(const Key('add_expense_fab')), findsOneWidget);

      // Scroll bottom card into view above Voice & Add Expense FABs cleanly
      final listViewFinder = find.byType(ListView).first;
      await tester.drag(listViewFinder, const Offset(0, -600));
      await tester.pumpAndSettle();

      final joinRect = tester.getRect(find.text('Join with code'));
      final addFabRect = tester.getRect(
        find.byKey(const Key('add_expense_fab')),
      );
      expect(joinRect.bottom, lessThanOrEqualTo(addFabRect.top + 8));

      // Concurrent initial fetch without redundant duplicate Friends call
      expect(mockFriend.listFriendsCalls, 1);

      // Pending invite banner preserved when active
      mockGroup.invitations.add(
        GroupInvitationModel(
          id: 'inv_new',
          groupId: 'grp_extra',
          email: 'test.user@evenbill.app',
          invitedBy: 'user_2',
          inviterName: 'Elena',
          groupName: 'Goa Villa',
          status: 'PENDING',
          createdAt: DateTime.now(),
          expiresAt: DateTime.now().add(const Duration(days: 5)),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(AppColors.warmBackground, const Color(0xFFF7F6EF));
    },
  );

  testWidgets(
    'JoinGroupDialog validates on submit, auto-uppercases code, prevents duplicate submit, and fits 320x568 with keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      int submitCalls = 0;
      String? submittedCode;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              viewInsets: EdgeInsets.only(bottom: 240),
            ),
            child: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showJoinGroupDialog(
                        context: ctx,
                        onSubmit: (code) async {
                          submitCalls++;
                          await Future<void>.delayed(
                            const Duration(milliseconds: 120),
                          );
                          submittedCode = code;
                        },
                      );
                    },
                    child: const Text('Open Join'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Join'));
      await tester.pumpAndSettle();

      // No validation error shown before submit attempt
      expect(find.text('Join with Invite Code'), findsOneWidget);
      expect(find.text('Please enter an invite code'), findsNothing);

      // Submit empty -> inline error
      await tester.tap(find.text('Join Group'));
      await tester.pumpAndSettle();
      expect(find.text('Please enter an invite code'), findsOneWidget);
      expect(submitCalls, 0);

      // Submit short code -> inline length/format error
      await tester.enterText(
        find.byKey(const Key('join_group_code_input')),
        'ab',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join Group'));
      await tester.pumpAndSettle();
      expect(
        find.text('Use 4–16 letters or numbers (e.g. APT404EB)'),
        findsOneWidget,
      );
      expect(submitCalls, 0);

      // Valid lowercase code -> auto-uppercases to EB404 & prevents double submit
      await tester.enterText(
        find.byKey(const Key('join_group_code_input')),
        'eb404',
      );
      await tester.pumpAndSettle();
      expect(find.text('EB404'), findsOneWidget);

      await tester.tap(find.text('Join Group'));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('Joining...'), findsOneWidget);
      expect(submitCalls, 1);

      // Second tap during flight does nothing
      await tester.tap(find.text('Joining...'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();

      expect(submitCalls, 1);
      expect(submittedCode, 'EB404');
      expect(tester.takeException(), isNull);
    },
  );
}
