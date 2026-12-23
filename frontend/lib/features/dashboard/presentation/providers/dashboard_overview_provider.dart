// ============================================================================
// FILE OVERVIEW: dashboard_overview_provider.dart
// What this file does: Sets up Riverpod "providers" (shared reactive boxes)
// that store the selected time range, the dashboard data fetcher, and the
// loaded dashboard data itself.
// How it fits into BakeBridge: Connects the data layer (repository) to the UI
// (DashboardPage). Think of Riverpod like a live radio station: when the user
// taps "Weekly", the time-range provider broadcasts the change, and the
// overview provider automatically re-fetches fresh data and updates the screen.
// ============================================================================

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: A simple StateProvider holding which chart tab is currently selected.
// WHY:  Any widget (like DashboardPage or the chart tabs) can read or change
//       this value without passing callbacks through lots of layers.
// INPUTS/STATE: Stores a `TimeRangeFilter` — defaults to `daily`.
// HOW:  `StateProvider` holds one small changeable piece of state. Calling
//       `ref.read(dashboardTimeRangeProvider.notifier).state = ...` updates it.
// ----------------------------------------------------------------------------
final StateProvider<TimeRangeFilter> dashboardTimeRangeProvider =
    StateProvider<TimeRangeFilter>((ref) => TimeRangeFilter.daily);

// ----------------------------------------------------------------------------
// WHAT: Provides the DashboardOverviewRepository instance to the rest of the app.
// WHY:  Centralizes how the repository is created, making it easy to swap in
//       SampleDashboardOverviewRepository during widget tests via overrides.
// INPUTS/STATE: Watches `apiClientProvider` so it receives the active HTTP client.
// HOW:  `Provider` creates and shares a single object (ApiDashboardOverviewRepository).
// ----------------------------------------------------------------------------
final Provider<DashboardOverviewRepository> dashboardOverviewRepositoryProvider =
    Provider<DashboardOverviewRepository>(
  // `ref.watch` listens to apiClientProvider and rebuilds this if it changes.
  (ref) => ApiDashboardOverviewRepository(ref.watch(apiClientProvider)),
);

// ----------------------------------------------------------------------------
// WHAT: Fetches and caches the full DashboardOverviewData asynchronously.
// WHY:  Automatically gives the UI three neat states: loading, error, and data
//       (wrapped in an AsyncValue) so we don't have to manually track booleans.
// INPUTS/STATE: Watches both `dashboardTimeRangeProvider` and the repository.
// HOW:
//   1. `FutureProvider` runs an async function and tracks its completion state.
//   2. `ref.watch(dashboardTimeRangeProvider)` means whenever the user taps
//      Daily / Weekly / Monthly, Riverpod automatically re-runs this fetcher!
//   3. `ref.watch(dashboardOverviewRepositoryProvider)` gets the real/test repo.
//   4. Calls `repo.fetchOverview(range)` and returns the loaded data.
// ----------------------------------------------------------------------------
final FutureProvider<DashboardOverviewData> dashboardOverviewProvider =
    FutureProvider<DashboardOverviewData>((ref) async {
  // Listen to the selected time range; changing it triggers a fresh API call.
  final range = ref.watch(dashboardTimeRangeProvider);
  // Grab the active repository (real API in app, sample repo in tests).
  final repo = ref.watch(dashboardOverviewRepositoryProvider);
  // Fetch the overview data from the server (or sample repo) and return it.
  return repo.fetchOverview(range);
});
