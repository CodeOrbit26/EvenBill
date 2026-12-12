import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide MultipartFile;

import '../config/app_config.dart';
import '../di/injection.dart';
import '../network/api_client.dart';
import '../network/token_storage.dart';
import '../models/user_model.dart';
import '../constants/api_constants.dart';
import '../constants/currency_constants.dart';
import '../services/avatar_cache_service.dart';
import '../services/avatar_resolver.dart';
import '../services/google_auth_service.dart';
import '../services/push_notification_service.dart';
import '../services/startup_perf.dart';
import '../services/supabase_service.dart';

/// Result returned when triggering external browser OAuth fallback.
class OAuthBrowserFlowPendingException implements Exception {
  final String message;
  const OAuthBrowserFlowPendingException([
    this.message = 'Continue signing in with Google in your browser.',
  ]);

  @override
  String toString() => message;
}

/// Thrown during registration when Supabase Auth requires the user to verify
/// their email address before an active session is issued.
class EmailConfirmationRequiredException implements Exception {
  final String message;
  const EmailConfirmationRequiredException([
    this.message = 'Account created! Please check your email to verify your account before logging in.',
  ]);

  @override
  String toString() => message;
}

class AuthRepository {
  final ApiClient apiClient;
  final TokenStorage tokenStorage;

  AuthRepository({required this.apiClient, required this.tokenStorage});

  /// Maps GoTrue exceptions cleanly to typed [ApiException] instances so callers
  /// preserve offline connection semantics vs auth rejection errors.
  ApiException _mapAuthException(
    AuthException e, {
    int defaultStatusCode = 400,
    bool isAuthError = false,
  }) {
    if (e is AuthRetryableFetchException) {
      return ApiException(
        'Network connection failed. Please check your internet connection and try again.',
        isConnectionError: true,
      );
    }
    final code = e.code?.toLowerCase();
    final msgLower = e.message.toLowerCase();
    if (code == ErrorCode.userAlreadyExists.code ||
        code == ErrorCode.emailExists.code ||
        code == 'identity_already_exists' ||
        code == 'email_conflict' ||
        msgLower.contains('already exists') ||
        msgLower.contains('already registered')) {
      return ApiException(
        'An account with this email already exists using another sign-in method. Please sign in with your original method.',
        statusCode: 409,
        details: {'code': code ?? 'email_conflict'},
      );
    }
    if (code == 'signup_disabled' ||
        code == 'provider_disabled' ||
        msgLower.contains('signups not allowed')) {
      return ApiException(
        'Google account creation is disabled in Supabase Auth settings.',
        statusCode: 403,
        details: {'code': code ?? 'signup_disabled'},
      );
    }
    final statusCode = int.tryParse(e.statusCode ?? '') ?? defaultStatusCode;
    return ApiException(
      e.message,
      statusCode: isAuthError ? 401 : statusCode,
      isAuthError: isAuthError,
      details: code != null ? {'code': code} : null,
    );
  }

  Future<SupabaseClient?> _ensureSupabaseClient() async {
    final existing = SupabaseService.client;
    if (existing != null) return existing;
    final pending = SupabaseService.pendingInitialization;
    if (pending != null) {
      try {
        await pending.timeout(
          const Duration(seconds: 4),
          onTimeout: () => false,
        );
      } catch (_) {}
      return SupabaseService.client;
    }
    return null;
  }

  /// Derives effective authentication capability claims from Supabase's active user.
  bool _supabaseUserHasPassword(User? sbUser) {
    if (sbUser == null) return false;
    final provider = sbUser.appMetadata['provider']?.toString().toLowerCase();
    final providers =
        (sbUser.appMetadata['providers'] as List?)
            ?.map((e) => e.toString().toLowerCase())
            .toList() ??
        const <String>[];
    return provider == 'email' || providers.contains('email');
  }

  bool _supabaseUserIsVerified(User? sbUser) {
    if (sbUser == null) return false;
    if (sbUser.emailConfirmedAt != null) return true;
    final provider = sbUser.appMetadata['provider']?.toString().toLowerCase();
    final providers =
        (sbUser.appMetadata['providers'] as List?)
            ?.map((e) => e.toString().toLowerCase())
            .toList() ??
        const <String>[];
    return provider == 'google' ||
        provider == 'apple' ||
        providers.contains('google') ||
        providers.contains('apple');
  }

  UserModel enrichUserWithSupabaseIdentity(UserModel user) =>
      _enrichWithSupabaseIdentity(user);

  UserModel _enrichWithSupabaseIdentity(UserModel user) {
    final sbUser = SupabaseService.client?.auth.currentUser;
    if (sbUser == null) return user;
    final idMatches = user.id.isNotEmpty && sbUser.id == user.id;
    final emailMatches =
        user.email.trim().isNotEmpty &&
        sbUser.email?.trim().toLowerCase() == user.email.trim().toLowerCase();
    if (user.id.isNotEmpty && !idMatches && !emailMatches) {
      return user;
    }
    final liveGooglePhoto = AvatarResolver.extractGoogleAvatarFromSupabase(
      sbUser,
    );
    final googlePhoto = liveGooglePhoto ?? user.googleAvatarUrl;
    final sbPhoto = AvatarResolver.extractSupabaseMetadataAvatar(sbUser);
    final rawProviders = sbUser.appMetadata['providers'];
    final sbProviders = <String>[
      if (sbUser.appMetadata['provider'] != null)
        sbUser.appMetadata['provider'].toString().trim().toLowerCase(),
      if (rawProviders is List)
        ...rawProviders.map((e) => e.toString().trim().toLowerCase()),
    ].where((e) => e.isNotEmpty).toSet().toList();
    final mergedProviders = <String>{
      ...user.authProviders,
      ...sbProviders,
    }.toList();

    final currentAvatar = user.avatarUrl?.trim();
    final resolvedFallbackAvatar =
        (liveGooglePhoto != null &&
            (currentAvatar == null ||
                currentAvatar.isEmpty ||
                AvatarResolver.looksLikeGooglePhotoUrl(currentAvatar)))
        ? liveGooglePhoto
        : ((currentAvatar != null && currentAvatar.isNotEmpty)
              ? currentAvatar
              : sbPhoto);

    return user.copyWith(
      hasPassword: user.hasPassword || _supabaseUserHasPassword(sbUser),
      isVerified: user.isVerified || _supabaseUserIsVerified(sbUser),
      googleAvatarUrl: googlePhoto,
      avatarUrl: resolvedFallbackAvatar,
      authProviders: mergedProviders,
    );
  }

  Future<void> _clearRejectedLocalSession() async {
    try {
      await SupabaseService.client?.auth.signOut(scope: SignOutScope.local);
    } catch (_) {}
    await AvatarCacheService.clearAll();
    await tokenStorage.clearAll();
  }

  /// Persists session tokens and fetches the authoritative FastAPI profile.
  /// Retries once on transient connection errors (e.g. cold starts), idempotently
  /// enriches OAuth metadata (name/avatar) for newly created accounts, and clears
  /// unverified local session state on rejection or persistent network failure.
  Future<UserModel> finalizeSupabaseSession(
    Session session,
    User? sbUser, {
    required String fallbackEmail,
    String? fallbackFullName,
    String? fallbackAvatarUrl,
    String? fallbackPhoneNumber,
    String defaultCurrency = CurrencyConstants.defaultCurrency,
    bool forceHasPassword = false,
  }) async {
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    PushNotificationService.resetSessionBinding();
    await tokenStorage.saveTokens(
      accessToken: session.accessToken,
      refreshToken: session.refreshToken ?? '',
    );

    try {
      var user = await getMe();
      final metaName = fallbackFullName?.trim();
      final metaAvatar =
          AvatarResolver.extractGoogleAvatarFromSupabase(sbUser) ??
          AvatarResolver.extractSupabaseMetadataAvatar(sbUser) ??
          fallbackAvatarUrl?.trim();
      final metaPhone = fallbackPhoneNumber?.trim();
      final emailPrefix = user.email.contains('@')
          ? user.email.split('@').first
          : '';
      final needsName =
          metaName != null &&
          metaName.isNotEmpty &&
          (user.fullName.trim().isEmpty || user.fullName == emailPrefix);
      final currentAvatar = user.avatarUrl?.trim();
      final needsAvatar =
          metaAvatar != null &&
          metaAvatar.isNotEmpty &&
          (currentAvatar == null ||
              currentAvatar.isEmpty ||
              (AvatarResolver.looksLikeGooglePhotoUrl(metaAvatar) &&
                  AvatarResolver.looksLikeGooglePhotoUrl(currentAvatar) &&
                  currentAvatar != metaAvatar));
      final needsPhone =
          metaPhone != null &&
          metaPhone.isNotEmpty &&
          (user.phoneNumber == null || user.phoneNumber!.trim().isEmpty);
      if (needsName || needsAvatar || needsPhone) {
        try {
          user = await updateMe(
            fullName: needsName ? metaName : null,
            avatarUrl: needsAvatar ? metaAvatar : null,
            phoneNumber: needsPhone ? metaPhone : null,
          );
        } catch (_) {}
      }
      return user;
    } catch (e) {
      if (e is ApiException && e.isConnectionError) {
        await Future<void>.delayed(const Duration(milliseconds: 800));
        try {
          return await getMe();
        } catch (_) {
          await _clearRejectedLocalSession();
          rethrow;
        }
      }
      await _clearRejectedLocalSession();
      rethrow;
    }
  }

  Future<UserModel> register({
    required String email,
    required String password,
    required String fullName,
    String? phoneNumber,
    String defaultCurrency = CurrencyConstants.defaultCurrency,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanName = fullName.trim();
    final cleanPhone = phoneNumber?.trim();
    final currency = defaultCurrency.toUpperCase().trim();

    final client = await _ensureSupabaseClient();
    if (client != null) {
      try {
        final res = await client.auth.signUp(
          email: cleanEmail,
          password: password,
          data: {
            'full_name': cleanName,
            'default_currency': currency,
            if (cleanPhone != null && cleanPhone.isNotEmpty)
              'phone_number': cleanPhone,
          },
        );

        final session = res.session;
        if (session != null) {
          return await finalizeSupabaseSession(
            session,
            res.user,
            fallbackEmail: cleanEmail,
            fallbackFullName: cleanName,
            fallbackPhoneNumber: cleanPhone,
            defaultCurrency: currency,
            forceHasPassword: true,
          );
        }

        // Email confirmation is required by Supabase GoTrue; no active session issued yet.
        throw const EmailConfirmationRequiredException();
      } on EmailConfirmationRequiredException {
        rethrow;
      } on AuthException catch (e) {
        throw _mapAuthException(e, defaultStatusCode: 400);
      }
    }

    // Fallback for mock/offline testing environments
    final payload = <String, dynamic>{
      'email': cleanEmail,
      'password': password,
      'full_name': cleanName,
      'default_currency': currency,
    };
    if (cleanPhone != null && cleanPhone.isNotEmpty) {
      payload['phone_number'] = cleanPhone;
    }
    await apiClient.post(ApiConstants.register, data: payload);

    return await login(email: cleanEmail, password: password);
  }

  Future<UserModel> login({
    required String email,
    required String password,
  }) async {
    final identifier = email.trim();
    final client = await _ensureSupabaseClient();

    // Route email/password logins through Supabase Auth; preserve backend lookup for phone numbers.
    if (client != null && identifier.contains('@')) {
      try {
        final res = await client.auth.signInWithPassword(
          email: identifier.toLowerCase(),
          password: password,
        );

        final session = res.session;
        if (session == null) {
          throw ApiException(
            'Unable to establish session. Please verify your email and try again.',
            statusCode: 401,
            isAuthError: true,
          );
        }

        return await finalizeSupabaseSession(
          session,
          res.user,
          fallbackEmail: identifier.toLowerCase(),
          forceHasPassword: true,
        );
      } on AuthException catch (e) {
        throw _mapAuthException(e, defaultStatusCode: 401, isAuthError: true);
      }
    }

    // Fallback for phone-number login or uninitialized Supabase environments
    final res = await apiClient.post(
      ApiConstants.login,
      data: {'email': identifier, 'password': password},
    );

    final accessToken = res['access_token'] as String;
    final refreshToken = res['refresh_token'] as String;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    await tokenStorage.saveTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
    );

    // Fetch and cache authenticated profile
    return await getMe();
  }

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
    final normalizedProvider = provider.toLowerCase().trim();
    final client = await _ensureSupabaseClient();

    if (client != null) {
      if (idToken == null || idToken.isEmpty) {
        throw ApiException(
          'Sign-in with $normalizedProvider did not return an ID token. Please try again.',
          statusCode: 401,
          isAuthError: true,
        );
      }

      final OAuthProvider oauthProvider;
      if (normalizedProvider == 'google') {
        oauthProvider = OAuthProvider.google;
      } else if (normalizedProvider == 'apple') {
        oauthProvider = OAuthProvider.apple;
      } else {
        throw ApiException(
          'Unsupported OAuth provider: $provider',
          statusCode: 400,
        );
      }

      try {
        final res = await client.auth.signInWithIdToken(
          provider: oauthProvider,
          idToken: idToken,
          nonce: nonce,
        );
        final session = res.session;
        if (session == null) {
          throw ApiException(
            'Unable to establish session with $normalizedProvider. Please try again.',
            statusCode: 401,
            isAuthError: true,
          );
        }

        return await finalizeSupabaseSession(
          session,
          res.user,
          fallbackEmail: email?.trim().toLowerCase() ?? '',
          fallbackFullName: fullName,
          fallbackAvatarUrl: avatarUrl,
          fallbackPhoneNumber: phoneNumber,
        );
      } on AuthException catch (e) {
        throw _mapAuthException(e, defaultStatusCode: 401, isAuthError: true);
      }
    }

    // Legacy backend OAuth fallback when Supabase SDK is uninitialized (e.g., widget/unit tests)
    final payload = <String, dynamic>{'provider': normalizedProvider};
    if (idToken != null) payload['id_token'] = idToken;
    if (email != null) payload['email'] = email.trim().toLowerCase();
    if (fullName != null) payload['full_name'] = fullName.trim();
    if (avatarUrl != null) payload['avatar_url'] = avatarUrl.trim();
    if (phoneNumber != null && phoneNumber.trim().isNotEmpty) {
      payload['phone_number'] = phoneNumber.trim();
    }
    if (password != null && password.isNotEmpty) {
      payload['password'] = password;
    }

    final res = await apiClient.post(ApiConstants.oauth, data: payload);

    final accessToken = res['access_token'] as String;
    final refreshToken = res['refresh_token'] as String;
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    await tokenStorage.saveTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
    );

    return await getMe();
  }

  Future<void> resetPasswordForEmail(String email) async {
    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isEmpty || !cleanEmail.contains('@')) {
      throw ApiException(
        'Please enter a valid email address.',
        statusCode: 400,
      );
    }

    final client = SupabaseService.client;
    if (client == null) {
      throw ApiException(
        'Password recovery service is currently unavailable. Please verify connectivity and try again.',
        isConnectionError: true,
      );
    }

    try {
      await client.auth.resetPasswordForEmail(cleanEmail);
    } on AuthException catch (e) {
      throw _mapAuthException(e, defaultStatusCode: 400);
    }
  }

  Future<UserModel> setPassword({
    required String password,
    String? phoneNumber,
    String? fullName,
  }) async {
    // Synchronize password & metadata with Supabase Auth as primary identity authority
    final client = SupabaseService.client;
    if (client != null && client.auth.currentSession != null) {
      try {
        await client.auth.updateUser(
          UserAttributes(
            password: password,
            data: {
              if (fullName != null && fullName.trim().isNotEmpty)
                'full_name': fullName.trim(),
              if (phoneNumber != null && phoneNumber.trim().isNotEmpty)
                'phone_number': phoneNumber.trim(),
            },
          ),
        );
      } on AuthException catch (e) {
        throw _mapAuthException(e, defaultStatusCode: 400);
      }
    }

    final payload = <String, dynamic>{'password': password};
    if (phoneNumber != null && phoneNumber.trim().isNotEmpty) {
      payload['phone_number'] = phoneNumber.trim();
    }
    if (fullName != null && fullName.trim().isNotEmpty) {
      payload['full_name'] = fullName.trim();
    }

    final res = await apiClient.post(ApiConstants.setPassword, data: payload);
    final user = _enrichWithSupabaseIdentity(
      UserModel.fromJson(res).copyWith(hasPassword: true),
    );
    await tokenStorage.saveUser(user);
    return user;
  }

  Future<String> refreshToken() async {
    final client = SupabaseService.client;
    if (client != null && client.auth.currentSession != null) {
      try {
        final res = await client.auth.refreshSession();
        final session = res.session;
        if (session != null) {
          await tokenStorage.saveTokens(
            accessToken: session.accessToken,
            refreshToken: session.refreshToken ?? '',
          );
          return session.accessToken;
        }
      } on AuthException catch (e) {
        throw _mapAuthException(e, defaultStatusCode: 401, isAuthError: true);
      }
    }

    final token = await tokenStorage.getRefreshToken();
    if (token == null || token.isEmpty) {
      throw ApiException(
        'No refresh token available',
        statusCode: 401,
        isAuthError: true,
      );
    }
    final res = await apiClient.post(
      ApiConstants.refresh,
      data: {'refresh_token': token},
    );
    final access = res['access_token'] as String;
    final refresh = res['refresh_token'] as String;
    await tokenStorage.saveTokens(accessToken: access, refreshToken: refresh);
    return access;
  }

  Future<void> refreshSupabaseIdentityMetadata({bool force = false}) async {
    final client = SupabaseService.client;
    if (client == null || client.auth.currentSession == null) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    const syncKey = 'last_sb_meta_sync_ms';
    if (!force) {
      final rawLast = Injection.nonSecretStorage.getStringSync(syncKey);
      final lastMs = rawLast != null ? int.tryParse(rawLast) : null;
      if (lastMs != null &&
          nowMs - lastMs < const Duration(hours: 6).inMilliseconds) {
        return;
      }
      // Run non-blocking on background startup checks so Supabase TLS never
      // delays Stage C / profile verification.
      unawaited(
        _performSupabaseMetadataRefresh(client, syncKey, nowMs),
      );
      return;
    }
    await _performSupabaseMetadataRefresh(client, syncKey, nowMs);
  }

  Future<void> _performSupabaseMetadataRefresh(
    dynamic client,
    String syncKey,
    int nowMs,
  ) async {
    StartupPerf.startSpan('supabase_get_user');
    try {
      await client.auth.getUser().timeout(const Duration(seconds: 4));
      await Injection.nonSecretStorage.setString(syncKey, nowMs.toString());
    } catch (_) {
    } finally {
      StartupPerf.endSpan('supabase_get_user');
    }
  }

  Future<UserModel> getMe() async {
    final res = await apiClient.get(ApiConstants.me);
    final user = _enrichWithSupabaseIdentity(
      UserModel.fromJson(res as Map<String, dynamic>),
    );
    await tokenStorage.saveUser(user);
    Injection.dataCache.bindOwner(user.id);
    Injection.dataCache.setProfile(user);
    Injection.currencyPreference.syncFromUser(user);
    return user;
  }

  Future<UserModel> updateMe({
    String? fullName,
    String? phoneNumber,
    String? defaultCurrency,
    String? avatarUrl,
  }) async {
    final data = <String, dynamic>{};
    if (fullName != null) data['full_name'] = fullName.trim();
    if (phoneNumber != null) data['phone_number'] = phoneNumber.trim();
    if (defaultCurrency != null)
      data['default_currency'] = defaultCurrency.toUpperCase().trim();
    if (avatarUrl != null) data['avatar_url'] = avatarUrl.trim();

    final res = await apiClient.put(ApiConstants.me, data: data);

    final client = SupabaseService.client;
    if (client != null &&
        client.auth.currentSession != null &&
        data.isNotEmpty) {
      try {
        await client.auth.updateUser(UserAttributes(data: data));
      } catch (e) {
        debugPrint(
          '[AuthRepository] Supabase updateMe userMetadata notice: $e',
        );
      }
    }

    final user = _enrichWithSupabaseIdentity(
      UserModel.fromJson(res as Map<String, dynamic>),
    );
    await tokenStorage.saveUser(user);
    Injection.dataCache.bindOwner(user.id);
    if (defaultCurrency != null) {
      Injection.dataCache.invalidateAfterMutation();
    }
    Injection.dataCache.setProfile(user);
    Injection.currencyPreference.syncFromUser(user);
    return user;
  }

  Future<Map<String, dynamic>> exportUserData() async {
    final res = await apiClient.post(ApiConstants.userExport);
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  Future<String> downloadUserExport({String format = 'json'}) async {
    final normalized = format.toLowerCase().trim() == 'csv' ? 'csv' : 'json';
    return await apiClient.getRawText(
      '${ApiConstants.userExport}/download',
      queryParameters: {'format': normalized},
      accept: normalized == 'csv' ? 'text/csv' : 'application/json',
    );
  }

  Future<void> signOut() async {
    try {
      await PushNotificationService.unregisterOnLogout();
    } catch (_) {}

    try {
      await GoogleAuthService.signOut();
    } catch (_) {}

    try {
      final client = SupabaseService.client;
      if (client != null) {
        await client.auth.signOut();
      }
    } catch (_) {}

    try {
      final refresh = await tokenStorage.getRefreshToken();
      // Only invoke legacy backend revocation for legacy JWT refresh tokens
      if (refresh != null &&
          refresh.isNotEmpty &&
          refresh.split('.').length == 3) {
        await apiClient.post('/auth/logout', data: {'refresh_token': refresh});
      }
    } catch (_) {
      // Best-effort remote revocation
    } finally {
      Injection.dataCache.clear();
      Injection.currencyPreference.clear();
      PushNotificationService.resetSessionBinding();
      await AvatarCacheService.clearAll();
      await tokenStorage.clearAll();
    }
  }

  /// Unified Google Sign-In flow supporting both existing users and automatic
  /// Supabase account creation for new Google users, with browser OAuth fallback
  /// if native Credential Manager cannot obtain an ID token.
  ///
  /// Returns `null` when the user cancels Google Sign-In.
  /// Throws [OAuthBrowserFlowPendingException] when external browser OAuth is
  /// launched and completes asynchronously via deep link.
  Future<UserModel?> authenticateWithGoogle({
    Future<GoogleAuthResult?> Function()? nativeSignInOverride,
  }) async {
    try {
      final googleResult =
          await (nativeSignInOverride ?? GoogleAuthService.signIn)();
      if (googleResult == null) {
        return null;
      }
      return await loginWithOAuth(
        provider: 'google',
        idToken: googleResult.idToken,
        nonce: googleResult.nonce,
        email: googleResult.email,
        fullName: googleResult.fullName,
        avatarUrl: googleResult.avatarUrl,
      );
    } on AuthException catch (e) {
      throw _mapAuthException(e, defaultStatusCode: 401, isAuthError: true);
    } on GoogleNativeSignInUnavailableException catch (nativeErr) {
      final client = await _ensureSupabaseClient();
      if (client == null) {
        throw ApiException(
          nativeErr.message,
          statusCode: 401,
          isAuthError: true,
        );
      }
      try {
        final launched = await client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: AppConfig.oauthRedirectUrl,
        );
        if (!launched) {
          throw ApiException(
            'Unable to open Google sign-in. Please verify your browser or Google Play Services.',
            statusCode: 401,
          );
        }
        throw const OAuthBrowserFlowPendingException();
      } on AuthException catch (e) {
        throw _mapAuthException(e, defaultStatusCode: 401, isAuthError: true);
      }
    }
  }

  Future<UserModel> uploadAvatar({
    required List<int> bytes,
    required String fileName,
    required String mimeType,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: fileName,
        contentType: DioMediaType.parse(mimeType),
      ),
    });
    final res = await apiClient.postMultipart(
      ApiConstants.userAvatar,
      formData: formData,
      onSendProgress: onSendProgress,
    );
    final user = _enrichWithSupabaseIdentity(
      UserModel.fromJson(res as Map<String, dynamic>),
    );
    await tokenStorage.saveUser(user);
    Injection.dataCache.bindOwner(user.id);
    Injection.dataCache.setProfile(user);
    return user;
  }

  Future<UserModel> removeUploadedAvatar() async {
    final res = await apiClient.delete(ApiConstants.userAvatar);
    final user = _enrichWithSupabaseIdentity(
      UserModel.fromJson(res as Map<String, dynamic>),
    );
    await tokenStorage.saveUser(user);
    Injection.dataCache.bindOwner(user.id);
    Injection.dataCache.setProfile(user);
    return user;
  }

  Future<Map<String, dynamic>> getSessionStatus() async {
    final res = await apiClient.get(ApiConstants.userSessions);
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  Future<void> revokeAllSessions() async {
    await apiClient.post(ApiConstants.userSessionsRevokeAll);
    await signOut();
  }

  Future<Map<String, dynamic>> checkDeletionEligibility() async {
    final res = await apiClient.get(ApiConstants.userDeletionEligibility);
    return res is Map<String, dynamic>
        ? res
        : <String, dynamic>{'eligible': true, 'blockers': const []};
  }

  Future<void> deleteAccount({
    String confirmationText = 'DELETE',
    String? password,
    String? reason,
  }) async {
    await apiClient.post(
      ApiConstants.userDeleteConfirm,
      data: <String, dynamic>{
        'confirmation_text': confirmationText.trim(),
        if (password != null && password.isNotEmpty) 'password': password,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      },
    );

    try {
      await PushNotificationService.unregisterOnLogout();
    } catch (_) {}
    try {
      await GoogleAuthService.signOut();
    } catch (_) {}
    try {
      final client = SupabaseService.client;
      if (client != null) {
        await client.auth.signOut(scope: SignOutScope.local);
      }
    } catch (_) {}
    Injection.dataCache.clear();
    Injection.currencyPreference.clear();
    PushNotificationService.resetSessionBinding();
    await AvatarCacheService.clearAll();
    await tokenStorage.clearAll();
  }

  Future<UserModel?> getCachedUser() async {
    final cached = await tokenStorage.getCachedUser();
    if (cached == null) return null;
    return _enrichWithSupabaseIdentity(cached);
  }

  Future<bool> isAuthenticated() async {
    return await tokenStorage.hasAccessToken();
  }
}
