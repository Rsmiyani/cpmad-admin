import 'package:bakebridge_admin/core/network/api_helpers.dart';

enum TimeRangeFilter {
  daily('Daily'),
  weekly('Weekly'),
  monthly('Monthly');

  const TimeRangeFilter(this.label);
  final String label;
}

enum FulfillmentType {
  pickup('Pickup'),
  delivery('Delivery');

  const FulfillmentType(this.label);
  final String label;

  static FulfillmentType fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toLowerCase();
    if (normalized == 'delivery') return FulfillmentType.delivery;
    return FulfillmentType.pickup;
  }
}

enum OrderStatus {
  pending('Pending'),
  confirmed('Confirmed'),
  preparing('Preparing'),
  ready('Ready'),
  dispatched('Dispatched'),
  completed('Completed'),
  cancelled('Cancelled');

  const OrderStatus(this.label);
  final String label;

  static OrderStatus fromApi(dynamic value) {
    return switch ((value ?? '').toString().trim().toUpperCase()) {
      'CONFIRMED' => OrderStatus.confirmed,
      'PREPARING' => OrderStatus.preparing,
      'READY' => OrderStatus.ready,
      'DISPATCHED' => OrderStatus.dispatched,
      'COMPLETED' => OrderStatus.completed,
      'CANCELLED' => OrderStatus.cancelled,
      _ => OrderStatus.pending,
    };
  }
}

enum PaymentStatus {
  paid('Paid'),
  partial('Partial'),
  pending('Pending'),
  refunded('Refunded');

  const PaymentStatus(this.label);
  final String label;

  static PaymentStatus fromApi(dynamic value) {
    return switch ((value ?? '').toString().trim().toUpperCase()) {
      'PAID' => PaymentStatus.paid,
      'PARTIAL' => PaymentStatus.partial,
      'REFUNDED' => PaymentStatus.refunded,
      _ => PaymentStatus.pending,
    };
  }
}

enum AlertSeverity {
  info,
  warning,
  urgent;

  static AlertSeverity fromApi(dynamic value) {
    return switch ((value ?? '').toString().trim().toLowerCase()) {
      'urgent' => AlertSeverity.urgent,
      'warning' => AlertSeverity.warning,
      _ => AlertSeverity.info,
    };
  }
}

class OrdersTimeSeriesPoint {
  const OrdersTimeSeriesPoint({
    required this.label,
    required this.orders,
    required this.revenue,
  });

  final String label;
  final int orders;
  final double revenue;

  factory OrdersTimeSeriesPoint.fromJson(Map<String, dynamic> json) {
    return OrdersTimeSeriesPoint(
      label: (json['label'] ?? '').toString(),
      orders: parseJsonInt(json['orders']),
      revenue: parseJsonDouble(json['revenue']),
    );
  }
}

class CakeCategoryStat {
  const CakeCategoryStat({
    required this.name,
    required this.orders,
    required this.percentage,
    required this.colorHex,
  });

  final String name;
  final int orders;
  final double percentage;
  final int colorHex;

  factory CakeCategoryStat.fromJson(Map<String, dynamic> json) {
    return CakeCategoryStat(
      name: (json['name'] ?? '').toString(),
      orders: parseJsonInt(json['orders']),
      percentage: parseJsonDouble(json['percentage']),
      colorHex: parseJsonColorHex(json['color_hex']),
    );
  }
}

class PendingOrderItem {
  const PendingOrderItem({
    required this.id,
    required this.customerName,
    required this.phone,
    required this.cakeSummary,
    required this.fulfillmentType,
    required this.scheduledSlot,
    required this.amount,
    required this.receivedAgo,
  });

  final String id;
  final String customerName;
  final String phone;
  final String cakeSummary;
  final FulfillmentType fulfillmentType;
  final String scheduledSlot;
  final double amount;
  final String receivedAgo;

  factory PendingOrderItem.fromJson(Map<String, dynamic> json) {
    final orderRef = json['order_number'] ?? json['id'];
    final rawReceived = json['received_ago'];
    final receivedLabel = (rawReceived != null && rawReceived.toString().trim().isNotEmpty)
        ? rawReceived.toString().trim()
        : formatIsoRelative(json['created_at'], fallback: '');
    return PendingOrderItem(
      id: (orderRef ?? '').toString(),
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      phone: (json['phone'] ?? json['customer_phone'] ?? '').toString(),
      cakeSummary: (json['cake_summary'] ?? json['items_summary'] ?? '').toString(),
      fulfillmentType: FulfillmentType.fromApi(json['fulfilment_type']),
      scheduledSlot:
          (json['scheduled_slot'] ?? json['requested_datetime'] ?? '').toString(),
      amount: parseJsonDouble(json['amount'] ?? json['final_total']),
      receivedAgo: receivedLabel,
    );
  }
}

class QuickAlertItem {
  const QuickAlertItem({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.timeAgo,
    required this.severity,
  });

  final String id;
  final String title;
  final String subtitle;
  final String timeAgo;
  final AlertSeverity severity;

  factory QuickAlertItem.fromJson(Map<String, dynamic> json) {
    return QuickAlertItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      timeAgo: (json['time_ago'] ?? '').toString(),
      severity: AlertSeverity.fromApi(json['severity']),
    );
  }
}

class UpcomingScheduleSummary {
  const UpcomingScheduleSummary({
    required this.dayLabel,
    required this.pickups,
    required this.deliveries,
    required this.nextSlot,
  });

  final String dayLabel;
  final int pickups;
  final int deliveries;
  final String nextSlot;

  factory UpcomingScheduleSummary.fromJson(Map<String, dynamic> json) {
    return UpcomingScheduleSummary(
      dayLabel: (json['day_label'] ?? '').toString(),
      pickups: parseJsonInt(json['pickups']),
      deliveries: parseJsonInt(json['deliveries']),
      nextSlot: (json['next_slot'] ?? '').toString(),
    );
  }
}

class RecentOrderRow {
  const RecentOrderRow({
    required this.id,
    required this.customerName,
    required this.cakeName,
    required this.fulfillmentType,
    required this.orderStatus,
    required this.paymentStatus,
    required this.scheduledDate,
    required this.amount,
  });

  final String id;
  final String customerName;
  final String cakeName;
  final FulfillmentType fulfillmentType;
  final OrderStatus orderStatus;
  final PaymentStatus paymentStatus;
  final String scheduledDate;
  final double amount;

  factory RecentOrderRow.fromJson(Map<String, dynamic> json) {
    return RecentOrderRow(
      id: (json['id'] ?? '').toString(),
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      cakeName: (json['cake_name'] ?? '').toString(),
      fulfillmentType: FulfillmentType.fromApi(json['fulfilment_type']),
      orderStatus: OrderStatus.fromApi(json['order_status']),
      paymentStatus: PaymentStatus.fromApi(json['payment_status']),
      scheduledDate: (json['scheduled_date'] ?? '').toString(),
      amount: parseJsonDouble(json['amount']),
    );
  }
}

class DashboardOverviewData {
  const DashboardOverviewData({
    required this.pendingConfirmationsCount,
    required this.ordersTodayCount,
    required this.ordersTodayDeltaText,
    required this.twoDayPickupsCount,
    required this.twoDayDeliveriesCount,
    required this.monthlyRevenue,
    required this.monthlyRevenueDeltaText,
    required this.pendingPaymentsAmount,
    required this.openInquiriesCount,
    required this.ordersSeries,
    required this.topCategories,
    required this.pendingOrders,
    required this.quickAlerts,
    required this.upcomingSchedule,
    required this.recentOrders,
    this.isSampleData = true,
  });

  final int pendingConfirmationsCount;
  final int ordersTodayCount;
  final String ordersTodayDeltaText;
  final int twoDayPickupsCount;
  final int twoDayDeliveriesCount;
  final double monthlyRevenue;
  final String monthlyRevenueDeltaText;
  final double pendingPaymentsAmount;
  final int openInquiriesCount;
  final List<OrdersTimeSeriesPoint> ordersSeries;
  final List<CakeCategoryStat> topCategories;
  final List<PendingOrderItem> pendingOrders;
  final List<QuickAlertItem> quickAlerts;
  final List<UpcomingScheduleSummary> upcomingSchedule;
  final List<RecentOrderRow> recentOrders;
  final bool isSampleData;

  factory DashboardOverviewData.fromJson(Map<String, dynamic> json) {
    return DashboardOverviewData(
      pendingConfirmationsCount: parseJsonInt(json['pending_confirmations_count']),
      ordersTodayCount: parseJsonInt(json['orders_today_count']),
      ordersTodayDeltaText: (json['orders_today_delta_text'] ?? '').toString(),
      twoDayPickupsCount: parseJsonInt(json['two_day_pickups_count']),
      twoDayDeliveriesCount: parseJsonInt(json['two_day_deliveries_count']),
      monthlyRevenue: parseJsonDouble(json['monthly_revenue']),
      monthlyRevenueDeltaText: (json['monthly_revenue_delta_text'] ?? '').toString(),
      pendingPaymentsAmount: parseJsonDouble(json['pending_payments_amount']),
      openInquiriesCount: parseJsonInt(json['open_inquiries_count']),
      ordersSeries: parseJsonMapList(json['orders_series'])
          .map(OrdersTimeSeriesPoint.fromJson)
          .toList(),
      topCategories: parseJsonMapList(json['top_categories'])
          .map(CakeCategoryStat.fromJson)
          .toList(),
      pendingOrders: parseJsonMapList(json['pending_orders'])
          .map(PendingOrderItem.fromJson)
          .toList(),
      quickAlerts: parseJsonMapList(json['quick_alerts'])
          .map(QuickAlertItem.fromJson)
          .toList(),
      upcomingSchedule: parseJsonMapList(json['upcoming_schedule'])
          .map(UpcomingScheduleSummary.fromJson)
          .toList(),
      recentOrders: parseJsonMapList(json['recent_orders'])
          .map(RecentOrderRow.fromJson)
          .toList(),
      isSampleData: false,
    );
  }
}
