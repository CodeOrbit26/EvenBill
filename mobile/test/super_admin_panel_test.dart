import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/admin_models.dart';
import 'package:evenbill/core/models/entitlement_model.dart';
import 'package:evenbill/core/models/notification_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/widgets/dialogs/evenbill_bottom_sheet.dart';
import 'package:evenbill/screens/admin/admin_audit_logs_screen.dart';
import 'package:evenbill/screens/admin/admin_plan_config_screen.dart';
import 'package:evenbill/screens/admin/admin_user_subscription_screen.dart';
import 'package:evenbill/screens/admin/admin_users_screen.dart';
import 'package:evenbill/screens/admin/super_admin_dashboard_screen.dart';
import 'package:evenbill/screens/profile/edit_profile_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

void main() {
  GoogleFonts.config.allowRuntimeFetching = false;

  late MockAuthRepository mockAuth;
  late MockSubscriptionRepository mockSub;
  late MockNotificationRepository mockNotif;
  late MockAdminRepository mockAdmin;

  setUp(() {
    Injection.reset();
    mockAuth = MockAuthRepository();
    mockSub = MockSubscriptionRepository();
    mockNotif = MockNotificationRepository();
    mockAdmin = MockAdminRepository()..seedDefaultSampleData();
    Injection.setMockRepositories(
      auth: mockAuth,
      subscription: mockSub,
      notification: mockNotif,
      admin: mockAdmin,
    );
  });

  tearDown(() {
    Injection.reset();
  });

  testWidgets(
    'Ordinary non-admin user NEVER sees Administration section in ProfileSettingsScreen',
    (WidgetTester tester) async {
      mockAuth.currentUser = const UserModel(
        id: 'user_regular',
        email: 'regular@evenbill.app',
        fullName: 'Regular User',
        isVerified: true,
        isSuperAdmin: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.dark,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('SUPPORT'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Administration'), findsNothing);
      expect(find.text('Admin Dashboard'), findsNothing);
      expect(find.text('Subscription Configuration'), findsNothing);
      expect(find.text('Admin Audit Logs'), findsNothing);
    },
  );

  testWidgets(
    'Verified Super Admin sees Administration section and navigates dashboard -> user -> grant & revoke Pro',
    (WidgetTester tester) async {
      mockAuth.currentUser = const UserModel(
        id: 'admin_1',
        email: 'abhaygupta26nov11@gmail.com',
        fullName: 'Abhay Gupta',
        isVerified: true,
        isPro: true,
        isSuperAdmin: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.dark,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Administration'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Administration'), findsOneWidget);
      expect(find.text('Admin Dashboard'), findsOneWidget);
      expect(find.text('User Management'), findsOneWidget);
      expect(find.text('Subscription Management'), findsOneWidget);
      expect(find.text('Subscription Configuration'), findsOneWidget);
      expect(find.text('Admin Audit Logs'), findsOneWidget);

      // Navigate into Admin Dashboard
      await tester.tap(find.text('Admin Dashboard'));
      await tester.pumpAndSettle();
      expect(find.byType(SuperAdminDashboardScreen), findsOneWidget);
      expect(find.text('Live System Metrics'), findsOneWidget);
      expect(find.text('Expired Subscriptions'), findsOneWidget);

      // Navigate into User Management
      final dashboardScroll = find
          .descendant(
            of: find.byType(SuperAdminDashboardScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byIcon(Icons.manage_accounts_rounded),
        250,
        scrollable: dashboardScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.manage_accounts_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(AdminUsersScreen), findsOneWidget);
      expect(find.text('Riya Sharma'), findsOneWidget);
      expect(find.text('Arjun Patel'), findsOneWidget);

      // Search for Free user Riya Sharma
      await tester.enterText(find.byType(TextField), 'free.member');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(find.text('Riya Sharma'), findsOneWidget);
      expect(find.text('Arjun Patel'), findsNothing);

      // Open Riya's entitlement detail screen
      await tester.tap(find.text('Riya Sharma'));
      await tester.pumpAndSettle();
      expect(find.byType(AdminUserSubscriptionScreen), findsOneWidget);
      expect(find.text('FREE'), findsWidgets);

      final detailScroll = find
          .descendant(
            of: find.byType(AdminUserSubscriptionScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      // Trigger Grant Pro dialog -> validate empty reason guard first
      await tester.scrollUntilVisible(
        find.text('Grant Pro'),
        250,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Grant Pro'));
      await tester.pumpAndSettle();
      expect(find.text('Grant Manual Pro Access'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.widgetWithText(ElevatedButton, 'Grant Pro'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('at least 3 characters'), findsOneWidget);

      // Enter mandatory reason + confirm checkbox -> apply Pro
      await tester.enterText(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.byType(TextField),
        ),
        'Supporter reward #104',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.byType(CheckboxListTile),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.widgetWithText(ElevatedButton, 'Grant Pro'),
        ),
      );
      await tester.pumpAndSettle();

      // Verify immediate UI reflects PRO state and audit log recorded
      await tester.scrollUntilVisible(
        find.text('Revoke Manual Pro'),
        250,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('Revoke Manual Pro'), findsOneWidget);
      expect(find.textContaining('Supporter reward #104'), findsWidgets);

      // Revoke manual Pro cleanly with confirmation & mandatory reason
      await tester.tap(find.text('Revoke Manual Pro'));
      await tester.pumpAndSettle();
      expect(find.text('Revoke Manual Pro Access?'), findsOneWidget);

      await tester.enterText(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.byType(TextField),
        ),
        'Completed manual verification window',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.byType(CheckboxListTile),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.widgetWithText(ElevatedButton, 'Revoke Manual Pro'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Grant Pro'),
        -250,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('Grant Pro'), findsOneWidget);
      expect(
        mockAdmin.auditLogs.any(
          (l) =>
              l.actionType == 'PRO_REVOKED' &&
              l.targetEmailSnapshot == 'free.member@evenbill.app',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Super Admin handles 403 backend errors honestly & Audit History screen renders in Light Mode',
    (WidgetTester tester) async {
      mockAdmin.overviewError = ApiException(
        'Super Admin privileges are required to access this resource.',
        statusCode: 403,
        isForbidden: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const SuperAdminDashboardScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Super Admin Access Unavailable'), findsOneWidget);
      expect(find.text('Try Again'), findsOneWidget);

      // Also verify Audit Logs screen in Light mode
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const AdminAuditLogsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Admin Audit Logs'), findsOneWidget);
      expect(find.text('Target: pro.member@evenbill.app'), findsOneWidget);
      expect(find.text('Reason: Verified early tester'), findsOneWidget);

      // Verify Subscription Configuration screen updates Free limit cleanly with reason & confirm dialog
      mockAdmin.overviewError = null;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AdminPlanConfigScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Subscription Configuration'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '2500');
      await tester.scrollUntilVisible(
        find.text('Save Plan Configuration'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Plan Configuration'));
      await tester.pumpAndSettle();

      expect(find.text('Apply Server Plan Configuration?'), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.byType(TextField),
        ),
        'Promotional free limit bump',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(EvenBillBottomSheetContainer),
          matching: find.byType(CheckboxListTile),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(ElevatedButton, 'Apply Configuration'),
      );
      await tester.pumpAndSettle();

      expect(mockAdmin.planConfig.freeDailyExpenseLimitInr, 2500.0);
      expect(
        mockAdmin.planConfig.lastUpdateReason,
        'Promotional free limit bump',
      );
      expect(
        mockAdmin.auditLogs.any((l) => l.actionType == 'PLAN_CONFIG_UPDATED'),
        isTrue,
      );
    },
  );

  testWidgets(
    'Super Admin displays ADMIN badge (not PRO), hides Delete Account tile, and sees ADMIN pill in user directory',
    (WidgetTester tester) async {
      final adminUser = const UserModel(
        id: 'admin_1',
        email: 'abhaygupta26nov11@gmail.com',
        fullName: 'Abhay Admin',
        isPro: true,
        isVerified: true,
        isSuperAdmin: true,
      );
      mockAuth.currentUser = adminUser;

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

      expect(find.byKey(const Key('accounts_admin_badge')), findsOneWidget);
      expect(find.byKey(const Key('accounts_pro_badge')), findsNothing);
      expect(find.text('Super Admin • Full Platform Access'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Sign out'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings_delete_account_tile')), findsNothing);

      // EditProfileScreen Membership card also renders ADMIN rather than PRO
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: EditProfileScreen(user: adminUser),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Account Membership'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('ADMIN'), findsOneWidget);
      expect(find.text('Protected platform administrator account'), findsOneWidget);
    },
  );

  testWidgets(
    'One-time "You\'re now a Pro member!" popup appears once when pendingProGrantNotice is active and marks notification read',
    (WidgetTester tester) async {
      final mockGroups = MockGroupRepository();
      final mockFriends = MockFriendRepository();
      final mockActivity = MockActivityRepository();
      Injection.setMockRepositories(
        auth: mockAuth,
        subscription: mockSub,
        notification: mockNotif,
        admin: mockAdmin,
        group: mockGroups,
        friend: mockFriends,
        activity: mockActivity,
      );
      final now = DateTime.now().toUtc();
      mockNotif.notifications.add(
        AppNotificationModel(
          id: 'notif_pro_1',
          recipientUserId: 'user_1',
          notificationType: 'PRO_GRANTED',
          title: "You're now a Pro member!",
          body: 'An administrator upgraded your account to EvenBill Pro.',
          isRead: false,
          createdAt: now,
        ),
      );
      mockSub.currentEntitlement = EntitlementModel(
        plan: 'PRO',
        isPro: true,
        status: 'ACTIVE',
        entitlementSource: 'ADMIN_MANUAL',
        voiceEnabled: true,
        scanAndPayEnabled: true,
        pendingProGrantNotice: PendingProGrantNotice(
          notificationId: 'notif_pro_1',
          title: "You're now a Pro member!",
          body: 'An administrator upgraded your account to EvenBill Pro.',
          createdAt: now,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("You're now a Pro member!"), findsOneWidget);
      expect(
        mockNotif.notifications.firstWhere((n) => n.id == 'notif_pro_1').isRead,
        isTrue,
      );
      await tester.tap(find.byKey(const Key('pro_grant_welcome_ok_button')));
      await tester.pumpAndSettle();
      expect(find.text("You're now a Pro member!"), findsNothing);

      // Rebuilding shell for the same user MUST NOT show popup a second time
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('shell_rebuild'),
          theme: AppTheme.lightTheme,
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text("You're now a Pro member!"), findsNothing);
    },
  );

  testWidgets(
    'Super Admin user detail shows Group Memberships, Suspends/Reactivates with reason, and executes Force Remove preview & REMOVE confirmation',
    (WidgetTester tester) async {
      final now = DateTime.now().toUtc();
      mockAdmin.userDetails['user_free'] = AdminUserDetailModel(
        id: 'user_free',
        email: 'free.member@evenbill.app',
        fullName: 'Riya Sharma',
        defaultCurrency: 'INR',
        timezone: 'Asia/Kolkata',
        isActive: true,
        isVerified: true,
        isSuperAdmin: false,
        plan: 'FREE',
        isPro: false,
        subscriptionStatus: 'FREE',
        entitlementSource: 'FREE',
        isLifetime: false,
        dailyLimitInr: 1500.0,
        dailyUsedInr: 450.0,
        dailyRemainingInr: 1050.0,
        dailyResetsAt: now.add(const Duration(hours: 8)),
        groupMemberships: [
          AdminUserGroupMembershipModel(
            groupId: 'grp_1',
            groupName: 'Goa Villa 2026',
            role: 'OWNER',
            isActive: true,
            isArchived: false,
            joinedAt: now.subtract(const Duration(days: 10)),
          ),
        ],
        createdAt: now.subtract(const Duration(days: 12)),
      );
      mockAdmin.removalPreviews['user_free'] = const AdminForceRemovePreviewModel(
        userId: 'user_free',
        email: 'free.member@evenbill.app',
        fullName: 'Riya Sharma',
        canForceRemove: true,
        unresolvedBalances: [
          AdminForceRemoveUnresolvedBalanceItem(
            scope: 'GROUP',
            groupId: 'grp_1',
            groupName: 'Goa Villa 2026',
            netBalance: 120.0,
            currency: 'INR',
          ),
        ],
        ownedGroups: [
          AdminForceRemoveOwnedGroupPreview(
            groupId: 'grp_1',
            groupName: 'Goa Villa 2026',
            activeMemberCount: 2,
            successorEmail: 'member2@evenbill.app',
            resolutionAction: 'TRANSFER_OWNERSHIP',
          ),
        ],
        groupMembershipsCount: 1,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AdminUserSubscriptionScreen(
            userId: 'user_free',
            initialSummary: mockAdmin.users.first,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Goa Villa 2026'), findsOneWidget);
      expect(find.byKey(const Key('admin_suspend_user_button')), findsOneWidget);

      // Suspend user
      await tester.tap(find.byKey(const Key('admin_suspend_user_button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('admin_lifecycle_reason_field')),
        'Policy abuse verified',
      );
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('admin_lifecycle_submit_button')));
      await tester.pumpAndSettle();

      expect(mockAdmin.userDetails['user_free']!.isSuspended, isTrue);
      expect(find.text('Policy abuse verified'), findsWidgets);
      expect(find.byKey(const Key('admin_reactivate_user_button')), findsOneWidget);

      // AdminUsersScreen Suspended filter shows Riya Sharma cleanly
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const AdminUsersScreen(initialFilter: 'SUSPENDED'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Riya Sharma'), findsOneWidget);
      expect(find.text('SUSPENDED'), findsOneWidget);

      // Reopen detail and Force Remove with REMOVE confirmation
      await tester.tap(find.text('Riya Sharma'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('admin_force_remove_button')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('admin_force_remove_button')));
      await tester.pumpAndSettle();

      expect(find.text('Unresolved Balances (1)'), findsOneWidget);
      expect(find.text('Owned Groups Resolution (1)'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('admin_force_remove_reason_field')),
        'Final fraud removal',
      );
      await tester.enterText(
        find.byKey(const Key('admin_force_remove_confirm_field')),
        'REMOVE',
      );
      await tester.tap(find.byKey(const Key('admin_force_remove_submit_button')));
      await tester.pumpAndSettle();

      expect(
        mockAdmin.auditLogs.any(
          (l) => l.actionType == 'ADMIN_FORCED_USER_REMOVAL',
        ),
        isTrue,
      );
      expect(mockAdmin.users.any((u) => u.id == 'user_free'), isFalse);
    },
  );
}
