import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:bakebridge_admin/core/router/app_router.dart';
import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/data/auth_repository.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/login_slider_section.dart';
import 'package:bakebridge_admin/features/customers/data/customers_repository.dart';
import 'package:bakebridge_admin/features/customers/presentation/providers/customers_provider.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/providers/dashboard_overview_provider.dart';
import 'package:bakebridge_admin/features/inquiries/data/inquiries_repository.dart';
import 'package:bakebridge_admin/features/inquiries/presentation/providers/inquiries_provider.dart';
import 'package:bakebridge_admin/features/orders/data/orders_repository.dart';
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';

class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({
    this.initialAdmin,
    this.shouldFailLogin = false,
    this.loginError = 'Invalid email address or password.',
    this.expectedOtp = '123456',
  });

  final AdminUser? initialAdmin;
  bool shouldFailLogin;
  String loginError;
  String expectedOtp;
  bool _hasSession = false;
  bool signOutCalled = false;
  bool resendCalled = false;
  String? lastResetEmail;
  String? lastUpdatedPassword;

  final _controller = StreamController<sb.AuthState>.broadcast();

  @override
  Stream<sb.AuthState> get authStateChanges => _controller.stream;

  @override
  bool get hasCurrentSession => _hasSession || initialAdmin != null;

  @override
  Future<TwoFactorChallenge> signInWithPassword({
    required String email,
    required String password,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (shouldFailLogin) {
      throw AuthExceptionMessage(loginError);
    }
    _hasSession = true;
    return TwoFactorChallenge(
      challengeId: '22222222-2222-2222-2222-222222222222',
      email: email,
      expiresInSeconds: 600,
    );
  }

  @override
  Future<AdminUser> verifyTwoFactorCode({
    required String challengeId,
    required String email,
    required String code,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (code.trim() != expectedOtp) {
      throw const AuthExceptionMessage(
        'The 6-digit verification code is invalid or has expired.',
      );
    }
    return AdminUser(
      id: '11111111-1111-1111-1111-111111111111',
      email: email,
      fullName: 'BakeBridge Owner',
      role: 'super_admin',
      isActive: true,
      lastLoginAt: DateTime(2026, 12, 20, 14, 0),
      createdAt: DateTime(2026, 1, 1),
    );
  }

  @override
  Future<void> resendTwoFactorCode({required String email}) async {
    resendCalled = true;
  }

  @override
  Future<AdminUser?> restoreAndVerifySession() async {
    return initialAdmin;
  }

  @override
  Future<void> sendPasswordResetEmail({
    required String email,
    required String redirectTo,
  }) async {
    lastResetEmail = email;
  }

  @override
  Future<void> updatePassword({required String newPassword}) async {
    lastUpdatedPassword = newPassword;
    _hasSession = false;
  }

  @override
  Future<void> signOut() async {
    signOutCalled = true;
    _hasSession = false;
  }

  @override
  Future<DashboardSummary> fetchDashboardSummary() async {
    final admin = initialAdmin ??
        AdminUser(
          id: '11111111-1111-1111-1111-111111111111',
          email: 'owner@bakebridge.shop',
          fullName: 'BakeBridge Owner',
          role: 'super_admin',
          isActive: true,
          lastLoginAt: DateTime(2026, 12, 20, 14, 0),
          createdAt: DateTime(2026, 1, 1),
        );
    return DashboardSummary(
      admin: admin,
      environment: 'test',
      message: 'Welcome to the BakeBridge Admin Portal.',
      modules: const [
        DashboardModulePlaceholder(
          key: 'orders',
          title: 'Order Management',
          description: 'Review custom cake requests.',
          status: 'coming_soon',
        ),
        DashboardModulePlaceholder(
          key: 'bakers',
          title: 'Baker Directory',
          description: 'Manage artisan bakers.',
          status: 'coming_soon',
        ),
      ],
    );
  }

  void emitRecoveryEvent() {
    _hasSession = true;
    _controller.add(sb.AuthState(sb.AuthChangeEvent.passwordRecovery, null));
  }

  void dispose() {
    _controller.close();
  }
}

Widget _buildTestApp(FakeAuthRepository repo) {
  return ProviderScope(
    overrides: [
      authRepositoryProvider.overrideWithValue(repo),
      dashboardOverviewRepositoryProvider
          .overrideWithValue(const SampleDashboardOverviewRepository()),
      ordersRepositoryProvider.overrideWithValue(SampleOrdersRepository()),
      customersRepositoryProvider
          .overrideWithValue(const SampleCustomersRepository()),
      inquiriesRepositoryProvider
          .overrideWithValue(SampleInquiriesRepository()),
    ],
    child: Consumer(
      builder: (context, ref, _) {
        final router = ref.watch(appRouterProvider);
        return MaterialApp.router(
          theme: BakeBridgeTheme.light(allowRuntimeFontFetching: false),
          routerConfig: router,
        );
      },
    ),
  );
}

void main() {
  testWidgets('Desktop login renders split screen with slider and form without signup',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository();
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    expect(find.byType(LoginSliderSection), findsOneWidget);
    expect(find.text('Every Celebration Begins with Something Sweet.'), findsOneWidget);
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.byKey(const Key('login_email_field')), findsOneWidget);
    expect(find.byKey(const Key('login_password_field')), findsOneWidget);
    expect(find.byKey(const Key('forgot_password_link')), findsOneWidget);
    expect(find.byKey(const Key('sign_in_button')), findsOneWidget);
    expect(find.byKey(const Key('back_to_website_link')), findsOneWidget);

    expect(find.textContaining('Sign Up'), findsNothing);
    expect(find.textContaining('Register'), findsNothing);
    expect(find.textContaining('Google'), findsNothing);
  });

  testWidgets('Mobile layout hides slider and prioritizes login form', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository();
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    expect(find.byType(LoginSliderSection), findsNothing);
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.byKey(const Key('sign_in_button')), findsOneWidget);
  });

  testWidgets('Slider autoplay and manual navigation do not reset login form inputs',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository();
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('login_email_field')),
      'owner@bakebridge.shop',
    );
    await tester.enterText(
      find.byKey(const Key('login_password_field')),
      'SecretPass123!',
    );

    await tester.pump(const Duration(milliseconds: 5600));
    await tester.pumpAndSettle();
    expect(find.text('Crafted with Care. Managed with Ease.'), findsOneWidget);

    await tester.tap(find.byTooltip('Next slide'));
    await tester.pumpAndSettle();
    expect(find.text('From Imagination to Celebration.'), findsOneWidget);
    expect(find.text('Paused'), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text('From Imagination to Celebration.'), findsOneWidget);

    await tester.tap(find.byTooltip('Next slide'));
    await tester.pumpAndSettle();
    expect(find.text('Connecting Bakers with Sweet Moments.'), findsOneWidget);

    expect(find.text('owner@bakebridge.shop'), findsOneWidget);
    expect(find.text('SecretPass123!'), findsOneWidget);

    await tester.pump(const Duration(seconds: 9));
  });

  testWidgets('Password visibility toggle and form validation work', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository();
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('sign_in_button')));
    await tester.pumpAndSettle();
    expect(
      find.text('Please enter your administrator email address.'),
      findsOneWidget,
    );
    expect(find.text('Please enter your password.'), findsOneWidget);

    expect(find.byTooltip('Show password'), findsOneWidget);
    await tester.tap(find.byKey(const Key('toggle_password_visibility')));
    await tester.pump();
    expect(find.byTooltip('Hide password'), findsOneWidget);
  });

  testWidgets('Two-factor login flow enforces 6-digit OTP before dashboard and supports logout',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(
      shouldFailLogin: true,
      loginError: 'Invalid email address or password.',
      expectedOtp: '654321',
    );
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    // 1. Invalid credentials stay on login
    await tester.enterText(
      find.byKey(const Key('login_email_field')),
      'wrong@bakebridge.shop',
    );
    await tester.enterText(
      find.byKey(const Key('login_password_field')),
      'WrongPass123',
    );
    await tester.tap(find.byKey(const Key('sign_in_button')));
    await tester.pumpAndSettle();

    expect(find.text('Invalid email address or password.'), findsOneWidget);
    expect(find.text('Welcome Back'), findsOneWidget);

    // 2. Valid credentials redirect to Two-Factor Verification page
    repo.shouldFailLogin = false;
    await tester.enterText(
      find.byKey(const Key('login_email_field')),
      'owner@bakebridge.shop',
    );
    await tester.tap(find.byKey(const Key('sign_in_button')));
    await tester.pumpAndSettle();

    expect(find.text('Two-Factor Verification'), findsOneWidget);
    expect(find.byKey(const Key('two_factor_code_field')), findsOneWidget);

    // 3. Wrong 6-digit OTP stays on 2FA page with error
    await tester.enterText(
      find.byKey(const Key('two_factor_code_field')),
      '000000',
    );
    await tester.tap(find.byKey(const Key('verify_2fa_button')));
    await tester.pumpAndSettle();
    expect(
      find.text('The 6-digit verification code is invalid or has expired.'),
      findsOneWidget,
    );
    expect(find.text('Two-Factor Verification'), findsOneWidget);

    // 4. Correct 6-digit OTP unlocks /dashboard
    await tester.enterText(
      find.byKey(const Key('two_factor_code_field')),
      '654321',
    );
    await tester.tap(find.byKey(const Key('verify_2fa_button')));
    await tester.pumpAndSettle();

    expect(find.text('Admin Dashboard'), findsOneWidget);
    expect(find.text('Pending Confirmations'), findsWidgets);
    expect(find.text('Orders Over Time'), findsOneWidget);
    expect(find.text('Top Cake Categories'), findsNothing);
    expect(find.text('Revenue This Month'), findsOneWidget);
    expect(find.text('Quick Alerts'), findsOneWidget);
    expect(find.text('Recent Orders'), findsOneWidget);
    expect(find.text('Baker Directory'), findsNothing);

    // Toggle Daily -> Weekly -> Monthly chart filter
    await tester.tap(find.byKey(const Key('range_tab_weekly')));
    await tester.pumpAndSettle();
    expect(find.textContaining('(weekly)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('range_tab_monthly')));
    await tester.pumpAndSettle();
    expect(find.textContaining('(monthly)'), findsOneWidget);

    // 5. Logout returns to login
    await tester.tap(find.byKey(const Key('topbar_logout_button')));
    await tester.pumpAndSettle();

    expect(repo.signOutCalled, isTrue);
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.text('You have been signed out securely.'), findsOneWidget);
  });

  testWidgets('Forgot password and password recovery flow work cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository();
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('forgot_password_link')));
    await tester.pumpAndSettle();

    expect(find.text('Forgot Password'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('forgot_email_field')),
      'owner@bakebridge.shop',
    );
    await tester.tap(find.byKey(const Key('send_reset_link_button')));
    await tester.pumpAndSettle();

    expect(repo.lastResetEmail, 'owner@bakebridge.shop');
    expect(
      find.textContaining('a password reset link has been sent'),
      findsOneWidget,
    );

    repo.emitRecoveryEvent();
    await tester.pumpAndSettle();

    expect(find.text('Set New Password'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('reset_new_password_field')),
      'NewStrongPass123!',
    );
    await tester.enterText(
      find.byKey(const Key('reset_confirm_password_field')),
      'NewStrongPass123!',
    );
    await tester.tap(find.byKey(const Key('update_password_button')));
    await tester.pumpAndSettle();

    expect(repo.lastUpdatedPassword, 'NewStrongPass123!');
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(
      find.textContaining('Your password has been updated'),
      findsOneWidget,
    );
  });

  testWidgets('Sidebar omits WhatsApp Logs/Settings and toggles collapse cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(
      initialAdmin: AdminUser(
        id: '11111111-1111-1111-1111-111111111111',
        email: 'owner@bakebridge.shop',
        fullName: 'BakeBridge Owner',
        role: 'super_admin',
        isActive: true,
        lastLoginAt: DateTime(2026, 12, 22, 14, 0),
        createdAt: DateTime(2026, 1, 1),
      ),
    );
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildTestApp(repo));
    await tester.pumpAndSettle();

    expect(find.text('WhatsApp Logs'), findsNothing);
    expect(find.text('Settings'), findsNothing);
    expect(find.text('ADMIN PORTAL'), findsOneWidget);

    await tester.tap(find.byKey(const Key('sidebar_toggle_button')));
    await tester.pumpAndSettle();
    expect(find.text('ADMIN PORTAL'), findsNothing);
    expect(find.byTooltip('Expand sidebar'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('sidebar_toggle_button')));
    await tester.pumpAndSettle();
    expect(find.text('ADMIN PORTAL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
