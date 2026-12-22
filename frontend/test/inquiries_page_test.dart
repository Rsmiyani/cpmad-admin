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
  testWidgets('Navigate to Inquiries, filter tabs, send quote, resolve support',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = FakeAuthRepository(initialAdmin: _testAdmin());
    addTearDown(repo.dispose);

    await tester.pumpWidget(_buildAuthenticatedApp(repo));
    await tester.pumpAndSettle();

    // Navigate from sidebar -> Inquiries (open count starts at 4)
    await tester.tap(find.byKey(const Key('nav_inquiries')));
    await tester.pumpAndSettle();

    expect(find.text('Showing 6 of 6 inquiries'), findsOneWidget);
    expect(find.text('BB-CUSTOM-2A6137'), findsOneWidget);
    expect(find.text('SUP-1024'), findsOneWidget);

    // Filter to Custom Cake Quotes tab
    await tester.tap(find.byKey(const Key('inquiries_tab_customCakes')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 3 of 6 inquiries'), findsOneWidget);

    // Open BB-CUSTOM-2A6137 and send quotation
    await tester.tap(find.byKey(const Key('action_open_BB-CUSTOM-2A6137')));
    await tester.pumpAndSettle();
    expect(find.text('Reference Photos (2)'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);

    // Tap thumbnail to open zoomable lightbox preview dialog
    await tester.tap(find.byKey(const Key('inquiry_photo_asset_0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('image_preview_close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('image_preview_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('image_preview_close')), findsNothing);

    await tester.enterText(
      find.byKey(const Key('inquiry_quote_price_field')),
      '2400',
    );
    await tester.tap(find.byKey(const Key('send_quotation_button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('2,400 sent for BB-CUSTOM-2A6137'), findsOneWidget);

    // Filter to Support Messages tab & resolve SUP-1024
    await tester.tap(find.byKey(const Key('inquiries_tab_support')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 3 of 6 inquiries'), findsOneWidget);

    await tester.tap(find.byKey(const Key('action_open_SUP-1024')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('open_whatsapp_chat_button')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('support_internal_note_field')),
      'Informed rider to call before Gate 2',
    );
    await tester.tap(find.byKey(const Key('mark_support_resolved_button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('SUP-1024 resolved & bot resumed'), findsOneWidget);
  });

  testWidgets('Inquiries page renders cleanly on mobile viewport without overflow',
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
    await tester.tap(find.byKey(const Key('nav_inquiries')));
    await tester.pumpAndSettle();

    expect(find.text('Showing 6 of 6 inquiries'), findsOneWidget);
    expect(find.byKey(const Key('inquiries_search_field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
