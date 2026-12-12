import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthChangeEvent, Session;

import '../models/user_model.dart';
import '../network/api_client.dart';
import '../repositories/auth_repository.dart';
import '../network/token_storage.dart';
import '../di/injection.dart';
import '../services/google_auth_service.dart';
import '../services/push_notification_service.dart';
import '../services/startup_perf.dart';
import '../services/supabase_service.dart';
import '../utils/identity_utils.dart';

/// Authentication state machine states
enum AuthStatus { initializing, unauthenticated, authenticated, expired, error }

/// Immutable authentication state
class AuthState {
  final AuthStatus status;
  final UserModel? user;
  final String? errorMessage;
  final bool setupSkipped;

  const AuthState({
    required this.status,
    this.user,
    this.errorMessage,
    this.setupSkipped = false,
  });

  const AuthState.initializing()
    : status = AuthStatus.initializing,
      user = null,
      errorMessage = null,
      setupSkipped = false;

  const AuthState.unauthenticated()
    : status = AuthStatus.unauthenticated,
      user = null,
      errorMessage = null,
      setupSkipped = false;

  const AuthState.authenticated(UserModel user, {bool setupSkipped = false})
    : status = AuthStatus.authenticated,
      user = user,
      errorMessage = null,
      setupSkipped = setupSkipped;

  const AuthState.expired({String? message, UserModel? cachedUser})
    : status = AuthStatus.expired,
      user = cachedUser,
      errorMessage =
          message ?? 'Your session has expired. Please sign in again.',
      setupSkipped = false;

  const AuthState.error(String message)
    : status = AuthStatus.error,
      user = null,
      errorMessage = message,
      setupSkipped = false;

  bool get isAuthenticated => status == AuthStatus.authenticated;
  bool get isInitializing => status == AuthStatus.initializing;
  bool get isExpired => status == AuthStatus.expired;
  bool get isUnauthenticated => status == AuthStatus.unauthenticated;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AuthState &&
          runtimeType == other.runtimeType &&
          status == other.status &&
          user == other.user &&
          errorMessage == other.errorMessage &&
          setupSkipped == other.setupSkipped;

  @override
  int get hashCode => Object.hash(status, user, errorMessage, setupSkipped);

  @override
  String toString() =>
      'AuthState(status: $status, user: ${user?.email}, setupSkipped: $setupSkipped, error: $errorMessage)';
}

/// Riverpod 3 Notifier managing the Authentication State Machine
class AuthNotifier extends Notifier<AuthState> {
  late final AuthRepository _authRepository;
  late final TokenStorage _tokenStorage;
  StreamSubscription<dynamic>? _authStateSubscription;
  int _authEpoch = 0;
  int _foregroundAuthDepth = 0;
  bool _isRestoringSession = false;
  bool _initialRestoreScheduled = false;
  bool _pendingExternalOAuthSignIn = false;
  String? _initialSupabaseAccessToken;

  @override
  AuthState build() {
    _authRepository = Injection.authRepository;
    _tokenStorage = Injection.tokenStorage;

    // Register global session expiry callback with ApiClient
    Injection.apiClient.onSessionExpired = (reason) {
      if (ref.mounted) {
        markExpired(reason);
      }
    };

    // Listen to Supabase auth state change events once SDK initializes (either
    // synchronously in tests or asynchronously post-frame in production).
    _initialSupabaseAccessToken =
        SupabaseService.client?.auth.currentSession?.accessToken;
    SupabaseService.whenInitialized((sbClient) {
      if (!ref.mounted) return;
      _attachSupabaseAuthListener(sbClient);
    });

    ref.onDispose(() {
      _authStateSubscription?.cancel();
      _authStateSubscription = null;
    });

    final client = SupabaseService.client;
    // Synchronous cached-session fast path when TokenStorage is already warmed
    // (e.g. unit tests or warm rebuilds), transitioning directly to shell on Frame 1.
    if (_tokenStorage.isWarmedUp) {
      final syncCached = _tokenStorage.getCachedUserSync();
      final syncAccess = _tokenStorage.getCachedAccessTokenSync() ?? '';
      final syncRefresh = _tokenStorage.getCachedRefreshTokenSync() ?? '';
      final activeSbId = client?.auth.currentSession?.user.id;
      final canFastBuildRestore =
          syncCached != null &&
          !isPlaceholderUserId(syncCached.id) &&
          !syncCached.email.endsWith('@member.evenbill.local') &&
          (activeSbId == null || syncCached.id == activeSbId) &&
          (syncAccess.isNotEmpty || syncRefresh.isNotEmpty);

      if (canFastBuildRestore) {
        final enriched = _authRepository.enrichUserWithSupabaseIdentity(
          syncCached,
        );
        Injection.dataCache.bindOwner(enriched.id);
        Injection.dataCache.setProfile(enriched);
        Injection.currencyPreference.syncFromUser(enriched);
        _initialRestoreScheduled = true;
        StartupPerf.mark('auth_stage_b_cached', detail: 'uid=${enriched.id}');
        Injection.dataCache.restorePersistedOverviewSync(
          _tokenStorage,
          enriched.id,
        );
        Future.microtask(() async {
          if (!ref.mounted || _authEpoch != 0) return;
          if (Injection.dataCache.overviewSnapshot == null) {
            await Injection.dataCache.restorePersistedOverview(
              _tokenStorage,
              enriched.id,
            );
          }
          unawaited(_revalidateSessionInBackground(_authEpoch, client));
        });
        return AuthState.authenticated(enriched);
      }
    }

    // Auto-restore session asynchronously on app start unless caller started first
    Future.microtask(() {
      if (ref.mounted && _authEpoch == 0 && !_initialRestoreScheduled) {
        restoreSession();
      }
    });

    return const AuthState.initializing();
  }

  void _attachSupabaseAuthListener(dynamic client) {
    if (_authStateSubscription != null) return;
    _initialSupabaseAccessToken ??= client.auth.currentSession?.accessToken;
    _authStateSubscription = client.auth.onAuthStateChange.listen((data) {
      final AuthChangeEvent event = data.event;
      final Session? session = data.session;
      if (!ref.mounted) return;

      if (event == AuthChangeEvent.signedOut) {
        _authEpoch++;
        _pendingExternalOAuthSignIn = false;
        _initialSupabaseAccessToken = null;
        Injection.dataCache.clear();
        Injection.currencyPreference.clear();
        PushNotificationService.resetSessionBinding();
        _tokenStorage.clearAll();
        if (state.status != AuthStatus.expired) {
          state = const AuthState.unauthenticated();
        }
      } else if ((event == AuthChangeEvent.tokenRefreshed ||
              event == AuthChangeEvent.signedIn ||
              event == AuthChangeEvent.userUpdated ||
              event == AuthChangeEvent.passwordRecovery) &&
          session != null) {
        _tokenStorage.saveTokens(
          accessToken: session.accessToken,
          refreshToken: session.refreshToken ?? '',
        );
        if ((event == AuthChangeEvent.userUpdated ||
                event == AuthChangeEvent.tokenRefreshed) &&
            state.isAuthenticated &&
            state.user != null &&
            state.user!.id == session.user.id) {
          final updatedUser = _authRepository.enrichUserWithSupabaseIdentity(
            state.user!,
          );
          if (updatedUser.googleAvatarUrl != state.user!.googleAvatarUrl ||
              updatedUser.avatarUrl != state.user!.avatarUrl) {
            Injection.dataCache.setProfile(updatedUser);
            unawaited(_tokenStorage.saveUser(updatedUser));
            state = AuthState.authenticated(
              updatedUser,
              setupSkipped: state.setupSkipped,
            );
          }
        }
        final isFreshExternalOAuth =
            event == AuthChangeEvent.signedIn &&
            _foregroundAuthDepth == 0 &&
            !_isRestoringSession &&
            state.status != AuthStatus.initializing &&
            (!state.isAuthenticated || state.user?.id != session.user.id) &&
            (_pendingExternalOAuthSignIn ||
                session.accessToken != _initialSupabaseAccessToken);
        if (isFreshExternalOAuth) {
          _pendingExternalOAuthSignIn = false;
          unawaited(_finalizeExternalOAuthSignIn(session));
        }
      }
    });
  }

  /// Restores session from secure storage, validating credentials against backend
  Future<void> restoreSession() async {
    if (!ref.mounted) return;
    _initialRestoreScheduled = true;
    _isRestoringSession = true;
    try {
      await _performRestoreSession();
    } finally {
      _isRestoringSession = false;
    }
  }

  Future<void> _performRestoreSession() async {
    if (!ref.mounted) return;
    StartupPerf.startSpan('auth_session_restore');
    final epoch = _authEpoch;
    if (!state.isAuthenticated) {
      state = const AuthState.initializing();
    }
    StartupPerf.startSpan('token_storage_warmup');
    await _tokenStorage.warmUp();
    StartupPerf.endSpan('token_storage_warmup');

    var hasAccess = await _tokenStorage.hasAccessToken();
    var refreshToken = await _tokenStorage.getRefreshToken();
    var cachedUser = await _tokenStorage.getCachedUser();
    var client = SupabaseService.client;
    var activeSbId = client?.auth.currentSession?.user.id;

    // Never treat a slow/timed-out secure-storage read as logged out: retry once.
    if (!hasAccess &&
        (refreshToken == null || refreshToken.isEmpty) &&
        _tokenStorage.hadCredentialReadFailure) {
      await _tokenStorage.warmUp(retryTimedOut: true);
      hasAccess = await _tokenStorage.hasAccessToken();
      refreshToken = await _tokenStorage.getRefreshToken();
      cachedUser ??= await _tokenStorage.getCachedUser();
    }

    // Stage B (Instant Local Session Restoration before waiting on Supabase SDK init):
    // If verified non-placeholder cached profile + local credentials exist,
    // render the authenticated shell immediately and revalidate/refresh in Stage C.
    final hasAnyCredential =
        hasAccess ||
        (refreshToken != null && refreshToken.isNotEmpty) ||
        activeSbId != null;
    final canFastRestoreCached =
        cachedUser != null &&
        !isPlaceholderUserId(cachedUser.id) &&
        !cachedUser.email.endsWith('@member.evenbill.local') &&
        (activeSbId == null || cachedUser.id == activeSbId) &&
        hasAnyCredential;

    if (canFastRestoreCached) {
      final enriched = _authRepository.enrichUserWithSupabaseIdentity(
        cachedUser,
      );
      Injection.dataCache.bindOwner(enriched.id);
      Injection.dataCache.setProfile(enriched);
      Injection.currencyPreference.syncFromUser(enriched);
      Injection.dataCache.restorePersistedOverviewSync(
        _tokenStorage,
        enriched.id,
      );
      if (Injection.dataCache.overviewSnapshot == null) {
        await Injection.dataCache.restorePersistedOverview(
          _tokenStorage,
          enriched.id,
        );
      }
      if (ref.mounted && epoch == _authEpoch) {
        StartupPerf.endSpan('auth_session_restore', detail: 'mode=cached');
        StartupPerf.mark('auth_stage_b_cached', detail: 'uid=${enriched.id}');
        state = AuthState.authenticated(enriched);
      }
      unawaited(_revalidateSessionInBackground(epoch, client));
      return;
    }

    // No fast cached profile available: wait briefly for Supabase init (starting
    // if deferred post-frame) to inspect native session cleanly.
    final pendingSb =
        SupabaseService.pendingInitialization ??
        (SupabaseService.isInitialized ? null : SupabaseService.initialize());
    if (pendingSb != null) {
      await pendingSb.timeout(
        const Duration(milliseconds: 1200),
        onTimeout: () => false,
      );
    }

    // Synchronize Supabase active session to token storage if present
    client = SupabaseService.client;
    activeSbId = client?.auth.currentSession?.user.id;
    if (client != null) {
      Session? currentSession = client.auth.currentSession;
      if (currentSession != null) {
        if (cachedUser != null && cachedUser.id != currentSession.user.id) {
          await _tokenStorage.clearAll();
        }
        if (!currentSession.isExpired) {
          await _tokenStorage.saveTokens(
            accessToken: currentSession.accessToken,
            refreshToken: currentSession.refreshToken ?? '',
          );
        }
      }
    }

    if (!ref.mounted || epoch != _authEpoch) return;

    final effectiveHasAccess = await _tokenStorage.hasAccessToken();
    final effectiveRefreshToken = await _tokenStorage.getRefreshToken();

    if (!effectiveHasAccess &&
        (effectiveRefreshToken == null || effectiveRefreshToken.isEmpty)) {
      if (_tokenStorage.hadCredentialReadFailure) {
        StartupPerf.endSpan(
          'auth_session_restore',
          detail: 'mode=storage_unavailable',
        );
        if (ref.mounted && epoch == _authEpoch) {
          if (cachedUser != null) {
            state = AuthState.authenticated(cachedUser);
          } else {
            state = const AuthState.error(
              'Secure device storage took too long to respond. Please retry.',
            );
          }
        }
        return;
      }
      StartupPerf.endSpan(
        'auth_session_restore',
        detail: 'mode=unauthenticated',
      );
      StartupPerf.mark('auth_stage_b_unauthenticated');
      unawaited(Injection.apiClient.warmUpBackend());
      if (ref.mounted && epoch == _authEpoch) {
        state = const AuthState.unauthenticated();
      }
      return;
    }

    // Cold / uncached login path: refresh if needed and validate authoritative user profile
    if (client != null) {
      Session? currentSession = client.auth.currentSession;
      if (currentSession != null && currentSession.isExpired) {
        try {
          final refreshRes = await client.auth.refreshSession();
          currentSession = refreshRes.session ?? currentSession;
          await _tokenStorage.saveTokens(
            accessToken: currentSession.accessToken,
            refreshToken: currentSession.refreshToken ?? '',
          );
        } catch (_) {}
      }
    }

    try {
      if (effectiveHasAccess) {
        final user = await _authRepository.getMe();
        Injection.currencyPreference.syncFromUser(user);
        Injection.dataCache.bindOwner(user.id);
        if (ref.mounted && epoch == _authEpoch) {
          StartupPerf.endSpan(
            'auth_session_restore',
            detail: 'mode=verified_live',
          );
          StartupPerf.mark('auth_stage_b_verified');
          StartupPerf.markAuthCompleted(detail: 'mode=verified_live');
          state = AuthState.authenticated(user);
        }
        return;
      }

      // No access token, but refresh token exists: try refresh
      await _authRepository.refreshToken();
      final user = await _authRepository.getMe();
      Injection.currencyPreference.syncFromUser(user);
      Injection.dataCache.bindOwner(user.id);
      if (ref.mounted && epoch == _authEpoch) {
        state = AuthState.authenticated(user);
      }
    } catch (e) {
      if (!ref.mounted || epoch != _authEpoch) return;

      if (e is ApiException && e.isAuthError) {
        // Access token rejected: attempt refresh
        try {
          await _authRepository.refreshToken();
          final user = await _authRepository.getMe();
          if (ref.mounted && epoch == _authEpoch) {
            state = AuthState.authenticated(user);
          }
          return;
        } catch (refreshErr) {
          if (!ref.mounted || epoch != _authEpoch) return;
          if (refreshErr is ApiException && refreshErr.isConnectionError) {
            final offlineCached = await _tokenStorage.getCachedUser();
            if (ref.mounted && epoch == _authEpoch) {
              if (offlineCached != null &&
                  (activeSbId == null || offlineCached.id == activeSbId)) {
                state = AuthState.authenticated(offlineCached);
              } else {
                state = AuthState.error(refreshErr.message);
              }
            }
            return;
          }

          final expiredCached = await _tokenStorage.getCachedUser();
          await _tokenStorage.clearAll();
          if (ref.mounted && epoch == _authEpoch) {
            state = AuthState.expired(cachedUser: expiredCached);
          }
          return;
        }
      }

      if (e is ApiException && e.isConnectionError) {
        // Offline or connection failure: allow cached session ONLY if it matches active Supabase sub (when present)
        final offlineCached = await _tokenStorage.getCachedUser();
        final sbId = SupabaseService.client?.auth.currentUser?.id;
        final matchesActiveUser =
            offlineCached != null && (sbId == null || offlineCached.id == sbId);
        if (ref.mounted && epoch == _authEpoch) {
          if (matchesActiveUser) {
            state = AuthState.authenticated(offlineCached);
          } else {
            state = AuthState.error(e.message);
          }
        }
        return;
      }

      // Any other exception: fallback safely
      final fallbackCached = await _tokenStorage.getCachedUser();
      if (ref.mounted && epoch == _authEpoch) {
        if (fallbackCached != null &&
            (activeSbId == null || fallbackCached.id == activeSbId)) {
          state = AuthState.authenticated(fallbackCached);
        } else {
          state = const AuthState.unauthenticated();
        }
      }
    }
  }

  /// Stage C background session verification after cached UI renders immediately.
  Future<void> _revalidateSessionInBackground(
    int epoch,
    dynamic sbClient,
  ) async {
    try {
      final pendingSb = SupabaseService.pendingInitialization;
      if (sbClient == null && pendingSb != null) {
        await pendingSb.timeout(
          const Duration(seconds: 4),
          onTimeout: () => false,
        );
      }
      final client = sbClient ?? SupabaseService.client;
      if (client != null) {
        final session = client.auth.currentSession;
        if (session != null) {
          if (session.isExpired) {
            try {
              final refreshRes = await client.auth.refreshSession();
              final next = refreshRes.session;
              if (next != null) {
                await _tokenStorage.saveTokens(
                  accessToken: next.accessToken,
                  refreshToken: next.refreshToken ?? '',
                );
              }
            } catch (_) {}
          } else {
            await _tokenStorage.saveTokens(
              accessToken: session.accessToken,
              refreshToken: session.refreshToken ?? '',
            );
          }
          await _authRepository.refreshSupabaseIdentityMetadata();
        }
      }
      if (!ref.mounted || epoch != _authEpoch) return;
      if (Injection.dataCache.overviewSnapshot != null &&
          !Injection.apiClient.isBackendReachable) {
        await Injection.apiClient.waitForBackendReachable(
          timeout: ApiClient.isTestEnvironment
              ? const Duration(seconds: 6)
              : const Duration(seconds: 90),
        );
        if (!ref.mounted || epoch != _authEpoch) return;
        if (!ApiClient.isTestEnvironment &&
            !Injection.apiClient.isBackendReachable) {
          StartupPerf.markAuthCompleted(detail: 'mode=cached_deferred');
          return;
        }
      }
      if (!ref.mounted || epoch != _authEpoch) return;
      StartupPerf.startSpan('auth_stage_c_me');
      final freshUser = await Injection.dataCache.deduplicate(
        'profile:me',
        () => _authRepository.getMe().timeout(const Duration(seconds: 35)),
      );
      if (!ref.mounted || epoch != _authEpoch) return;
      StartupPerf.endSpan('auth_stage_c_me');
      StartupPerf.mark('auth_stage_c_revalidated');
      StartupPerf.markAuthCompleted(detail: 'mode=stage_c');
      state = AuthState.authenticated(
        freshUser,
        setupSkipped: state.setupSkipped,
      );
    } on ApiException catch (e) {
      if (!ref.mounted || epoch != _authEpoch) return;
      if (e.isAuthError) {
        final cached = await _tokenStorage.getCachedUser();
        await _tokenStorage.clearAll();
        if (ref.mounted && epoch == _authEpoch) {
          state = AuthState.expired(cachedUser: cached);
        }
      }
    } catch (_) {
      // Transient timeout / offline keeps Stage B cached authenticated session cleanly
    } finally {
      StartupPerf.markAuthCompleted(detail: 'mode=settled');
    }
  }

  Future<void> _finalizeExternalOAuthSignIn(Session session) async {
    final epoch = ++_authEpoch;
    _foregroundAuthDepth++;
    try {
      final sbUser = session.user;
      final meta = sbUser.userMetadata ?? const <String, dynamic>{};
      final user = await _authRepository.finalizeSupabaseSession(
        session,
        sbUser,
        fallbackEmail: (sbUser.email ?? '').trim().toLowerCase(),
        fallbackFullName: (meta['full_name'] ?? meta['name'])?.toString(),
        fallbackAvatarUrl: (meta['avatar_url'] ?? meta['picture'])?.toString(),
      );
      if (!ref.mounted || epoch != _authEpoch) return;
      Injection.currencyPreference.syncFromUser(user);
      Injection.dataCache.bindOwner(user.id);
      state = AuthState.authenticated(user, setupSkipped: false);
    } catch (e) {
      if (!ref.mounted || epoch != _authEpoch) return;
      final message = e is ApiException ? e.message : e.toString();
      state = AuthState.error(message);
    } finally {
      _foregroundAuthDepth = (_foregroundAuthDepth - 1).clamp(0, 999);
    }
  }

  /// Authenticates user credentials against backend
  Future<UserModel> login({
    required String email,
    required String password,
  }) async {
    _authEpoch++;
    _foregroundAuthDepth++;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    try {
      final user = await _authRepository.login(
        email: email,
        password: password,
      );
      if (ref.mounted) {
        Injection.currencyPreference.syncFromUser(user);
        Injection.dataCache.bindOwner(user.id);
        state = AuthState.authenticated(user, setupSkipped: false);
      }
      return user;
    } catch (e) {
      final message = e is ApiException ? e.message : e.toString();
      if (ref.mounted) {
        state = AuthState.error(message);
      }
      rethrow;
    } finally {
      _foregroundAuthDepth = (_foregroundAuthDepth - 1).clamp(0, 999);
    }
  }

  /// Registers a new account and establishes authenticated session
  Future<UserModel> register({
    required String email,
    required String password,
    required String fullName,
    String? phoneNumber,
    String defaultCurrency = 'USD',
  }) async {
    _authEpoch++;
    _foregroundAuthDepth++;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    try {
      final user = await _authRepository.register(
        email: email,
        password: password,
        fullName: fullName,
        phoneNumber: phoneNumber,
        defaultCurrency: defaultCurrency,
      );
      if (ref.mounted) {
        Injection.currencyPreference.syncFromUser(user);
        Injection.dataCache.bindOwner(user.id);
        state = AuthState.authenticated(user, setupSkipped: false);
      }
      return user;
    } catch (e) {
      if (e is EmailConfirmationRequiredException) {
        if (ref.mounted) {
          state = const AuthState.unauthenticated();
        }
        rethrow;
      }
      final message = e is ApiException ? e.message : e.toString();
      if (ref.mounted) {
        state = AuthState.error(message);
      }
      rethrow;
    } finally {
      _foregroundAuthDepth = (_foregroundAuthDepth - 1).clamp(0, 999);
    }
  }

  /// Authenticates using OAuth provider (Google)
  Future<UserModel> loginWithOAuth({
    required String provider,
    String? idToken,
    String? nonce,
    String? email,
    String? fullName,
    String? avatarUrl,
    String? phoneNumber,
    String? password,
  }) async {
    _authEpoch++;
    _foregroundAuthDepth++;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    try {
      final user = await _authRepository.loginWithOAuth(
        provider: provider,
        idToken: idToken,
        nonce: nonce,
        email: email,
        fullName: fullName,
        avatarUrl: avatarUrl,
        phoneNumber: phoneNumber,
        password: password,
      );
      if (ref.mounted) {
        Injection.currencyPreference.syncFromUser(user);
        Injection.dataCache.bindOwner(user.id);
        state = AuthState.authenticated(user, setupSkipped: false);
      }
      return user;
    } catch (e) {
      final message = e is ApiException ? e.message : e.toString();
      if (ref.mounted) {
        state = AuthState.error(message);
      }
      rethrow;
    } finally {
      _foregroundAuthDepth = (_foregroundAuthDepth - 1).clamp(0, 999);
    }
  }

  /// Executes Google sign-in for both new & existing EvenBill accounts, with
  /// clean cancellation handling and external browser OAuth fallback.
  Future<UserModel?> authenticateWithGoogle({
    Future<GoogleAuthResult?> Function()? nativeSignInOverride,
  }) async {
    _authEpoch++;
    _foregroundAuthDepth++;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    try {
      final user = await _authRepository.authenticateWithGoogle(
        nativeSignInOverride: nativeSignInOverride,
      );
      if (user == null) {
        if (ref.mounted) {
          state = const AuthState.unauthenticated();
        }
        return null;
      }
      if (ref.mounted) {
        Injection.currencyPreference.syncFromUser(user);
        Injection.dataCache.bindOwner(user.id);
        state = AuthState.authenticated(user, setupSkipped: false);
      }
      return user;
    } on OAuthBrowserFlowPendingException {
      _pendingExternalOAuthSignIn = true;
      if (ref.mounted) {
        state = const AuthState.unauthenticated();
      }
      rethrow;
    } catch (e) {
      final message = e is ApiException ? e.message : e.toString();
      if (ref.mounted) {
        state = AuthState.error(message);
      }
      rethrow;
    } finally {
      _foregroundAuthDepth = (_foregroundAuthDepth - 1).clamp(0, 999);
    }
  }

  /// Requests password recovery instructions without disturbing current UI state
  Future<void> resetPasswordForEmail(String email) async {
    await _authRepository.resetPasswordForEmail(email);
  }

  /// Sets or updates password and phone number for authenticated user
  Future<UserModel> setPassword({
    required String password,
    String? phoneNumber,
    String? fullName,
  }) async {
    _authEpoch++;
    try {
      final user = await _authRepository.setPassword(
        password: password,
        phoneNumber: phoneNumber,
        fullName: fullName,
      );
      if (ref.mounted) {
        Injection.currencyPreference.syncFromUser(user);
        Injection.dataCache.bindOwner(user.id);
        state = AuthState.authenticated(user, setupSkipped: false);
      }
      return user;
    } catch (e) {
      final message = e is ApiException ? e.message : e.toString();
      if (ref.mounted) {
        state = AuthState.error(message);
      }
      rethrow;
    }
  }

  /// Skips direct password setup for OAuth users who choose to set it later
  Future<void> skipSetup() async {
    final activeUser = state.user;
    if (ref.mounted && activeUser != null) {
      await _tokenStorage.saveSetupSkipped(activeUser.id, true);
      state = AuthState.authenticated(activeUser, setupSkipped: true);
    }
  }

  /// Clears user session and tokens
  Future<void> signOut() async {
    _authEpoch++;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    await _authRepository.signOut();
    if (ref.mounted) {
      state = const AuthState.unauthenticated();
    }
  }

  /// Invalidates all sessions across devices and signs out locally
  Future<void> revokeAllSessions() async {
    _authEpoch++;
    _pendingExternalOAuthSignIn = false;
    await _authRepository.revokeAllSessions();
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    if (ref.mounted) {
      state = const AuthState.unauthenticated();
    }
  }

  /// Permanently deletes the account after reauthentication and resets local state
  Future<void> deleteAccount({
    String confirmationText = 'DELETE',
    String? password,
    String? reason,
  }) async {
    _authEpoch++;
    _pendingExternalOAuthSignIn = false;
    await _authRepository.deleteAccount(
      confirmationText: confirmationText,
      password: password,
      reason: reason,
    );
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    if (ref.mounted) {
      state = const AuthState.unauthenticated();
    }
  }

  /// Marks session as expired (e.g. from 401 refresh failure)
  void markExpired([String? reason]) {
    if (!ref.mounted) return;
    _authEpoch++;
    final cachedUser = state.user;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    state = AuthState.expired(message: reason, cachedUser: cachedUser);
  }

  /// Updates user profile (name, currency, etc.) and propagates state
  Future<UserModel> updateUser({
    String? fullName,
    String? defaultCurrency,
    String? avatarUrl,
  }) async {
    try {
      final updated = await _authRepository.updateMe(
        fullName: fullName,
        defaultCurrency: defaultCurrency,
        avatarUrl: avatarUrl,
      );
      Injection.currencyPreference.syncFromUser(updated);
      Injection.dataCache.setProfile(updated);
      if (ref.mounted) {
        state = AuthState.authenticated(
          updated,
          setupSkipped: state.setupSkipped,
        );
      }
      return updated;
    } catch (e) {
      rethrow;
    }
  }

  /// Manually update cached user in state
  void setUser(UserModel user) {
    Injection.currencyPreference.syncFromUser(user);
    if (ref.mounted) {
      state = AuthState.authenticated(user, setupSkipped: state.setupSkipped);
    }
  }

  /// Resets error state back to unauthenticated
  void clearError() {
    if (!ref.mounted) return;
    if (state.status == AuthStatus.error) {
      state = const AuthState.unauthenticated();
    }
  }
}

/// Global provider for AuthNotifier
final authProvider = NotifierProvider<AuthNotifier, AuthState>(
  AuthNotifier.new,
);

/// Listenable adapter that notifies GoRouter when AuthState changes
class AuthRouterListenable extends ChangeNotifier {
  final Ref _ref;

  AuthRouterListenable(this._ref) {
    _ref.listen<AuthState>(authProvider, (previous, next) {
      if (previous?.status != next.status ||
          previous?.user?.id != next.user?.id ||
          previous?.setupSkipped != next.setupSkipped) {
        notifyListeners();
      }
    });
  }
}

/// Global Listenable provider for GoRouter refreshListenable
final authRouterListenableProvider = Provider<AuthRouterListenable>((ref) {
  return AuthRouterListenable(ref);
});
