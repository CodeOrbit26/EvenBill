import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/config/app_config.dart';
import 'core/theme/app_theme.dart';
import 'core/providers/theme_provider.dart';
import 'core/utils/identity_utils.dart';
import 'routing/app_router.dart';
import 'screens/splash/startup_transition_screen.dart';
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
  await Injection.tokenStorage.warmUp().timeout(
    const Duration(milliseconds: 3000),
    onTimeout: () {},
  );
  final cachedUser = Injection.tokenStorage.getCachedUserSync();
  final cachedAccess = Injection.tokenStorage.getCachedAccessTokenSync() ?? '';
  final cachedRefresh =
      Injection.tokenStorage.getCachedRefreshTokenSync() ?? '';
  if (cachedUser != null &&
      !isPlaceholderUserId(cachedUser.id) &&
      !cachedUser.email.endsWith('@member.evenbill.local') &&
      (cachedAccess.isNotEmpty || cachedRefresh.isNotEmpty)) {
    Injection.dataCache.bindOwner(cachedUser.id);
    Injection.dataCache.setProfile(cachedUser);
    Injection.currencyPreference.syncFromUser(cachedUser);
    await Injection.dataCache
        .restorePersistedOverview(Injection.tokenStorage, cachedUser.id)
        .timeout(const Duration(milliseconds: 400), onTimeout: () => null);
  }
  final savedThemeRaw = Injection.tokenStorage.getCachedThemeModeSync();
  final initialThemeMode = parseThemeModeName(savedThemeRaw);
  StartupPerf.mark('main_init_done');
  runApp(EvenBillApp(useRouter: true, initialThemeMode: initialThemeMode));
}

enum AppFlowState {
  initializing,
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
    this.initialThemeMode = ThemeMode.system,
  });

  @override
  State<EvenBillApp> createState() => _EvenBillAppState();
}

class _EvenBillAppState extends State<EvenBillApp> {
  late ThemeMode _themeMode;
  AppFlowState _flowState = AppFlowState.initializing;

  @override
  void initState() {
    super.initState();
    _themeMode = widget.initialThemeMode;
    if (!widget.useRouter) {
      _resolveInitialFlowState();
    }
  }

  Future<void> _resolveInitialFlowState() async {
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
      case AppFlowState.initializing:
        return const StartupTransitionScreen();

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
