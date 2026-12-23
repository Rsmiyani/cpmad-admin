// FILE OVERVIEW:
// Creates and configures our HTTP client (`Dio`) that talks to the FastAPI backend.
// Think of it as the smart messenger between the Flutter app and our server:
// before every request, it attaches the admin's login token automatically, and if
// the token expires (401 error), it tries to refresh the token and retry the request once.
// Connects to: `auth_provider.dart` (creates one shared `ApiClient`), `auth_repository.dart`,
// and all feature repositories (orders, customers, inquiries, dashboard).

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:bakebridge_admin/core/config/app_config.dart';

// WHAT: Wrapper around the `Dio` HTTP client with automatic auth headers and token refresh.
// WHY: Without this, every API call would have to manually attach the JWT token and handle expiry.
// INPUTS/STATE:
//   - `_supabase`: Supabase client used to read/refresh the current login session.
//   - `_onSessionInvalidated`: callback fired to log the user out if the session is permanently dead.
//   - `_dio`: the configured Dio HTTP instance.
//   - `_refreshInFlight`: holds an active refresh call so multiple requests don't refresh at the same time.
// HOW: Registers two interceptors (`onRequest` and `onError`) that run automatically on every API call.
class ApiClient {
  // Constructor initializes `_dio` with base URL, timeouts, JSON headers, and interceptors.
  ApiClient({
    required SupabaseClient? supabaseClient,
    VoidCallback? onSessionInvalidated,
    String? baseUrl,
  })  : _supabase = supabaseClient,
        _onSessionInvalidated = onSessionInvalidated {
    _dio = Dio(
      BaseOptions(
        // Use custom baseUrl if given, else `AppConfig.apiBaseUrl`, stripping trailing `/` slashes.
        baseUrl: (baseUrl ?? AppConfig.apiBaseUrl).replaceAll(RegExp(r'/+$'), ''),
        // Give up waiting to connect after 15 seconds.
        connectTimeout: const Duration(seconds: 15),
        // Give up waiting for the server reply after 15 seconds.
        receiveTimeout: const Duration(seconds: 15),
        // Tell the server we send and expect JSON data.
        headers: const {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    // Interceptors act like security checkpoints that inspect every outgoing request and every error.
    _dio.interceptors.add(
      InterceptorsWrapper(
        // Runs BEFORE each request leaves the app.
        onRequest: _handleRequest,
        // Runs whenever a request fails (for example, HTTP 401 Unauthorized).
        onError: _handleError,
      ),
    );
  }

  // Reference to Supabase client (may be null if Supabase isn't configured).
  final SupabaseClient? _supabase;
  // Callback (usually triggers `handleSessionExpired`) when the admin's session is revoked/expired.
  final VoidCallback? _onSessionInvalidated;
  // `late final` means `_dio` is assigned once inside the constructor body and never reassigned.
  late final Dio _dio;
  // Tracks an ongoing token refresh so parallel API calls share one refresh request.
  Future<Session?>? _refreshInFlight;

  // Getter exposing the configured Dio instance to repositories.
  Dio get dio => _dio;

  // WHAT: Refreshes the Supabase login session, sharing one call across simultaneous requests.
  // WHY: Supabase rotates refresh tokens; if two requests refreshed at the same instant,
  //      one could fail and wrongly log the admin out.
  // INPUTS/STATE: `client` (SupabaseClient), reads/updates `_refreshInFlight`.
  // HOW: If a refresh is already running, return that same `Future`; otherwise start one,
  //      clear `_refreshInFlight` in `finally`, and return the newest session.
  /// Ensures concurrent requests share a single Supabase refresh call so
  /// rotated refresh tokens never race and trigger false 401 logouts.
  Future<Session?> _refreshSessionSingleFlight(SupabaseClient client) async {
    // If another request already started refreshing, wait for that exact same promise.
    final existing = _refreshInFlight;
    if (existing != null) {
      return existing;
    }

    // Create and immediately invoke an async function to perform the refresh once.
    final future = () async {
      try {
        // Ask Supabase for a fresh access token.
        final refreshed = await client.auth.refreshSession();
        // Return the new session, or fall back to whatever currentSession Supabase has.
        return refreshed.session ?? client.auth.currentSession;
      } catch (_) {
        // If refresh throws an error, fall back to the existing session (may still be null/expired).
        return client.auth.currentSession;
      } finally {
        // Always clear the lock when done so future refreshes can run normally.
        _refreshInFlight = null;
      }
    }();

    // Save the in-flight Future so concurrent callers reuse it.
    _refreshInFlight = future;
    return future;
  }

  // WHAT: Interceptor that runs BEFORE every HTTP request is sent to FastAPI.
  // WHY: FastAPI protected routes require a valid `Authorization: Bearer <token>` header.
  // INPUTS/STATE: `options` (outgoing request details), `handler` (lets the request continue).
  // HOW: Checks if the token is missing/almost expired, refreshes it if needed, attaches it, then calls `handler.next`.
  Future<void> _handleRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final client = _supabase;
    if (client != null) {
      var session = client.auth.currentSession;
      // Refresh early if the token is already expired or will expire within 30 seconds.
      if (session != null && _shouldRefresh(session)) {
        session = await _refreshSessionSingleFlight(client);
      }
      // Attach the JWT access token as a Bearer header so the backend knows which admin is calling.
      if (session != null) {
        options.headers['Authorization'] = 'Bearer ${session.accessToken}';
      }
    }
    // Tell Dio to proceed and actually send the request.
    handler.next(options);
  }

  // WHAT: Interceptor that runs whenever an HTTP request fails.
  // WHY: If a request fails with HTTP 401 (expired/rejected token), we refresh the token and
  //      silently retry ONCE so the user doesn't see a random error. If it is truly dead, log out.
  // INPUTS/STATE: `err` (DioException details), `handler` (resolves with retry response or passes error along).
  // HOW: Checks for 401 + not yet retried, refreshes token, retries via `_dio.fetch`, and calls
  //      `_onSessionInvalidated` on fatal session errors (except on `/api/v1/auth/` routes).
  Future<void> _handleError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final statusCode = err.response?.statusCode;
    // Flag stored in `extra` prevents infinite retry loops if the server keeps returning 401.
    final alreadyRetried = err.requestOptions.extra['retried'] == true;
    final path = err.requestOptions.path;
    // Auth endpoints (like login/2FA) handle their own 401 errors instead of triggering auto-logout.
    final isAuthEndpoint = path.contains('/api/v1/auth/');

    // First-time 401 error while Supabase is available: attempt token refresh + single retry.
    if (statusCode == 401 && !alreadyRetried && _supabase != null) {
      final originalAuth = err.requestOptions.headers['Authorization']?.toString();
      var currentSession = _supabase.auth.currentSession;

      // If another request already refreshed the token while this one was in flight,
      // retry with the newer token first without triggering another refresh.
      if (currentSession == null ||
          'Bearer ${currentSession.accessToken}' == originalAuth) {
        currentSession = await _refreshSessionSingleFlight(_supabase);
      }

      // If we now have a non-empty access token, replay the original request with it.
      if (currentSession != null && currentSession.accessToken.isNotEmpty) {
        try {
          final retryOptions = err.requestOptions;
          // Mark as retried so a second 401 won't loop forever.
          retryOptions.extra['retried'] = true;
          retryOptions.headers['Authorization'] =
              'Bearer ${currentSession.accessToken}';
          // Re-send the request and wait for the reply.
          final response = await _dio.fetch<dynamic>(retryOptions);
          // Hand the successful retry response back to the caller as if nothing failed.
          handler.resolve(response);
          return;
        } on DioException catch (retryErr) {
          // Retry also failed with a fatal 401 session error on a non-auth route -> log the user out.
          if (retryErr.response?.statusCode == 401 &&
              _isFatalSessionError(retryErr) &&
              !isAuthEndpoint) {
            _onSessionInvalidated?.call();
          }
          // Pass the retry error back to whoever made the API call.
          handler.next(retryErr);
          return;
        } catch (_) {
          // Any unexpected error during retry -> forward the original error.
          handler.next(err);
          return;
        }
      }

      // No usable session after refresh and error is fatal -> notify app to sign out.
      if (_isFatalSessionError(err) && !isAuthEndpoint) {
        _onSessionInvalidated?.call();
      }
    } else if (statusCode == 401 &&
        _isFatalSessionError(err) &&
        !isAuthEndpoint) {
      // Already retried (or no Supabase client) and still a fatal session error -> force sign out.
      _onSessionInvalidated?.call();
    }

    // Forward the error to the calling repository so it can display a friendly message.
    handler.next(err);
  }

  // WHAT: Checks the backend's JSON error code to see if the login session is permanently invalid.
  // WHY: Only certain 401 codes (like revoked/expired tokens) mean "kick the user back to login".
  // INPUTS/STATE: `err` (the DioException response).
  // HOW: Safely drills into `response.data['detail']['code']` and matches known fatal codes.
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

  // WHAT: Decides whether the current Supabase access token should be refreshed proactively.
  // WHY: Refreshing 30 seconds before expiry prevents failed API calls mid-request.
  // INPUTS/STATE: `session` (current Supabase Session).
  // HOW: Returns true if already expired or if `expiresAt` (Unix seconds converted to ms) is <= 30s away.
  bool _shouldRefresh(Session session) {
    if (session.isExpired) return true;
    final expiresAt = session.expiresAt;
    if (expiresAt == null) return false;
    // Supabase gives expiry in seconds since 1970; Dart DateTime expects milliseconds (* 1000).
    final expiry = DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000, isUtc: true);
    return expiry.difference(DateTime.now().toUtc()) <= const Duration(seconds: 30);
  }
}
