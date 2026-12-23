// ============================================================================
// FILE OVERVIEW: dashboard_page.dart
// What this file does: The main Admin Dashboard screen that greets the bakery
// admin and arranges the KPI cards, Orders Over Time chart, Quick Alerts +
// 2-Day Schedule card, and Pending Confirmations list.
// How it fits into BakeBridge: This is the landing page after login. It uses
// Riverpod (`ConsumerWidget`) to watch the logged-in admin and live dashboard
// data, and automatically handles loading, error, refresh, and responsive
// desktop vs mobile layouts.
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/providers/dashboard_overview_provider.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/widgets/alerts_and_schedule_card.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/widgets/orders_over_time_chart_card.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/widgets/overview_kpi_grid.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/widgets/pending_confirmations_card.dart';

// ----------------------------------------------------------------------------
// WHAT: Main Dashboard screen widget powered by Riverpod (`ConsumerWidget`).
// WHY:  Displays the bakery's at-a-glance health right after the admin signs in.
//       `ConsumerWidget` gives `build` an extra `ref` parameter so it can
//       listen to Riverpod providers.
// INPUTS/STATE: Watches authControllerProvider (logged-in admin name),
//               dashboardTimeRangeProvider (Daily/Weekly/Monthly tab), and
//               dashboardOverviewProvider (server API data + loading/error state).
// HOW:
//   1. Watches the 3 Riverpod providers so the screen auto-updates on changes.
//   2. Wraps the page inside AdminPortalShell (sidebar, top header, mobile drawer).
//   3. Uses `overviewAsync.when(...)` to show a spinner, an error+Retry button,
//      or the full dashboard layout once data arrives.
// ----------------------------------------------------------------------------
class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  // --------------------------------------------------------------------------
  // WHAT: Constructs the visual layout of the Admin Dashboard screen.
  // WHY:  Re-runs automatically whenever auth state, selected time range, or
  //       fetched dashboard data changes.
  // INPUTS/STATE: `context` (theme/navigation) and `ref` (Riverpod handle).
  // HOW:  Handles loading/error/data states, places a thin progress bar during
  //       refreshes, and uses LayoutBuilder to switch between side-by-side
  //       desktop layout (>= 900px) and stacked mobile layout (< 900px).
  // --------------------------------------------------------------------------
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // `ref.watch` subscribes to these providers and rebuilds the UI on change.
    final authState = ref.watch(authControllerProvider);
    final selectedRange = ref.watch(dashboardTimeRangeProvider);
    final overviewAsync = ref.watch(dashboardOverviewProvider);
    // Currently signed-in admin profile (may be null before login completes).
    final admin = authState.adminUser;
    final textTheme = Theme.of(context).textTheme;

    // Shared portal frame that provides the left sidebar, header, and mobile menu.
    return AdminPortalShell(
      activeSection: AdminNavSection.dashboard,
      pageTitle: 'Admin Dashboard',
      // Shows the admin's real name, falling back to 'Administrator' if missing.
      pageSubtitle:
          'Welcome, ${admin?.fullName ?? 'Administrator'} · Single Bakery Overview',
      mobileTitle: 'Admin Portal',
      // Top-right header action button(s).
      headerActions: [
        IconButton(
          key: const Key('dashboard_refresh_button'),
          tooltip: 'Refresh dashboard',
          // Disable the button while already loading; otherwise call invalidate()
          // which tells Riverpod to throw away cached data and re-fetch from API.
          onPressed: overviewAsync.isLoading
              ? null
              : () => ref.invalidate(dashboardOverviewProvider),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      // `.when(...)` cleanly handles the 3 possible states of a FutureProvider:
      // loading (waiting), error (failed), and data (succeeded).
      body: overviewAsync.when(
        // Keep showing old data instead of flashing a big spinner during refresh/tab switch.
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        // State 1: First-time load — show a centered spinning circle.
        loading: () => const Center(
          child: CircularProgressIndicator(color: BakeBridgeColors.primary),
        ),
        // State 2: Network/API failure — show error message and a Retry button.
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  err.toString(),
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: BakeBridgeColors.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                // Tapping Retry invalidates the provider so it fetches again.
                OutlinedButton.icon(
                  onPressed: () => ref.invalidate(dashboardOverviewProvider),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        // State 3: Success — render the full dashboard using `data`.
        data: (data) => Column(
          children: [
            // Show a subtle thin orange bar across the top while re-fetching in background.
            if (overviewAsync.isRefreshing || overviewAsync.isReloading)
              const LinearProgressIndicator(
                minHeight: 2.5,
                color: BakeBridgeColors.primary,
                backgroundColor: BakeBridgeColors.primarySoft,
              ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Center(
                  // Limit max width to 1240px so ultra-wide monitors stay readable.
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1240),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 1. KPI Summary Cards
                        OverviewKpiGrid(data: data),
                        const SizedBox(height: 20),

                        // 2. Orders Over Time + Quick Alerts & 2-Day Schedule
                        // LayoutBuilder measures the exact available screen width
                        // so we can adapt between desktop and mobile layouts.
                        LayoutBuilder(
                          builder: (context, rowConstraints) {
                            // True on wide desktop/tablet screens (900px or wider).
                            final wide = rowConstraints.maxWidth >= 900;
                            final ordersChart = OrdersOverTimeChartCard(
                              points: data.ordersSeries,
                              selectedRange: selectedRange,
                              // `ref.read` (not watch!) inside callbacks updates the
                              // state provider once when the user clicks a range tab.
                              onRangeChanged: (range) {
                                ref
                                    .read(dashboardTimeRangeProvider.notifier)
                                    .state = range;
                              },
                            );
                            final alertsCard = AlertsAndScheduleCard(
                              alerts: data.quickAlerts,
                              schedule: data.upcomingSchedule,
                            );

                            // Desktop layout: chart (65%) and alerts (35%) side by side.
                            if (wide) {
                              // IntrinsicHeight makes both cards match the taller card's height.
                              return IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(flex: 65, child: ordersChart),
                                    const SizedBox(width: 20),
                                    Expanded(flex: 35, child: alertsCard),
                                  ],
                                ),
                              );
                            }
                            // Mobile/narrow layout: stack the chart above the alerts card.
                            return Column(
                              children: [
                                ordersChart,
                                const SizedBox(height: 20),
                                alertsCard,
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 20),

                        // 3. Pending Confirmations (full width)
                        PendingConfirmationsCard(
                          orders: data.pendingOrders,
                          totalPendingCount: data.pendingConfirmationsCount,
                          // Shows a small toast/snackbar notification for fallback taps.
                          onActionTap: (msg) => showAdminNotice(context, msg),
                          // GoRouter navigation to the Orders list page.
                          onViewAll: () => context.go('/orders'),
                          // GoRouter navigation straight to a specific order's detail page.
                          onOpenOrder: (orderId) =>
                              context.go('/orders/$orderId'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
