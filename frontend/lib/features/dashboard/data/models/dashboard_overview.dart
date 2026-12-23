// ============================================================================
// FILE OVERVIEW: dashboard_overview.dart
// What this file does: Defines all the data blueprints ("models") and fixed
// option lists ("enums") used by the BakeBridge Admin Dashboard.
// How it fits into BakeBridge: When the backend sends raw JSON text (like a
// delivery order or chart point), these classes turn it into safe, structured
// Dart objects so widgets can read fields like `order.customerName` without
// worrying about typos or missing values crashing the screen.
// ============================================================================

import 'package:bakebridge_admin/core/network/api_helpers.dart';

// ----------------------------------------------------------------------------
// WHAT: A fixed list (enum) of time windows the admin can pick on the chart.
// WHY:  Prevents typos like "dayly" and pairs each code option with a nice
//       human-readable tab label.
// INPUTS/STATE: Each value stores its display `label` ('Daily', 'Weekly', etc.).
// HOW:  Used by dashboardTimeRangeProvider, the API query param (?range=daily),
//       and the tab switcher in OrdersOverTimeChartCard.
// ----------------------------------------------------------------------------
enum TimeRangeFilter {
  daily('Daily'),
  weekly('Weekly'),
  monthly('Monthly');

  const TimeRangeFilter(this.label);
  final String label;
}

// ----------------------------------------------------------------------------
// WHAT: A fixed list representing how a customer will get their cake.
// WHY:  A bakery order is always either Pickup (customer visits) or Delivery.
// INPUTS/STATE: Holds a display `label`.
// HOW:  `fromApi` safely converts whatever string the backend sends into one of
//       these two values, defaulting to `pickup` if unknown/missing.
// ----------------------------------------------------------------------------
enum FulfillmentType {
  pickup('Pickup'),
  delivery('Delivery');

  const FulfillmentType(this.label);
  final String label;

  // Parses the API value case-insensitively (e.g. "Delivery" / "DELIVERY").
  static FulfillmentType fromApi(dynamic value) {
    // Turn null into '', trim spaces, and lowercase for safe comparison.
    final normalized = (value ?? '').toString().trim().toLowerCase();
    // Exact match for delivery; anything else falls back to pickup.
    if (normalized == 'delivery') return FulfillmentType.delivery;
    return FulfillmentType.pickup;
  }
}

// ----------------------------------------------------------------------------
// WHAT: A fixed list of every stage in an order's life cycle.
// WHY:  Powers consistent order status badges and colors across the dashboard.
// INPUTS/STATE: Each enum item carries a neat capitalized `label`.
// HOW:  `fromApi` uppercases the raw API string and matches it with a Dart
//       switch expression; unrecognized values safely default to `pending`.
// ----------------------------------------------------------------------------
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

  // Converts raw backend text (e.g. "confirmed") into an OrderStatus enum value.
  static OrderStatus fromApi(dynamic value) {
    // Normalize text to UPPERCASE with no extra spaces, then match it.
    return switch ((value ?? '').toString().trim().toUpperCase()) {
      'CONFIRMED' => OrderStatus.confirmed,
      'PREPARING' => OrderStatus.preparing,
      'READY' => OrderStatus.ready,
      'DISPATCHED' => OrderStatus.dispatched,
      'COMPLETED' => OrderStatus.completed,
      'CANCELLED' => OrderStatus.cancelled,
      // `_` is the wildcard fallback if the value doesn't match any known case.
      _ => OrderStatus.pending,
    };
  }
}

// ----------------------------------------------------------------------------
// WHAT: A fixed list representing whether the customer has paid for an order.
// WHY:  Keeps payment badges (Paid, Partial, Pending, Refunded) consistent.
// INPUTS/STATE: Stores a readable `label`.
// HOW:  `fromApi` normalizes backend text to uppercase and matches it; defaults
//       to `pending` if missing or unknown.
// ----------------------------------------------------------------------------
enum PaymentStatus {
  paid('Paid'),
  partial('Partial'),
  pending('Pending'),
  refunded('Refunded');

  const PaymentStatus(this.label);
  final String label;

  // Converts raw backend payment string into a PaymentStatus enum value.
  static PaymentStatus fromApi(dynamic value) {
    return switch ((value ?? '').toString().trim().toUpperCase()) {
      'PAID' => PaymentStatus.paid,
      'PARTIAL' => PaymentStatus.partial,
      'REFUNDED' => PaymentStatus.refunded,
      // Any unknown/empty value safely shows as Pending.
      _ => PaymentStatus.pending,
    };
  }
}

// ----------------------------------------------------------------------------
// WHAT: Urgency levels for Quick Alerts on the dashboard.
// WHY:  Decides each alert's color and icon (red=urgent, orange=warning, etc.).
// INPUTS/STATE: None beyond the enum name itself.
// HOW:  `fromApi` lowercases the backend string and defaults to `info`.
// ----------------------------------------------------------------------------
enum AlertSeverity {
  info,
  warning,
  urgent;

  // Converts backend severity text into an AlertSeverity value.
  static AlertSeverity fromApi(dynamic value) {
    return switch ((value ?? '').toString().trim().toLowerCase()) {
      'urgent' => AlertSeverity.urgent,
      'warning' => AlertSeverity.warning,
      _ => AlertSeverity.info,
    };
  }
}

// ----------------------------------------------------------------------------
// WHAT: Represents a single dot/point on the "Orders Over Time" line chart.
// WHY:  Packages the X-axis label (e.g. "Mon"), order count, and revenue into
//       one neat object per day/week/month.
// INPUTS/STATE: `label` (String), `orders` (int), `revenue` (double).
// HOW:  Built directly from JSON using `fromJson` with safe number parsers.
// ----------------------------------------------------------------------------
class OrdersTimeSeriesPoint {
  const OrdersTimeSeriesPoint({
    required this.label,
    required this.orders,
    required this.revenue,
  });

  final String label;
  final int orders;
  final double revenue;

  // Factory constructor: builds an OrdersTimeSeriesPoint from a JSON map.
  factory OrdersTimeSeriesPoint.fromJson(Map<String, dynamic> json) {
    return OrdersTimeSeriesPoint(
      // Default to empty string if 'label' is null so the UI never crashes.
      label: (json['label'] ?? '').toString(),
      // Safely convert JSON value to whole number (int).
      orders: parseJsonInt(json['orders']),
      // Safely convert JSON value to decimal number (double).
      revenue: parseJsonDouble(json['revenue']),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Holds stats for one cake category slice in the "Top Categories" chart.
// WHY:  Bundles name, order count, percentage share, and slice color together.
// INPUTS/STATE: `name`, `orders`, `percentage`, and `colorHex` (0xFF...... int).
// HOW:  `fromJson` parses the server dictionary using safe helper functions.
// ----------------------------------------------------------------------------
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

  // Factory constructor: turns JSON category data into a CakeCategoryStat.
  factory CakeCategoryStat.fromJson(Map<String, dynamic> json) {
    return CakeCategoryStat(
      name: (json['name'] ?? '').toString(),
      orders: parseJsonInt(json['orders']),
      percentage: parseJsonDouble(json['percentage']),
      // Turns a hex color string (like "#FF8A00") into a Flutter color integer.
      colorHex: parseJsonColorHex(json['color_hex']),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Represents one order waiting for payment/confirmation on the dashboard.
// WHY:  Supplies every field displayed inside each row of PendingConfirmationsCard.
// INPUTS/STATE: ID, customer name, phone, cake summary, fulfillment type,
//               scheduled slot, amount, and "received X ago" text.
// HOW:  `fromJson` checks alternate backend key names (like `order_number` vs
//       `id`) so it stays compatible even if field names vary slightly.
// ----------------------------------------------------------------------------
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

  // Factory constructor: converts JSON into a PendingOrderItem safely.
  factory PendingOrderItem.fromJson(Map<String, dynamic> json) {
    // Prefer readable 'order_number' (e.g. BB-1048), else fall back to 'id'.
    final orderRef = json['order_number'] ?? json['id'];
    // Check if the server already sent a friendly label like "8m ago".
    final rawReceived = json['received_ago'];
    // Use server's label if non-empty; otherwise compute it from 'created_at'.
    final receivedLabel = (rawReceived != null && rawReceived.toString().trim().isNotEmpty)
        ? rawReceived.toString().trim()
        : formatIsoRelative(json['created_at'], fallback: '');
    return PendingOrderItem(
      id: (orderRef ?? '').toString(),
      // Default to 'Customer' if the name field is missing.
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      // Accept either 'phone' or 'customer_phone' from the backend.
      phone: (json['phone'] ?? json['customer_phone'] ?? '').toString(),
      // Accept either 'cake_summary' or 'items_summary'.
      cakeSummary: (json['cake_summary'] ?? json['items_summary'] ?? '').toString(),
      // Notice the British spelling 'fulfilment_type' used by the backend API.
      fulfillmentType: FulfillmentType.fromApi(json['fulfilment_type']),
      // Accept either 'scheduled_slot' or 'requested_datetime'.
      scheduledSlot:
          (json['scheduled_slot'] ?? json['requested_datetime'] ?? '').toString(),
      // Accept either 'amount' or 'final_total' and parse safely as double.
      amount: parseJsonDouble(json['amount'] ?? json['final_total']),
      receivedAgo: receivedLabel,
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Represents a single notification card in the "Quick Alerts" panel.
// WHY:  Keeps alert title, description, timestamp, and urgency grouped cleanly.
// INPUTS/STATE: `id`, `title`, `subtitle`, `timeAgo`, and `severity`.
// HOW:  `fromJson` reads each JSON field with safe empty-string defaults.
// ----------------------------------------------------------------------------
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

  // Factory constructor: turns JSON alert data into a QuickAlertItem.
  factory QuickAlertItem.fromJson(Map<String, dynamic> json) {
    return QuickAlertItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      timeAgo: (json['time_ago'] ?? '').toString(),
      // Convert raw string severity into the AlertSeverity enum.
      severity: AlertSeverity.fromApi(json['severity']),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Summarizes pickups and deliveries for one upcoming day (Today/Tomorrow).
// WHY:  Feeds the "2-Day Fulfillment Snapshot" boxes inside AlertsAndScheduleCard.
// INPUTS/STATE: `dayLabel`, `pickups` count, `deliveries` count, and `nextSlot`.
// HOW:  `fromJson` parses strings and integers safely.
// ----------------------------------------------------------------------------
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

  // Factory constructor: parses one upcoming day's summary from JSON.
  factory UpcomingScheduleSummary.fromJson(Map<String, dynamic> json) {
    return UpcomingScheduleSummary(
      dayLabel: (json['day_label'] ?? '').toString(),
      pickups: parseJsonInt(json['pickups']),
      deliveries: parseJsonInt(json['deliveries']),
      nextSlot: (json['next_slot'] ?? '').toString(),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Represents one row in the "Recent Orders" table / mobile list.
// WHY:  Bundles everything needed to display a quick order summary row.
// INPUTS/STATE: Order ID, customer, cake, fulfillment/order/payment statuses,
//               scheduled date, and price.
// HOW:  `fromJson` reads raw values and converts status strings to enums.
// ----------------------------------------------------------------------------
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

  // Factory constructor: converts JSON into a RecentOrderRow object.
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

// ----------------------------------------------------------------------------
// WHAT: The master container holding EVERY piece of data for the Dashboard page.
// WHY:  So the entire dashboard loads in one single API call instead of 6 separate
//       requests, and every widget receives strongly-typed data from one object.
// INPUTS/STATE: KPI counts/amounts/deltas, 6 lists (chart points, categories,
//               pending orders, alerts, schedule, recent orders), and a flag
//               `isSampleData` telling whether this came from dummy data.
// HOW:  `fromJson` parses the top-level KPI numbers and converts every nested
//       JSON list into a typed Dart list via `.map(...fromJson).toList()`.
// ----------------------------------------------------------------------------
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
    // Defaults to true for sample/dummy objects; fromJson overrides to false.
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

  // Factory constructor: parses the entire /api/v1/dashboard/overview JSON.
  factory DashboardOverviewData.fromJson(Map<String, dynamic> json) {
    return DashboardOverviewData(
      // --- Top KPI summary numbers and comparison texts ---
      pendingConfirmationsCount: parseJsonInt(json['pending_confirmations_count']),
      ordersTodayCount: parseJsonInt(json['orders_today_count']),
      ordersTodayDeltaText: (json['orders_today_delta_text'] ?? '').toString(),
      twoDayPickupsCount: parseJsonInt(json['two_day_pickups_count']),
      twoDayDeliveriesCount: parseJsonInt(json['two_day_deliveries_count']),
      monthlyRevenue: parseJsonDouble(json['monthly_revenue']),
      monthlyRevenueDeltaText: (json['monthly_revenue_delta_text'] ?? '').toString(),
      pendingPaymentsAmount: parseJsonDouble(json['pending_payments_amount']),
      openInquiriesCount: parseJsonInt(json['open_inquiries_count']),
      // --- Nested JSON lists converted into lists of typed Dart objects ---
      // parseJsonMapList safely returns [] if the JSON key is null/missing.
      // .map(...fromJson) runs fromJson on every item; .toList() saves the list.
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
      // Mark explicitly as real server data since it came from JSON parsing.
      isSampleData: false,
    );
  }
}
