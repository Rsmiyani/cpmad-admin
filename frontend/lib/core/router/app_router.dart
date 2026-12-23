// FILE OVERVIEW:
// Defines all URL routes/pages in the BakeBridge Admin app using `go_router`,
// AND acts as our route guard (security gatekeeper).
// Whenever the user's login status changes (initializing, logged out, waiting for 2FA,
// password recovery, or logged in), the `redirect` function automatically sends them
// to the right screen so nobody can open admin pages without signing in + completing 2FA.
// Connects to: `main.dart`, `auth_provider.dart`, and every top-level page widget.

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

// WHAT: Riverpod provider that builds and owns the single `GoRouter` navigation controller.
// WHY: Connecting GoRouter to `AuthRouterNotifier` lets login/logout/2FA automatically redirect pages.
// INPUTS/STATE: Uses `ref.read(authControllerProvider)` inside `redirect` and `errorBuilder`
//               so it reads the latest auth status on demand without recreating the whole router.
// HOW:
//   1. Creates `AuthRouterNotifier` (listens for AuthStatus changes) and disposes it when done.
//   2. `redirect` enforces security rules for every AuthStatus.
//   3. `routes` maps URL paths (like `/orders/:orderNumber`) to page widgets.
//   4. `errorBuilder` catches unknown URLs and sends logged-in users to Dashboard, others to Login.
final appRouterProvider = Provider<GoRouter>((ref) {
  // Listens to auth status changes and pings GoRouter to re-run `redirect`.
  final notifier = AuthRouterNotifier(ref);
  // Clean up the notifier automatically if this provider is ever destroyed (prevents memory leaks).
  ref.onDispose(notifier.dispose);

  return GoRouter(
    // First URL checked when the app opens.
    initialLocation: '/login',
    // Whenever `notifier` calls `notifyListeners()`, GoRouter re-checks `redirect`.
    refreshListenable: notifier,
    // Security gatekeeper that runs before every navigation.
    // Returns a path string to redirect there, or `null` to allow the requested page.
    redirect: (context, state) {
      // `ref.read` grabs the current auth state right now (we don't use `watch` inside callbacks).
      final authState = ref.read(authControllerProvider);
      final location = state.uri.path;

      // Pages that anyone can view before signing in.
      final isPublicAuthRoute =
          location == '/login' || location == '/forgot-password';
      final isResetRoute = location == '/reset-password';
      final isVerify2faRoute = location == '/verify-2fa';

      // Case 1: App is still checking if an old session is saved in the browser.
      if (authState.status == AuthStatus.initializing) {
        if (isResetRoute || isPublicAuthRoute || location == '/loading') {
          return null;
        }
        // Save the page the user tried to open in `?next=...` so we can return them there after check.
        final target = Uri.encodeComponent(location);
        return '/loading?next=$target';
      }

      // Case 2: User clicked a password-reset link from email — lock them to `/reset-password`.
      if (authState.status == AuthStatus.passwordRecovery) {
        return isResetRoute ? null : '/reset-password';
      }

      // Case 3: Password succeeded, waiting for the 6-digit email OTP — lock them to `/verify-2fa`.
      if (authState.status == AuthStatus.twoFactorRequired) {
        return isVerify2faRoute ? null : '/verify-2fa';
      }

      // Case 4: Not logged in — allow only public auth pages and reset page; redirect everything else to `/login`.
      if (authState.status == AuthStatus.unauthenticated) {
        if (isPublicAuthRoute || isResetRoute) return null;
        return '/login';
      }

      // Case 5: Fully signed in AND 2FA verified.
      if (authState.status == AuthStatus.authenticated) {
        // After bootstrap `/loading` finishes, jump to the originally requested `?next=...` page (or dashboard).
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
        // Logged-in admins shouldn't stay on login, forgot-password, 2FA, or `/` — send to dashboard.
        if (isPublicAuthRoute || isVerify2faRoute || location == '/') {
          return '/dashboard';
        }
        // Allow access to all protected admin pages.
        return null;
      }

      // Default safety fallback.
      return '/login';
    },
    // List of every URL route in the app. `NoTransitionPage` switches instantly (feels snappy on web desktop).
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
      // Dynamic route: `:orderNumber` in the URL (e.g., `/orders/BB-1024`) is passed into `OrderDetailPage`.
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
    // Fallback screen if someone types a broken/non-existent URL.
    errorBuilder: (context, state) {
      final authState = ref.read(authControllerProvider);
      if (authState.status == AuthStatus.authenticated) {
        return const DashboardPage();
      }
      return const LoginPage();
    },
  );
});

// WHAT: Temporary splash/loading page shown while the app checks the saved admin session.
// WHY: Prevents flashing the login screen or a blank white page during startup.
// INPUTS/STATE: Stateless (no changing data).
// HOW: Centers the BakeBridge logo, a spinning circle, and a short status message.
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
            // Spinning orange progress ring indicating background verification.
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
