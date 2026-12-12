import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

import '../config/app_config.dart';
import '../network/non_secret_storage.dart';

class PendingGroupInvite {
  final String inviteCode;
  final String? inviteToken;
  final String? rawUri;

  const PendingGroupInvite({
    required this.inviteCode,
    this.inviteToken,
    this.rawUri,
  });

  String get normalizedKey =>
      '${inviteCode.toUpperCase()}|${(inviteToken ?? '').trim()}';

  Map<String, dynamic> toJson() => {
        'invite_code': inviteCode,
        if (inviteToken != null && inviteToken!.isNotEmpty)
          'invite_token': inviteToken,
        if (rawUri != null && rawUri!.isNotEmpty) 'raw_uri': rawUri,
      };

  factory PendingGroupInvite.fromJson(Map<String, dynamic> json) {
    return PendingGroupInvite(
      inviteCode: (json['invite_code'] as String? ?? '').trim().toUpperCase(),
      inviteToken: json['invite_token'] as String?,
      rawUri: json['raw_uri'] as String?,
    );
  }
}

/// Manages incoming Android App Links, iOS Universal Links, and custom-scheme
/// group invitation URLs across terminated, background, and foreground states,
/// preserving pending invitations cleanly across login/registration flows.
class DeepLinkService {
  static const String _storageKey = 'evenbill_pending_group_invite_v1';
  static final RegExp _inviteCodePattern = RegExp(r'^[A-Z0-9]{4,16}$');
  static final Set<String> _supportedHttpsHosts = {
    'evenbill-api.onrender.com',
    ...(Uri.tryParse(AppConfig.publicBaseUrl)?.host.trim().isNotEmpty == true
        ? {Uri.parse(AppConfig.publicBaseUrl).host.trim().toLowerCase()}
        : const <String>{}),
  };

  final NonSecretStorage _storage;
  final ValueNotifier<PendingGroupInvite?> pendingInviteNotifier =
      ValueNotifier<PendingGroupInvite?>(null);

  StreamSubscription<Uri>? _linkSub;
  bool _initialized = false;
  String? _lastCapturedKey;
  DateTime? _lastCapturedAt;

  DeepLinkService({required NonSecretStorage storage}) : _storage = storage;

  PendingGroupInvite? get pendingInvite => pendingInviteNotifier.value;

  static bool get _isFlutterTest {
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  /// Parses `https://evenbill-api.onrender.com/join/<code>`,
  /// `com.evenbill.evenbill://join/<code>`, or in-app `/join/<code>`.
  /// Ignores OAuth callback URLs such as `com.evenbill.evenbill://login-callback`.
  static PendingGroupInvite? parseGroupInviteUri(Uri uri) {
    final scheme = uri.scheme.trim().toLowerCase();
    final host = uri.host.trim().toLowerCase();

    if (scheme == 'com.evenbill.evenbill') {
      if (host == 'login-callback') return null;
      if (host == 'join') {
        final segments = uri.pathSegments
            .where((s) => s.trim().isNotEmpty)
            .toList(growable: false);
        if (segments.isEmpty) return null;
        return _buildValidatedInvite(
          rawCode: segments.first,
          uri: uri,
        );
      }
      return null;
    }

    final isSupportedWeb =
        (scheme == 'https' || scheme == 'http') &&
        (_supportedHttpsHosts.contains(host) || host.isEmpty);
    final isRelativeJoinPath = scheme.isEmpty;
    if (!isSupportedWeb && !isRelativeJoinPath) {
      return null;
    }

    final segments = uri.pathSegments
        .where((s) => s.trim().isNotEmpty)
        .toList(growable: false);
    if (segments.length >= 2 && segments[0].toLowerCase() == 'join') {
      return _buildValidatedInvite(rawCode: segments[1], uri: uri);
    }
    return null;
  }

  static PendingGroupInvite? _buildValidatedInvite({
    required String rawCode,
    required Uri uri,
  }) {
    final cleanCode = rawCode.trim().toUpperCase();
    if (!_inviteCodePattern.hasMatch(cleanCode)) {
      return null;
    }
    final token =
        (uri.queryParameters['invite'] ??
                uri.queryParameters['invite_token'] ??
                uri.queryParameters['token'] ??
                '')
            .trim();
    return PendingGroupInvite(
      inviteCode: cleanCode,
      inviteToken: token.isEmpty ? null : token,
      rawUri: uri.toString(),
    );
  }

  Future<void> initialize({AppLinks? appLinksOverride}) async {
    if (_initialized) return;
    _initialized = true;

    await _restorePersistedInvite();

    if (kIsWeb || (_isFlutterTest && appLinksOverride == null)) {
      return;
    }

    final appLinks = appLinksOverride ?? AppLinks();
    try {
      final initialUri = await appLinks.getInitialLink();
      if (initialUri != null) {
        await handleIncomingUri(initialUri);
      }
    } catch (e) {
      debugPrint('[DeepLinkService] Initial link check notice: $e');
    }

    _linkSub = appLinks.uriLinkStream.listen(
      (uri) {
        unawaited(handleIncomingUri(uri));
      },
      onError: (Object err) {
        debugPrint('[DeepLinkService] URI stream notice: $err');
      },
    );
  }

  Future<void> _restorePersistedInvite() async {
    try {
      final raw = await _storage.getString(_storageKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = PendingGroupInvite.fromJson(decoded);
      if (_inviteCodePattern.hasMatch(parsed.inviteCode)) {
        pendingInviteNotifier.value = parsed;
      }
    } catch (_) {}
  }

  Future<bool> handleIncomingUri(Uri uri) async {
    final parsed = parseGroupInviteUri(uri);
    if (parsed == null) return false;

    final now = DateTime.now();
    if (_lastCapturedKey == parsed.normalizedKey &&
        _lastCapturedAt != null &&
        now.difference(_lastCapturedAt!) < const Duration(seconds: 2)) {
      return true;
    }
    _lastCapturedKey = parsed.normalizedKey;
    _lastCapturedAt = now;

    await setPendingInvite(parsed);
    return true;
  }

  Future<void> setPendingInvite(PendingGroupInvite invite) async {
    pendingInviteNotifier.value = invite;
    try {
      await _storage.setString(_storageKey, jsonEncode(invite.toJson()));
    } catch (_) {}
  }

  Future<void> clearPendingInvite() async {
    pendingInviteNotifier.value = null;
    _lastCapturedKey = null;
    _lastCapturedAt = null;
    try {
      await _storage.remove(_storageKey);
    } catch (_) {}
  }

  @visibleForTesting
  Future<void> resetForTesting() async {
    await _linkSub?.cancel();
    _linkSub = null;
    _initialized = false;
    await clearPendingInvite();
  }
}
