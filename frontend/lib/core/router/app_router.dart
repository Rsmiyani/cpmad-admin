import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/presentation/pages/forgot_password_page.dart';
import 'package:bakebridge_admin/features/auth/presentation/pages/login_page.dart';
import 'package:bakebridge_admin/features/auth/presentation/pages/reset_password_page.dart';
import 'package:bakebridge_admin/features/auth/presentation/pages/verify_two_factor_page.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';
import 'package:bakebridge_admin/features/customers/presentation/pages/customers_page.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/pages/dashboard_page.dart';
import 'package:bakebridge_admin/features/inquiries/presentation/pages/inquiries_page.dart';
import 'package:bakebridge_admin/features/orders/presentation/pages/order_detail_page.dart';
import 'package:bakebridge_admin/features/orders/presentation/pages/orders_page.dart';

final appRouterProvider = Provider<GoRouter>((ref) {
  final notifier = AuthRouterNotifier(ref);
  ref.onDispose(notifier.dispose);

  return GoRouter(
    initialLocation: '/login',
    refreshListenable: notifier,
    redirect: (context, state) {
      final authState = ref.read(authControllerProvider);
      final location = state.uri.path;

      final isPublicAuthRoute =
          location == '/login' || location == '/forgot-password';
      final isResetRoute = location == '/reset-password';
      final isVerify2faRoute = location == '/verify-2fa';

      if (authState.status == AuthStatus.initializing) {
        if (isResetRoute || isPublicAuthRoute || location == '/loading') {
          return null;
        }
        final target = Uri.encodeComponent(location);
        return '/loading?next=$target';
      }

      if (authState.status == AuthStatus.passwordRecovery) {
        return isResetRoute ? null : '/reset-password';
      }

      if (authState.status == AuthStatus.twoFactorRequired) {
        return isVerify2faRoute ? null : '/verify-2fa';
      }

      if (authState.status == AuthStatus.unauthenticated) {
        if (isPublicAuthRoute || isResetRoute) return null;
        return '/login';
      }

      if (authState.status == AuthStatus.authenticated) {
        if (location == '/loading') {
          final next = state.uri.queryParameters['next'];
          if (next != null &&
              next.startsWith('/') &&
              next != '/loading' &&
              next != '/verify-2fa') {
            return next;
          }
          return '/dashboard';
        }
        if (isPublicAuthRoute || isVerify2faRoute || location == '/') {
          return '/dashboard';
        }
        return null;
      }

      return '/login';
    },
    routes: [
      GoRoute(
        path: '/loading',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: _SessionBootstrapPage(),
        ),
      ),
      GoRoute(
        path: '/login',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: LoginPage(),
        ),
      ),
      GoRoute(
        path: '/verify-2fa',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: VerifyTwoFactorPage(),
        ),
      ),
      GoRoute(
        path: '/forgot-password',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: ForgotPasswordPage(),
        ),
      ),
      GoRoute(
        path: '/reset-password',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: ResetPasswordPage(),
        ),
      ),
      GoRoute(
        path: '/dashboard',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: DashboardPage(),
        ),
      ),
      GoRoute(
        path: '/orders',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: OrdersPage(),
        ),
      ),
      GoRoute(
        path: '/orders/:orderNumber',
        pageBuilder: (context, state) => NoTransitionPage(
          child: OrderDetailPage(
            orderNumber: state.pathParameters['orderNumber'] ?? '',
          ),
        ),
      ),
      GoRoute(
        path: '/customers',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: CustomersPage(),
        ),
      ),
      GoRoute(
        path: '/inquiries',
        pageBuilder: (context, state) => const NoTransitionPage(
          child: InquiriesPage(),
        ),
      ),
    ],
    errorBuilder: (context, state) {
      final authState = ref.read(authControllerProvider);
      if (authState.status == AuthStatus.authenticated) {
        return const DashboardPage();
      }
      return const LoginPage();
    },
  );
});

class _SessionBootstrapPage extends StatelessWidget {
  const _SessionBootstrapPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BakeBridgeColors.background,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BakeBridgeLogo(height: 84),
            const SizedBox(height: 24),
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.8,
                color: BakeBridgeColors.primary,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Verifying administrator session...',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: BakeBridgeColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
