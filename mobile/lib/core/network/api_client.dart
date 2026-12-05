import 'dart:async';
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
  final bool isAuthError;
  final bool isForbidden;

  ApiException(
    this.message, {
    this.statusCode,
    this.details,
    this.isConnectionError = false,
    this.isTimeout = false,
    this.isAuthError = false,
    this.isForbidden = false,
  });

  bool get isNotFound => statusCode == 404;
  bool get isServerError => statusCode != null && statusCode! >= 500;

  @override
  String toString() => message;
}

class ApiClient {
  final Dio dio;
  final TokenStorage tokenStorage;
  Completer<String?>? _refreshCompleter;
  Future<void>? _warmUpFuture;
  void Function(String reason)? onSessionExpired;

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
               connectTimeout: const Duration(seconds: 30),
               sendTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(seconds: 65),
               headers: {
                 'Content-Type': 'application/json',
                 'Accept': 'application/json',
               },
             ),
           ) {
    _setupInterceptors();
  }

  /// Sends a single-flight unauthenticated lightweight health probe on app cold start
  /// so sleeping Render instances start booting before authenticated Overview sync fires.
  Future<void> warmUpBackend() {
    if (_isFlutterTest) return Future<void>.value();
    final existing = _warmUpFuture;
    if (existing != null) return existing;
    final future = dio
        .get(
          '/health/live',
          options: Options(
            sendTimeout: const Duration(seconds: 65),
            receiveTimeout: const Duration(seconds: 65),
          ),
        )
        .then<void>((_) {}, onError: (_) {})
        .whenComplete(() {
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
    } catch (_) {
      completer.complete(null);
      if (clearSessionOnRejection && hadAccess) {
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
          StartupPerf.recordStartupApiCall(options.path);
          final isPublicAuth =
              options.path.contains('/auth/login') ||
              options.path.contains('/auth/register') ||
              options.path.contains('/auth/refresh') ||
              options.path.contains('/auth/oauth') ||
              options.path.contains('/health');

          if (!isPublicAuth) {
            String? token = await tokenStorage.getAccessToken();
            final session = SupabaseService.client?.auth.currentSession;
            if (session != null) {
              if (!session.isExpired && session.accessToken.isNotEmpty) {
                token = session.accessToken;
              } else if (session.isExpired) {
                final refreshed = await _refreshTokenSingleFlight(
                  clearSessionOnRejection: false,
                );
                if (refreshed != null && refreshed.isNotEmpty) {
                  token = refreshed;
                }
              }
            }
            if (token != null && token.isNotEmpty) {
              options.headers['Authorization'] = 'Bearer $token';
            }
          }
          return handler.next(options);
        },
        onError: (DioException error, handler) async {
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
                (rawDetail['message'] ?? rawDetail['detail'] ?? rawDetail['error'])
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
  }) async {
    try {
      final res = await dio.get(path, queryParameters: queryParameters);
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
