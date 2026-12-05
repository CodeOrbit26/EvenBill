import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

typedef AvatarByteFetcher = Future<Uint8List?> Function(String url);

/// Per-user, per-URL memory and disk cache for profile avatar images.
///
/// Cache keys include both the authenticated user's ID and exact photo URL so
/// images are never shared across accounts and automatically refresh whenever a
/// Google or uploaded avatar URL changes.
class AvatarCacheService {
  static const int _maxMemoryEntries = 32;
  static const int _maxAvatarBytes = 5 * 1024 * 1024;

  static final LinkedHashMap<String, Uint8List> _memoryCache =
      LinkedHashMap<String, Uint8List>();
  static final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};

  static AvatarByteFetcher? _fetcherOverride;
  static Directory? _cacheDirOverride;
  static Dio? _dio;

  static bool get _isFlutterTest {
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  static String _normalizeUserId(String? userId) {
    final clean = userId?.trim() ?? '';
    return clean.isEmpty ? 'anon' : clean;
  }

  static String _memoryKey(String? userId, String url) =>
      '${_normalizeUserId(userId)}|${url.trim()}';

  static String _sha256Hex(String input) =>
      sha256.convert(utf8.encode(input)).toString();

  static String _userDiskPrefix(String? userId) =>
      '${_sha256Hex(_normalizeUserId(userId)).substring(0, 16)}_';

  static String _diskFilename(String? userId, String url) =>
      '${_userDiskPrefix(userId)}${_sha256Hex(url.trim()).substring(0, 24)}.bin';

  static Uint8List? getCachedBytesSync({String? userId, required String url}) {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) return null;
    final key = _memoryKey(userId, cleanUrl);
    final existing = _memoryCache.remove(key);
    if (existing != null) {
      _memoryCache[key] = existing;
    }
    return existing;
  }

  static void _putMemory(String key, Uint8List bytes) {
    _memoryCache.remove(key);
    _memoryCache[key] = bytes;
    while (_memoryCache.length > _maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  static Future<Directory?> _resolveCacheDir() async {
    if (_cacheDirOverride != null) return _cacheDirOverride;
    if (kIsWeb || _isFlutterTest) return null;
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/evenbill_avatar_cache');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_) {
      return null;
    }
  }

  static Dio _httpClient() {
    return _dio ??= Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 12),
        followRedirects: true,
        maxRedirects: 3,
      ),
    );
  }

  static Future<Uint8List?> _downloadBytes(String url) async {
    if (_fetcherOverride != null) {
      return _fetcherOverride!(url);
    }
    if (_isFlutterTest) {
      return null;
    }
    try {
      final res = await _httpClient().get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 300,
        ),
      );
      final contentType =
          res.headers.value(Headers.contentTypeHeader)?.toLowerCase() ?? '';
      if (contentType.isNotEmpty &&
          (contentType.startsWith('text/') ||
              contentType.contains('html') ||
              contentType.contains('json'))) {
        return null;
      }
      final data = res.data;
      if (data == null || data.isEmpty || data.length > _maxAvatarBytes) {
        return null;
      }
      final bytes = Uint8List.fromList(data);
      if (!_looksLikeImageBytes(bytes)) {
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  static bool _looksLikeImageBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    // PNG
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true;
    }
    // JPEG
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }
    // GIF
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) {
      return true;
    }
    // WEBP (RIFF....WEBP)
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // AVIF / HEIC ftyp container
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      return true;
    }
    return false;
  }

  static Future<void> _pruneOldDiskFilesForUser({
    required Directory dir,
    required String? userId,
    required String keepFilename,
  }) async {
    final prefix = _userDiskPrefix(userId);
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (name.startsWith(prefix) && name != keepFilename) {
          await entity.delete().catchError((_) => entity);
        }
      }
    } catch (_) {}
  }

  static Future<Uint8List?> getOrFetch({
    String? userId,
    required String url,
    bool forceRefresh = false,
  }) {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) return Future<Uint8List?>.value(null);
    final lower = cleanUrl.toLowerCase();
    if (!lower.startsWith('https://') && !lower.startsWith('http://')) {
      return Future<Uint8List?>.value(null);
    }

    final key = _memoryKey(userId, cleanUrl);
    if (!forceRefresh) {
      final memHit = getCachedBytesSync(userId: userId, url: cleanUrl);
      if (memHit != null) {
        return Future<Uint8List?>.value(memHit);
      }
    } else {
      _memoryCache.remove(key);
    }

    final inflight = _inFlight[key];
    if (inflight != null && !forceRefresh) {
      return inflight;
    }

    final future = () async {
      try {
        final dir = await _resolveCacheDir();
        final filename = _diskFilename(userId, cleanUrl);
        final diskFile = dir != null ? File('${dir.path}/$filename') : null;

        if (diskFile != null) {
          if (forceRefresh && await diskFile.exists()) {
            await diskFile.delete().catchError((_) => diskFile);
          } else if (await diskFile.exists()) {
            try {
              final bytes = await diskFile.readAsBytes();
              if (bytes.isNotEmpty && bytes.length <= _maxAvatarBytes) {
                _putMemory(key, bytes);
                return bytes;
              }
            } catch (_) {}
          }
        }

        final downloaded = await _downloadBytes(cleanUrl);
        if (downloaded == null ||
            downloaded.isEmpty ||
            downloaded.length > _maxAvatarBytes) {
          return null;
        }

        _putMemory(key, downloaded);
        if (dir != null && diskFile != null) {
          try {
            await diskFile.writeAsBytes(downloaded, flush: true);
            await _pruneOldDiskFilesForUser(
              dir: dir,
              userId: userId,
              keepFilename: filename,
            );
          } catch (_) {}
        }
        return downloaded;
      } finally {
        _inFlight.remove(key);
      }
    }();

    _inFlight[key] = future;
    return future;
  }

  /// Removes cached avatar images for a specific user (and all memory entries
  /// for other URLs belonging to that user) when switching or refreshing.
  static Future<void> clearForUser(String? userId) async {
    final normPrefix = '${_normalizeUserId(userId)}|';
    _memoryCache.removeWhere((k, _) => k.startsWith(normPrefix));
    final dir = await _resolveCacheDir();
    if (dir != null) {
      final diskPrefix = _userDiskPrefix(userId);
      try {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : '';
          if (name.startsWith(diskPrefix)) {
            await entity.delete().catchError((_) => entity);
          }
        }
      } catch (_) {}
    }
  }

  /// Clears all cached avatar bytes on logout or full cache wipe.
  static Future<void> clearAll() async {
    _memoryCache.clear();
    _inFlight.clear();
    final dir = await _resolveCacheDir();
    if (dir != null && await dir.exists()) {
      try {
        await for (final entity in dir.list()) {
          await entity.delete(recursive: true).catchError((_) => entity);
        }
      } catch (_) {}
    }
  }

  @visibleForTesting
  static void setTestingHooks({
    AvatarByteFetcher? fetcher,
    Directory? cacheDir,
  }) {
    _fetcherOverride = fetcher;
    _cacheDirOverride = cacheDir;
  }

  @visibleForTesting
  static void resetForTesting() {
    _fetcherOverride = null;
    _cacheDirOverride = null;
    _memoryCache.clear();
    _inFlight.clear();
  }
}
