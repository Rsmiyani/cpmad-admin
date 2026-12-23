// FILE OVERVIEW:
// The "brain" (state management layer) for authentication using Riverpod.
// It tracks whether the admin is initializing, logged out, waiting for 2FA, resetting a password,
// or fully signed in. It also wires together our core providers (`supabaseClientProvider`,
// `apiClientProvider`, `authRepositoryProvider`, `authControllerProvider`) and notifies GoRouter
// whenever the login status changes.
// Connects to: `app_router.dart`, `admin_portal_shell.dart`, and all auth pages/widgets.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:bakebridge_admin/core/config/app_config.dart';
import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/features/auth/data/auth_repository.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';

// Enum representing every possible stage of the admin login lifecycle.
enum AuthStatus {
  initializing, // Checking if a saved browser session exists
  unauthenticated, // Logged out — show login page
  twoFactorRequired, // Password verified — waiting for 6-digit email OTP
  authenticated, // Fully verified — allowed inside admin portal
  passwordRecovery, // Clicked password-reset link — locked to reset page
}

// WHAT: Immutable snapshot object holding the entire current auth state of the app.
// WHY: Riverpod rebuilds widgets cleanly whenever `AuthController` emits a brand-new `AppAuthState`.
// INPUTS/STATE: `status`, `adminUser`, `pendingChallenge` (2FA), `isBusy` (loading spinner flag),
//               `errorMessage` (red banner), `infoMessage` (green banner).
// HOW: Provides `initializing()` named constructor for startup and `copyWith(...)` for safe partial updates.
class AppAuthState {
  const AppAuthState({
    required this.status,
    this.adminUser,
    this.pendingChallenge,
    this.isBusy = false,
    this.errorMessage,
    this.infoMessage,
  });

  // Named constructor used as the initial startup state before `_init()` finishes checking the session.
  const AppAuthState.initializing()
      : status = AuthStatus.initializing,
        adminUser = null,
        pendingChallenge = null,
        isBusy = false,
        errorMessage = null,
        infoMessage = null;

  final AuthStatus status;
  final AdminUser? adminUser;
  final TwoFactorChallenge? pendingChallenge;
  final bool isBusy;
  final String? errorMessage;
  final String? infoMessage;

  // WHAT: Creates a modified copy of this `AppAuthState` while keeping all untouched fields the same.
  // WHY: Because state objects are immutable (cannot be edited in place), `copyWith` is how we update one or two fields.
  //      Special `clear*` booleans let us intentionally reset nullable fields back to `null` (since passing `null`
  //      normally means "keep the old value").
  AppAuthState copyWith({
    AuthStatus? status,
    AdminUser? adminUser,
    bool clearAdminUser = false,
    TwoFactorChallenge? pendingChallenge,
    bool clearPendingChallenge = false,
    bool? isBusy,
    String? errorMessage,
    bool clearError = false,
    String? infoMessage,
    bool clearInfo = false,
  }) {
    return AppAuthState(
      status: status ?? this.status,
      adminUser: clearAdminUser ? null : (adminUser ?? this.adminUser),
      pendingChallenge: clearPendingChallenge
          ? null
          : (pendingChallenge ?? this.pendingChallenge),
      isBusy: isBusy ?? this.isBusy,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      infoMessage: clearInfo ? null : (infoMessage ?? this.infoMessage),
    );
  }
}

// --- RIVERPOD PROVIDERS (shared dependency graph) ---

// WHAT: Provides the SupabaseClient instance (or `null` if keys are missing/not initialized).
// WHY: Lets repositories and API interceptors share one Supabase connection without global variables.
final Provider<sb.SupabaseClient?> supabaseClientProvider =
    Provider<sb.SupabaseClient?>((ref) {
  if (!AppConfig.isSupabaseConfigured) return null;
  try {
    return sb.Supabase.instance.client;
  } catch (_) {
    return null;
  }
});

// WHAT: Provides the single shared `ApiClient` (Dio HTTP client with auto token refresh).
// WHY: Watches `supabaseClientProvider` and passes a callback to log the admin out on fatal session expiry.
final Provider<ApiClient> apiClientProvider = Provider<ApiClient>((ref) {
  // `ref.watch` rebuilds ApiClient if the Supabase client provider changes.
  final supabase = ref.watch(supabaseClientProvider);
  return ApiClient(
    supabaseClient: supabase,
    onSessionInvalidated: () {
      // `ref.read` calls a one-time method inside a callback (never use `watch` inside callbacks).
      ref.read(authControllerProvider.notifier).handleSessionExpired();
    },
  );
});

// WHAT: Provides the `AuthRepository` implementation backed by Supabase + FastAPI.
// WHY: Keeps `AuthController` decoupled from direct HTTP/Supabase calls (also makes testing easy).
final Provider<AuthRepository> authRepositoryProvider =
    Provider<AuthRepository>((ref) {
  return SupabaseAuthRepository(
    supabaseClient: ref.watch(supabaseClientProvider),
    apiClient: ref.watch(apiClientProvider),
  );
});

// WHAT: Main provider exposing the `AuthController` and its current `AppAuthState`.
// WHY: Widgets `ref.watch(authControllerProvider)` to rebuild on login/logout/errors, and
//      call `ref.read(authControllerProvider.notifier).someMethod()` to trigger actions.
final StateNotifierProvider<AuthController, AppAuthState>
    authControllerProvider =
    StateNotifierProvider<AuthController, AppAuthState>((ref) {
  final repository = ref.watch(authRepositoryProvider);
  return AuthController(repository);
});

// WHAT: Async provider that fetches the dashboard summary only while authenticated.
// WHY: `autoDispose` automatically frees cached data when no screen is watching it.
final AutoDisposeFutureProvider<DashboardSummary> dashboardSummaryProvider =
    FutureProvider.autoDispose<DashboardSummary>((ref) async {
  final authState = ref.watch(authControllerProvider);
  if (authState.status != AuthStatus.authenticated) {
    throw const AuthExceptionMessage('Administrator session required.');
  }
  return ref.read(authRepositoryProvider).fetchDashboardSummary();
});

// WHAT: StateNotifier controller managing every authentication action and state transition.
// WHY: Centralizes login, 2FA verification, resend, password reset, logout, and session-expiry logic.
// INPUTS/STATE: Receives `_repository` (`AuthRepository`) and manages `state` (`AppAuthState`).
// HOW: Starts in `initializing`, automatically runs `_init()` (unless disabled in unit tests via `autoInitialize: false`),
//      and listens to Supabase auth events via `_authSub`.
class AuthController extends StateNotifier<AppAuthState> {
  AuthController(this._repository, {bool autoInitialize = true})
      : super(const AppAuthState.initializing()) {
    if (autoInitialize) {
      _init();
    }
  }

  final AuthRepository _repository;
  // Holds the active listener to Supabase auth events so we can cancel it in `dispose()`.
  StreamSubscription<sb.AuthState>? _authSub;

  // WHAT: Runs automatically on app startup to detect password recovery links or restore an existing session.
  // WHY: Keeps logged-in admins signed in across refreshes and catches expired/unfinished 2FA sessions.
  // HOW (step-by-step):
  //   1. Subscribe to Supabase's `authStateChanges` stream (`passwordRecovery` and `signedOut`).
  //   2. Check the browser URL for reset-password hints (`?code=` or `#type=recovery`).
  //   3. If no session exists (after a brief 300ms wait for recovery URLs), switch to `unauthenticated`.
  //   4. Otherwise call `_repository.restoreAndVerifySession()` and transition to `authenticated`,
  //      `twoFactorRequired`, or `unauthenticated`.
  Future<void> _init() async {
    _authSub = _repository.authStateChanges.listen((event) {
      if (event.event == sb.AuthChangeEvent.passwordRecovery) {
        state = state.copyWith(
          status: AuthStatus.passwordRecovery,
          clearPendingChallenge: true,
          clearError: true,
          clearInfo: true,
          isBusy: false,
        );
      } else if (event.event == sb.AuthChangeEvent.signedOut) {
        if (state.status == AuthStatus.authenticated) {
          state = state.copyWith(
            status: AuthStatus.unauthenticated,
            clearAdminUser: true,
            clearPendingChallenge: true,
            isBusy: false,
          );
        }
      }
    });

    // Check if the browser URL looks like a clicked Supabase password-reset email link.
    final uri = Uri.base;
    final hasRecoveryHint = uri.path.contains('reset-password') &&
        (uri.queryParameters.containsKey('code') ||
            uri.fragment.contains('type=recovery'));

    // If no session is loaded yet, wait briefly for Supabase PKCE recovery handling to finish.
    if (!_repository.hasCurrentSession) {
      if (hasRecoveryHint) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      if (!_repository.hasCurrentSession) {
        state = state.copyWith(
          status: AuthStatus.unauthenticated,
          clearAdminUser: true,
          clearPendingChallenge: true,
          isBusy: false,
        );
        return;
      }
    }

    if (hasRecoveryHint) {
      state = state.copyWith(
        status: AuthStatus.passwordRecovery,
        isBusy: false,
      );
      return;
    }

    try {
      final admin = await _repository.restoreAndVerifySession();
      if (admin != null) {
        state = state.copyWith(
          status: AuthStatus.authenticated,
          adminUser: admin,
          clearPendingChallenge: true,
          clearError: true,
          isBusy: false,
        );
      } else {
        state = state.copyWith(
          status: AuthStatus.unauthenticated,
          clearAdminUser: true,
          clearPendingChallenge: true,
          isBusy: false,
        );
      }
    } on TwoFactorPendingException catch (pending) {
      state = state.copyWith(
        status: AuthStatus.twoFactorRequired,
        pendingChallenge: TwoFactorChallenge(
          challengeId: pending.challengeId,
          email: pending.email,
          expiresInSeconds: 600,
        ),
        clearAdminUser: true,
        clearError: true,
        isBusy: false,
      );
    } on AuthExceptionMessage catch (e) {
      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        clearAdminUser: true,
        clearPendingChallenge: true,
        errorMessage: e.message,
        isBusy: false,
      );
    }
  }

  // WHAT: Starts Step 1 of login using email and password.
  // WHY: Sets `isBusy` so the UI shows a spinner, calls the repository, and moves to `twoFactorRequired` on success.
  // RETURNS: `true` if OTP was sent, `false` if login failed (with `errorMessage` set).
  Future<bool> signIn({
    required String email,
    required String password,
  }) async {
    state = state.copyWith(
      isBusy: true,
      clearError: true,
      clearInfo: true,
    );
    try {
      final challenge = await _repository.signInWithPassword(
        email: email,
        password: password,
      );
      state = state.copyWith(
        status: AuthStatus.twoFactorRequired,
        pendingChallenge: challenge,
        clearAdminUser: true,
        isBusy: false,
        clearError: true,
        infoMessage:
            'A 6-digit verification code has been sent to ${challenge.email}.',
      );
      return true;
    } on AuthExceptionMessage catch (e) {
      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        clearAdminUser: true,
        clearPendingChallenge: true,
        isBusy: false,
        errorMessage: e.message,
      );
      return false;
    }
  }

  // WHAT: Completes Step 2 of login using the 6-digit email OTP code.
  // WHY: Verifies the code against Supabase and FastAPI before setting `status: AuthStatus.authenticated`.
  // RETURNS: `true` on full login success, `false` if code is invalid/expired.
  Future<bool> verifyTwoFactorCode(String code) async {
    final challenge = state.pendingChallenge;
    if (challenge == null) {
      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        errorMessage: 'Verification session expired. Please sign in again.',
      );
      return false;
    }

    state = state.copyWith(isBusy: true, clearError: true, clearInfo: true);
    try {
      final admin = await _repository.verifyTwoFactorCode(
        challengeId: challenge.challengeId,
        email: challenge.email,
        code: code,
      );
      state = state.copyWith(
        status: AuthStatus.authenticated,
        adminUser: admin,
        clearPendingChallenge: true,
        isBusy: false,
        clearError: true,
        clearInfo: true,
      );
      return true;
    } on AuthExceptionMessage catch (e) {
      state = state.copyWith(
        isBusy: false,
        errorMessage: e.message,
      );
      return false;
    }
  }

  // WHAT: Sends a new 6-digit OTP email during an active 2FA challenge.
  // WHY: Helps admins whose first email was delayed or expired.
  Future<bool> resendTwoFactorCode() async {
    final challenge = state.pendingChallenge;
    if (challenge == null) return false;

    state = state.copyWith(isBusy: true, clearError: true, clearInfo: true);
    try {
      await _repository.resendTwoFactorCode(email: challenge.email);
      state = state.copyWith(
        isBusy: false,
        infoMessage:
            'A new 6-digit verification code has been sent to ${challenge.email}.',
      );
      return true;
    } on AuthExceptionMessage catch (e) {
      state = state.copyWith(
        isBusy: false,
        errorMessage: e.message,
      );
      return false;
    }
  }

  // WHAT: Cancels the 2FA screen, signs out of the partial session, and returns to `/login`.
  // WHY: Lets admins switch accounts or start over if they used the wrong email.
  Future<void> cancelTwoFactorLogin() async {
    state = state.copyWith(isBusy: true, clearError: true, clearInfo: true);
    await _repository.signOut();
    state = state.copyWith(
      status: AuthStatus.unauthenticated,
      clearAdminUser: true,
      clearPendingChallenge: true,
      isBusy: false,
    );
  }

  // WHAT: Requests a password-reset email link for the given administrator email.
  // WHY: Shows a neutral success message ("If an administrator account matches...") to avoid leaking valid emails.
  Future<bool> sendPasswordReset(String email) async {
    state = state.copyWith(
      isBusy: true,
      clearError: true,
      clearInfo: true,
    );
    try {
      await _repository.sendPasswordResetEmail(
        email: email,
        redirectTo: AppConfig.resetPasswordRedirectUrl,
      );
      state = state.copyWith(
        isBusy: false,
        infoMessage:
            'If an administrator account matches that email, a password reset link has been sent.',
      );
      return true;
    } on AuthExceptionMessage catch (e) {
      state = state.copyWith(
        isBusy: false,
        errorMessage: e.message,
      );
      return false;
    }
  }

  // WHAT: Saves the new password during recovery mode and returns the user to `/login`.
  // WHY: Ensures the admin logs back in freshly using their new password.
  Future<bool> completePasswordReset(String newPassword) async {
    state = state.copyWith(
      isBusy: true,
      clearError: true,
      clearInfo: true,
    );
    try {
      await _repository.updatePassword(newPassword: newPassword);
      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        clearAdminUser: true,
        clearPendingChallenge: true,
        isBusy: false,
        infoMessage:
            'Your password has been updated. Please sign in with your new password.',
      );
      return true;
    } on AuthExceptionMessage catch (e) {
      state = state.copyWith(
        isBusy: false,
        errorMessage: e.message,
      );
      return false;
    }
  }

  // WHAT: Signs the admin out cleanly and displays a confirmation message on `/login`.
  Future<void> signOut() async {
    state = state.copyWith(isBusy: true, clearError: true);
    await _repository.signOut();
    state = state.copyWith(
      status: AuthStatus.unauthenticated,
      clearAdminUser: true,
      clearPendingChallenge: true,
      isBusy: false,
      infoMessage: 'You have been signed out securely.',
    );
  }

  // WHAT: Called automatically by `ApiClient` when the server rejects the session as expired/revoked.
  // WHY: Immediately clears local state and sends the user back to `/login` with a clear explanation.
  // Note: `unawaited(...)` runs sign-out in the background without blocking this synchronous callback.
  void handleSessionExpired() {
    if (state.status == AuthStatus.unauthenticated) return;
    unawaited(_repository.signOut());
    state = state.copyWith(
      status: AuthStatus.unauthenticated,
      clearAdminUser: true,
      clearPendingChallenge: true,
      isBusy: false,
      errorMessage: 'Your session has expired. Please sign in again.',
    );
  }

  // Clears any red error or green info banners (used when navigating between auth pages).
  void clearMessages() {
    state = state.copyWith(clearError: true, clearInfo: true);
  }

  // Cancels the Supabase auth listener stream when the controller is destroyed to avoid memory leaks.
  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }
}

// WHAT: Small bridge class connecting Riverpod (`authControllerProvider`) to GoRouter (`refreshListenable`).
// WHY: GoRouter listens to `ChangeNotifier` objects; whenever `AuthStatus` changes (e.g. unauthenticated -> twoFactorRequired),
//      `notifyListeners()` tells GoRouter to re-run its `redirect` rules immediately.
class AuthRouterNotifier extends ChangeNotifier {
  AuthRouterNotifier(Ref ref) {
    ref.listen<AppAuthState>(authControllerProvider, (prev, next) {
      if (prev?.status != next.status) {
        notifyListeners();
      }
    });
  }
}
