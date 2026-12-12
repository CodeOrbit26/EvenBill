import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

/// Fast, non-blocking storage for non-secret application caches & UI preferences
/// (overview snapshots, theme mode, remembered email, currency, FCM registration state).
///
/// Secrets (access tokens, refresh tokens, authenticated identity payload) remain
/// exclusively in [FlutterSecureStorage] inside [TokenStorage].
class NonSecretStorage {
  SharedPreferences? _prefs;
  final Map<String, String> _memory = <String, String>{};
  bool _initialized = false;
  Future<void>? _initFuture;

  NonSecretStorage({@visibleForTesting SharedPreferences? prefs})
    : _prefs = prefs {
    if (prefs != null) {
      for (final k in prefs.getKeys()) {
        final v = prefs.get(k);
        if (v is String) {
          _memory[k] = v;
        }
      }
      _initialized = true;
    }
  }

  bool get isInitialized => _initialized;

  bool get _isTest {
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
      final script = Platform.script.toString();
      if (script.contains('_test.dart') || script.contains('flutter_test')) {
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Initializes the underlying [SharedPreferences] instance once cleanly.
  Future<void> init({
    Duration timeout = const Duration(seconds: 3),
  }) {
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _performInit(timeout: timeout);
  }

  Future<void> _performInit({required Duration timeout}) async {
    try {
      if (!_isTest) {
        _prefs ??= await SharedPreferences.getInstance().timeout(timeout);
      }
      if (_prefs != null) {
        for (final k in _prefs!.getKeys()) {
          final v = _prefs!.get(k);
          if (v is String) {
            _memory.putIfAbsent(k, () => v);
          }
        }
      }
    } catch (_) {
      // Safe fallback to in-memory cache if SharedPreferences channel fails.
    } finally {
      _initialized = true;
      _initFuture = null;
    }
  }

  /// Synchronously reads a cached string value without triggering platform I/O.
  String? getStringSync(String key) {
    final mem = _memory[key];
    if (mem != null) return mem;
    final val = _prefs?.getString(key);
    if (val != null) {
      _memory[key] = val;
    }
    return val;
  }

  Future<String?> getString(String key) async {
    if (!_initialized) {
      await init();
    }
    return getStringSync(key);
  }

  Future<void> setString(String key, String value) async {
    _memory[key] = value;
    if (!_initialized) {
      await init();
    }
    try {
      await _prefs?.setString(key, value);
    } catch (_) {}
  }

  Future<void> remove(String key) async {
    _memory.remove(key);
    if (!_initialized) {
      await init();
    }
    try {
      await _prefs?.remove(key);
    } catch (_) {}
  }

  Future<void> removeWherePrefix(String prefix) async {
    _memory.removeWhere((k, _) => k.startsWith(prefix));
    if (!_initialized) {
      await init();
    }
    final p = _prefs;
    if (p == null) return;
    try {
      final matching = p
          .getKeys()
          .where((k) => k.startsWith(prefix))
          .toList(growable: false);
      for (final key in matching) {
        await p.remove(key);
      }
    } catch (_) {}
  }

  Future<void> clearAll() async {
    _memory.clear();
    if (!_initialized) {
      await init();
    }
    try {
      await _prefs?.clear();
    } catch (_) {}
  }
}
