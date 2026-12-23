// FILE OVERVIEW:
// The "data layer" for authentication: it performs ALL real login, 2FA, session restore,
// password reset, logout, and dashboard summary calls to Supabase Auth and our FastAPI backend.
// Think of it as the translator between `auth_provider.dart` (app logic) and external servers.
// Connects to: `api_client.dart`, `admin_user.dart`, `app_config.dart`, and `auth_provider.dart`.

import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:bakebridge_admin/core/config/app_config.dart';
import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';

// WHAT: Simple custom exception holding a clean error message meant to be shown straight to the user.
// WHY: Keeps UI error banners friendly instead of exposing technical stack traces.
// INPUTS/STATE: `message` (display text), optional `code` (machine-readable tag like `not_configured`).
// HOW: Overrides `toString()` to return `message`.
class AuthExceptionMessage implements Exception {
  const AuthExceptionMessage(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

// WHAT: Special exception thrown during session restore when the admin passed password login
//       but has NOT yet finished the 6-digit 2FA email verification.
// WHY: Tells `auth_provider.dart` to redirect the user to `/verify-2fa` instead of logging them out.
// INPUTS/STATE: `challengeId` (from FastAPI) and `email` (where the 6-digit code was sent).
// HOW: Caught specifically with `on TwoFactorPendingException` inside `AuthController._init()`.
class TwoFactorPendingException implements Exception {
  const TwoFactorPendingException({
    required this.challengeId,
    required this.email,
  });

  final String challengeId;
  final String email;
}

// WHAT: Blueprint (abstract interface) listing every authentication operation the app supports.
// WHY: Allows swapping the real Supabase implementation for a fake/mock repository during automated tests.
// INPUTS/STATE: No state or logic — only method signatures.
// HOW: `SupabaseAuthRepository` implements all of these methods below.
abstract class AuthRepository {
  Stream<sb.AuthState> get authStateChanges;
  bool get hasCurrentSession;

  Future<TwoFactorChallenge> signInWithPassword({
    required String email,
    required String password,
  });

  Future<AdminUser> verifyTwoFactorCode({
    required String challengeId,
    required String email,
    required String code,
  });

  Future<void> resendTwoFactorCode({required String email});

  Future<AdminUser?> restoreAndVerifySession();

  Future<void> sendPasswordResetEmail({
    required String email,
    required String redirectTo,
  });

  Future<void> updatePassword({required String newPassword});

  Future<void> signOut();

  Future<DashboardSummary> fetchDashboardSummary();
}

// WHAT: Real implementation of `AuthRepository` combining Supabase Auth + FastAPI admin checks.
// WHY: We use TWO systems together for strong security:
//      Supabase verifies email/password & sends/checks 6-digit OTPs;
//      FastAPI confirms the user is actually an active Admin and enforces the 2FA challenge lock.
// INPUTS/STATE: `_supabase` (SupabaseClient, may be null if unconfigured), `_apiClient` (Dio wrapper).
// HOW: Every method uses `async`/`await` and `try`/`catch`, converting errors into `AuthExceptionMessage`.
class SupabaseAuthRepository implements AuthRepository {
  SupabaseAuthRepository({
    required sb.SupabaseClient? supabaseClient,
    required ApiClient apiClient,
  })  : _supabase = supabaseClient,
        _apiClient = apiClient;

  final sb.SupabaseClient? _supabase;
  final ApiClient _apiClient;

  // WHAT: Guard getter that returns a guaranteed non-null SupabaseClient.
  // WHY: Throws a clear message if someone runs the app without SUPABASE_URL / SUPABASE_ANON_KEY.
  // INPUTS/STATE: Reads `_supabase` and `AppConfig.isSupabaseConfigured`.
  // HOW: Throws `AuthExceptionMessage` if null/unconfigured, else returns the client.
  sb.SupabaseClient get _client {
    final client = _supabase;
    if (client == null || !AppConfig.isSupabaseConfigured) {
      throw const AuthExceptionMessage(
        'Supabase authentication is not configured yet. Provide SUPABASE_URL and SUPABASE_ANON_KEY.',
        code: 'not_configured',
      );
    }
    return client;
  }

  // Live stream emitting login/logout/passwordRecovery events from Supabase.
  @override
  Stream<sb.AuthState> get authStateChanges =>
      _supabase?.auth.onAuthStateChange ?? const Stream.empty();

  // Returns true if Supabase currently holds an active session in memory/browser storage.
  @override
  bool get hasCurrentSession => _supabase?.auth.currentSession != null;

  // WHAT: Step 1 of our two-factor login flow.
  // WHY: Verifies email/password, checks FastAPI admin authorization, starts a 2FA lock, and sends a 6-digit OTP.
  // INPUTS/STATE: `email` and `password` from the login form.
  // HOW (step-by-step):
  //   1. Sign in with Supabase email + password to get a session.
  //   2. Call FastAPI `POST /api/v1/auth/2fa/start` to verify admin role and create a challenge lock.
  //   3. Tell Supabase to email a 6-digit OTP code (`shouldCreateUser: false` blocks unknown accounts).
  //   4. On ANY failure, sign out locally (`_safeSignOut`) so no half-authenticated session remains.
  @override
  Future<TwoFactorChallenge> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final client = _client;
    // Clean up whitespace and uppercase letters in the email before sending.
    final normalizedEmail = email.trim().toLowerCase();
    try {
      // Check email + password directly with Supabase Auth.
      final response = await client.auth.signInWithPassword(
        email: normalizedEmail,
        password: password,
      );
      if (response.session == null) {
        throw const AuthExceptionMessage(
          'Could not establish an active authentication session.',
        );
      }

      // 1. Validate administrator authorization on FastAPI & open 2FA challenge lock
      final challengeResponse = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/auth/2fa/start',
      );
      final data = challengeResponse.data;
      if (data == null || data['challenge_id'] == null) {
        await _safeSignOut(client);
        throw const AuthExceptionMessage(
          'Unable to initialize two-factor verification on the server.',
        );
      }
      final challenge = TwoFactorChallenge.fromJson(data);

      // 2. Ask Supabase Auth to send the 6-digit email OTP
      await client.auth.signInWithOtp(
        email: challenge.email,
        shouldCreateUser: false,
      );

      return challenge;
    // Re-throw our already-friendly messages without modifying them.
    } on AuthExceptionMessage {
      rethrow;
    // Supabase error (e.g. wrong password, rate limit): sign out and translate message.
    } on sb.AuthException catch (e) {
      await _safeSignOut(client);
      throw AuthExceptionMessage(_mapSupabaseAuthError(e));
    // FastAPI error (e.g. not an admin, server down): sign out and translate message.
    } on DioException catch (e) {
      await _safeSignOut(client);
      throw AuthExceptionMessage(_mapDioError(e));
    // Catch-all safety net for any unexpected crash.
    } catch (_) {
      await _safeSignOut(client);
      throw const AuthExceptionMessage(
        'An unexpected error occurred while signing in. Please try again.',
      );
    }
  }

  // WHAT: Step 2 of two-factor login — checks the 6-digit email OTP and unlocks the admin session.
  // WHY: Both Supabase (OTP validity) AND FastAPI (completing the 2FA challenge) must approve.
  // INPUTS/STATE: `challengeId` (from step 1), `email`, and user-entered 6-digit `code`.
  // HOW:
  //   1. Call `client.auth.verifyOTP` to validate the 6-digit email token.
  //   2. Call FastAPI `POST /api/v1/auth/2fa/complete` with `challenge_id`.
  //   3. Parse and return the verified `AdminUser` profile.
  @override
  Future<AdminUser> verifyTwoFactorCode({
    required String challengeId,
    required String email,
    required String code,
  }) async {
    final client = _client;
    try {
      final otpResponse = await client.auth.verifyOTP(
        email: email.trim().toLowerCase(),
        token: code.trim(),
        type: sb.OtpType.email,
      );
      if (otpResponse.session == null) {
        throw const AuthExceptionMessage(
          'Invalid or expired verification code. Please try again.',
        );
      }

      final completeResponse = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/auth/2fa/complete',
        data: {'challenge_id': challengeId},
      );
      final data = completeResponse.data;
      if (data == null || data['admin'] is! Map<String, dynamic>) {
        throw const AuthExceptionMessage(
          'Invalid verification response from server.',
        );
      }
      return AdminUser.fromJson(data['admin'] as Map<String, dynamic>);
    } on AuthExceptionMessage {
      rethrow;
    } on sb.AuthException catch (e) {
      throw AuthExceptionMessage(_mapSupabaseOtpError(e));
    } on DioException catch (e) {
      throw AuthExceptionMessage(_mapDioError(e));
    } catch (_) {
      throw const AuthExceptionMessage(
        'Could not verify the 6-digit code. Please try again.',
      );
    }
  }

  // WHAT: Asks Supabase to email a fresh 6-digit OTP code.
  // WHY: Used when the admin clicks "Resend Code" after the 60-second cooldown timer.
  // INPUTS/STATE: `email` of the pending 2FA login.
  // HOW: Calls `signInWithOtp` with `shouldCreateUser: false`.
  @override
  Future<void> resendTwoFactorCode({required String email}) async {
    final client = _client;
    try {
      await client.auth.signInWithOtp(
        email: email.trim().toLowerCase(),
        shouldCreateUser: false,
      );
    } on sb.AuthException catch (e) {
      throw AuthExceptionMessage(_mapSupabaseAuthError(e));
    } catch (_) {
      throw const AuthExceptionMessage(
        'Unable to resend verification code right now. Please try again.',
      );
    }
  }

  // WHAT: Checks on app startup/refresh whether the browser's saved session is still valid.
  // WHY: Keeps legitimate admins logged in across page reloads while blocking revoked users or unfinished 2FA.
  // INPUTS/STATE: Reads current session from `_supabase`.
  // HOW: Calls FastAPI `GET /api/v1/auth/me`.
  //      If 403 says `two_factor_required`, throws `TwoFactorPendingException` to resume `/verify-2fa`.
  //      If 401/403 otherwise, signs out cleanly and throws an error message.
  @override
  Future<AdminUser?> restoreAndVerifySession() async {
    final client = _supabase;
    if (client == null || client.auth.currentSession == null) {
      return null;
    }
    try {
      final apiResponse = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/v1/auth/me',
      );
      final data = apiResponse.data;
      if (data == null) {
        await _safeSignOut(client);
        return null;
      }
      return AdminUser.fromJson(data);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final data = e.response?.data;
      // Special case: backend returned 403 saying password login happened but 2FA is still pending.
      if (status == 403 && data is Map<String, dynamic>) {
        final detail = data['detail'];
        if (detail is Map<String, dynamic> &&
            detail['code'] == 'two_factor_required' &&
            detail['challenge_id'] != null &&
            detail['email'] != null) {
          throw TwoFactorPendingException(
            challengeId: detail['challenge_id'].toString(),
            email: detail['email'].toString(),
          );
        }
      }
      if (status == 401 || status == 403) {
        await _safeSignOut(client);
        throw AuthExceptionMessage(_mapDioError(e));
      }
      await _safeSignOut(client);
      return null;
    } catch (_) {
      await _safeSignOut(client);
      return null;
    }
  }

  // WHAT: Requests a password-reset email from Supabase.
  // WHY: Lets locked-out admins securely regain access without developer intervention.
  // INPUTS/STATE: `email` and `redirectTo` (our `/reset-password` URL from `AppConfig`).
  // HOW: Calls Supabase's `resetPasswordForEmail`.
  @override
  Future<void> sendPasswordResetEmail({
    required String email,
    required String redirectTo,
  }) async {
    final client = _client;
    try {
      await client.auth.resetPasswordForEmail(
        email.trim().toLowerCase(),
        redirectTo: redirectTo,
      );
    } on sb.AuthException catch (e) {
      throw AuthExceptionMessage(_mapSupabaseAuthError(e));
    } catch (_) {
      throw const AuthExceptionMessage(
        'Unable to send password reset email right now. Please try again.',
      );
    }
  }

  // WHAT: Saves a new password for the admin during a password-recovery session.
  // WHY: Completes the forgot-password flow and signs out so they re-login cleanly with the new password.
  // INPUTS/STATE: `newPassword` typed by the admin.
  // HOW: Checks that a recovery session exists, calls `updateUser`, then calls `_safeSignOut`.
  @override
  Future<void> updatePassword({required String newPassword}) async {
    final client = _client;
    if (client.auth.currentSession == null) {
      throw const AuthExceptionMessage(
        'Your password reset link has expired or is invalid. Please request a new link.',
        code: 'recovery_session_missing',
      );
    }
    try {
      await client.auth.updateUser(
        sb.UserAttributes(password: newPassword),
      );
      await _safeSignOut(client);
    } on sb.AuthException catch (e) {
      throw AuthExceptionMessage(_mapSupabaseAuthError(e));
    } catch (_) {
      throw const AuthExceptionMessage(
        'Unable to update password. Please request a new reset link and try again.',
      );
    }
  }

  // WHAT: Logs the admin out of BOTH FastAPI and Supabase.
  // WHY: Notifies the backend audit log before clearing the local browser session tokens.
  // INPUTS/STATE: Uses current session if present.
  // HOW: Best-effort POST to `/api/v1/auth/logout`, then always runs `_safeSignOut`.
  @override
  Future<void> signOut() async {
    final client = _supabase;
    if (client == null) return;
    if (client.auth.currentSession != null) {
      try {
        await _apiClient.dio.post<void>('/api/v1/auth/logout');
      } catch (_) {
        // Proceed with Supabase local/remote sign-out even if backend audit fails.
      }
    }
    await _safeSignOut(client);
  }

  // WHAT: Fetches the authenticated admin's dashboard summary data from FastAPI.
  // WHY: Powers the overview summary endpoint connected to the auth layer.
  // INPUTS/STATE: Uses `_apiClient` (which automatically attaches the Bearer token).
  // HOW: Sends `GET /api/v1/dashboard/summary` and parses JSON into `DashboardSummary`.
  @override
  Future<DashboardSummary> fetchDashboardSummary() async {
    try {
      final response = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/v1/dashboard/summary',
      );
      final data = response.data;
      if (data == null) {
        throw const AuthExceptionMessage('Empty dashboard response from server.');
      }
      return DashboardSummary.fromJson(data);
    } on DioException catch (e) {
      throw AuthExceptionMessage(_mapDioError(e));
    }
  }

  // WHAT: Helper that signs out from Supabase while ignoring any errors.
  // WHY: Cleanup code must never crash if the user is already offline or signed out.
  // INPUTS/STATE: `client` (SupabaseClient).
  // HOW: Wraps `client.auth.signOut()` in an empty `try`/`catch`.
  Future<void> _safeSignOut(sb.SupabaseClient client) async {
    try {
      await client.auth.signOut();
    } catch (_) {}
  }

  // Translates technical Supabase login/reset errors into clear, polite English messages.
  String _mapSupabaseAuthError(sb.AuthException e) {
    final lower = e.message.toLowerCase();
    if (lower.contains('invalid login credentials')) {
      return 'Invalid email address or password. Please check your credentials and try again.';
    }
    if (lower.contains('email not confirmed')) {
      return 'This administrator email address has not been confirmed yet.';
    }
    if (lower.contains('too many requests') ||
        lower.contains('rate limit') ||
        lower.contains('security purposes')) {
      return 'Too many verification email requests. Please wait a minute and try again.';
    }
    return e.message;
  }

  // Translates Supabase 6-digit OTP verification errors into clear instructions.
  String _mapSupabaseOtpError(sb.AuthException e) {
    final lower = e.message.toLowerCase();
    if (lower.contains('expired') || lower.contains('invalid') || lower.contains('token')) {
      return 'The 6-digit verification code is invalid or has expired. Please check or resend the code.';
    }
    if (lower.contains('rate limit') || lower.contains('too many')) {
      return 'Too many attempts. Please wait a moment and try again.';
    }
    return e.message;
  }

  // Translates FastAPI / Dio HTTP errors into user-friendly auth error text.
  String _mapDioError(DioException e) {
    final data = e.response?.data;
    if (data is Map<String, dynamic>) {
      final detail = data['detail'];
      if (detail is Map<String, dynamic> && detail['message'] != null) {
        return detail['message'].toString();
      }
      if (detail is String && detail.isNotEmpty) {
        return detail;
      }
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError) {
      return 'Unable to reach the BakeBridge authentication server. Please verify the API is running.';
    }
    return 'Authentication verification failed (${e.response?.statusCode ?? 'network error'}).';
  }
}
