import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:bakebridge_admin/core/config/app_config.dart';

class ApiClient {
  ApiClient({
    required SupabaseClient? supabaseClient,
    VoidCallback? onSessionInvalidated,
    String? baseUrl,
  })  : _supabase = supabaseClient,
        _onSessionInvalidated = onSessionInvalidated {
    _dio = Dio(
      BaseOptions(
        baseUrl: (baseUrl ?? AppConfig.apiBaseUrl).replaceAll(RegExp(r'/+$'), ''),
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: const {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: _handleRequest,
        onError: _handleError,
      ),
    );
  }

  final SupabaseClient? _supabase;
  final VoidCallback? _onSessionInvalidated;
  late final Dio _dio;
  Future<Session?>? _refreshInFlight;

  Dio get dio => _dio;

  /// Ensures concurrent requests share a single Supabase refresh call so
  /// rotated refresh tokens never race and trigger false 401 logouts.
  Future<Session?> _refreshSessionSingleFlight(SupabaseClient client) async {
    final existing = _refreshInFlight;
    if (existing != null) {
      return existing;
    }

    final future = () async {
      try {
        final refreshed = await client.auth.refreshSession();
        return refreshed.session ?? client.auth.currentSession;
      } catch (_) {
        return client.auth.currentSession;
      } finally {
        _refreshInFlight = null;
      }
    }();

    _refreshInFlight = future;
    return future;
  }

  Future<void> _handleRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final client = _supabase;
    if (client != null) {
      var session = client.auth.currentSession;
      if (session != null && _shouldRefresh(session)) {
        session = await _refreshSessionSingleFlight(client);
      }
      if (session != null) {
        options.headers['Authorization'] = 'Bearer ${session.accessToken}';
      }
    }
    handler.next(options);
  }

  Future<void> _handleError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final statusCode = err.response?.statusCode;
    final alreadyRetried = err.requestOptions.extra['retried'] == true;
    final path = err.requestOptions.path;
    final isAuthEndpoint = path.contains('/api/v1/auth/');

    if (statusCode == 401 && !alreadyRetried && _supabase != null) {
      final originalAuth = err.requestOptions.headers['Authorization']?.toString();
      var currentSession = _supabase.auth.currentSession;

      // If another request already refreshed the token while this one was in flight,
      // retry with the newer token first without triggering another refresh.
      if (currentSession == null ||
          'Bearer ${currentSession.accessToken}' == originalAuth) {
        currentSession = await _refreshSessionSingleFlight(_supabase);
      }

      if (currentSession != null && currentSession.accessToken.isNotEmpty) {
        try {
          final retryOptions = err.requestOptions;
          retryOptions.extra['retried'] = true;
          retryOptions.headers['Authorization'] =
              'Bearer ${currentSession.accessToken}';
          final response = await _dio.fetch<dynamic>(retryOptions);
          handler.resolve(response);
          return;
        } on DioException catch (retryErr) {
          if (retryErr.response?.statusCode == 401 &&
              _isFatalSessionError(retryErr) &&
              !isAuthEndpoint) {
            _onSessionInvalidated?.call();
          }
          handler.next(retryErr);
          return;
        } catch (_) {
          handler.next(err);
          return;
        }
      }

      if (_isFatalSessionError(err) && !isAuthEndpoint) {
        _onSessionInvalidated?.call();
      }
    } else if (statusCode == 401 &&
        _isFatalSessionError(err) &&
        !isAuthEndpoint) {
      _onSessionInvalidated?.call();
    }

    handler.next(err);
  }

  bool _isFatalSessionError(DioException err) {
    final data = err.response?.data;
    if (data is Map<String, dynamic>) {
      final detail = data['detail'];
      if (detail is Map<String, dynamic>) {
        final code = detail['code']?.toString();
        return code == 'token_expired' ||
            code == 'invalid_token' ||
            code == 'invalid_session' ||
            code == 'session_revoked' ||
            code == 'not_authenticated';
      }
    }
    return false;
  }

  bool _shouldRefresh(Session session) {
    if (session.isExpired) return true;
    final expiresAt = session.expiresAt;
    if (expiresAt == null) return false;
    final expiry = DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000, isUtc: true);
    return expiry.difference(DateTime.now().toUtc()) <= const Duration(seconds: 30);
  }
}
