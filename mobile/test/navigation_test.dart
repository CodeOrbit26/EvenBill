import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:evenbill/main.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';
import 'package:evenbill/core/widgets/buttons/primary_button.dart';

import 'mocks/mock_repositories.dart';

void main() {
  setUp(() {
    Injection.setMockRepositories(
      auth: MockAuthRepository(),
      group: MockGroupRepository(),
      expense: MockExpenseRepository(),
      settlement: MockSettlementRepository(),
      friend: MockFriendRepository(),
      activity: MockActivityRepository(),
      subscription: MockSubscriptionRepository(),
    );
  });

  tearDown(() {
    Injection.reset();
  });

  testWidgets(
    'Full navigation flow from Onboarding to Shell and Tab switching',
    (tester) async {
      await tester.pumpWidget(const EvenBillApp());
      // Advance splash screen timer (2200ms)
      await tester.pump(const Duration(milliseconds: 2300));
      await tester.pumpAndSettle();

      // Verify Two-Option Welcome screen is shown
      expect(find.text('Welcome to EvenBill'), findsOneWidget);
      expect(find.text('Log In'), findsOneWidget);
      expect(find.text('Create Account'), findsOneWidget);

      // Tap Log In to go to SignInScreen
      await tester.tap(find.text('Log In'));
      await tester.pumpAndSettle();

      // Verify Sign In screen is shown
      expect(find.text('Sign In to EvenBill'), findsOneWidget);

      // Enter credentials and tap Sign In
      await tester.enterText(
        find.byType(TextField).first,
        'abhay.gupta@gmail.com',
      );
      await tester.enterText(find.byType(TextField).last, 'Password123!');
      final signInButton = find.widgetWithText(PrimaryButton, 'Sign In');
      await tester.ensureVisible(signInButton);
      await tester.tap(signInButton);
      await tester.pumpAndSettle();

      // Verify we are in the main shell on the Overview tab
      expect(find.byType(AppNavigationShell), findsOneWidget);
      expect(find.text('Recent Expenses'), findsOneWidget);
      expect(find.text('Add Expense'), findsOneWidget);

      // Switch to Groups Tab (Destination index 1)
      await tester.tap(find.text('Groups'));
      await tester.pumpAndSettle();
      expect(find.text('People & Groups'), findsOneWidget);
      expect(find.text('Your Groups'), findsOneWidget);
      expect(find.text('Apartment 404'), findsOneWidget);

      // Switch to Accounts Tab (Destination index 2)
      await tester.tap(find.text('Accounts'));
      await tester.pumpAndSettle();
      expect(find.text('Accounts'), findsWidgets);
      expect(find.text('Abhay Gupta'), findsOneWidget);
      expect(find.text('Subscription & Pro Status'), findsOneWidget);

      // Open Pro Paywall from Subscription & Pro Status row
      await tester.tap(find.widgetWithText(TextButton, 'Upgrade'));
      await tester.pumpAndSettle();
      expect(find.text('EvenBill Pro'), findsOneWidget);
      expect(find.text('Unlimited AI Receipt Itemization'), findsOneWidget);

      // Close Paywall
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      // Switch back to Overview
      await tester.tap(find.text('Overview'));
      await tester.pumpAndSettle();

      // Verify redundant History/Activity button is removed and Notifications + Recent Expenses are active
      expect(find.byTooltip('Activity'), findsNothing);
      expect(find.byTooltip('Notifications'), findsOneWidget);
      await tester.tap(find.byTooltip('Notifications'));
      await tester.pumpAndSettle();
      expect(find.text('Notifications'), findsOneWidget);

      // Back from Notifications and let transient welcome snackbar dismiss cleanly
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('Recent Expenses'), findsOneWidget);

      // Switch to consolidated Recent Expenses directly inside Overview
      await tester.tap(find.text('Recent Expenses'));
      await tester.pumpAndSettle();
      expect(find.textContaining('All ('), findsOneWidget);

      // Tap Add Expense FAB
      await tester.tap(find.text('Add Expense'));
      await tester.pumpAndSettle();
      expect(find.text('Description'), findsOneWidget);
      expect(find.text('Split method'), findsOneWidget);

      // Close Add Expense
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
    },
  );
}
