import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/api_constants.dart';
import '../services/startup_perf.dart';
import '../services/supabase_service.dart';
import 'token_storage.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  final dynamic details;
  final bool isConnectionError;
  final bool isTimeout;
  final bool isCancelled;
  final bool isAuthError;
  final bool isForbidden;

  ApiException(
    this.message, {
    this.statusCode,
    this.details,
    this.isConnectionError = false,
    this.isTimeout = false,
    this.isCancelled = false,
    this.isAuthError = false,
    this.isForbidden = false,
  });

  bool get isNotFound => statusCode == 404;
  bool get isServerError => statusCode != null && statusCode! >= 500;
  bool get isRetryable =>
      !isCancelled &&
      !isAuthError &&
      (isConnectionError ||
          isTimeout ||
          statusCode == 408 ||
          statusCode == 429 ||
          statusCode == 502 ||
          statusCode == 503 ||
          statusCode == 504);

  @override
  String toString() => message;
}

class ApiClient {
  final Dio dio;
  final TokenStorage tokenStorage;
  final ValueNotifier<bool> backendReachableNotifier = ValueNotifier<bool>(
    false,
  );
  final List<Completer<bool>> _reachabilityWaiters = <Completer<bool>>[];
  Completer<String?>? _refreshCompleter;
  Future<void>? _warmUpFuture;
  DateTime? lastBackendReachableAt;
  void Function(String reason)? onSessionExpired;

  static bool get isTestEnvironment => _isFlutterTest;

  bool get isBackendReachable => backendReachableNotifier.value;

  static bool get _isFlutterTest {
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  ApiClient({
    Dio? customDio,
    TokenStorage? customTokenStorage,
    this.onSessionExpired,
  }) : tokenStorage = customTokenStorage ?? TokenStorage(),
       dio =
           customDio ??
           Dio(
             BaseOptions(
               baseUrl: ApiConstants.baseUrl,
               connectTimeout: const Duration(seconds: 10),
               sendTimeout: const Duration(seconds: 15),
               receiveTimeout: const Duration(seconds: 30),
               headers: {
                 'Content-Type': 'application/json',
                 'Accept': 'application/json',
               },
             ),
           ) {
    _setupInterceptors();
  }

  void markBackendReachable({String path = ''}) {
    lastBackendReachableAt = DateTime.now();
    if (!backendReachableNotifier.value) {
      backendReachableNotifier.value = true;
    }
    if (_reachabilityWaiters.isNotEmpty) {
      final waiters = List<Completer<bool>>.from(_reachabilityWaiters);
      _reachabilityWaiters.clear();
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete(true);
        }
      }
    }
    StartupPerf.markBackendReachable(path);
  }

  void markBackendUnreachable() {
    if (backendReachableNotifier.value) {
      backendReachableNotifier.value = false;
    }
  }

  /// Waits cleanly up to [timeout] for the backend to respond on another active
  /// primary startup call so low-priority requests do not contend on cold wake.
  Future<bool> waitForBackendReachable({
    Duration timeout = const Duration(seconds: 6),
  }) {
    if (isBackendReachable || _isFlutterTest) {
      return Future<bool>.value(true);
    }
    final completer = Completer<bool>();
    _reachabilityWaiters.add(completer);
    Timer? timer;
    timer = Timer(timeout, () {
      _reachabilityWaiters.remove(completer);
      if (!completer.isCompleted) {
        completer.complete(isBackendReachable);
      }
    });
    return completer.future.whenComplete(() {
      timer?.cancel();
    });
  }

  static bool _isJwtExpiredLocally(String? token) {
    if (token == null || token.trim().isEmpty) return false;
    final parts = token.split('.');
    if (parts.length != 3) return false;
    try {
      final normalized = base64Url.normalize(parts[1]);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is Map && decoded['exp'] is num) {
        final expMs = (decoded['exp'] as num).toInt() * 1000;
        return DateTime.now().millisecondsSinceEpoch >= (expMs - 30000);
      }
    } catch (_) {}
    return false;
  }

  /// Sends a single-flight unauthenticated lightweight health probe on cold wake
  /// when needed so sleeping Render instances boot cleanly.
  Future<void> warmUpBackend() {
    if (_isFlutterTest || isBackendReachable) return Future<void>.value();
    final existing = _warmUpFuture;
    if (existing != null) return existing;
    StartupPerf.startSpan('backend_health');
    int? healthStatus;
    String? healthErr;
    final future = dio
        .get(
          '/health/live',
          options: Options(
            connectTimeout: const Duration(seconds: 10),
            sendTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 75),
          ),
        )
        .then<void>(
          (res) {
            healthStatus = res.statusCode;
          },
          onError: (Object err) {
            if (err is DioException) {
              healthStatus = err.response?.statusCode;
              healthErr = err.type.name;
            } else {
              healthErr = err.runtimeType.toString();
            }
          },
        )
        .whenComplete(() {
          StartupPerf.endSpan(
            'backend_health',
            detail:
                'status=${healthStatus ?? 'err'}${healthErr != null ? ' err=$healthErr' : ''}',
          );
          if (identical(_warmUpFuture, null) == false) {
            _warmUpFuture = null;
          }
        });
    _warmUpFuture = future;
    return future;
  }

  Future<String?> _refreshTokenSingleFlight({
    bool clearSessionOnRejection = true,
  }) async {
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final hadAccess = await tokenStorage.hasAccessToken();
    final storedRefresh = await tokenStorage.getRefreshToken();
    final client = SupabaseService.client;
    final hasSupabaseSession = client?.auth.currentSession != null;

    if (!hasSupabaseSession &&
        (storedRefresh == null || storedRefresh.isEmpty)) {
      if (clearSessionOnRejection && hadAccess) {
        await tokenStorage.clearAll();
        onSessionExpired?.call(
          'Your session has expired. Please sign in again.',
        );
      }
      return null;
    }

    final completer = Completer<String?>();
    _refreshCompleter = completer;
    try {
      String? newAccess;
      bool isNetworkFailure = false;

      // 1. Prioritize Supabase session refresh when Supabase session is active
      if (hasSupabaseSession) {
        try {
          final refreshRes = await client!.auth.refreshSession();
          final session = refreshRes.session;
          if (session != null) {
            newAccess = session.accessToken;
            await tokenStorage.saveTokens(
              accessToken: newAccess,
              refreshToken: session.refreshToken ?? '',
            );
          }
        } on AuthRetryableFetchException catch (e) {
          isNetworkFailure = true;
          debugPrint('[ApiClient] Supabase refresh network error: $e');
        } on SocketException catch (e) {
          isNetworkFailure = true;
          debugPrint('[ApiClient] Supabase refresh socket error: $e');
        } on TimeoutException catch (e) {
          isNetworkFailure = true;
          debugPrint('[ApiClient] Supabase refresh timeout: $e');
        } catch (e) {
          debugPrint('[ApiClient] Supabase refresh exception: $e');
        }
      }

      // 2. Fall back to backend refresh for legacy JWT sessions or uninitialized Supabase tests
      final shouldTryBackendRefresh =
          (newAccess == null || newAccess.isEmpty) &&
          !isNetworkFailure &&
          storedRefresh != null &&
          storedRefresh.isNotEmpty &&
          (client == null || storedRefresh.split('.').length == 3);

      if (shouldTryBackendRefresh) {
        try {
          final refreshDio = Dio(
            BaseOptions(
              baseUrl: ApiConstants.baseUrl,
              connectTimeout: const Duration(seconds: 30),
              sendTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(seconds: 65),
            ),
          );
          refreshDio.httpClientAdapter = dio.httpClientAdapter;
          final res = await refreshDio.post(
            ApiConstants.refresh,
            data: {'refresh_token': storedRefresh},
          );

          if (res.statusCode == 200 && res.data != null) {
            final data =
                res.data is Map<String, dynamic> && res.data.containsKey('data')
                ? res.data['data']
                : res.data;
            newAccess = data['access_token'] as String;
            final newRefresh = data['refresh_token'] as String;
            await tokenStorage.saveTokens(
              accessToken: newAccess,
              refreshToken: newRefresh,
            );
          }
        } on DioException catch (e) {
          if (e.type == DioExceptionType.connectionTimeout ||
              e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.sendTimeout ||
              e.type == DioExceptionType.connectionError) {
            isNetworkFailure = true;
          }
        }
      }

      if (newAccess != null && newAccess.isNotEmpty) {
        completer.complete(newAccess);
        return newAccess;
      }

      completer.complete(null);
      if (!isNetworkFailure && clearSessionOnRejection && hadAccess) {
        await tokenStorage.clearAll();
        onSessionExpired?.call(
          'Your session has expired. Please sign in again.',
        );
      }
      return null;
    } catch (e) {
      completer.complete(null);
      final caughtNetworkFailure =
          e is SocketException ||
          e is TimeoutException ||
          e is AuthRetryableFetchException ||
          (e is DioException &&
              (e.type == DioExceptionType.connectionError ||
                  e.type == DioExceptionType.connectionTimeout ||
                  e.type == DioExceptionType.receiveTimeout ||
                  e.type == DioExceptionType.sendTimeout));
      if (!caughtNetworkFailure && clearSessionOnRejection && hadAccess) {
        await tokenStorage.clearAll();
        onSessionExpired?.call(
          'Your session has expired. Please sign in again.',
        );
      }
      return null;
    } finally {
      _refreshCompleter = null;
    }
  }

  void _setupInterceptors() {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          options.extra['_perfStartUs'] = DateTime.now().microsecondsSinceEpoch;
          StartupPerf.markFirstBackendRequest(options.path);
          StartupPerf.recordStartupApiCall(options.path);
          final isPublicAuth =
              options.path.contains('/auth/login') ||
              options.path.contains('/auth/register') ||
              options.path.contains('/auth/refresh') ||
              options.path.contains('/auth/oauth') ||
              options.path.contains('/health');

          if (!isPublicAuth) {
            final pendingSbInit = SupabaseService.pendingInitialization;
            if (SupabaseService.client == null && pendingSbInit != null) {
              await pendingSbInit.timeout(
                const Duration(milliseconds: 800),
                onTimeout: () => false,
              );
            }
            String? token = await tokenStorage.getAccessToken();
            final session = SupabaseService.client?.auth.currentSession;
            final sessionExpired = session?.isExpired ?? false;
            final localTokenExpired =
                session == null && _isJwtExpiredLocally(token);
            if (session != null &&
                !sessionExpired &&
                session.accessToken.isNotEmpty) {
              token = session.accessToken;
            } else if (sessionExpired || localTokenExpired) {
              final refreshed = await _refreshTokenSingleFlight(
                clearSessionOnRejection: false,
              );
              if (refreshed != null && refreshed.isNotEmpty) {
                token = refreshed;
              }
            }
            if (token != null && token.isNotEmpty) {
              options.headers['Authorization'] = 'Bearer $token';
            }
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          markBackendReachable(path: response.requestOptions.path);
          final startUs = response.requestOptions.extra['_perfStartUs'];
          if (startUs is int) {
            final durMs =
                ((DateTime.now().microsecondsSinceEpoch - startUs) / 1000)
                    .round();
            StartupPerf.recordApiCallCompleted(
              method: response.requestOptions.method,
              path: response.requestOptions.path,
              durationMs: durMs,
              statusCode: response.statusCode,
            );
          }
          return handler.next(response);
        },
        onError: (DioException error, handler) async {
          if (error.response?.statusCode != null) {
            markBackendReachable(path: error.requestOptions.path);
          } else if (error.type == DioExceptionType.connectionError ||
              error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.sendTimeout) {
            markBackendUnreachable();
          }
          final startUs = error.requestOptions.extra['_perfStartUs'];
          if (startUs is int) {
            final durMs =
                ((DateTime.now().microsecondsSinceEpoch - startUs) / 1000)
                    .round();
            StartupPerf.recordApiCallCompleted(
              method: error.requestOptions.method,
              path: error.requestOptions.path,
              durationMs: durMs,
              statusCode: error.response?.statusCode,
            );
          }
          final isAuthEndpoint =
              error.requestOptions.path.contains('/auth/login') ||
              error.requestOptions.path.contains('/auth/register') ||
              error.requestOptions.path.contains('/auth/refresh') ||
              error.requestOptions.path.contains('/auth/oauth') ||
              error.requestOptions.path.contains('/auth/logout');
          final alreadyRetried =
              error.requestOptions.extra['_authRetried'] == true;

          // Automatic token refresh on 401 for protected endpoints (at most once per request)
          if (error.response?.statusCode == 401 &&
              !isAuthEndpoint &&
              !alreadyRetried) {
            try {
              final newAccess = await _refreshTokenSingleFlight(
                clearSessionOnRejection: true,
              );
              if (newAccess != null && newAccess.isNotEmpty) {
                final retryOptions = error.requestOptions;
                retryOptions.extra['_authRetried'] = true;
                retryOptions.headers['Authorization'] = 'Bearer $newAccess';
                final retryRes = await dio.fetch(retryOptions);
                return handler.resolve(retryRes);
              }
            } catch (_) {}
          }

          // Account suspension (403 ACCOUNT_SUSPENDED): invalidate local session immediately
          if (error.response?.statusCode == 403 && !isAuthEndpoint) {
            final resData = error.response?.data;
            if (resData is Map) {
              final detail = resData['detail'];
              final code = detail is Map
                  ? detail['code']?.toString()
                  : resData['code']?.toString();
              if (code == 'ACCOUNT_SUSPENDED') {
                final msg =
                    (detail is Map ? detail['message']?.toString() : null) ??
                    'Your account has been suspended by an administrator.';
                await tokenStorage.clearAll();
                onSessionExpired?.call(msg);
              }
            }
          }
          return handler.next(error);
        },
      ),
    );
  }

  ApiException _handleError(dynamic error) {
    if (error is ApiException) return error;

    if (error is TimeoutException) {
      return ApiException(
        'Request timed out while waiting for EvenBill server.',
        isConnectionError: true,
        isTimeout: true,
      );
    }

    if (error is DioException) {
      if (error.type == DioExceptionType.cancel) {
        return ApiException('Request cancelled.', isCancelled: true);
      }
      final res = error.response;
      final statusCode = res?.statusCode;
      final isTimeoutError =
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout;
      final isConnection =
          isTimeoutError || error.type == DioExceptionType.connectionError;

      if (isTimeoutError) {
        return ApiException(
          'Request timed out while contacting EvenBill server. Please try again.',
          statusCode: statusCode,
          isConnectionError: true,
          isTimeout: true,
        );
      }

      if (isConnection) {
        return ApiException(
          'Unable to connect to EvenBill server. Please verify backend is running.',
          statusCode: statusCode,
          isConnectionError: true,
        );
      }

      if (res != null && res.data is Map) {
        final data = Map<String, dynamic>.from(res.data as Map);
        String? message;
        if (data.containsKey('detail') && data['detail'] != null) {
          final rawDetail = data['detail'];
          if (rawDetail is Map) {
            message =
                (rawDetail['message'] ??
                        rawDetail['detail'] ??
                        rawDetail['error'])
                    ?.toString() ??
                rawDetail.toString();
          } else {
            message = rawDetail.toString();
          }
        } else if (data.containsKey('error') && data['error'] != null) {
          final rawError = data['error'];
          if (rawError is Map) {
            message =
                (rawError['message'] ?? rawError['detail'])?.toString() ??
                rawError.toString();
          } else {
            message = rawError.toString();
          }
        }

        if (message != null && message.trim().isNotEmpty) {
          return ApiException(
            message,
            statusCode: statusCode,
            details: data,
            isAuthError: statusCode == 401,
            isForbidden: statusCode == 403,
          );
        }
      }

      if (statusCode == 401) {
        return ApiException(
          'Authentication required or session expired.',
          statusCode: 401,
          isAuthError: true,
        );
      }

      if (statusCode == 403) {
        return ApiException(
          'Access forbidden. Pro subscription or permissions required.',
          statusCode: 403,
          isForbidden: true,
        );
      }

      if (statusCode == 404) {
        return ApiException(
          'Requested endpoint or resource was not found (HTTP 404).',
          statusCode: 404,
        );
      }

      if (statusCode != null && statusCode >= 500) {
        return ApiException(
          'EvenBill server encountered an error (HTTP $statusCode). Please try again shortly.',
          statusCode: statusCode,
        );
      }

      return ApiException(
        error.message ?? 'A network error occurred. Please try again.',
        statusCode: statusCode,
      );
    }
    return ApiException(error.toString());
  }

  Future<dynamic> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
  }) async {
    try {
      final res = await dio.get(
        path,
        queryParameters: queryParameters,
        cancelToken: cancelToken,
        options: receiveTimeout != null
            ? Options(receiveTimeout: receiveTimeout)
            : null,
      );
      return _extractData(res);
    } catch (e) {
      throw _handleError(e);
    }
  }

  Future<String> getRawText(
    String path, {
    Map<String, dynamic>? queryParameters,
    String accept = 'text/plain, application/json',
  }) async {
    try {
      final res = await dio.get<String>(
        path,
        queryParameters: queryParameters,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Accept': accept},
        ),
      );
      return res.data ?? '';
    } catch (e) {
      throw _handleError(e);
    }
  }

  Future<dynamic> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? headers,
  }) async {
    try {
      final res = await dio.post(
        path,
        data: data,
        queryParameters: queryParameters,
        options: headers != null ? Options(headers: headers) : null,
      );
      return _extractData(res);
    } catch (e) {
      throw _handleError(e);
    }
  }

  Future<dynamic> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? headers,
  }) async {
    try {
      final res = await dio.put(
        path,
        data: data,
        queryParameters: queryParameters,
        options: headers != null ? Options(headers: headers) : null,
      );
      return _extractData(res);
    } catch (e) {
      throw _handleError(e);
    }
  }

  Future<dynamic> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
  }) async {
    try {
      final res = await dio.delete(
        path,
        data: data,
        queryParameters: queryParameters,
      );
      return _extractData(res);
    } catch (e) {
      throw _handleError(e);
    }
  }

  Future<dynamic> postMultipart(
    String path, {
    required FormData formData,
    Map<String, dynamic>? queryParameters,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    try {
      final res = await dio.post(
        path,
        data: formData,
        queryParameters: queryParameters,
        options: Options(contentType: 'multipart/form-data'),
        onSendProgress: onSendProgress,
      );
      return _extractData(res);
    } catch (e) {
      throw _handleError(e);
    }
  }

  dynamic _extractData(Response response) {
    final body = response.data;
    if (body is Map<String, dynamic> && body.containsKey('data')) {
      return body['data'];
    }
    return body;
  }
}
