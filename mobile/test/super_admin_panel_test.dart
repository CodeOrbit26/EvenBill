import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/widgets/dialogs/evenbill_bottom_sheet.dart';
import 'package:evenbill/screens/admin/admin_audit_logs_screen.dart';
import 'package:evenbill/screens/admin/admin_plan_config_screen.dart';
import 'package:evenbill/screens/admin/admin_user_subscription_screen.dart';
import 'package:evenbill/screens/admin/admin_users_screen.dart';
import 'package:evenbill/screens/admin/super_admin_dashboard_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';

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
}
