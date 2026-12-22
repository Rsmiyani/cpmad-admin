import 'package:dio/dio.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

abstract class DashboardOverviewRepository {
  Future<DashboardOverviewData> fetchOverview(TimeRangeFilter range);
}

class ApiDashboardOverviewRepository implements DashboardOverviewRepository {
  const ApiDashboardOverviewRepository(this._apiClient);

  final ApiClient _apiClient;

  @override
  Future<DashboardOverviewData> fetchOverview(TimeRangeFilter range) async {
    try {
      final response = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/v1/dashboard/overview',
        queryParameters: {'range': range.name},
      );
      final data = response.data;
      if (data == null) {
        throw const ApiException('Empty dashboard overview response.');
      }
      return DashboardOverviewData.fromJson(data);
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to load dashboard overview.');
    }
  }
}

/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleDashboardOverviewRepository implements DashboardOverviewRepository {
  const SampleDashboardOverviewRepository();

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

  List<OrdersTimeSeriesPoint> _seriesForRange(TimeRangeFilter range) {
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

String formatInr(double amount) {
  final rounded = amount.round();
  final digits = rounded.abs().toString();
  final sign = rounded < 0 ? '-' : '';
  if (digits.length <= 3) return '$sign₹$digits';
  final lastThree = digits.substring(digits.length - 3);
  final restReversed = digits
      .substring(0, digits.length - 3)
      .split('')
      .reversed
      .toList();
  final chunks = <String>[];
  for (var i = 0; i < restReversed.length; i += 2) {
    final end = (i + 2 < restReversed.length) ? i + 2 : restReversed.length;
    chunks.add(restReversed.sublist(i, end).reversed.join());
  }
  final formattedPrefix = chunks.reversed.join(',');
  return '$sign₹$formattedPrefix,$lastThree';
}
