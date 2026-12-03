import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/main.dart';
import 'package:evenbill/screens/onboarding/onboarding_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';
import 'package:evenbill/screens/splash/startup_transition_screen.dart';

import 'mocks/mock_repositories.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  tearDown(() {
    Injection.reset();
  });

  testWidgets(
    'EvenBillApp transitions directly to Onboarding without a prolonged logo splash screen',
    (tester) async {
      final tokenStorage = InMemoryTokenStorage();
      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: MockAuthRepository(tokenStorage: tokenStorage),
      );

      await tester.pumpWidget(const EvenBillApp());
      await tester.pumpAndSettle();

      // Transitions directly to Onboarding without a lingering startup splash screen
      expect(find.byType(StartupTransitionScreen), findsNothing);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      expect(find.text('Welcome to EvenBill'), findsOneWidget);
      expect(find.text('Log In'), findsOneWidget);
      expect(find.text('Create Account'), findsOneWidget);
    },
  );

  testWidgets(
    'EvenBillApp with warmed cached session opens directly into authenticated shell without splash',
    (tester) async {
      final tokenStorage = InMemoryTokenStorage();
      const user = UserModel(
        id: '11111111-1111-4111-8111-111111111111',
        email: 'abhay@evenbill.app',
        fullName: 'Abhay Gupta',
        defaultCurrency: 'INR',
      );
      await tokenStorage.saveTokens(
        accessToken: 'cached_access_token',
        refreshToken: 'cached_refresh_token',
      );
      await tokenStorage.saveUser(user);

      final mockAuth = MockAuthRepository(tokenStorage: tokenStorage)
        ..currentUser = user;
      Injection.setMockRepositories(
        tokens: tokenStorage,
        auth: mockAuth,
        group: MockGroupRepository(),
        expense: MockExpenseRepository(),
        settlement: MockSettlementRepository(),
        friend: MockFriendRepository(),
        activity: MockActivityRepository(),
        subscription: MockSubscriptionRepository(),
        notification: MockNotificationRepository(),
      );

      await tester.pumpWidget(const EvenBillApp(useRouter: true));
      await tester.pumpAndSettle();

      expect(find.byType(AppNavigationShell), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );
}
