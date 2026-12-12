import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../di/injection.dart';

/// Top-level background handler registered safely when Firebase client config exists.
@pragma('vm:entry-point')
Future<void> evenbillFirebaseBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
    // Data-only FCM pushes do not auto-render via OS system tray when backgrounded;
    // render a local notification cleanly so users still receive real-time alerts.
    if (message.notification == null) {
      final rawTitle = message.data['title']?.toString() ?? '';
      final rawBody = message.data['body']?.toString() ?? '';
      if (rawTitle.trim().isNotEmpty || rawBody.trim().isNotEmpty) {
        final plugin = FlutterLocalNotificationsPlugin();
        const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
        const iosInit = DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        );
        await plugin.initialize(
          const InitializationSettings(android: androidInit, iOS: iosInit),
        );
        final androidImpl = plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        await androidImpl?.createNotificationChannel(
          const AndroidNotificationChannel(
            PushNotificationService.androidChannelId,
            PushNotificationService.androidChannelName,
            description: PushNotificationService.androidChannelDescription,
            importance: Importance.high,
          ),
        );
        final payloadMap = Map<String, dynamic>.from(message.data);
        final encoded = payloadMap.isEmpty ? null : jsonEncode(payloadMap);
        await plugin.show(
          message.hashCode,
          rawTitle.trim().isNotEmpty ? rawTitle : 'EvenBill',
          rawBody,
          const NotificationDetails(
            android: AndroidNotificationDetails(
              PushNotificationService.androidChannelId,
              PushNotificationService.androidChannelName,
              channelDescription: PushNotificationService.androidChannelDescription,
              importance: Importance.high,
              priority: Priority.high,
            ),
            iOS: DarwinNotificationDetails(
              presentAlert: true,
              presentBadge: true,
              presentSound: true,
            ),
          ),
          payload: encoded,
        );
      }
    }
  } catch (_) {}
}

enum PushNotificationStatus {
  notConfigured,
  permissionRequired,
  permissionDenied,
  deviceRegistered,
  pushDeliveryActive,
  temporarilyUnavailable,
}

extension PushNotificationStatusDisplay on PushNotificationStatus {
  String get label {
    switch (this) {
      case PushNotificationStatus.notConfigured:
        return 'Not configured';
      case PushNotificationStatus.permissionRequired:
        return 'Permission required';
      case PushNotificationStatus.permissionDenied:
        return 'Permission denied';
      case PushNotificationStatus.deviceRegistered:
        return 'Device registered';
      case PushNotificationStatus.pushDeliveryActive:
        return 'Push delivery active';
      case PushNotificationStatus.temporarilyUnavailable:
        return 'Temporarily unavailable';
    }
  }

  bool get isDeliveryActive =>
      this == PushNotificationStatus.pushDeliveryActive;

  bool get canTogglePreference =>
      this == PushNotificationStatus.deviceRegistered ||
      this == PushNotificationStatus.pushDeliveryActive;
}

class PushNotificationSnapshot {
  final PushNotificationStatus status;
  final String detailMessage;
  final bool clientConfigured;
  final bool backendConfigured;
  final bool hasPermission;
  final bool osPermanentlyDenied;
  final bool deviceRegistered;
  final bool pushEnabled;
  final bool canRequestPermission;
  final bool canOpenAppSettings;
  final bool fcmTokenObtained;
  final int backendActiveDevicesCount;
  final bool? backendFcmAuthInitialized;
  final String? backendInitError;

  const PushNotificationSnapshot({
    required this.status,
    required this.detailMessage,
    this.clientConfigured = false,
    this.backendConfigured = false,
    this.hasPermission = false,
    this.osPermanentlyDenied = false,
    this.deviceRegistered = false,
    this.pushEnabled = false,
    this.canRequestPermission = false,
    this.canOpenAppSettings = false,
    this.fcmTokenObtained = false,
    this.backendActiveDevicesCount = 0,
    this.backendFcmAuthInitialized,
    this.backendInitError,
  });

  bool get osPermissionGranted => hasPermission;

  bool get fcmRegistrationSuccessful =>
      clientConfigured &&
      (fcmTokenObtained ||
          deviceRegistered ||
          status == PushNotificationStatus.pushDeliveryActive);

  bool get backendCredentialsConfigured => backendConfigured;

  bool get deviceTokenRegistered =>
      deviceRegistered || (backendConfigured && backendActiveDevicesCount > 0);

  bool get pushDeliveryOperational =>
      status == PushNotificationStatus.pushDeliveryActive;

  static const PushNotificationSnapshot initial = PushNotificationSnapshot(
    status: PushNotificationStatus.notConfigured,
    detailMessage:
        'Not configured on this build. In-app notifications remain active.',
  );
}

typedef PushNotificationTapCallback = void Function(
  String? deepLink,
  Map<String, dynamic> data,
);

/// Manages Firebase/APNs push lifecycle, permission checks, local foreground alerts,
/// backend token registration, logout revocation, and honest UI status reporting.
class PushNotificationService {
  static const String androidChannelId = 'evenbill_alerts';
  static const String androidChannelName = 'EvenBill Alerts';
  static const String androidChannelDescription =
      'Expense, group invitation, and settlement alerts';
  static const String _pushSyncMetaKeyPrefix = 'push_sync_meta_';

  static final ValueNotifier<PushNotificationSnapshot> statusNotifier =
      ValueNotifier<PushNotificationSnapshot>(PushNotificationSnapshot.initial);

  static final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  static bool _initAttempted = false;
  static bool _clientConfigured = false;
  static bool _localPluginReady = false;
  static bool _listenersBound = false;
  static String? _registeredToken;
  static String? _registeredUserId;
  static Future<bool>? _registeringTokenFuture;
  static String? _registeringTokenValue;
  static String? _registeringUserId;
  static PushNotificationTapCallback? _onNotificationTap;
  static (String? deepLink, Map<String, dynamic> data)? _pendingNotificationTap;
  static StreamSubscription<String>? _tokenRefreshSub;
  static StreamSubscription<RemoteMessage>? _foregroundSub;
  static StreamSubscription<RemoteMessage>? _openedAppSub;
  static Future<bool>? _initFuture;
  static PushNotificationSnapshot? _testOverride;

  static PushNotificationSnapshot get currentSnapshot =>
      _testOverride ?? statusNotifier.value;

  static bool get isClientConfigured => _clientConfigured;

  static void setOnNotificationTap(PushNotificationTapCallback? callback) {
    _onNotificationTap = callback;
    final pending = _pendingNotificationTap;
    if (callback != null && pending != null) {
      _pendingNotificationTap = null;
      Future.microtask(() {
        _onNotificationTap?.call(pending.$1, pending.$2);
      });
    }
  }

  @visibleForTesting
  static void dispatchNotificationTap(
    String? deepLink,
    Map<String, dynamic> data,
  ) {
    final cb = _onNotificationTap;
    final copiedData = Map<String, dynamic>.from(data);
    if (cb == null) {
      _pendingNotificationTap = (deepLink, copiedData);
      return;
    }
    cb(deepLink, copiedData);
  }

  @visibleForTesting
  static (String? deepLink, Map<String, dynamic> data)
  decodeLocalNotificationPayload(String rawPayload) {
    try {
      final decoded = jsonDecode(rawPayload);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        return (map['deep_link']?.toString(), map);
      }
    } catch (_) {}
    return (rawPayload, <String, dynamic>{'deep_link': rawPayload});
  }

  @visibleForTesting
  static void setSnapshotForTesting(PushNotificationSnapshot? snapshot) {
    _testOverride = snapshot;
    statusNotifier.value = snapshot ?? PushNotificationSnapshot.initial;
  }

  static Future<bool> initializeClient() {
    if (_testOverride != null) {
      return Future<bool>.value(_testOverride!.clientConfigured);
    }
    if (_initAttempted) return Future<bool>.value(_clientConfigured);
    return _initFuture ??= _performInitializeClient();
  }

  static Future<bool> _performInitializeClient() async {
    try {
      bool runningInTest = false;
      try {
        runningInTest = Platform.environment.containsKey('FLUTTER_TEST');
      } catch (_) {}

      if (kIsWeb || runningInTest) {
        _clientConfigured = false;
        return false;
      }

      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      _clientConfigured = Firebase.apps.isNotEmpty;
      await _ensureLocalNotificationsReady();

      if (_clientConfigured && !_listenersBound) {
        _listenersBound = true;
        FirebaseMessaging.onBackgroundMessage(
          evenbillFirebaseBackgroundHandler,
        );
        if (Platform.isIOS) {
          try {
            await FirebaseMessaging.instance
                .setForegroundNotificationPresentationOptions(
                  alert: true,
                  badge: true,
                  sound: true,
                );
          } catch (_) {}
        }

        _foregroundSub ??= FirebaseMessaging.onMessage.listen(
          _handleForegroundMessage,
        );
        _openedAppSub ??= FirebaseMessaging.onMessageOpenedApp.listen(
          _handleOpenedMessage,
        );
        // FCM registration token refresh listener for HTTP v1 delivery
        // ignore: deprecated_member_use
        _tokenRefreshSub ??= FirebaseMessaging.instance.onTokenRefresh.listen((
          freshToken,
        ) {
          unawaited(_handleTokenRefresh(freshToken));
        });

        try {
          final initialMessage = await FirebaseMessaging.instance
              .getInitialMessage();
          if (initialMessage != null) {
            _handleOpenedMessage(initialMessage);
          }
        } catch (_) {}
      }
      return _clientConfigured;
    } catch (e) {
      // Honest degradation when google-services.json / GoogleService-Info.plist are missing.
      _clientConfigured = false;
      debugPrint('[PushNotificationService] Firebase not configured: $e');
      return false;
    } finally {
      _initAttempted = true;
      _initFuture = null;
    }
  }

  static Future<void> _ensureLocalNotificationsReady() async {
    if (_localPluginReady || kIsWeb) return;
    try {
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosInit = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      await _localNotifications.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
        onDidReceiveNotificationResponse: (details) {
          final payload = details.payload;
          if (payload != null && payload.isNotEmpty) {
            final decoded = decodeLocalNotificationPayload(payload);
            dispatchNotificationTap(decoded.$1, decoded.$2);
          }
        },
      );

      final androidImpl = _localNotifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidImpl?.createNotificationChannel(
        const AndroidNotificationChannel(
          androidChannelId,
          androidChannelName,
          description: androidChannelDescription,
          importance: Importance.high,
        ),
      );
      _localPluginReady = true;
      try {
        final launchDetails = await _localNotifications
            .getNotificationAppLaunchDetails();
        final payload = launchDetails?.notificationResponse?.payload;
        if (launchDetails?.didNotificationLaunchApp == true &&
            payload != null &&
            payload.isNotEmpty) {
          final decoded = decodeLocalNotificationPayload(payload);
          dispatchNotificationTap(decoded.$1, decoded.$2);
        }
      } catch (_) {}
    } catch (e) {
      debugPrint(
        '[PushNotificationService] Local notification init skipped: $e',
      );
    }
  }

  static void _handleForegroundMessage(RemoteMessage message) {
    Injection.dataCache.invalidateNotifications();
    final rawTitle =
        message.notification?.title ?? message.data['title']?.toString() ?? '';
    final rawBody =
        message.notification?.body ?? message.data['body']?.toString() ?? '';
    final hasContent = rawTitle.trim().isNotEmpty || rawBody.trim().isNotEmpty;
    if (!_localPluginReady || !hasContent) return;

    final title = rawTitle.trim().isNotEmpty ? rawTitle : 'EvenBill';
    final body = rawBody;
    final deepLink = message.data['deep_link']?.toString();
    final payloadMap = Map<String, dynamic>.from(message.data);
    if (deepLink != null && deepLink.isNotEmpty) {
      payloadMap['deep_link'] = deepLink;
    }
    final encodedPayload = payloadMap.isEmpty ? null : jsonEncode(payloadMap);

    _localNotifications.show(
      message.hashCode,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          androidChannelId,
          androidChannelName,
          channelDescription: androidChannelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
      payload: encodedPayload,
    );
  }

  static void _handleOpenedMessage(RemoteMessage message) {
    final deepLink = message.data['deep_link']?.toString();
    dispatchNotificationTap(deepLink, message.data);
  }

  static String _currentPlatformName() {
    if (kIsWeb) return 'web';
    try {
      if (Platform.isIOS) return 'ios';
      if (Platform.isAndroid) return 'android';
    } catch (_) {}
    return 'android';
  }

  static Future<(bool granted, bool permanentlyDenied)>
  _checkPermissionState() async {
    if (kIsWeb) return (false, false);
    try {
      if (Platform.isAndroid) {
        final permStatus = await Permission.notification.status;
        if (permStatus.isGranted) return (true, false);
        if (permStatus.isPermanentlyDenied) return (false, true);
        return (false, false);
      }
      final settings = await FirebaseMessaging.instance
          .getNotificationSettings();
      if (settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional) {
        return (true, false);
      }
      if (settings.authorizationStatus == AuthorizationStatus.denied) {
        return (false, true);
      }
      return (false, false);
    } catch (_) {
      return (false, false);
    }
  }

  static Future<(bool granted, bool permanentlyDenied)>
  _requestPermissionState() async {
    if (kIsWeb) return (false, false);
    try {
      if (Platform.isAndroid) {
        final res = await Permission.notification.request();
        return (res.isGranted, res.isPermanentlyDenied);
      }
      final res = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      final ok =
          res.authorizationStatus == AuthorizationStatus.authorized ||
          res.authorizationStatus == AuthorizationStatus.provisional;
      return (ok, res.authorizationStatus == AuthorizationStatus.denied);
    } catch (_) {
      return (false, false);
    }
  }

  static Future<void> _handleTokenRefresh(String freshToken) async {
    try {
      final hasSession = await Injection.tokenStorage.hasAccessToken();
      if (!hasSession) return;
      final backendConfigured =
          Injection.dataCache.cachedNotificationPreferences?.pushConfigured ??
          statusNotifier.value.backendConfigured;
      if (!backendConfigured) return;
      await _registerTokenWithBackend(freshToken);
    } catch (e) {
      debugPrint('[PushNotificationService] Token refresh sync deferred: $e');
    }
  }

  static Future<void> _restorePersistedBindingIfNeeded() async {
    if (_registeredToken != null &&
        _registeredToken!.isNotEmpty &&
        _registeredUserId != null &&
        _registeredUserId!.isNotEmpty) {
      return;
    }
    try {
      final (persistedToken, persistedUser) = await Injection.tokenStorage
          .getRegisteredFcmBinding();
      if ((_registeredToken == null || _registeredToken!.isEmpty) &&
          persistedToken != null &&
          persistedToken.isNotEmpty) {
        _registeredToken = persistedToken;
      }
      if ((_registeredUserId == null || _registeredUserId!.isEmpty) &&
          persistedUser != null &&
          persistedUser.isNotEmpty) {
        _registeredUserId = persistedUser;
      }
    } catch (_) {}
  }

  static Future<void> _persistSyncMetadata({
    required String userId,
    required bool backendConfigured,
    required bool pushEnabled,
    required bool hasPermission,
    required int activeDevicesCount,
    bool? backendFcmAuthInitialized,
    String? backendInitError,
  }) async {
    if (userId.trim().isEmpty) return;
    try {
      await Injection.nonSecretStorage.setString(
        '$_pushSyncMetaKeyPrefix${userId.trim()}',
        jsonEncode({
          'user_id': userId.trim(),
          'token': _registeredToken ?? '',
          'push_configured': backendConfigured,
          'push_enabled': pushEnabled,
          'has_permission': hasPermission,
          'active_devices_count': activeDevicesCount,
          'fcm_auth_initialized': backendFcmAuthInitialized,
          'init_error': backendInitError,
          'synced_at_ms': DateTime.now().millisecondsSinceEpoch,
        }),
      );
    } catch (_) {}
  }

  static Future<bool> _registerTokenWithBackend(
    String token, {
    String? userId,
  }) async {
    final clean = token.trim();
    if (clean.length < 16) return false;
    final currentUserId = (userId != null && userId.isNotEmpty)
        ? userId
        : Injection.dataCache.cachedProfile?.id;
    if (_registeringTokenFuture != null &&
        _registeringTokenValue == clean &&
        _registeringUserId == currentUserId) {
      return await _registeringTokenFuture!;
    }
    _registeringTokenValue = clean;
    _registeringUserId = currentUserId;
    final future = () async {
      String? appVersion;
      try {
        final info = await PackageInfo.fromPlatform();
        appVersion = '${info.version}+${info.buildNumber}';
      } catch (_) {}

      await Injection.notificationRepository
          .registerPushDevice(
            token: clean,
            platform: _currentPlatformName(),
            appVersion: appVersion,
          )
          .timeout(const Duration(seconds: 20));
      _registeredToken = clean;
      _registeredUserId = currentUserId;
      if (currentUserId != null && currentUserId.isNotEmpty) {
        try {
          await Injection.tokenStorage.saveRegisteredFcmBinding(
            token: clean,
            userId: currentUserId,
          );
        } catch (_) {}
      }
      return true;
    }();
    _registeringTokenFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_registeringTokenFuture, future)) {
        _registeringTokenFuture = null;
        _registeringTokenValue = null;
        _registeringUserId = null;
      }
    }
  }

  static Future<PushNotificationSnapshot> resolveFromProbe({
    required bool clientConfigured,
    required bool backendPushConfigured,
    required bool pushEnabled,
    required Future<(bool granted, bool permanentlyDenied)> Function()
    checkPermission,
    required Future<(bool granted, bool permanentlyDenied)> Function()
    requestPermission,
    required Future<String?> Function() fetchToken,
    required Future<bool> Function(String token) registerToken,
    bool requestPermissionIfNeeded = false,
    bool forceRegister = false,
    String? currentUserId,
    int backendActiveDevicesCount = 0,
    bool? backendFcmAuthInitialized,
    String? backendInitError,
  }) async {
    var (granted, permanentlyDenied) = await checkPermission();
    if (!granted && !permanentlyDenied && requestPermissionIfNeeded) {
      final requested = await requestPermission();
      granted = requested.$1;
      permanentlyDenied = requested.$2;
    }

    if (!clientConfigured || !backendPushConfigured) {
      // Probe local FCM registration token when client & OS permission are active,
      // but never upload/register a token while backend credentials are inactive.
      var hasLocalFcmToken = false;
      if (clientConfigured && granted) {
        try {
          final localToken = await fetchToken();
          hasLocalFcmToken =
              localToken != null && localToken.trim().isNotEmpty;
        } catch (_) {
          hasLocalFcmToken = false;
        }
      }
      final reason = !clientConfigured && !backendPushConfigured
          ? 'Not configured: Firebase push configuration and server credentials are not provisioned yet. In-app alerts remain active.'
          : (!backendPushConfigured
                ? 'Not configured: backend push delivery credentials are not active on this server. In-app alerts remain active.'
                : 'Not configured: Firebase mobile push configuration is not included in this build.');
      final snap = PushNotificationSnapshot(
        status: PushNotificationStatus.notConfigured,
        detailMessage: reason,
        clientConfigured: clientConfigured,
        backendConfigured: backendPushConfigured,
        hasPermission: granted,
        osPermanentlyDenied: !granted && permanentlyDenied,
        canRequestPermission: !granted && !permanentlyDenied,
        canOpenAppSettings: !granted && permanentlyDenied,
        pushEnabled: false,
        fcmTokenObtained: hasLocalFcmToken,
        backendActiveDevicesCount: backendActiveDevicesCount,
        backendFcmAuthInitialized: backendFcmAuthInitialized,
        backendInitError: backendInitError,
      );
      statusNotifier.value = snap;
      return snap;
    }

    if (!granted) {
      final snap = permanentlyDenied
          ? PushNotificationSnapshot(
              status: PushNotificationStatus.permissionDenied,
              detailMessage: 'Permission denied. Enable EvenBill notifications in device settings.',
              clientConfigured: true,
              backendConfigured: true,
              hasPermission: false,
              osPermanentlyDenied: true,
              canOpenAppSettings: true,
              backendActiveDevicesCount: backendActiveDevicesCount,
              backendFcmAuthInitialized: backendFcmAuthInitialized,
              backendInitError: backendInitError,
            )
          : PushNotificationSnapshot(
              status: PushNotificationStatus.permissionRequired,
              detailMessage: 'Permission required to register this device for push alerts.',
              clientConfigured: true,
              backendConfigured: true,
              hasPermission: false,
              canRequestPermission: true,
              backendActiveDevicesCount: backendActiveDevicesCount,
              backendFcmAuthInitialized: backendFcmAuthInitialized,
              backendInitError: backendInitError,
            );
      statusNotifier.value = snap;
      return snap;
    }

    try {
      final token = await fetchToken();
      if (token == null || token.trim().isEmpty) {
        final snap = PushNotificationSnapshot(
          status: PushNotificationStatus.temporarilyUnavailable,
          detailMessage: 'Temporarily unavailable: waiting for device push token from Google/Apple.',
          clientConfigured: true,
          backendConfigured: true,
          hasPermission: true,
          pushEnabled: pushEnabled,
          fcmTokenObtained: false,
          backendActiveDevicesCount: backendActiveDevicesCount,
          backendFcmAuthInitialized: backendFcmAuthInitialized,
          backendInitError: backendInitError,
        );
        statusNotifier.value = snap;
        return snap;
      }

      final cleanToken = token.trim();
      final userChanged =
          currentUserId != null &&
          currentUserId.isNotEmpty &&
          currentUserId != _registeredUserId;
      if (forceRegister || cleanToken != _registeredToken || userChanged) {
        final registered = await registerToken(cleanToken);
        if (!registered) {
          final snap = PushNotificationSnapshot(
            status: PushNotificationStatus.temporarilyUnavailable,
            detailMessage: 'Temporarily unavailable: device token registration failed. Retry when online.',
            clientConfigured: true,
            backendConfigured: true,
            hasPermission: true,
            deviceRegistered: false,
            pushEnabled: pushEnabled,
            fcmTokenObtained: true,
            backendActiveDevicesCount: backendActiveDevicesCount,
            backendFcmAuthInitialized: backendFcmAuthInitialized,
            backendInitError: backendInitError,
          );
          statusNotifier.value = snap;
          return snap;
        }
        _registeredToken = cleanToken;
        if (currentUserId != null && currentUserId.isNotEmpty) {
          _registeredUserId = currentUserId;
        }
      }

      final effectiveActiveCount =
          backendActiveDevicesCount > 0 ? backendActiveDevicesCount : 1;
      final snap = pushEnabled
          ? PushNotificationSnapshot(
              status: PushNotificationStatus.pushDeliveryActive,
              detailMessage: 'Push delivery active on this device.',
              clientConfigured: true,
              backendConfigured: true,
              hasPermission: true,
              deviceRegistered: true,
              pushEnabled: true,
              fcmTokenObtained: true,
              backendActiveDevicesCount: effectiveActiveCount,
              backendFcmAuthInitialized: backendFcmAuthInitialized,
              backendInitError: backendInitError,
            )
          : PushNotificationSnapshot(
              status: PushNotificationStatus.deviceRegistered,
              detailMessage:
                  'Device registered, push alerts paused by your preference.',
              clientConfigured: true,
              backendConfigured: true,
              hasPermission: true,
              deviceRegistered: true,
              pushEnabled: false,
              fcmTokenObtained: true,
              backendActiveDevicesCount: effectiveActiveCount,
              backendFcmAuthInitialized: backendFcmAuthInitialized,
              backendInitError: backendInitError,
            );
      statusNotifier.value = snap;
      return snap;
    } catch (_) {
      final hasMatchedBinding =
          _registeredToken != null &&
          (currentUserId == null || currentUserId == _registeredUserId);
      final snap = PushNotificationSnapshot(
        status: PushNotificationStatus.temporarilyUnavailable,
        detailMessage: 'Temporarily unavailable: could not sync device push registration right now.',
        clientConfigured: true,
        backendConfigured: true,
        hasPermission: true,
        deviceRegistered: hasMatchedBinding,
        pushEnabled: pushEnabled,
        fcmTokenObtained: hasMatchedBinding,
        backendActiveDevicesCount: backendActiveDevicesCount,
        backendFcmAuthInitialized: backendFcmAuthInitialized,
        backendInitError: backendInitError,
      );
      statusNotifier.value = snap;
      return snap;
    }
  }

  /// Resolves real client Firebase, OS permission, backend FCM config, and registration
  /// state, ensuring Settings switches never misrepresent actual push availability.
  static Future<PushNotificationSnapshot> evaluateAndSync({
    required bool backendPushConfigured,
    required bool pushEnabled,
    bool requestPermissionIfNeeded = false,
    String? currentUserId,
    int backendActiveDevicesCount = 0,
    bool backendDeviceCountKnown = false,
    bool backendStatusKnown = false,
    bool? backendFcmAuthInitialized,
    String? backendInitError,
  }) async {
    if (_testOverride != null) {
      return _testOverride!;
    }

    await _restorePersistedBindingIfNeeded();
    final clientReady = await initializeClient();
    final effectiveUserId =
        currentUserId ?? Injection.dataCache.cachedProfile?.id;
    final snap = await resolveFromProbe(
      clientConfigured: clientReady,
      backendPushConfigured: backendPushConfigured,
      pushEnabled: pushEnabled,
      requestPermissionIfNeeded: requestPermissionIfNeeded,
      forceRegister: backendDeviceCountKnown && backendActiveDevicesCount == 0,
      currentUserId: effectiveUserId,
      backendActiveDevicesCount: backendActiveDevicesCount,
      backendFcmAuthInitialized: backendFcmAuthInitialized,
      backendInitError: backendInitError,
      checkPermission: _checkPermissionState,
      requestPermission: _requestPermissionState,
      fetchToken: () async {
        if (!clientReady) return null;
        if (Platform.isIOS) {
          await FirebaseMessaging.instance
              .getAPNSToken()
              .timeout(const Duration(seconds: 3))
              .catchError((_) => null);
        }
        // ignore: deprecated_member_use
        return await FirebaseMessaging.instance.getToken().timeout(
          const Duration(seconds: 6),
        );
      },
      registerToken: (tok) =>
          _registerTokenWithBackend(tok, userId: effectiveUserId),
    );
    if ((backendStatusKnown || backendDeviceCountKnown || backendPushConfigured) &&
        effectiveUserId != null &&
        effectiveUserId.isNotEmpty &&
        snap.status != PushNotificationStatus.temporarilyUnavailable) {
      unawaited(
        _persistSyncMetadata(
          userId: effectiveUserId,
          backendConfigured: snap.backendConfigured,
          pushEnabled: snap.pushEnabled,
          hasPermission: snap.hasPermission,
          activeDevicesCount: snap.backendActiveDevicesCount,
          backendFcmAuthInitialized: snap.backendFcmAuthInitialized,
          backendInitError: snap.backendInitError,
        ),
      );
    }
    return snap;
  }

  /// Checks whether a recent push-registration snapshot is already persisted for
  /// [userId] and still matches local permission + FCM token state, avoiding
  /// redundant startup calls to `/notifications/preferences`, `/push-status`,
  /// and `/notifications/devices`.
  static Future<bool> hasFreshPersistedSync({
    required String? userId,
    Duration syncCooldown = const Duration(hours: 6),
  }) async {
    final cleanUid = userId?.trim();
    if (cleanUid == null || cleanUid.isEmpty) return false;
    final raw = Injection.nonSecretStorage.getStringSync(
      '$_pushSyncMetaKeyPrefix$cleanUid',
    );
    if (raw == null || raw.isEmpty) return false;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['user_id']?.toString() != cleanUid) return false;
      final syncedAtMs = (decoded['synced_at_ms'] as num?)?.toInt();
      if (syncedAtMs == null) return false;
      final ageMs = DateTime.now().millisecondsSinceEpoch - syncedAtMs;
      if (ageMs < 0 || ageMs >= syncCooldown.inMilliseconds) return false;

      await _restorePersistedBindingIfNeeded();
      final clientReady = await initializeClient();
      final savedBackendConfigured =
          decoded['push_configured'] as bool? ?? false;
      final savedPushEnabled = decoded['push_enabled'] as bool? ?? false;
      final savedPermission = decoded['has_permission'] as bool? ?? false;
      final savedActiveCount =
          (decoded['active_devices_count'] as num?)?.toInt() ?? 0;
      final savedToken = decoded['token']?.toString() ?? '';

      if (!clientReady) {
        if (!savedBackendConfigured) {
          statusNotifier.value = PushNotificationSnapshot(
            status: PushNotificationStatus.notConfigured,
            detailMessage:
                'Not configured: Firebase mobile push configuration is not included in this build.',
            clientConfigured: false,
            backendConfigured: false,
            hasPermission: savedPermission,
            pushEnabled: false,
            backendActiveDevicesCount: savedActiveCount,
            backendFcmAuthInitialized:
                decoded['fcm_auth_initialized'] as bool?,
            backendInitError: decoded['init_error']?.toString(),
          );
          return true;
        }
        return false;
      }

      if (!savedBackendConfigured) {
        statusNotifier.value = PushNotificationSnapshot(
          status: PushNotificationStatus.notConfigured,
          detailMessage:
              'Not configured: backend push delivery credentials are not active on this server. In-app alerts remain active.',
          clientConfigured: true,
          backendConfigured: false,
          hasPermission: savedPermission,
          pushEnabled: false,
          backendActiveDevicesCount: savedActiveCount,
          backendFcmAuthInitialized: decoded['fcm_auth_initialized'] as bool?,
          backendInitError: decoded['init_error']?.toString(),
        );
        return true;
      }

      final (granted, _) = await _checkPermissionState();
      if (granted != savedPermission) return false;
      if (!granted) {
        return true;
      }

      if (savedToken.isEmpty ||
          _registeredToken != savedToken ||
          _registeredUserId != cleanUid ||
          savedActiveCount <= 0) {
        return false;
      }

      String? localToken;
      try {
        // ignore: deprecated_member_use
        localToken = await FirebaseMessaging.instance.getToken().timeout(
          const Duration(seconds: 4),
        );
      } catch (_) {
        localToken = savedToken;
      }
      if (localToken == null || localToken.trim() != savedToken) {
        return false;
      }

      statusNotifier.value = savedPushEnabled
          ? PushNotificationSnapshot(
              status: PushNotificationStatus.pushDeliveryActive,
              detailMessage: 'Push delivery active on this device.',
              clientConfigured: true,
              backendConfigured: true,
              hasPermission: true,
              deviceRegistered: true,
              pushEnabled: true,
              fcmTokenObtained: true,
              backendActiveDevicesCount: savedActiveCount,
              backendFcmAuthInitialized:
                  decoded['fcm_auth_initialized'] as bool?,
              backendInitError: decoded['init_error']?.toString(),
            )
          : PushNotificationSnapshot(
              status: PushNotificationStatus.deviceRegistered,
              detailMessage:
                  'Device registered, push alerts paused by your preference.',
              clientConfigured: true,
              backendConfigured: true,
              hasPermission: true,
              deviceRegistered: true,
              pushEnabled: false,
              fcmTokenObtained: true,
              backendActiveDevicesCount: savedActiveCount,
              backendFcmAuthInitialized:
                  decoded['fcm_auth_initialized'] as bool?,
              backendInitError: decoded['init_error']?.toString(),
            );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Deactivates the device token on the backend before local credentials are cleared.
  static Future<void> unregisterOnLogout() async {
    await _restorePersistedBindingIfNeeded();
    var token = _registeredToken;
    final previousUid = _registeredUserId;
    _registeredToken = null;
    _registeredUserId = null;
    _pendingNotificationTap = null;
    try {
      await Injection.tokenStorage.clearRegisteredFcmBinding();
      if (previousUid != null && previousUid.isNotEmpty) {
        await Injection.nonSecretStorage.remove(
          '$_pushSyncMetaKeyPrefix$previousUid',
        );
      }
    } catch (_) {}
    if ((token == null || token.isEmpty) && _clientConfigured) {
      try {
        // ignore: deprecated_member_use
        token = await FirebaseMessaging.instance.getToken().timeout(
          const Duration(seconds: 2),
        );
      } catch (_) {}
    }
    if (token != null && token.isNotEmpty) {
      try {
        await Injection.notificationRepository
            .unregisterPushDevice(token: token)
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
      try {
        if (_clientConfigured) {
          // ignore: deprecated_member_use
          await FirebaseMessaging.instance.deleteToken().timeout(
            const Duration(seconds: 2),
          );
        }
      } catch (_) {}
    }
    statusNotifier.value = PushNotificationSnapshot(
      status: _clientConfigured
          ? PushNotificationStatus.permissionRequired
          : PushNotificationStatus.notConfigured,
      detailMessage: _clientConfigured
          ? 'Signed out cleanly.'
          : PushNotificationSnapshot.initial.detailMessage,
      clientConfigured: _clientConfigured,
      backendConfigured: statusNotifier.value.backendConfigured,
    );
  }

  static Future<void> openSystemNotificationSettings() async {
    try {
      await openAppSettings();
    } catch (_) {}
  }

  /// Clears cached registration binding when switching or expiring accounts so
  /// the next authenticated user always re-registers their device token cleanly.
  static void resetSessionBinding() {
    final previousUid = _registeredUserId;
    _registeredToken = null;
    _registeredUserId = null;
    _registeringTokenFuture = null;
    _registeringTokenValue = null;
    _registeringUserId = null;
    unawaited(Injection.tokenStorage.clearRegisteredFcmBinding());
    if (previousUid != null && previousUid.isNotEmpty) {
      unawaited(
        Injection.nonSecretStorage.remove(
          '$_pushSyncMetaKeyPrefix$previousUid',
        ),
      );
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _testOverride = null;
    _initAttempted = false;
    _clientConfigured = false;
    _registeredToken = null;
    _registeredUserId = null;
    _registeringTokenFuture = null;
    _registeringTokenValue = null;
    _registeringUserId = null;
    _pendingNotificationTap = null;
    _onNotificationTap = null;
    statusNotifier.value = PushNotificationSnapshot.initial;
  }
}
