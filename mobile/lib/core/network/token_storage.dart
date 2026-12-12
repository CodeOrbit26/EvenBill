import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/user_model.dart';
import 'non_secret_storage.dart';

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
  static const _keyRegisteredFcmToken = 'evenbill_registered_fcm_token';
  static const _keyRegisteredFcmUserId = 'evenbill_registered_fcm_user_id';
  static const _keyNonSecretMigrationDone = 'evenbill_non_secret_migrated_v1';

  final FlutterSecureStorage _storage;
  final NonSecretStorage _nonSecretStorage;
  final Map<String, String> _fallback = {};
  final Map<String, Future<String?>> _inFlightSecretReads = {};
  final Set<String> _timedOutKeys = {};
  final Set<String> _legacyCheckedKeys = {};
  bool _initializedFreshInstall = false;
  Future<void>? _freshInstallFuture;
  bool _warmedUp = false;
  Future<void>? _warmUpFuture;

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

  TokenStorage({
    FlutterSecureStorage? storage,
    NonSecretStorage? nonSecretStorage,
  }) : _storage =
           storage ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(encryptedSharedPreferences: true),
           ),
       _nonSecretStorage = nonSecretStorage ?? NonSecretStorage();

  bool get hadCredentialReadFailure => _timedOutKeys.isNotEmpty;

  Future<void> ensureFreshInstallCheck() {
    if (_isTest || _initializedFreshInstall) {
      _initializedFreshInstall = true;
      return Future<void>.value();
    }
    return _freshInstallFuture ??= _performFreshInstallCheck();
  }

  Future<void> _performFreshInstallCheck() async {
    try {
      await _nonSecretStorage.init();
      if (Platform.isAndroid) {
        final marker = File(
          '/data/user/0/com.evenbill.evenbill/no_backup/.evenbill_installed',
        );
        if (!await marker.exists()) {
          // Fresh installation or re-install: wipe any stale backed-up storage.
          await _storage.deleteAll();
          await _nonSecretStorage.clearAll();
          await marker.create(recursive: true);
        }
      }
    } catch (_) {
    } finally {
      _initializedFreshInstall = true;
      _freshInstallFuture = null;
    }
  }

  Future<void> warmUp({bool retryTimedOut = false}) {
    if (_isTest) {
      _warmedUp = true;
      return Future<void>.value();
    }
    if (retryTimedOut && _timedOutKeys.isNotEmpty) {
      _warmedUp = false;
    }
    if (_warmedUp) {
      return Future<void>.value();
    }
    return _warmUpFuture ??= _performWarmUp();
  }

  Future<String?> _readSecretOnce(String key, Duration timeout) async {
    final val = await _storage.read(key: key).timeout(timeout);
    _timedOutKeys.remove(key);
    if (val != null) {
      _fallback[key] = val;
    }
    return val ?? _fallback[key];
  }

  Future<String?> _readSecret(
    String key, {
    Duration timeout = const Duration(seconds: 3),
  }) {
    if (_fallback.containsKey(key)) {
      return Future<String?>.value(_fallback[key]);
    }
    if (_isTest) {
      return Future<String?>.value(_fallback[key]);
    }
    final existing = _inFlightSecretReads[key];
    if (existing != null) {
      return existing;
    }
    final future = () async {
      await ensureFreshInstallCheck();
      if (_fallback.containsKey(key)) return _fallback[key];
      try {
        return await _readSecretOnce(key, timeout);
      } catch (_) {
        // Retry once after brief yield before flagging storage as unavailable so
        // slow Android KeyStore initialization never prematurely drops sessions.
        try {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          return await _readSecretOnce(key, const Duration(milliseconds: 2500));
        } catch (_) {
          _timedOutKeys.add(key);
          return _fallback[key];
        }
      } finally {
        _inFlightSecretReads.remove(key);
      }
    }();
    _inFlightSecretReads[key] = future;
    return future;
  }

  Future<void> _performWarmUp() async {
    try {
      await Future.wait([ensureFreshInstallCheck(), _nonSecretStorage.init()]);
      // Only warm secrets & profile from FlutterSecureStorage; non-secret caches
      // (overview snapshots, theme, prefs) live in SharedPreferences.
      await Future.wait([
        _readSecret(_keyAccessToken),
        _readSecret(_keyRefreshToken),
        _readSecret(_keyUser),
      ]);
      // Run legacy KeyStore cleanup asynchronously so it never delays initial dashboard render.
      unawaited(_migrateLegacyOverviewFlagCleanup());
    } catch (_) {
    } finally {
      _warmedUp = true;
      _warmUpFuture = null;
    }
  }

  Future<void> _migrateLegacyOverviewFlagCleanup() async {
    if (_isTest) return;
    if (_nonSecretStorage.getStringSync(_keyNonSecretMigrationDone) == 'true') {
      return;
    }
    try {
      final cachedUser = getCachedUserSync();
      if (cachedUser != null && cachedUser.id.trim().isNotEmpty) {
        final ovKey = '$_keyOverviewSnapshotPrefix${cachedUser.id.trim()}';
        if (_nonSecretStorage.getStringSync(ovKey) == null) {
          final legacyOv = await _storage
              .read(key: ovKey)
              .timeout(const Duration(milliseconds: 800));
          if (legacyOv != null && legacyOv.isNotEmpty) {
            await _nonSecretStorage.setString(ovKey, legacyOv);
          }
        }
        unawaited(_storage.delete(key: ovKey).catchError((_) {}));
      }
      if (_nonSecretStorage.getStringSync(_keyThemeMode) == null) {
        final legacyTheme = await _storage
            .read(key: _keyThemeMode)
            .timeout(const Duration(milliseconds: 600));
        if (legacyTheme != null && legacyTheme.isNotEmpty) {
          await _nonSecretStorage.setString(_keyThemeMode, legacyTheme);
        }
      }
      unawaited(_storage.delete(key: _keyThemeMode).catchError((_) {}));
      await _nonSecretStorage.setString(_keyNonSecretMigrationDone, 'true');
    } catch (_) {}
  }

  Future<String?> _readNonSecretOrMigrate(String key) async {
    await ensureFreshInstallCheck();
    final direct = await _nonSecretStorage.getString(key);
    if (direct != null) return direct;
    if (_isTest || _legacyCheckedKeys.contains(key)) {
      return null;
    }
    _legacyCheckedKeys.add(key);
    try {
      final legacy = await _storage
          .read(key: key)
          .timeout(const Duration(milliseconds: 1200));
      if (legacy != null) {
        await _nonSecretStorage.setString(key, legacy);
        unawaited(_storage.delete(key: key).catchError((_) {}));
      }
      return legacy;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeNonSecret(String key, String value) async {
    await ensureFreshInstallCheck();
    await _nonSecretStorage.setString(key, value);
  }

  Future<void> _deleteNonSecret(String key) async {
    await ensureFreshInstallCheck();
    await _nonSecretStorage.remove(key);
    if (!_isTest) {
      unawaited(_storage.delete(key: key).catchError((_) {}));
    }
  }

  Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    await ensureFreshInstallCheck();
    _fallback[_keyAccessToken] = accessToken;
    _fallback[_keyRefreshToken] = refreshToken;
    _timedOutKeys.remove(_keyAccessToken);
    _timedOutKeys.remove(_keyRefreshToken);
    if (_isTest) return;
    try {
      await Future.wait([
        _storage.write(key: _keyAccessToken, value: accessToken),
        _storage.write(key: _keyRefreshToken, value: refreshToken),
      ]);
    } catch (_) {}
  }

  Future<String?> getAccessToken() => _readSecret(_keyAccessToken);

  Future<String?> getRefreshToken() => _readSecret(_keyRefreshToken);

  Future<void> saveUser(UserModel user) async {
    await ensureFreshInstallCheck();
    final str = jsonEncode(user.toJson());
    _fallback[_keyUser] = str;
    _timedOutKeys.remove(_keyUser);
    if (user.defaultCurrency.trim().isNotEmpty) {
      await _writeNonSecret(
        _currencyKeyForUser(user.id),
        user.defaultCurrency.trim().toUpperCase(),
      );
    }
    if (_isTest) return;
    try {
      await _storage.write(key: _keyUser, value: str);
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
    final normalized = currency.trim().toUpperCase();
    await _writeNonSecret(_currencyKeyForUser(userId), normalized);
  }

  Future<String?> getDefaultCurrency({String? userId}) =>
      _readNonSecretOrMigrate(_currencyKeyForUser(userId));

  Future<void> saveLastEmail(String email) =>
      _writeNonSecret(_keyLastEmail, email);

  Future<void> clearLastEmail() => _deleteNonSecret(_keyLastEmail);

  Future<String?> getLastEmail() => _readNonSecretOrMigrate(_keyLastEmail);

  Future<bool> isRememberEmailEnabled() async =>
      (await _readNonSecretOrMigrate(_keyRememberEmail)) == 'true';

  Future<void> setRememberEmailEnabled(bool enabled) =>
      _writeNonSecret(_keyRememberEmail, enabled ? 'true' : 'false');

  Future<UserModel?> getCachedUser() async {
    final str = await _readSecret(_keyUser);
    if (str == null) return null;
    try {
      final map = jsonDecode(str) as Map<String, dynamic>;
      return UserModel.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  String? getCachedOverviewSnapshotJsonSync(String userId) {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return null;
    return _nonSecretStorage.getStringSync(
      '$_keyOverviewSnapshotPrefix$cleanUid',
    );
  }

  Future<void> saveOverviewSnapshotJson(String userId, String jsonStr) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    final key = '$_keyOverviewSnapshotPrefix$cleanUid';
    await _writeNonSecret(key, jsonStr);
    if (!_isTest) {
      // Remove any pre-migration duplicate stored in FlutterSecureStorage.
      unawaited(_storage.delete(key: key).catchError((_) {}));
    }
  }

  Future<String?> getOverviewSnapshotJson(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return null;
    return _readNonSecretOrMigrate('$_keyOverviewSnapshotPrefix$cleanUid');
  }

  Future<void> clearAll({bool clearRememberedEmail = false}) async {
    _fallback.remove(_keyAccessToken);
    _fallback.remove(_keyRefreshToken);
    _fallback.remove(_keyUser);
    _timedOutKeys.clear();
    await _nonSecretStorage.removeWherePrefix(_keyOverviewSnapshotPrefix);
    await _nonSecretStorage.removeWherePrefix(_keyDefaultCurrency);
    await _nonSecretStorage.removeWherePrefix(_keySetupSkippedPrefix);
    await _nonSecretStorage.remove(_keyRegisteredFcmToken);
    await _nonSecretStorage.remove(_keyRegisteredFcmUserId);
    if (clearRememberedEmail) {
      await _nonSecretStorage.remove(_keyLastEmail);
      await _nonSecretStorage.remove(_keyRememberEmail);
    }
    if (_isTest) return;
    try {
      await _storage.delete(key: _keyAccessToken);
      await _storage.delete(key: _keyRefreshToken);
      await _storage.delete(key: _keyUser);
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

  Future<void> saveSetupSkipped(String userId, bool skipped) => _writeNonSecret(
    '$_keySetupSkippedPrefix$userId',
    skipped ? 'true' : 'false',
  );

  Future<bool> isSetupSkipped(String userId) async =>
      (await _readNonSecretOrMigrate('$_keySetupSkippedPrefix$userId')) ==
      'true';

  Future<void> saveThemeMode(String modeName) =>
      _writeNonSecret(_keyThemeMode, modeName.trim().toLowerCase());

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

  String? getCachedThemeModeSync() =>
      _nonSecretStorage.getStringSync(_keyThemeMode);

  Future<String?> getThemeMode() => _readNonSecretOrMigrate(_keyThemeMode);

  Future<bool> hasPromptedPushPermission() async =>
      (await _readNonSecretOrMigrate(_keyPushPermissionPrompted)) == 'true';

  Future<void> markPushPermissionPrompted() =>
      _writeNonSecret(_keyPushPermissionPrompted, 'true');

  static String _proNoticeKeyForUser(String? userId) {
    final clean = (userId ?? '').trim();
    return clean.isEmpty
        ? '${_keyShownProNoticePrefix}default'
        : '$_keyShownProNoticePrefix$clean';
  }

  Future<String?> getShownProNoticeId({String? userId}) =>
      _readNonSecretOrMigrate(_proNoticeKeyForUser(userId));

  Future<void> markProNoticeShown(String notificationId, {String? userId}) =>
      _writeNonSecret(_proNoticeKeyForUser(userId), notificationId.trim());

  Future<void> saveRegisteredFcmBinding({
    required String token,
    required String userId,
  }) async {
    await _writeNonSecret(_keyRegisteredFcmToken, token.trim());
    await _writeNonSecret(_keyRegisteredFcmUserId, userId.trim());
  }

  Future<(String? token, String? userId)> getRegisteredFcmBinding() async {
    final tok = await _nonSecretStorage.getString(_keyRegisteredFcmToken);
    final uid = await _nonSecretStorage.getString(_keyRegisteredFcmUserId);
    return (tok, uid);
  }

  Future<void> clearRegisteredFcmBinding() async {
    await _nonSecretStorage.remove(_keyRegisteredFcmToken);
    await _nonSecretStorage.remove(_keyRegisteredFcmUserId);
  }
}

class InMemoryTokenStorage extends TokenStorage {
  final Map<String, String> _memory = {};

  InMemoryTokenStorage() : super();

  @override
  bool get hadCredentialReadFailure => false;

  @override
  Future<void> warmUp({bool retryTimedOut = false}) async {}

  @override
  String? getCachedOverviewSnapshotJsonSync(String userId) =>
      _memory['overview_snapshot_${userId.trim()}'];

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
  Future<void> markProNoticeShown(
    String notificationId, {
    String? userId,
  }) async {
    _memory[TokenStorage._proNoticeKeyForUser(userId)] = notificationId.trim();
  }

  @override
  Future<void> saveRegisteredFcmBinding({
    required String token,
    required String userId,
  }) async {
    _memory[TokenStorage._keyRegisteredFcmToken] = token.trim();
    _memory[TokenStorage._keyRegisteredFcmUserId] = userId.trim();
  }

  @override
  Future<(String? token, String? userId)> getRegisteredFcmBinding() async => (
    _memory[TokenStorage._keyRegisteredFcmToken],
    _memory[TokenStorage._keyRegisteredFcmUserId],
  );

  @override
  Future<void> clearRegisteredFcmBinding() async {
    _memory.remove(TokenStorage._keyRegisteredFcmToken);
    _memory.remove(TokenStorage._keyRegisteredFcmUserId);
  }
}
