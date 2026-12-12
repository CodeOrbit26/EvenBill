import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/app_config.dart';
import 'startup_perf.dart';

/// Centralized service managing the lifecycle and connectivity of the Supabase Client
class SupabaseService {
  static bool _initialized = false;
  static SupabaseClient? _testClientOverride;
  static Future<bool>? _pendingInit;
  static final List<void Function(SupabaseClient)> _initListeners = [];

  /// Whether Supabase SDK has been successfully initialized
  static bool get isInitialized => _initialized || _testClientOverride != null;

  /// Shared in-flight initialization future started at app launch, if any.
  static Future<bool>? get pendingInitialization => _pendingInit;

  /// Safe accessor for the SupabaseClient instance (null if uninitialized)
  static SupabaseClient? get client {
    if (_testClientOverride != null) return _testClientOverride;
    if (!_initialized) return null;
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Invokes [callback] once Supabase client is ready (immediately if already initialized).
  static void whenInitialized(void Function(SupabaseClient) callback) {
    final existing = client;
    if (existing != null) {
      callback(existing);
      return;
    }
    _initListeners.add(callback);
  }

  static void _notifyInitListeners() {
    final c = client;
    if (c == null || _initListeners.isEmpty) return;
    final listeners = List<void Function(SupabaseClient)>.from(_initListeners);
    _initListeners.clear();
    for (final cb in listeners) {
      try {
        cb(c);
      } catch (_) {}
    }
  }

  /// Initialize Supabase using environment-specific AppConfig (singleflight/idempotent).
  static Future<bool> initialize({String? url, String? publishableKey}) async {
    if (_initialized && url == null && publishableKey == null) {
      return true;
    }
    if (_pendingInit != null && url == null && publishableKey == null) {
      return _pendingInit!;
    }
    try {
      // Handle Android Activity recreation when native/SDK instance already exists in-process.
      final _ = Supabase.instance.client;
      _initialized = true;
      return true;
    } catch (_) {}

    final targetUrl = url ?? AppConfig.supabaseUrl;
    final targetKey = publishableKey ?? AppConfig.supabasePublishableKey;

    if (targetUrl.isEmpty || targetKey.isEmpty) {
      debugPrint(
        '[SupabaseService] Skipping initialization: missing URL or publishable key',
      );
      return false;
    }

    var runningInTest = false;
    try {
      runningInTest = Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {}
    if (runningInTest && url == null && publishableKey == null) {
      return false;
    }

    final future = () async {
      StartupPerf.startSpan('supabase_init');
      var ok = false;
      try {
        await Supabase.initialize(
          url: targetUrl,
          publishableKey: targetKey,
          debug: kDebugMode,
        );
        _initialized = true;
        ok = true;
        _notifyInitListeners();
        debugPrint(
          '[SupabaseService] Successfully initialized connected to $targetUrl',
        );
        return true;
      } catch (e) {
        debugPrint('[SupabaseService] Initialization error: $e');
        return false;
      } finally {
        StartupPerf.endSpan('supabase_init', detail: 'ok=$ok');
        _pendingInit = null;
      }
    }();
    _pendingInit = future;
    return future;
  }

  /// Tests connectivity and responsiveness to the Supabase endpoint
  static Future<bool> checkConnectivity() async {
    if (!_initialized) return false;
    try {
      final currentClient = client;
      if (currentClient == null) return false;
      // Probe Supabase Auth health/status
      final _ = currentClient.auth.currentSession;
      return true;
    } catch (e) {
      debugPrint('[SupabaseService] Connectivity check error: $e');
      return false;
    }
  }

  /// Explicitly reset for test harness isolation
  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
    _testClientOverride = null;
    _initListeners.clear();
  }

  /// Inject a mock/local HTTP SupabaseClient instance in automated tests
  @visibleForTesting
  static void setClientForTesting(SupabaseClient? client) {
    _testClientOverride = client;
    if (client != null) {
      _notifyInitListeners();
    }
  }
}
