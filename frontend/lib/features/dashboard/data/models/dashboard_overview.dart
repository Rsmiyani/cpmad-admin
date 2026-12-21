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
}

enum OrderStatus {
  pending('Pending'),
  confirmed('Confirmed'),
  preparing('Preparing'),
  ready('Ready'),
  dispatched('Dispatched'),
  cancelled('Cancelled');

  const OrderStatus(this.label);
  final String label;
}

enum PaymentStatus {
  paid('Paid'),
  partial('Partial'),
  pending('Pending');

  const PaymentStatus(this.label);
  final String label;
}

enum AlertSeverity { info, warning, urgent }

class OrdersTimeSeriesPoint {
  const OrdersTimeSeriesPoint({
    required this.label,
    required this.orders,
    required this.revenue,
  });

  final String label;
  final int orders;
  final double revenue;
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
}
