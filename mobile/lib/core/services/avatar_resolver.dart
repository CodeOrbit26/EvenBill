import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../constants/api_constants.dart';
import '../models/user_model.dart';
import '../services/supabase_service.dart';

/// Resolves profile image candidate URLs in strict precedence order:
/// 1. Google account profile photo when available
/// 2. Existing uploaded EvenBill profile photo
/// 3. Supabase Auth user avatar URL
/// 4. Empty list -> initials avatar fallback in [UserAvatar]
class AvatarResolver {
  /// Validates a user-entered custom profile photo URL.
  /// Returns `null` if valid (or empty), or a concise error message if invalid.
  static String? validateCustomImageUrl(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return null;
    if (RegExp(r'\s').hasMatch(trimmed)) {
      return 'Profile image URL cannot contain spaces.';
    }
    final uri = Uri.tryParse(trimmed);
    final host = uri?.host.trim().toLowerCase() ?? '';
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        !uri.hasAuthority ||
        host.isEmpty ||
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        !host.contains('.')) {
      return 'Enter a valid secure https:// image URL.';
    }
    return null;
  }

  static String? _cleanUrl(String? raw) {
    final resolved = ApiConstants.resolveMediaUrl(raw);
    if (resolved == null) return null;
    final lower = resolved.toLowerCase();
    if (lower == 'null' || lower == 'none' || lower == 'undefined') {
      return null;
    }
    if (!lower.startsWith('https://') && !lower.startsWith('http://')) {
      return null;
    }
    final uri = Uri.tryParse(resolved);
    if (uri == null || !uri.hasAuthority) return null;
    return resolved;
  }

  static String? _extractAvatarField(
    Map<String, dynamic>? map, {
    List<String> keys = const <String>[
      'picture',
      'avatar_url',
      'photo_url',
      'photoUrl',
      'image_url',
      'profile_image_url',
      'image',
    ],
  }) {
    if (map == null || map.isEmpty) return null;
    for (final key in keys) {
      final candidate = _cleanUrl(map[key]?.toString());
      if (candidate != null) return candidate;
    }
    return null;
  }

  static bool looksLikeGooglePhotoUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('googleusercontent.com') ||
        lower.contains('ggpht.com') ||
        lower.contains('google.com');
  }

  static String? extractGoogleAvatarFromSupabase(sb.User? sbUser) {
    if (sbUser == null) return null;
    final identities = sbUser.identities;
    if (identities != null) {
      for (final identity in identities) {
        if (identity.provider.toLowerCase() == 'google') {
          final valid = _extractAvatarField(identity.identityData);
          if (valid != null) return valid;
        }
      }
    }
    final provider = sbUser.appMetadata['provider']?.toString().toLowerCase();
    final providers =
        (sbUser.appMetadata['providers'] as List?)
            ?.map((e) => e.toString().toLowerCase())
            .toList() ??
        const <String>[];
    final meta = sbUser.userMetadata;
    if (meta != null) {
      final candidate = _extractAvatarField(meta);
      if (candidate != null &&
          (provider == 'google' ||
              providers.contains('google') ||
              looksLikeGooglePhotoUrl(candidate))) {
        return candidate;
      }
    }
    return null;
  }

  static String? extractSupabaseMetadataAvatar(sb.User? sbUser) {
    final meta = sbUser?.userMetadata;
    return _extractAvatarField(
      meta,
      keys: const <String>[
        'avatar_url',
        'picture',
        'photo_url',
        'photoUrl',
        'image_url',
        'profile_image_url',
        'image',
      ],
    );
  }

  static List<String> resolveCandidates(
    UserModel? user, {
    sb.User? supabaseUser,
  }) {
    final sbClientUser =
        supabaseUser ?? SupabaseService.client?.auth.currentUser;
    final matchingSbUser =
        (sbClientUser != null &&
            (user == null ||
                user.id.isEmpty ||
                sbClientUser.id == user.id ||
                (user.email.trim().isNotEmpty &&
                    sbClientUser.email?.trim().toLowerCase() ==
                        user.email.trim().toLowerCase())))
        ? sbClientUser
        : null;

    final seen = <String>{};
    final result = <String>[];

    void addCandidate(String? raw) {
      final valid = _cleanUrl(raw);
      if (valid != null && seen.add(valid)) {
        result.add(valid);
      }
    }

    // Priority 1: Google account profile photo
    addCandidate(extractGoogleAvatarFromSupabase(matchingSbUser));
    addCandidate(user?.googleAvatarUrl);
    final rawAvatar = user?.avatarUrl;
    if (rawAvatar != null && looksLikeGooglePhotoUrl(rawAvatar)) {
      addCandidate(rawAvatar);
    }

    // Priority 2: Existing uploaded EvenBill profile photo
    addCandidate(user?.uploadedAvatarUrl);

    // Priority 3: Supabase Auth user avatar URL / general profile avatar URL
    addCandidate(extractSupabaseMetadataAvatar(matchingSbUser));
    addCandidate(user?.avatarUrl);

    return result;
  }

  static String? resolvePrimaryUrl(UserModel? user, {sb.User? supabaseUser}) {
    final candidates = resolveCandidates(user, supabaseUser: supabaseUser);
    return candidates.isNotEmpty ? candidates.first : null;
  }
}
