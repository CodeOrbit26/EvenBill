import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/user_model.dart';

class TokenStorage {
  static const _keyAccessToken = 'evenbill_access_token';
  static const _keyRefreshToken = 'evenbill_refresh_token';
  static const _keyUser = 'evenbill_cached_user';
  static const _keyDefaultCurrency = 'evenbill_default_currency';
  static const _keyLastEmail = 'evenbill_last_email';
  static const _keyRememberEmail = 'evenbill_remember_email_enabled';
  static const _keySetupSkippedPrefix = 'evenbill_setup_skipped_';
  static const _keyThemeMode = 'evenbill_theme_mode';
  static const _keyOverviewSnapshotPrefix = 'evenbill_overview_snapshot_';
  static const _keyPushPermissionPrompted = 'evenbill_push_permission_prompted';
  static const _keyShownProNoticePrefix = 'evenbill_shown_pro_notice_';

  final FlutterSecureStorage _storage;
  final Map<String, String> _fallback = {};
  bool _initializedFreshInstall = false;
  bool _warmedUp = false;
  bool _readAllSucceeded = false;
  Future<void>? _warmUpFuture;

  bool get _isTest {
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
      final script = Platform.script.toString();
      if (script.contains('_test.dart') || script.contains('flutter_test'))
        return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  TokenStorage({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
          );

  Future<void> ensureFreshInstallCheck() async {
    if (_isTest || _initializedFreshInstall) return;
    _initializedFreshInstall = true;
    try {
      if (Platform.isAndroid) {
        final marker = File(
          '/data/user/0/com.evenbill.evenbill/no_backup/.evenbill_installed',
        );
        if (!await marker.exists()) {
          // Fresh installation or re-install: wipe any stale backed-up secure storage
          await _storage.deleteAll();
          await marker.create(recursive: true);
        }
      }
    } catch (_) {}
  }

  Future<void> warmUp() {
    if (_warmedUp || _isTest) {
      _warmedUp = true;
      return Future<void>.value();
    }
    return _warmUpFuture ??= _performWarmUp();
  }

  Future<void> _readKeyIntoFallback(
    String key, {
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    try {
      final val = await _storage.read(key: key).timeout(timeout);
      if (val != null) {
        _fallback[key] = val;
      }
    } catch (_) {}
  }

  Future<void> _performWarmUp() async {
    try {
      await ensureFreshInstallCheck();
      await Future.wait([
        _readKeyIntoFallback(_keyAccessToken),
        _readKeyIntoFallback(_keyRefreshToken),
        _readKeyIntoFallback(_keyUser),
        _readKeyIntoFallback(_keyThemeMode),
      ]);
      final cachedUser = getCachedUserSync();
      if (cachedUser != null && cachedUser.id.trim().isNotEmpty) {
        await _readKeyIntoFallback(
          '$_keyOverviewSnapshotPrefix${cachedUser.id.trim()}',
        );
      }
      _readAllSucceeded = false;
    } catch (_) {
      _readAllSucceeded = false;
    } finally {
      _warmedUp = true;
      _warmUpFuture = null;
    }
  }

  Future<String?> _readCachedOrStore(String key) async {
    if (_fallback.containsKey(key)) {
      return _fallback[key];
    }
    if (_isTest || _readAllSucceeded) {
      return _fallback[key];
    }
    await ensureFreshInstallCheck();
    if (_fallback.containsKey(key)) return _fallback[key];
    try {
      final val = await _storage
          .read(key: key)
          .timeout(const Duration(milliseconds: 1200));
      if (val != null) {
        _fallback[key] = val;
      }
      return val ?? _fallback[key];
    } catch (_) {
      return _fallback[key];
    }
  }

  Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    await ensureFreshInstallCheck();
    _fallback[_keyAccessToken] = accessToken;
    _fallback[_keyRefreshToken] = refreshToken;
    if (_isTest) return;
    try {
      await Future.wait([
        _storage.write(key: _keyAccessToken, value: accessToken),
        _storage.write(key: _keyRefreshToken, value: refreshToken),
      ]);
    } catch (_) {}
  }

  Future<String?> getAccessToken() => _readCachedOrStore(_keyAccessToken);

  Future<String?> getRefreshToken() => _readCachedOrStore(_keyRefreshToken);

  Future<void> saveUser(UserModel user) async {
    await ensureFreshInstallCheck();
    final str = jsonEncode(user.toJson());
    _fallback[_keyUser] = str;
    if (user.defaultCurrency.trim().isNotEmpty) {
      _fallback[_currencyKeyForUser(user.id)] = user.defaultCurrency
          .trim()
          .toUpperCase();
    }
    if (_isTest) return;
    try {
      await _storage.write(key: _keyUser, value: str);
      if (user.defaultCurrency.trim().isNotEmpty) {
        await _storage.write(
          key: _currencyKeyForUser(user.id),
          value: user.defaultCurrency.trim().toUpperCase(),
        );
      }
    } catch (_) {}
  }

  static String _currencyKeyForUser(String? userId) {
    final clean = userId?.trim();
    if (clean != null && clean.isNotEmpty) {
      return '${_keyDefaultCurrency}_$clean';
    }
    return _keyDefaultCurrency;
  }

  Future<void> saveDefaultCurrency(String currency, {String? userId}) async {
    await ensureFreshInstallCheck();
    final normalized = currency.trim().toUpperCase();
    final key = _currencyKeyForUser(userId);
    _fallback[key] = normalized;
    if (_isTest) return;
    try {
      await _storage.write(key: key, value: normalized);
    } catch (_) {}
  }

  Future<String?> getDefaultCurrency({String? userId}) =>
      _readCachedOrStore(_currencyKeyForUser(userId));

  Future<void> saveLastEmail(String email) async {
    await ensureFreshInstallCheck();
    _fallback[_keyLastEmail] = email;
    if (_isTest) return;
    try {
      await _storage.write(key: _keyLastEmail, value: email);
    } catch (_) {}
  }

  Future<void> clearLastEmail() async {
    await ensureFreshInstallCheck();
    _fallback.remove(_keyLastEmail);
    if (_isTest) return;
    try {
      await _storage.delete(key: _keyLastEmail);
    } catch (_) {}
  }

  Future<String?> getLastEmail() => _readCachedOrStore(_keyLastEmail);

  Future<bool> isRememberEmailEnabled() async =>
      (await _readCachedOrStore(_keyRememberEmail)) == 'true';

  Future<void> setRememberEmailEnabled(bool enabled) async {
    await ensureFreshInstallCheck();
    _fallback[_keyRememberEmail] = enabled ? 'true' : 'false';
    if (_isTest) return;
    try {
      await _storage.write(
        key: _keyRememberEmail,
        value: enabled ? 'true' : 'false',
      );
    } catch (_) {}
  }

  Future<UserModel?> getCachedUser() async {
    final str = await _readCachedOrStore(_keyUser);
    if (str == null) return null;
    try {
      final map = jsonDecode(str) as Map<String, dynamic>;
      return UserModel.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveOverviewSnapshotJson(String userId, String jsonStr) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    await ensureFreshInstallCheck();
    final key = '$_keyOverviewSnapshotPrefix$cleanUid';
    _fallback[key] = jsonStr;
    if (_isTest) return;
    try {
      await _storage.write(key: key, value: jsonStr);
    } catch (_) {}
  }

  Future<String?> getOverviewSnapshotJson(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return null;
    return _readCachedOrStore('$_keyOverviewSnapshotPrefix$cleanUid');
  }

  Future<void> clearAll({bool clearRememberedEmail = false}) async {
    final overviewKeys = _fallback.keys
        .where((k) => k.startsWith(_keyOverviewSnapshotPrefix))
        .toList();
    _fallback.remove(_keyAccessToken);
    _fallback.remove(_keyRefreshToken);
    _fallback.remove(_keyUser);
    _fallback.remove(_keyDefaultCurrency);
    for (final ok in overviewKeys) {
      _fallback.remove(ok);
    }
    if (clearRememberedEmail) {
      _fallback.remove(_keyLastEmail);
      _fallback.remove(_keyRememberEmail);
    }
    if (_isTest) return;
    try {
      await _storage.delete(key: _keyAccessToken);
      await _storage.delete(key: _keyRefreshToken);
      await _storage.delete(key: _keyUser);
      await _storage.delete(key: _keyDefaultCurrency);
      for (final ok in overviewKeys) {
        await _storage.delete(key: ok);
      }
      if (clearRememberedEmail) {
        await _storage.delete(key: _keyLastEmail);
        await _storage.delete(key: _keyRememberEmail);
      }
    } catch (_) {}
  }

  Future<bool> hasAccessToken() async {
    final token = await getAccessToken();
    return token != null && token.isNotEmpty;
  }

  Future<void> saveSetupSkipped(String userId, bool skipped) async {
    await ensureFreshInstallCheck();
    final key = '$_keySetupSkippedPrefix$userId';
    _fallback[key] = skipped ? 'true' : 'false';
    if (_isTest) return;
    try {
      await _storage.write(key: key, value: skipped ? 'true' : 'false');
    } catch (_) {}
  }

  Future<bool> isSetupSkipped(String userId) async =>
      (await _readCachedOrStore('$_keySetupSkippedPrefix$userId')) == 'true';

  Future<void> saveThemeMode(String modeName) async {
    await ensureFreshInstallCheck();
    final clean = modeName.trim().toLowerCase();
    _fallback[_keyThemeMode] = clean;
    if (_isTest) return;
    try {
      await _storage.write(key: _keyThemeMode, value: clean);
    } catch (_) {}
  }

  bool get isWarmedUp => _warmedUp || _isTest;

  String? getCachedAccessTokenSync() => _fallback[_keyAccessToken];

  String? getCachedRefreshTokenSync() => _fallback[_keyRefreshToken];

  UserModel? getCachedUserSync() {
    final str = _fallback[_keyUser];
    if (str == null) return null;
    try {
      final map = jsonDecode(str) as Map<String, dynamic>;
      return UserModel.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  String? getCachedThemeModeSync() => _fallback[_keyThemeMode];

  Future<String?> getThemeMode() => _readCachedOrStore(_keyThemeMode);

  Future<bool> hasPromptedPushPermission() async =>
      (await _readCachedOrStore(_keyPushPermissionPrompted)) == 'true';

  Future<void> markPushPermissionPrompted() async {
    await ensureFreshInstallCheck();
    _fallback[_keyPushPermissionPrompted] = 'true';
    if (_isTest) return;
    try {
      await _storage.write(key: _keyPushPermissionPrompted, value: 'true');
    } catch (_) {}
  }

  static String _proNoticeKeyForUser(String? userId) {
    final clean = (userId ?? '').trim();
    return clean.isEmpty
        ? '${_keyShownProNoticePrefix}default'
        : '$_keyShownProNoticePrefix$clean';
  }

  Future<String?> getShownProNoticeId({String? userId}) =>
      _readCachedOrStore(_proNoticeKeyForUser(userId));

  Future<void> markProNoticeShown(String notificationId, {String? userId}) async {
    await ensureFreshInstallCheck();
    final key = _proNoticeKeyForUser(userId);
    final clean = notificationId.trim();
    _fallback[key] = clean;
    if (_isTest) return;
    try {
      await _storage.write(key: key, value: clean);
    } catch (_) {}
  }
}

class InMemoryTokenStorage extends TokenStorage {
  final Map<String, String> _memory = {};

  InMemoryTokenStorage() : super();

  @override
  Future<void> warmUp() async {}

  @override
  Future<void> ensureFreshInstallCheck() async {}

  @override
  Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    _memory['access_token'] = accessToken;
    _memory['refresh_token'] = refreshToken;
  }

  @override
  Future<String?> getAccessToken() async => _memory['access_token'];

  @override
  Future<String?> getRefreshToken() async => _memory['refresh_token'];

  @override
  Future<void> saveUser(UserModel user) async {
    _memory['user'] = jsonEncode(user.toJson());
    if (user.defaultCurrency.trim().isNotEmpty) {
      _memory[TokenStorage._currencyKeyForUser(user.id)] = user.defaultCurrency
          .trim()
          .toUpperCase();
    }
  }

  @override
  Future<void> saveDefaultCurrency(String currency, {String? userId}) async {
    _memory[TokenStorage._currencyKeyForUser(userId)] = currency
        .trim()
        .toUpperCase();
  }

  @override
  Future<String?> getDefaultCurrency({String? userId}) async =>
      _memory[TokenStorage._currencyKeyForUser(userId)];

  @override
  Future<void> saveLastEmail(String email) async {
    _memory['last_email'] = email;
  }

  @override
  Future<void> clearLastEmail() async {
    _memory.remove('last_email');
  }

  @override
  Future<String?> getLastEmail() async => _memory['last_email'];

  @override
  Future<bool> isRememberEmailEnabled() async =>
      _memory['remember_email'] == 'true';

  @override
  Future<void> setRememberEmailEnabled(bool enabled) async {
    _memory['remember_email'] = enabled ? 'true' : 'false';
  }

  @override
  bool get isWarmedUp => true;

  @override
  String? getCachedAccessTokenSync() => _memory['access_token'];

  @override
  String? getCachedRefreshTokenSync() => _memory['refresh_token'];

  @override
  UserModel? getCachedUserSync() {
    final str = _memory['user'];
    if (str == null) return null;
    try {
      return UserModel.fromJson(jsonDecode(str) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<UserModel?> getCachedUser() async {
    final str = _memory['user'];
    if (str == null) return null;
    return UserModel.fromJson(jsonDecode(str) as Map<String, dynamic>);
  }

  @override
  Future<void> saveOverviewSnapshotJson(String userId, String jsonStr) async {
    _memory['overview_snapshot_${userId.trim()}'] = jsonStr;
  }

  @override
  Future<String?> getOverviewSnapshotJson(String userId) async =>
      _memory['overview_snapshot_${userId.trim()}'];

  @override
  Future<void> clearAll({bool clearRememberedEmail = false}) async {
    _memory.remove('access_token');
    _memory.remove('refresh_token');
    _memory.remove('user');
    _memory.remove('default_currency');
    _memory.removeWhere((k, _) => k.startsWith('overview_snapshot_'));
    if (clearRememberedEmail) {
      _memory.remove('last_email');
      _memory.remove('remember_email');
    }
  }

  @override
  Future<bool> hasAccessToken() async {
    final token = await getAccessToken();
    return token != null && token.isNotEmpty;
  }

  @override
  Future<void> saveSetupSkipped(String userId, bool skipped) async {
    _memory['setup_skipped_$userId'] = skipped ? 'true' : 'false';
  }

  @override
  Future<bool> isSetupSkipped(String userId) async =>
      _memory['setup_skipped_$userId'] == 'true';

  @override
  Future<void> saveThemeMode(String modeName) async {
    _memory['theme_mode'] = modeName.trim().toLowerCase();
  }

  @override
  Future<String?> getThemeMode() async => _memory['theme_mode'];

  @override
  Future<bool> hasPromptedPushPermission() async =>
      _memory['push_permission_prompted'] == 'true';

  @override
  Future<void> markPushPermissionPrompted() async {
    _memory['push_permission_prompted'] = 'true';
  }

  @override
  Future<String?> getShownProNoticeId({String? userId}) async =>
      _memory[TokenStorage._proNoticeKeyForUser(userId)];

  @override
  Future<void> markProNoticeShown(String notificationId, {String? userId}) async {
    _memory[TokenStorage._proNoticeKeyForUser(userId)] =
        notificationId.trim();
  }
}
