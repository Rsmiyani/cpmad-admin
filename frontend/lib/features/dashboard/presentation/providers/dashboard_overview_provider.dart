import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

final StateProvider<TimeRangeFilter> dashboardTimeRangeProvider =
    StateProvider<TimeRangeFilter>((ref) => TimeRangeFilter.daily);

final Provider<DashboardOverviewRepository> dashboardOverviewRepositoryProvider =
    Provider<DashboardOverviewRepository>(
  (ref) => ApiDashboardOverviewRepository(ref.watch(apiClientProvider)),
);

final FutureProvider<DashboardOverviewData> dashboardOverviewProvider =
    FutureProvider<DashboardOverviewData>((ref) async {
  final range = ref.watch(dashboardTimeRangeProvider);
  final repo = ref.watch(dashboardOverviewRepositoryProvider);
  return repo.fetchOverview(range);
});
