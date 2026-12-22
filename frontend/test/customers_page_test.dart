import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bakebridge_admin/core/router/app_router.dart';
import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/customers/data/customers_repository.dart';
import 'package:bakebridge_admin/features/customers/presentation/providers/customers_provider.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/providers/dashboard_overview_provider.dart';
import 'package:bakebridge_admin/features/inquiries/data/inquiries_repository.dart';
import 'package:bakebridge_admin/features/inquiries/presentation/providers/inquiries_provider.dart';
import 'package:bakebridge_admin/features/orders/data/orders_repository.dart';
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';

import 'widget_test.dart' show FakeAuthRepository;

AdminUser _testAdmin() => AdminUser(
      id: '11111111-1111-1111-1111-111111111111',
      email: 'owner@bakebridge.shop',
      fullName: 'BakeBridge Owner',
      role: 'super_admin',
      isActive: true,
      lastLoginAt: DateTime(2026, 12, 22, 14, 0),
      createdAt: DateTime(2026, 1, 1),
    );

Widget _buildAuthenticatedApp(FakeAuthRepository repo) {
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
  testWidgets('Navigate to Customers, search, inspect history and open order',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildAuthenticatedApp(repo));
    await tester.pumpAndSettle();

    // Navigate from sidebar -> Customers
    await tester.tap(find.byKey(const Key('nav_customers')));
    await tester.pumpAndSettle();

    expect(find.text('Showing 8 of 8 customers'), findsOneWidget);
    expect(find.text('Aarav Patel'), findsOneWidget);
    expect(find.text('Priya Sharma'), findsOneWidget);

    // Search by phone number
    await tester.enterText(
      find.byKey(const Key('customers_search_field')),
      '98250',
    );
    await tester.pumpAndSettle();
    expect(find.text('Showing 1 of 8 customers'), findsOneWidget);
    expect(find.text('Aarav Patel'), findsOneWidget);

    // Clear search
    await tester.tap(find.byKey(const Key('clear_customers_search')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 8 of 8 customers'), findsOneWidget);

    // Open customer detail sheet for Aarav Patel
    await tester.tap(find.byKey(const Key('customer_row_+919825011234')));
    await tester.pumpAndSettle();

    expect(find.text('Saved Delivery Locations'), findsOneWidget);
    expect(find.text('Navrangpura Home, Ahmedabad'), findsOneWidget);
    expect(find.text('Open Map'), findsOneWidget);
    expect(find.byKey(const Key('sheet_open_order_BB-1048')), findsOneWidget);

    // Jump straight into Order Detail view
    await tester.tap(find.byKey(const Key('sheet_open_order_BB-1048')));
    await tester.pumpAndSettle();
    expect(find.text('Order BB-1048'), findsOneWidget);
  });

  testWidgets('Customers page renders cleanly on mobile viewport without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildAuthenticatedApp(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    tester.takeException(); // clear pre-existing Dashboard mobile overflows
    await tester.tap(find.byKey(const Key('nav_customers')));
    await tester.pumpAndSettle();

    expect(find.text('Showing 8 of 8 customers'), findsOneWidget);
    expect(find.byKey(const Key('customers_search_field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
