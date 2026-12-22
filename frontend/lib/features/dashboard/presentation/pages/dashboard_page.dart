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
import 'package:bakebridge_admin/features/dashboard/presentation/widgets/recent_orders_card.dart';
import 'package:bakebridge_admin/features/dashboard/presentation/widgets/top_categories_chart_card.dart';

class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authControllerProvider);
    final selectedRange = ref.watch(dashboardTimeRangeProvider);
    final overviewAsync = ref.watch(dashboardOverviewProvider);
    final admin = authState.adminUser;
    final textTheme = Theme.of(context).textTheme;

    return AdminPortalShell(
      activeSection: AdminNavSection.dashboard,
      pageTitle: 'Admin Dashboard',
      pageSubtitle:
          'Welcome, ${admin?.fullName ?? 'Administrator'} · Single Bakery Overview',
      mobileTitle: 'Admin Portal',
      headerBadgeText: overviewAsync.valueOrNull?.isSampleData == true
          ? 'Preview Data'
          : 'Live Data',
      headerActions: [
        IconButton(
          key: const Key('dashboard_refresh_button'),
          tooltip: 'Refresh dashboard',
          onPressed: overviewAsync.isLoading
              ? null
              : () => ref.invalidate(dashboardOverviewProvider),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      body: overviewAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: BakeBridgeColors.primary),
        ),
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
                OutlinedButton.icon(
                  onPressed: () => ref.invalidate(dashboardOverviewProvider),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (data) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1240),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. KPI Summary Cards
                  OverviewKpiGrid(data: data),
                  const SizedBox(height: 20),

                  // 2. Charts Row (Orders Over Time + Top Cake Categories)
                  LayoutBuilder(
                    builder: (context, rowConstraints) {
                      final wide = rowConstraints.maxWidth >= 900;
                      final ordersChart = OrdersOverTimeChartCard(
                        points: data.ordersSeries,
                        selectedRange: selectedRange,
                        onRangeChanged: (range) {
                          ref.read(dashboardTimeRangeProvider.notifier).state =
                              range;
                        },
                      );
                      final categoriesChart = TopCategoriesChartCard(
                        categories: data.topCategories,
                      );

                      if (wide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 65, child: ordersChart),
                            const SizedBox(width: 20),
                            Expanded(flex: 35, child: categoriesChart),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          ordersChart,
                          const SizedBox(height: 20),
                          categoriesChart,
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 20),

                  // 3. Pending Confirmations + Quick Alerts & 2-Day Schedule
                  LayoutBuilder(
                    builder: (context, rowConstraints) {
                      final wide = rowConstraints.maxWidth >= 900;
                      final pendingCard = PendingConfirmationsCard(
                        orders: data.pendingOrders,
                        totalPendingCount: data.pendingConfirmationsCount,
                        onActionTap: (msg) => showAdminNotice(context, msg),
                        onViewAll: () => context.go('/orders'),
                        onOpenOrder: (orderId) => context.go('/orders/$orderId'),
                      );
                      final alertsCard = AlertsAndScheduleCard(
                        alerts: data.quickAlerts,
                        schedule: data.upcomingSchedule,
                      );

                      if (wide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 62, child: pendingCard),
                            const SizedBox(width: 20),
                            Expanded(flex: 38, child: alertsCard),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          pendingCard,
                          const SizedBox(height: 20),
                          alertsCard,
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 20),

                  // 4. Recent Orders Table / Mobile Cards
                  RecentOrdersCard(
                    orders: data.recentOrders,
                    onOrderTap: (msg) => showAdminNotice(context, msg),
                    onViewAll: () => context.go('/orders'),
                    onOpenOrder: (orderId) => context.go('/orders/$orderId'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
