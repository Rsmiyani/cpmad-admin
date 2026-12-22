import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:bakebridge_admin/core/config/app_config.dart';
import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/features/auth/data/auth_repository.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';

enum AuthStatus {
  initializing,
  unauthenticated,
  twoFactorRequired,
  authenticated,
  passwordRecovery,
}

class AppAuthState {
  const AppAuthState({
    required this.status,
    this.adminUser,
    this.pendingChallenge,
    this.isBusy = false,
    this.errorMessage,
    this.infoMessage,
  });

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

final Provider<sb.SupabaseClient?> supabaseClientProvider =
    Provider<sb.SupabaseClient?>((ref) {
  if (!AppConfig.isSupabaseConfigured) return null;
  try {
    return sb.Supabase.instance.client;
  } catch (_) {
    return null;
  }
});

final Provider<ApiClient> apiClientProvider = Provider<ApiClient>((ref) {
  final supabase = ref.watch(supabaseClientProvider);
  return ApiClient(
    supabaseClient: supabase,
    onSessionInvalidated: () {
      ref.read(authControllerProvider.notifier).handleSessionExpired();
    },
  );
});

final Provider<AuthRepository> authRepositoryProvider =
    Provider<AuthRepository>((ref) {
  return SupabaseAuthRepository(
    supabaseClient: ref.watch(supabaseClientProvider),
    apiClient: ref.watch(apiClientProvider),
  );
});

final StateNotifierProvider<AuthController, AppAuthState>
    authControllerProvider =
    StateNotifierProvider<AuthController, AppAuthState>((ref) {
  final repository = ref.watch(authRepositoryProvider);
  return AuthController(repository);
});

final AutoDisposeFutureProvider<DashboardSummary> dashboardSummaryProvider =
    FutureProvider.autoDispose<DashboardSummary>((ref) async {
  final authState = ref.watch(authControllerProvider);
  if (authState.status != AuthStatus.authenticated) {
    throw const AuthExceptionMessage('Administrator session required.');
  }
  return ref.read(authRepositoryProvider).fetchDashboardSummary();
});

class AuthController extends StateNotifier<AppAuthState> {
  AuthController(this._repository, {bool autoInitialize = true})
      : super(const AppAuthState.initializing()) {
    if (autoInitialize) {
      _init();
    }
  }

  final AuthRepository _repository;
  StreamSubscription<sb.AuthState>? _authSub;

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

    final uri = Uri.base;
    final hasRecoveryHint = uri.path.contains('reset-password') &&
        (uri.queryParameters.containsKey('code') ||
            uri.fragment.contains('type=recovery'));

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

  void clearMessages() {
    state = state.copyWith(clearError: true, clearInfo: true);
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }
}

class AuthRouterNotifier extends ChangeNotifier {
  AuthRouterNotifier(Ref ref) {
    ref.listen<AppAuthState>(authControllerProvider, (prev, next) {
      if (prev?.status != next.status) {
        notifyListeners();
      }
    });
  }
}
