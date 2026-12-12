import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show kIsWeb, kProfileMode, kReleaseMode, visibleForTesting;

/// Explicit runtime environment selection for EvenBill Mobile.
enum AppEnvironment { production, development }

/// Environment & Network Configuration for EvenBill Mobile.
class AppConfig {
  /// Authoritative production API base URL (deployed Render service).
  static const String productionApiBaseUrl =
      'https://evenbill-api.onrender.com/api/v1';

  /// Authoritative public web base URL used for group invitation links (`/join/{code}`).
  static const String productionPublicBaseUrl =
      'https://evenbill-api.onrender.com';

  /// Optional compile-time public web base override via `--dart-define=APP_PUBLIC_BASE_URL=...`.
  static const String _definedPublicBaseUrl = String.fromEnvironment(
    'APP_PUBLIC_BASE_URL',
  );

  /// Explicit environment flag passed via `--dart-define=EVENBILL_ENV=development`.
  /// Defaults to `production` so normal runs never silently fall back to localhost.
  static const String _definedEnvironment = String.fromEnvironment(
    'EVENBILL_ENV',
    defaultValue: 'production',
  );

  /// Optional compile-time API override via `--dart-define=API_BASE_URL=...`.
  static const String _definedApiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
  );

  /// Active application environment.
  /// Release and profile builds are always locked to [AppEnvironment.production].
  static AppEnvironment get environment {
    if (kReleaseMode || kProfileMode) {
      return AppEnvironment.production;
    }
    return _definedEnvironment.toLowerCase().trim() == 'development'
        ? AppEnvironment.development
        : AppEnvironment.production;
  }

  /// Whether the active configuration targets live production infrastructure.
  static bool get isProduction => environment == AppEnvironment.production;

  /// Human-readable environment label (`production` or `development`).
  static String get environmentName =>
      isProduction ? 'production' : 'development';

  static bool _isLoopbackOrLocalUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '0.0.0.0' ||
        host == '10.0.2.2' ||
        host.endsWith('.local');
  }

  /// Dynamically resolved public web base URL for group invite links (`/join/{code}`).
  static String get publicBaseUrl {
    final trimmed = _definedPublicBaseUrl.trim().replaceFirst(
      RegExp(r'/+$'),
      '',
    );
    if (kReleaseMode || kProfileMode) {
      if (trimmed.isNotEmpty &&
          !_isLoopbackOrLocalUrl(trimmed) &&
          trimmed.startsWith('https://')) {
        return trimmed;
      }
      return productionPublicBaseUrl;
    }
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    return productionPublicBaseUrl;
  }

  /// Dynamically resolved API Base URL.
  ///
  /// - **Release / Profile builds**: strictly return [productionApiBaseUrl]
  ///   (or an explicit non-local HTTPS `--dart-define=API_BASE_URL=...`),
  ///   so local backend URLs are tree-shaken out of production binaries.
  /// - **Debug builds**: default to [productionApiBaseUrl] unless
  ///   `--dart-define=API_BASE_URL=...` or `--dart-define=EVENBILL_ENV=development`
  ///   is explicitly provided.
  static String get apiBaseUrl {
    if (kReleaseMode || kProfileMode) {
      if (_definedApiBaseUrl.isNotEmpty &&
          !_isLoopbackOrLocalUrl(_definedApiBaseUrl) &&
          _definedApiBaseUrl.startsWith('https://')) {
        return _definedApiBaseUrl;
      }
      return productionApiBaseUrl;
    }

    if (_definedApiBaseUrl.isNotEmpty) {
      return _definedApiBaseUrl;
    }

    if (environment == AppEnvironment.development) {
      return _resolveDevelopmentApiBaseUrl();
    }

    return productionApiBaseUrl;
  }

  static String _resolveDevelopmentApiBaseUrl() {
    if (kIsWeb) {
      return 'http://localhost:8000/api/v1';
    }
    try {
      if (Platform.isAndroid) {
        return 'http://10.0.2.2:8000/api/v1';
      }
    } catch (_) {
      // Platform check not supported in certain test runners
    }
    return 'http://127.0.0.1:8000/api/v1';
  }

  /// Pure resolution helper for unit tests without mutating compile-time flags.
  @visibleForTesting
  static String resolveApiBaseUrlForTesting({
    required bool isReleaseOrProfile,
    required AppEnvironment env,
    String definedApiBaseUrl = '',
    bool isWeb = false,
    bool isAndroid = false,
  }) {
    final trimmed = definedApiBaseUrl.trim();
    if (isReleaseOrProfile) {
      if (trimmed.isNotEmpty &&
          !_isLoopbackOrLocalUrl(trimmed) &&
          trimmed.startsWith('https://')) {
        return trimmed;
      }
      return productionApiBaseUrl;
    }

    if (trimmed.isNotEmpty) {
      return trimmed;
    }

    if (env == AppEnvironment.development) {
      if (isWeb) return 'http://localhost:8000/api/v1';
      if (isAndroid) return 'http://10.0.2.2:8000/api/v1';
      return 'http://127.0.0.1:8000/api/v1';
    }

    return productionApiBaseUrl;
  }

  /// Supabase Configuration
  /// Injected at compile/run time via:
  /// `--dart-define=SUPABASE_URL=https://<project-ref>.supabase.co`
  /// `--dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_...`
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://aniqkrmuurmhwxkiahxv.supabase.co',
  );

  static const String supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'sb_publishable_GSrWtiv5G3Egh6YjoMz28Q_PXoMt-x5',
  );

  /// Deep link callback registered in AndroidManifest.xml and Info.plist for OAuth redirects.
  static const String oauthRedirectUrl =
      'com.evenbill.evenbill://login-callback';

  /// Default Google Web OAuth client ID used as `serverClientId` when neither
  /// `--dart-define=GOOGLE_WEB_CLIENT_ID=...` nor `google-services.json`'s
  /// `default_web_client_id` resource overrides it.
  static const String defaultGoogleWebClientId =
      '34497581041-m4kcf9orlm764lq0bh60l46rgjjamo1f.apps.googleusercontent.com';

  /// Optional Google Web OAuth client ID override via `--dart-define=GOOGLE_WEB_CLIENT_ID=...`.
  static const String googleWebClientId = String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
  );

  /// Optional Google iOS client ID when configuring iOS native Google Sign-In via dart-define.
  static const String googleIosClientId = String.fromEnvironment(
    'GOOGLE_IOS_CLIENT_ID',
  );

  /// Check whether Supabase configuration is present
  static bool get isSupabaseConfigured =>
      supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;
}
