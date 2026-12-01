import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/config/app_config.dart';
import 'core/theme/app_theme.dart';
import 'core/providers/theme_provider.dart';
import 'routing/app_router.dart';
import 'screens/splash/splash_screen.dart';
import 'screens/onboarding/onboarding_screen.dart';
import 'screens/auth/sign_in_screen.dart';
import 'screens/auth/registration_screen.dart';
import 'screens/shell/app_navigation_shell.dart';
import 'core/di/injection.dart';
import 'core/services/push_notification_service.dart';
import 'core/services/startup_perf.dart';
import 'core/services/supabase_service.dart';

Future<void> main() async {
  StartupPerf.resetForMeasurement();
  WidgetsFlutterBinding.ensureInitialized();
  debugPrint(
    '[AppConfig] env=${AppConfig.environmentName} api=${AppConfig.apiBaseUrl}',
  );
  // Stage A: kick off backend wakeup, Supabase, and Firebase SDK initialization
  // concurrently without blocking first paint, while waiting briefly for local token/theme warm-up.
  unawaited(Injection.apiClient.warmUpBackend());
  unawaited(SupabaseService.initialize());
  unawaited(PushNotificationService.initializeClient());
  await Future.any<void>([
    Injection.tokenStorage.warmUp(),
    Future<void>.delayed(const Duration(milliseconds: 550)),
  ]);
  final savedThemeRaw = await Injection.tokenStorage.getThemeMode().timeout(
    const Duration(milliseconds: 250),
    onTimeout: () => null,
  );
  final initialThemeMode = parseThemeModeName(savedThemeRaw);
  StartupPerf.mark('main_init_done');
  runApp(EvenBillApp(useRouter: true, initialThemeMode: initialThemeMode));
}

enum AppFlowState {
  splash,
  onboarding,
  signIn,
  registration,
  authenticatedShell,
}

class EvenBillApp extends StatefulWidget {
  final bool useRouter;
  final String? initialLocation;
  final ThemeMode initialThemeMode;

  const EvenBillApp({
    super.key,
    this.useRouter = false,
    this.initialLocation,
    this.initialThemeMode = ThemeMode.light,
  });

  @override
  State<EvenBillApp> createState() => _EvenBillAppState();
}

class _EvenBillAppState extends State<EvenBillApp> {
  late ThemeMode _themeMode;
  AppFlowState _flowState = AppFlowState.splash;

  @override
  void initState() {
    super.initState();
    _themeMode = widget.initialThemeMode;
  }

  void _handleThemeChange(ThemeMode mode) {
    setState(() => _themeMode = mode);
    Injection.tokenStorage.saveThemeMode(mode.name);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.useRouter) {
      return ProviderScope(
        overrides: [
          initialThemeModeProvider.overrideWithValue(widget.initialThemeMode),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            final activeThemeMode = ref.watch(themeModeProvider);
            final router = widget.initialLocation != null
                ? createAppRouter(
                    getThemeMode: () => ref.watch(themeModeProvider),
                    onThemeChanged: (mode) =>
                        ref.read(themeModeProvider.notifier).setThemeMode(mode),
                    initialLocation: widget.initialLocation!,
                  )
                : ref.watch(appRouterProvider);

            return MaterialApp.router(
              title: 'EvenBill',
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: activeThemeMode,
              routerConfig: router,
            );
          },
        ),
      );
    }

    return ProviderScope(
      child: MaterialApp(
        title: 'EvenBill',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: _themeMode,
        home: _buildCurrentScreen(),
      ),
    );
  }

  Widget _buildCurrentScreen() {
    switch (_flowState) {
      case AppFlowState.splash:
        return SplashScreen(
          onFinish: () async {
            try {
              final token = await Injection.tokenStorage.getAccessToken();
              if (token != null && token.isNotEmpty && mounted) {
                setState(() => _flowState = AppFlowState.authenticatedShell);
                return;
              }
            } catch (_) {}
            if (mounted) {
              setState(() => _flowState = AppFlowState.onboarding);
            }
          },
        );

      case AppFlowState.onboarding:
        return OnboardingScreen(
          onGetStarted: () =>
              setState(() => _flowState = AppFlowState.registration),
          onSignIn: () => setState(() => _flowState = AppFlowState.signIn),
          onSkipToApp: () =>
              setState(() => _flowState = AppFlowState.authenticatedShell),
        );

      case AppFlowState.signIn:
        return SignInScreen(
          onSignInSuccess: () =>
              setState(() => _flowState = AppFlowState.authenticatedShell),
          onNavigateToRegister: () =>
              setState(() => _flowState = AppFlowState.registration),
          onBack: () => setState(() => _flowState = AppFlowState.onboarding),
        );

      case AppFlowState.registration:
        return RegistrationScreen(
          onRegisterSuccess: () =>
              setState(() => _flowState = AppFlowState.authenticatedShell),
          onNavigateToLogin: () =>
              setState(() => _flowState = AppFlowState.signIn),
          onBack: () => setState(() => _flowState = AppFlowState.onboarding),
        );

      case AppFlowState.authenticatedShell:
        return AppNavigationShell(
          currentThemeMode: _themeMode,
          onThemeChanged: _handleThemeChange,
          onSignOut: () => setState(() => _flowState = AppFlowState.signIn),
        );
    }
  }
}
