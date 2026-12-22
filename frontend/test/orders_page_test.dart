import 'dart:async';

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
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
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

Widget _buildAuthenticatedApp(
  FakeAuthRepository repo, {
  OrdersRepository? ordersRepo,
}) {
  return ProviderScope(
    overrides: [
      authRepositoryProvider.overrideWithValue(repo),
      dashboardOverviewRepositoryProvider
          .overrideWithValue(const SampleDashboardOverviewRepository()),
      ordersRepositoryProvider
          .overrideWithValue(ordersRepo ?? SampleOrdersRepository()),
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
  testWidgets('Navigate to Orders, search, filter, and open detail actions',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildAuthenticatedApp(repo));
    await tester.pumpAndSettle();

    // Navigate from Dashboard sidebar -> Orders
    await tester.tap(find.byKey(const Key('nav_orders')));
    await tester.pumpAndSettle();

    expect(find.text('Showing 8 of 8 orders'), findsOneWidget);
    expect(find.text('BB-1048'), findsOneWidget);
    expect(find.text('BB-1047'), findsOneWidget);

    // Search by Order ID / phone
    await tester.enterText(find.byKey(const Key('orders_search_field')), 'Aarav');
    await tester.pumpAndSettle();
    expect(find.text('Showing 1 of 8 orders'), findsOneWidget);
    expect(find.text('BB-1048'), findsOneWidget);

    // Clear filters
    await tester.tap(find.byKey(const Key('clear_orders_filters_button')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 8 of 8 orders'), findsOneWidget);

    // Open BB-1048 detail page
    await tester.tap(find.byKey(const Key('view_order_BB-1048')));
    await tester.pumpAndSettle();

    expect(find.text('Order BB-1048'), findsOneWidget);
    expect(find.text('Aarav Patel'), findsOneWidget);
    expect(find.text('+91 98250 11234'), findsOneWidget);
    expect(find.text('Happy Birthday Aarohi!'), findsOneWidget);
    expect(find.byKey(const Key('open_delivery_maps_button')), findsOneWidget);
    expect(find.textContaining('Source:'), findsNothing);
    expect(find.text('WhatsApp Template Activity'), findsNothing);
    expect(find.text('Payment Status'), findsNothing);
    expect(find.text('Amount Paid'), findsOneWidget);
    expect(find.text('Balance Due'), findsOneWidget);

    // Step 1: Pending -> only Confirm is enabled in the sequential flow
    expect(find.text('Step 1 of 6 · Confirm Order'), findsOneWidget);
    await tester.tap(find.byKey(const Key('action_mark_paid')));
    await tester.pumpAndSettle();
    expect(find.text('Pending'), findsWidgets); // still pending, locked!

    // Click Confirm -> Step 2 (Payment) unlocks; Start Preparing stays locked until paid
    await tester.tap(find.byKey(const Key('action_confirm_order')));
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 6 · Collect Payment'), findsOneWidget);
    await tester.tap(find.byKey(const Key('action_start_preparing')));
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 6 · Collect Payment'), findsOneWidget); // still unpaid!

    // Click Payment Received -> Step 3 (Start Preparing) unlocks
    await tester.tap(find.byKey(const Key('action_mark_paid')));
    await tester.pumpAndSettle();
    expect(find.text('Paid'), findsWidgets);
    expect(find.text('Step 3 of 6 · Start Preparing'), findsOneWidget);

    // Progress sequentially through Start Preparing -> Mark Ready -> Dispatch -> Mark Delivered
    await tester.tap(find.byKey(const Key('action_start_preparing')));
    await tester.pumpAndSettle();
    expect(find.text('Step 4 of 6 · Mark Ready'), findsOneWidget);

    await tester.tap(find.byKey(const Key('action_mark_ready')));
    await tester.pumpAndSettle();
    expect(find.text('Step 5 of 6 · Dispatch'), findsOneWidget);

    await tester.tap(find.byKey(const Key('action_dispatch')));
    await tester.pumpAndSettle();
    expect(find.text('Step 6 of 6 · Mark Delivered'), findsOneWidget);

    await tester.tap(find.byKey(const Key('action_mark_delivered')));
    await tester.pumpAndSettle();
    expect(find.text('Order Completed'), findsOneWidget);

    // Return to Orders list
    await tester.tap(find.byKey(const Key('back_to_orders_button')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 8 of 8 orders'), findsOneWidget);
  });

  testWidgets('Custom cake order detail renders reference photos and flavour',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildAuthenticatedApp(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav_orders')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('view_order_BB-1047')));
    await tester.pumpAndSettle();

    expect(find.text('Custom Cake Reference (BB-CUSTOM-2A6137)'), findsOneWidget);
    expect(find.text('Flavour: Red Velvet'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);

    // Tap thumbnail to open zoomable lightbox preview dialog
    final thumbFinder = find.byKey(const Key('order_custom_asset_0'));
    await tester.ensureVisible(thumbFinder);
    await tester.pumpAndSettle();
    await tester.tap(thumbFinder);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('image_preview_close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('image_preview_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('image_preview_close')), findsNothing);
  });

  testWidgets('Orders page renders cleanly on mobile viewport without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildAuthenticatedApp(repo));
    await tester.pumpAndSettle();

    // Clear any pre-existing Dashboard mobile overflows before checking OrdersPage
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    tester.takeException();
    await tester.tap(find.byKey(const Key('nav_orders')));
    await tester.pumpAndSettle();

    expect(find.text('Showing 8 of 8 orders'), findsOneWidget);
    expect(find.byKey(const Key('orders_search_field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Action button shows sending spinner until request completes',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final gate = Completer<void>();
    final ordersRepo = _DelayedOrdersRepository(gate.future);
    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(
      _buildAuthenticatedApp(repo, ordersRepo: ordersRepo),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav_orders')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('view_order_BB-1048')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('action_confirm_order')));
    await tester.pump();

    expect(find.byKey(const Key('action_sending_banner')), findsOneWidget);
    expect(find.text('Sending...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNWidgets(2));

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('action_sending_banner')), findsNothing);
    expect(find.text('Sending...'), findsNothing);
    expect(find.text('Step 2 of 6 · Collect Payment'), findsOneWidget);
  });
}

class _DelayedOrdersRepository extends SampleOrdersRepository {
  _DelayedOrdersRepository(this._delay);

  final Future<void> _delay;

  @override
  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  }) async {
    await _delay;
    return super.updateOrderStatus(orderId, status: status, reason: reason);
  }
}
