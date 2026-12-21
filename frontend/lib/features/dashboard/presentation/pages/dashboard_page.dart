import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';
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

    void showNotice(String message) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          backgroundColor: BakeBridgeColors.text,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktopOrTablet = constraints.maxWidth >= 960;

        if (isDesktopOrTablet) {
          return Scaffold(
            backgroundColor: BakeBridgeColors.background,
            body: Row(
              children: [
                _DashboardSidebar(
                  admin: admin,
                  isBusy: authState.isBusy,
                  onSignOut: () =>
                      ref.read(authControllerProvider.notifier).signOut(),
                  onModuleNotice: showNotice,
                ),
                Expanded(
                  child: _DashboardMainArea(
                    admin: admin,
                    isBusy: authState.isBusy,
                    selectedRange: selectedRange,
                    overviewAsync: overviewAsync,
                    onRangeChanged: (range) {
                      ref.read(dashboardTimeRangeProvider.notifier).state = range;
                    },
                    onActionNotice: showNotice,
                    onSignOut: () =>
                        ref.read(authControllerProvider.notifier).signOut(),
                  ),
                ),
              ],
            ),
          );
        }

        return Scaffold(
          backgroundColor: BakeBridgeColors.background,
          appBar: AppBar(
            backgroundColor: BakeBridgeColors.card,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleSpacing: 0,
            title: const Row(
              children: [
                BakeBridgeLogo(height: 36),
                SizedBox(width: 10),
                Text(
                  'Admin Portal',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: BakeBridgeColors.text,
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                key: const Key('mobile_logout_button'),
                tooltip: 'Sign Out',
                onPressed: authState.isBusy
                    ? null
                    : () => ref.read(authControllerProvider.notifier).signOut(),
                icon: const Icon(
                  Icons.logout_rounded,
                  color: BakeBridgeColors.text,
                ),
              ),
            ],
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(1),
              child: Divider(height: 1),
            ),
          ),
          drawer: Drawer(
            backgroundColor: BakeBridgeColors.card,
            child: _DashboardSidebar(
              admin: admin,
              isBusy: authState.isBusy,
              onSignOut: () =>
                  ref.read(authControllerProvider.notifier).signOut(),
              onModuleNotice: showNotice,
            ),
          ),
          body: _DashboardMainArea(
            admin: admin,
            isBusy: authState.isBusy,
            selectedRange: selectedRange,
            overviewAsync: overviewAsync,
            showTopBar: false,
            onRangeChanged: (range) {
              ref.read(dashboardTimeRangeProvider.notifier).state = range;
            },
            onActionNotice: showNotice,
            onSignOut: () =>
                ref.read(authControllerProvider.notifier).signOut(),
          ),
        );
      },
    );
  }
}

class _DashboardSidebar extends StatelessWidget {
  const _DashboardSidebar({
    required this.admin,
    required this.isBusy,
    required this.onSignOut,
    required this.onModuleNotice,
  });

  final AdminUser? admin;
  final bool isBusy;
  final VoidCallback onSignOut;
  final ValueChanged<String> onModuleNotice;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Container(
      width: 260,
      decoration: const BoxDecoration(
        color: BakeBridgeColors.card,
        border: Border(
          right: BorderSide(color: BakeBridgeColors.border),
        ),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BakeBridgeLogo(height: 52),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: BakeBridgeColors.primarySoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'ADMIN PORTAL',
                      style: textTheme.labelSmall?.copyWith(
                        color: BakeBridgeColors.primaryHover,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            const SizedBox(height: 16),

            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: [
                  _SidebarNavItem(
                    icon: Icons.dashboard_rounded,
                    label: 'Dashboard',
                    isActive: true,
                    onTap: () {},
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    icon: Icons.receipt_long_outlined,
                    label: 'Orders',
                    badge: 'Soon',
                    onTap: () => onModuleNotice(
                      'Order Management module will connect to Supabase next.',
                    ),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    icon: Icons.people_outline_rounded,
                    label: 'Customers',
                    badge: 'Soon',
                    onTap: () => onModuleNotice(
                      'Customer Management module will connect to Supabase next.',
                    ),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    icon: Icons.chat_outlined,
                    label: 'WhatsApp Logs',
                    badge: 'Soon',
                    onTap: () => onModuleNotice(
                      'WhatsApp template logs & resend tools will connect next.',
                    ),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    badge: 'Soon',
                    onTap: () => onModuleNotice(
                      'Settings & Audit Logs viewer will be added next.',
                    ),
                  ),
                ],
              ),
            ),

            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (admin != null) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: BakeBridgeColors.background,
                        borderRadius: BorderRadius.circular(
                          BakeBridgeTheme.radius,
                        ),
                        border: Border.all(color: BakeBridgeColors.border),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 18,
                            backgroundColor: BakeBridgeColors.primary,
                            child: Text(
                              admin!.initials,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  admin!.fullName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  admin!.email,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  OutlinedButton.icon(
                    key: const Key('sidebar_logout_button'),
                    onPressed: isBusy ? null : onSignOut,
                    icon: const Icon(Icons.logout_rounded, size: 18),
                    label: const Text('Sign Out'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.badge,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: isActive ? BakeBridgeColors.primarySoft : Colors.transparent,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: isActive
                    ? BakeBridgeColors.primaryHover
                    : BakeBridgeColors.textMuted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
                    color: isActive
                        ? BakeBridgeColors.text
                        : BakeBridgeColors.textMuted,
                  ),
                ),
              ),
              if (badge != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: BakeBridgeColors.secondarySoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badge!,
                    style: textTheme.labelSmall?.copyWith(
                      color: BakeBridgeColors.secondaryAccent,
                      fontWeight: FontWeight.w800,
                      fontSize: 10.5,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashboardMainArea extends StatelessWidget {
  const _DashboardMainArea({
    required this.admin,
    required this.isBusy,
    required this.selectedRange,
    required this.overviewAsync,
    required this.onRangeChanged,
    required this.onActionNotice,
    required this.onSignOut,
    this.showTopBar = true,
  });

  final AdminUser? admin;
  final bool isBusy;
  final TimeRangeFilter selectedRange;
  final AsyncValue<DashboardOverviewData> overviewAsync;
  final ValueChanged<TimeRangeFilter> onRangeChanged;
  final ValueChanged<String> onActionNotice;
  final VoidCallback onSignOut;
  final bool showTopBar;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Column(
      children: [
        if (showTopBar)
          Container(
            height: 76,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            decoration: const BoxDecoration(
              color: BakeBridgeColors.card,
              border: Border(
                bottom: BorderSide(color: BakeBridgeColors.border),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Admin Dashboard',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Welcome, ${admin?.fullName ?? 'Administrator'} · Single Bakery Overview',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: BakeBridgeColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: BakeBridgeColors.primarySoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'Preview Data',
                    style: textTheme.labelSmall?.copyWith(
                      color: BakeBridgeColors.primaryHover,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                if (admin != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: BakeBridgeColors.successSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.verified_user_outlined,
                          size: 15,
                          color: BakeBridgeColors.success,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          admin!.displayRole,
                          style: textTheme.labelMedium?.copyWith(
                            color: BakeBridgeColors.success,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                OutlinedButton.icon(
                  key: const Key('topbar_logout_button'),
                  onPressed: isBusy ? null : onSignOut,
                  icon: const Icon(Icons.logout_rounded, size: 17),
                  label: const Text('Logout'),
                ),
              ],
            ),
          ),

        Expanded(
          child: overviewAsync.when(
            loading: () => const Center(
              child: CircularProgressIndicator(color: BakeBridgeColors.primary),
            ),
            error: (err, _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  err.toString(),
                  style: textTheme.bodyMedium?.copyWith(
                    color: BakeBridgeColors.error,
                    fontWeight: FontWeight.w600,
                  ),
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
                      if (!showTopBar) ...[
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'Dashboard Overview',
                              style: textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: BakeBridgeColors.primarySoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                'Preview Data',
                                style: textTheme.labelSmall?.copyWith(
                                  color: BakeBridgeColors.primaryHover,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],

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
                            onRangeChanged: onRangeChanged,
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
                            onActionTap: onActionNotice,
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
                        onOrderTap: onActionNotice,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
