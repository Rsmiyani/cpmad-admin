// ============================================================================
// FILE OVERVIEW: dashboard_overview_repository.dart
// What this file does: Fetches all the numbers, chart points, alerts, schedule,
// and pending/recent orders shown on the BakeBridge Admin Dashboard.
// How it fits into BakeBridge: This is the "data fetcher" (Repository layer).
// It asks the backend server for live data over the internet, OR supplies fake
// sample data during automated tests/local previews. It also formats money
// values into Indian Rupees (e.g., ₹1,28,450).
// ============================================================================

import 'package:dio/dio.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: An abstract contract (rulebook) listing what any dashboard data fetcher
//       must be able to do.
// WHY:  So the app can easily swap between the REAL server fetcher (used in
//       production) and a FAKE sample fetcher (used in tests) without changing
//       any screen code.
// INPUTS/STATE: None (it is just an interface/blueprint, not a real object).
// HOW:  Any class that "implements" this must provide fetchOverview(range),
//       which eventually returns a DashboardOverviewData object.
// ----------------------------------------------------------------------------
abstract class DashboardOverviewRepository {
  // "Future" means the result will arrive later (like waiting for a web page
  // to load), and "TimeRangeFilter" tells it whether we want Daily/Weekly/Monthly.
  Future<DashboardOverviewData> fetchOverview(TimeRangeFilter range);
}

// ----------------------------------------------------------------------------
// WHAT: The REAL repository that talks to the BakeBridge backend server API.
// WHY:  So the admin sees live, up-to-date bakery numbers from the database.
// INPUTS/STATE: Takes an ApiClient (_apiClient), which is our configured HTTP
//               messenger (built with the Dio library) that knows the server URL
//               and login token.
// HOW:  Sends an HTTP GET request to /api/v1/dashboard/overview?range=...,
//       checks that the reply isn't empty, converts the JSON text into a Dart
//       object, and translates network errors into friendly messages.
// ----------------------------------------------------------------------------
class ApiDashboardOverviewRepository implements DashboardOverviewRepository {
  const ApiDashboardOverviewRepository(this._apiClient);

  // Leading underscore (_) makes this variable private to this file.
  final ApiClient _apiClient;

  // --------------------------------------------------------------------------
  // WHAT: Fetches dashboard overview data from the server for a chosen range.
  // WHY:  Called by dashboardOverviewProvider whenever the dashboard opens,
  //       refreshes, or switches between Daily, Weekly, and Monthly tabs.
  // INPUTS/STATE: `range` (daily, weekly, or monthly). Uses `_apiClient.dio`.
  // HOW:
  //   1. Wrap the network call in try/catch so crashes become readable errors.
  //   2. Use `await` to pause until the server replies with a JSON map.
  //   3. Throw an ApiException if the response body is unexpectedly null.
  //   4. Parse raw JSON into strongly-typed DashboardOverviewData via fromJson.
  //   5. If Dio throws a network/HTTP error, convert it using mapApiDioError.
  // --------------------------------------------------------------------------
  @override
  Future<DashboardOverviewData> fetchOverview(TimeRangeFilter range) async {
    // try/catch safely handles failures (no internet, server down, 401/500).
    try {
      // `await` waits for the GET request to finish without freezing the UI.
      // `<Map<String, dynamic>>` expects a JSON dictionary (key -> value pairs).
      final response = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/v1/dashboard/overview',
        // Sends ?range=daily (or weekly/monthly) at the end of the URL.
        queryParameters: {'range': range.name},
      );
      // Extract the decoded JSON body from the HTTP response.
      final data = response.data;
      // Guard clause: stop right away if the server sent back nothing.
      if (data == null) {
        throw const ApiException('Empty dashboard overview response.');
      }
      // Convert the raw JSON map into a clean DashboardOverviewData object.
      return DashboardOverviewData.fromJson(data);
    } on DioException catch (e) {
      // Only catch Dio network errors and convert them into friendly app errors.
      throw mapApiDioError(e, fallback: 'Unable to load dashboard overview.');
    }
  }
}

// ----------------------------------------------------------------------------
// WHAT: A FAKE/mock repository that returns hard-coded bakery sample data.
// WHY:  Allows widget tests and offline previews to render the full dashboard
//       instantly without needing a running backend server or internet.
// INPUTS/STATE: None. All sample numbers and lists are baked directly into code.
// HOW:  When fetchOverview(range) is called, it immediately returns a ready-made
//       DashboardOverviewData filled with realistic dummy orders, alerts,
//       categories, schedule entries, and time-series points for that range.
// ----------------------------------------------------------------------------
/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleDashboardOverviewRepository implements DashboardOverviewRepository {
  const SampleDashboardOverviewRepository();

  // --------------------------------------------------------------------------
  // WHAT: Returns hard-coded dummy dashboard statistics and lists.
  // WHY:  Lets developers and tests verify UI layout without a live database.
  // INPUTS/STATE: `range` picks which dummy chart series to attach.
  // HOW:  Builds and returns a DashboardOverviewData object with constant
  //       values for KPIs, categories, pending orders, alerts, schedule, and
  //       recent orders. (`isSampleData` defaults to true on the model.)
  // --------------------------------------------------------------------------
  @override
  Future<DashboardOverviewData> fetchOverview(TimeRangeFilter range) async {
    return DashboardOverviewData(
      pendingConfirmationsCount: 5,
      ordersTodayCount: 14,
      ordersTodayDeltaText: '+3 vs yesterday',
      twoDayPickupsCount: 7,
      twoDayDeliveriesCount: 6,
      monthlyRevenue: 128450,
      monthlyRevenueDeltaText: '+16.4% vs last month',
      pendingPaymentsAmount: 14200,
      openInquiriesCount: 4,
      // Picks daily/weekly/monthly dummy chart points based on the tab.
      ordersSeries: _seriesForRange(range),
      topCategories: const [
        CakeCategoryStat(
          name: 'Birthday',
          orders: 46,
          percentage: 34,
          colorHex: 0xFFFF8A00,
        ),
        CakeCategoryStat(
          name: 'Chocolate',
          orders: 32,
          percentage: 24,
          colorHex: 0xFF542D17,
        ),
        CakeCategoryStat(
          name: 'Anniversary',
          orders: 26,
          percentage: 19,
          colorHex: 0xFFF57591,
        ),
        CakeCategoryStat(
          name: 'Black Forest',
          orders: 19,
          percentage: 14,
          colorHex: 0xFF9C5A34,
        ),
        CakeCategoryStat(
          name: 'Custom Theme',
          orders: 12,
          percentage: 9,
          colorHex: 0xFFFFC173,
        ),
      ],
      pendingOrders: const [
        PendingOrderItem(
          id: 'BB-1048',
          customerName: 'Aarav Patel',
          phone: '+91 98250 11234',
          cakeSummary: 'Chocolate Truffle · 1.5 kg · Eggless',
          fulfillmentType: FulfillmentType.delivery,
          scheduledSlot: 'Today, 6:30 PM',
          amount: 1850,
          receivedAgo: '8m ago',
        ),
        PendingOrderItem(
          id: 'BB-1047',
          customerName: 'Priya Sharma',
          phone: '+91 98981 44520',
          cakeSummary: 'Floral Anniversary Tier · 2 kg · Vanilla Berry',
          fulfillmentType: FulfillmentType.pickup,
          scheduledSlot: 'Tomorrow, 11:00 AM',
          amount: 2900,
          receivedAgo: '24m ago',
        ),
        PendingOrderItem(
          id: 'BB-1046',
          customerName: 'Devanshi Mehta',
          phone: '+91 97123 77890',
          cakeSummary: 'Black Forest Classic · 1 kg',
          fulfillmentType: FulfillmentType.pickup,
          scheduledSlot: 'Tomorrow, 4:00 PM',
          amount: 1150,
          receivedAgo: '42m ago',
        ),
      ],
      quickAlerts: const [
        QuickAlertItem(
          id: 'al-1',
          title: '4 new WhatsApp inquiries waiting',
          subtitle: 'Custom theme quote requests need reply',
          timeAgo: '12m ago',
          severity: AlertSeverity.urgent,
        ),
        QuickAlertItem(
          id: 'al-2',
          title: 'Pending advance payments (₹14,200)',
          subtitle: '3 confirmed orders awaiting UPI payment',
          timeAgo: '35m ago',
          severity: AlertSeverity.warning,
        ),
        QuickAlertItem(
          id: 'al-3',
          title: 'Pickup reminder ready for BB-1039',
          subtitle: 'Scheduled for Today, 5:00 PM',
          timeAgo: '1h ago',
          severity: AlertSeverity.info,
        ),
      ],
      upcomingSchedule: const [
        UpcomingScheduleSummary(
          dayLabel: 'Today',
          pickups: 4,
          deliveries: 3,
          nextSlot: 'Next: 5:00 PM Pickup (BB-1039)',
        ),
        UpcomingScheduleSummary(
          dayLabel: 'Tomorrow',
          pickups: 3,
          deliveries: 3,
          nextSlot: 'First: 10:30 AM Delivery (BB-1042)',
        ),
      ],
      recentOrders: const [
        RecentOrderRow(
          id: 'BB-1048',
          customerName: 'Aarav Patel',
          cakeName: 'Chocolate Truffle (1.5 kg)',
          fulfillmentType: FulfillmentType.delivery,
          orderStatus: OrderStatus.pending,
          paymentStatus: PaymentStatus.pending,
          scheduledDate: 'Today, 6:30 PM',
          amount: 1850,
        ),
        RecentOrderRow(
          id: 'BB-1045',
          customerName: 'Neha Desai',
          cakeName: 'Rose Buttercream Anniversary (2 kg)',
          fulfillmentType: FulfillmentType.pickup,
          orderStatus: OrderStatus.confirmed,
          paymentStatus: PaymentStatus.paid,
          scheduledDate: 'Today, 7:00 PM',
          amount: 3200,
        ),
        RecentOrderRow(
          id: 'BB-1044',
          customerName: 'Rohan Joshi',
          cakeName: 'Black Forest Drip (1 kg)',
          fulfillmentType: FulfillmentType.delivery,
          orderStatus: OrderStatus.preparing,
          paymentStatus: PaymentStatus.partial,
          scheduledDate: 'Today, 8:00 PM',
          amount: 1250,
        ),
        RecentOrderRow(
          id: 'BB-1043',
          customerName: 'Kavya Nair',
          cakeName: 'Birthday Berry Tier (1.5 kg)',
          fulfillmentType: FulfillmentType.pickup,
          orderStatus: OrderStatus.ready,
          paymentStatus: PaymentStatus.paid,
          scheduledDate: 'Today, 4:30 PM',
          amount: 2150,
        ),
        RecentOrderRow(
          id: 'BB-1042',
          customerName: 'Siddharth Shah',
          cakeName: 'Belgian Dark Chocolate (1 kg)',
          fulfillmentType: FulfillmentType.delivery,
          orderStatus: OrderStatus.dispatched,
          paymentStatus: PaymentStatus.paid,
          scheduledDate: 'Today, 3:45 PM',
          amount: 1550,
        ),
      ],
    );
  }

  // --------------------------------------------------------------------------
  // WHAT: Private helper that returns dummy chart points for the chosen period.
  // WHY:  Makes the Daily / Weekly / Monthly chart tabs look realistic in tests.
  // INPUTS/STATE: `range` (daily, weekly, or monthly).
  // HOW:  Uses a switch statement to return Mon-Sun for daily, W1-W4 for weekly,
  //       or Jul-Dec for monthly.
  // --------------------------------------------------------------------------
  List<OrdersTimeSeriesPoint> _seriesForRange(TimeRangeFilter range) {
    // Check which time-range tab was selected and return matching dummy data.
    switch (range) {
      case TimeRangeFilter.daily:
        return const [
          OrdersTimeSeriesPoint(label: 'Mon', orders: 9, revenue: 14200),
          OrdersTimeSeriesPoint(label: 'Tue', orders: 12, revenue: 19600),
          OrdersTimeSeriesPoint(label: 'Wed', orders: 8, revenue: 12800),
          OrdersTimeSeriesPoint(label: 'Thu', orders: 15, revenue: 23400),
          OrdersTimeSeriesPoint(label: 'Fri', orders: 18, revenue: 29800),
          OrdersTimeSeriesPoint(label: 'Sat', orders: 22, revenue: 36500),
          OrdersTimeSeriesPoint(label: 'Sun', orders: 14, revenue: 22900),
        ];
      case TimeRangeFilter.weekly:
        return const [
          OrdersTimeSeriesPoint(label: 'W1', orders: 42, revenue: 64500),
          OrdersTimeSeriesPoint(label: 'W2', orders: 51, revenue: 79200),
          OrdersTimeSeriesPoint(label: 'W3', orders: 47, revenue: 73800),
          OrdersTimeSeriesPoint(label: 'W4', orders: 64, revenue: 102400),
        ];
      case TimeRangeFilter.monthly:
        return const [
          OrdersTimeSeriesPoint(label: 'Jul', orders: 84, revenue: 118500),
          OrdersTimeSeriesPoint(label: 'Aug', orders: 96, revenue: 136200),
          OrdersTimeSeriesPoint(label: 'Sep', orders: 91, revenue: 129400),
          OrdersTimeSeriesPoint(label: 'Oct', orders: 112, revenue: 164800),
          OrdersTimeSeriesPoint(label: 'Nov', orders: 126, revenue: 182300),
          OrdersTimeSeriesPoint(label: 'Dec', orders: 135, revenue: 198450),
        ];
    }
  }
}

// ----------------------------------------------------------------------------
// WHAT: Formats a raw number into an Indian Rupee string (e.g. 128450 -> ₹1,28,450).
// WHY:  India uses the lakh/crore comma pattern (last 3 digits, then pairs of 2)
//       instead of Western 3-3 grouping (128,450). Doing it once here ensures
//       every money label across the app matches consistently.
// INPUTS/STATE: `amount` — any double (decimal number), positive or negative.
// HOW:
//   1. Round to the nearest whole rupee and remember if it was negative.
//   2. If 3 digits or fewer (0–999), no commas are needed — return immediately.
//   3. Split off the last 3 digits (hundreds/tens/ones).
//   4. Reverse the remaining prefix digits so we can easily slice them in pairs.
//   5. Group those digits into chunks of 2, un-reverse each chunk, join with commas.
//   6. Reassemble: sign + ₹ + comma-grouped prefix + , + lastThree.
// ----------------------------------------------------------------------------
String formatInr(double amount) {
  // Remove paise/decimals by rounding to the nearest whole rupee.
  final rounded = amount.round();
  // Convert the positive version (abs) of the number into text digits.
  final digits = rounded.abs().toString();
  // Keep a minus sign only if the original rounded value is negative.
  final sign = rounded < 0 ? '-' : '';
  // Numbers up to 999 never need a comma.
  if (digits.length <= 3) return '$sign₹$digits';
  // Take the rightmost 3 digits (e.g., "450" from "128450").
  final lastThree = digits.substring(digits.length - 3);
  // Take everything before the last 3 digits (e.g., "128") and reverse it ("821")
  // so grouping from right-to-left becomes a simple forward loop.
  final restReversed = digits
      .substring(0, digits.length - 3)
      .split('')
      .reversed
      .toList();
  // Will hold 2-digit groups like ["28", "1"].
  final chunks = <String>[];
  // Step through the reversed digits 2 at a time.
  for (var i = 0; i < restReversed.length; i += 2) {
    // Prevent going past the end of the list on the last (possibly 1-digit) group.
    final end = (i + 2 < restReversed.length) ? i + 2 : restReversed.length;
    // Slice 1 or 2 digits, flip them back to normal order, and join into a string.
    chunks.add(restReversed.sublist(i, end).reversed.join());
  }
  // Reverse the chunk order back to left-to-right and separate with commas.
  final formattedPrefix = chunks.reversed.join(',');
  // Put it all together, e.g., "₹1,28,450".
  return '$sign₹$formattedPrefix,$lastThree';
}
