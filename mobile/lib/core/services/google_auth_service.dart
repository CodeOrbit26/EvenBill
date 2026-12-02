import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

import '../config/app_config.dart';

class GoogleAuthResult {
  final String email;
  final String fullName;
  final String? avatarUrl;
  final String? idToken;
  final String? nonce;

  const GoogleAuthResult({
    required this.email,
    required this.fullName,
    this.avatarUrl,
    this.idToken,
    this.nonce,
  });
}

/// Thrown when native Google Credential Manager fails for non-cancellation
/// configuration or Play Services reasons, allowing browser OAuth fallback.
class GoogleNativeSignInUnavailableException implements Exception {
  final String message;

  const GoogleNativeSignInUnavailableException(this.message);

  @override
  String toString() => message;
}

class GoogleAuthService {
  static const String serverClientId =
      '34497581041-m4kcf9orlm764lq0bh60l46rgjjamo1f.apps.googleusercontent.com';

  static bool _initialized = false;

  static String? get _platformClientId {
    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        AppConfig.googleIosClientId.isNotEmpty) {
      return AppConfig.googleIosClientId;
    }
    return null;
  }

  /// Generates a fresh 256-bit cryptographically secure random URL-safe raw nonce.
  static String generateRawNonce([Random? random]) {
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  /// Computes the SHA-256 hex digest of [rawNonce] to pass to Google Sign-In.
  static String hashNonce(String rawNonce) {
    return sha256.convert(utf8.encode(rawNonce)).toString();
  }

  static bool isCancellationError(Object error) {
    if (error is GoogleSignInException) {
      if (error.code == GoogleSignInExceptionCode.canceled ||
          error.code == GoogleSignInExceptionCode.interrupted) {
        return true;
      }
      final str = '${error.description ?? ''} $error'.toLowerCase();
      return str.contains('cancel') || str.contains('16:');
    }
    final str = error.toString().toLowerCase();
    return str.contains('canceled') ||
        str.contains('cancelled') ||
        str.contains('16:') ||
        str.contains('cancel') ||
        str.contains('activity was cancelled');
  }

  static Future<void> _configureAttemptNonce(String hashedNonce) async {
    final iosClientId = _platformClientId;
    if (!_initialized) {
      await GoogleSignIn.instance.initialize(
        clientId: iosClientId,
        serverClientId: serverClientId,
        nonce: hashedNonce,
      );
      _initialized = true;
      return;
    }

    // google_sign_in ^7.2.0 only accepts `nonce` via initialization parameters
    // and warns against calling GoogleSignIn.initialize() more than once.
    if (!kIsWeb && GoogleSignInPlatform.instance.authenticationEvents == null) {
      await GoogleSignInPlatform.instance.init(
        InitParameters(
          clientId: iosClientId,
          serverClientId: serverClientId,
          nonce: hashedNonce,
        ),
      );
    }
  }

  /// Initiates native Google Sign-In via Google Play Services / Credential Manager
  /// with a fresh per-attempt raw/SHA-256 nonce pair.
  ///
  /// Returns `null` when explicitly cancelled by the user.
  /// Throws [GoogleNativeSignInUnavailableException] when Credential Manager cannot
  /// obtain an ID token cleanly so callers can fall back to Supabase browser OAuth.
  static Future<GoogleAuthResult?> signIn() async {
    final rawNonce = generateRawNonce();
    final hashedNonce = hashNonce(rawNonce);

    try {
      await _configureAttemptNonce(hashedNonce);
      final GoogleSignInAccount account = await GoogleSignIn.instance
          .authenticate(scopeHint: const ['email', 'profile']);

      final GoogleSignInAuthentication auth = account.authentication;
      final idToken = auth.idToken;
      if (idToken == null || idToken.trim().isEmpty) {
        throw const GoogleNativeSignInUnavailableException(
          'Native Google Sign-In returned an empty ID token.',
        );
      }

      return GoogleAuthResult(
        email: account.email,
        fullName: account.displayName ?? account.email.split('@').first,
        avatarUrl: account.photoUrl,
        idToken: idToken,
        nonce: rawNonce,
      );
    } on GoogleNativeSignInUnavailableException {
      rethrow;
    } on GoogleSignInException catch (e) {
      if (isCancellationError(e)) {
        debugPrint('Google Sign-In notice: flow ${e.code.name} by user.');
        return null;
      }
      debugPrint(
        'Google Sign-In native error (${e.code.name}): ${e.description ?? e}',
      );
      throw GoogleNativeSignInUnavailableException(
        e.description?.trim().isNotEmpty == true
            ? e.description!
            : 'Native Google Sign-In unavailable (${e.code.name}).',
      );
    } catch (e) {
      if (isCancellationError(e)) {
        debugPrint(
          'Google Sign-In notice: flow cancelled or dismissed by user.',
        );
        return null;
      }
      debugPrint('Google Sign In Notice: $e');
      throw GoogleNativeSignInUnavailableException(e.toString());
    }
  }

  /// Signs out of Google session
  static Future<void> signOut() async {
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }

  /// Resets initialization flag strictly for test isolation.
  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
  }
}
