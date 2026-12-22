import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/network/api_helpers.dart';

enum OrdersStatus {
  pending('Pending', 'PENDING'),
  confirmed('Confirmed', 'CONFIRMED'),
  preparing('Preparing', 'PREPARING'),
  ready('Ready', 'READY'),
  dispatched('Dispatched', 'DISPATCHED'),
  completed('Completed', 'COMPLETED'),
  cancelled('Cancelled', 'CANCELLED');

  const OrdersStatus(this.label, this.apiValue);
  final String label;
  final String apiValue;

  static OrdersStatus fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toUpperCase();
    for (final s in OrdersStatus.values) {
      if (s.apiValue == normalized) return s;
    }
    return OrdersStatus.pending;
  }
}

enum OrderPaymentStatus {
  pending('Pending', 'PAYMENT_PENDING'),
  partial('Partial', 'PARTIAL'),
  paid('Paid', 'PAID'),
  refunded('Refunded', 'REFUNDED');

  const OrderPaymentStatus(this.label, this.apiValue);
  final String label;
  final String apiValue;

  static OrderPaymentStatus fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toUpperCase();
    if (normalized == 'PENDING' || normalized == 'PAYMENT_PENDING') {
      return OrderPaymentStatus.pending;
    }
    for (final s in OrderPaymentStatus.values) {
      if (s.apiValue == normalized) return s;
    }
    return OrderPaymentStatus.pending;
  }
}

enum OrderFulfillmentType {
  pickup('Pickup', 'pickup'),
  delivery('Delivery', 'delivery');

  const OrderFulfillmentType(this.label, this.apiValue);
  final String label;
  final String apiValue;

  static OrderFulfillmentType fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toLowerCase();
    if (normalized == 'delivery') return OrderFulfillmentType.delivery;
    return OrderFulfillmentType.pickup;
  }
}

/// All 12 Meta-approved WhatsApp Utility templates mapped to admin actions.
enum WhatsAppOrderTemplate {
  orderReceived('order_received', 'Order Received'),
  orderConfirmation('order_confirmation', 'Confirm Order'),
  paymentPending('payment_pending', 'Payment Reminder'),
  paymentReceived('payment_received', 'Mark Payment Received'),
  orderPreparing('order_preparing', 'Start Preparing'),
  orderReady('order_ready', 'Mark Ready'),
  pickupReminder('pickup_reminder', 'Send Pickup Reminder'),
  orderDispatched('order_dispatched', 'Dispatch'),
  orderModified('order_modified', 'Modify'),
  orderRescheduled('order_rescheduled', 'Reschedule'),
  orderCancelled('order_cancelled', 'Cancel'),
  refundProcessed('refund_processed', 'Refund');

  const WhatsAppOrderTemplate(this.templateName, this.actionLabel);
  final String templateName;
  final String actionLabel;
}

class OrderLineItem {
  const OrderLineItem({
    required this.productCode,
    required this.name,
    required this.selectedWeight,
    required this.quantity,
    required this.unitPrice,
    this._lineTotal,
  });

  final String productCode;
  final String name;
  final String selectedWeight;
  final int quantity;
  final double unitPrice;
  final double? _lineTotal;

  double get lineTotal => _lineTotal ?? (unitPrice * quantity);

  factory OrderLineItem.fromJson(Map<String, dynamic> json) {
    final qty = parseJsonInt(json['quantity'], fallback: 1);
    final unit = parseJsonDouble(
      json['unit_price_snapshot'] ?? json['unit_price'],
    );
    return OrderLineItem(
      productCode: (json['product_code'] ?? '').toString(),
      name: (json['product_name_snapshot'] ?? json['name'] ?? 'Item').toString(),
      selectedWeight: (json['selected_weight'] ?? '').toString(),
      quantity: qty,
      unitPrice: unit,
      lineTotal: json['line_total'] != null
          ? parseJsonDouble(json['line_total'])
          : unit * qty,
    );
  }
}

class CustomCakeReference {
  const CustomCakeReference({
    required this.requestCode,
    required this.flavour,
    this.photoCaptions = const [],
    this.imageAssets = const [],
    this.imageUrls = const [],
    this.notes = '',
  });

  final String requestCode;
  final String flavour;
  final List<String> photoCaptions;
  final List<String> imageAssets;
  final List<String> imageUrls;
  final String notes;

  int get totalPhotoCount => imageUrls.length + imageAssets.length;

  factory CustomCakeReference.fromJson(Map<String, dynamic> json) {
    return CustomCakeReference(
      requestCode: (json['request_code'] ?? '').toString(),
      flavour: (json['flavour'] ?? 'Custom Cake').toString(),
      photoCaptions: parseJsonStringList(json['photo_captions']),
      imageUrls: parseJsonStringList(json['image_urls']),
      notes: (json['notes'] ?? '').toString(),
    );
  }
}

class OrderTemplateEvent {
  const OrderTemplateEvent({
    required this.templateName,
    required this.actionLabel,
    required this.status,
    required this.sentAtLabel,
    this.note,
  });

  final String templateName;
  final String actionLabel;
  final String status; // queued_preview | sent | delivered | read | failed
  final String sentAtLabel;
  final String? note;

  factory OrderTemplateEvent.fromJson(Map<String, dynamic> json) {
    return OrderTemplateEvent(
      templateName: (json['template_name'] ?? '').toString(),
      actionLabel: (json['action_label'] ?? json['template_name'] ?? '').toString(),
      status: (json['status'] ?? 'sent').toString(),
      sentAtLabel: formatIsoDateTime(json['sent_at'], fallback: 'Just now'),
      note: json['note']?.toString(),
    );
  }
}

class OrderRecord {
  const OrderRecord({
    required this.id,
    required this.orderNumber,
    required this.customerName,
    required this.customerPhone,
    required this.items,
    required this.fulfillmentType,
    required this.scheduledDate,
    required this.scheduledSlot,
    required this.orderStatus,
    required this.paymentStatus,
    required this.subtotal,
    required this.finalTotal,
    required this.createdAtLabel,
    required this.updatedAtLabel,
    required this.templateHistory,
    this.customerId,
    this.additionalCharges = 0,
    this.discount = 0,
    this.deliveryAddress,
    this.requestedDatetime,
    this.orderSource = 'WhatsApp',
    this.deliveryPlaceLabel,
    this.deliveryMapsUrl,
    this.notes = '',
    this.cakeMessage = '',
    this.isEggless = false,
    this.amountPaid = 0,
    this.customCake,
  });

  final int id;
  final String orderNumber;
  final int? customerId;
  final String customerName;
  final String customerPhone;
  final List<OrderLineItem> items;
  final OrderFulfillmentType fulfillmentType;
  final String scheduledDate;
  final String scheduledSlot;
  final OrdersStatus orderStatus;
  final OrderPaymentStatus paymentStatus;
  final double subtotal;
  final double additionalCharges;
  final double discount;
  final double finalTotal;
  final String createdAtLabel;
  final String updatedAtLabel;
  final List<OrderTemplateEvent> templateHistory;
  final String orderSource;
  final String? deliveryAddress;
  final String? deliveryPlaceLabel;
  final String? deliveryMapsUrl;
  final String? requestedDatetime;
  final String notes;
  final String cakeMessage;
  final bool isEggless;
  final double amountPaid;
  final CustomCakeReference? customCake;

  factory OrderRecord.fromJson(Map<String, dynamic> json) {
    final (scheduledDate, scheduledSlot) =
        parseIsoDateAndSlot(json['requested_datetime']);
    final deliveryAddr = json['delivery_address']?.toString();
    final placeLabelRaw = json['delivery_place_label']?.toString();
    final placeLabel = (placeLabelRaw != null && placeLabelRaw.trim().isNotEmpty)
        ? placeLabelRaw.trim()
        : ((deliveryAddr != null && deliveryAddr.trim().isNotEmpty)
            ? deliveryAddr.trim()
            : null);

    return OrderRecord(
      id: parseJsonInt(json['id']),
      orderNumber: (json['order_number'] ?? '').toString(),
      customerId: json['customer_id'] == null
          ? null
          : parseJsonInt(json['customer_id']),
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      customerPhone: (json['customer_phone'] ?? '').toString(),
      items: parseJsonMapList(json['items'])
          .map(OrderLineItem.fromJson)
          .toList(),
      fulfillmentType: OrderFulfillmentType.fromApi(json['fulfilment_type']),
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      orderStatus: OrdersStatus.fromApi(json['order_status']),
      paymentStatus: OrderPaymentStatus.fromApi(json['payment_status']),
      subtotal: parseJsonDouble(json['subtotal']),
      additionalCharges: parseJsonDouble(json['additional_charges']),
      discount: parseJsonDouble(json['discount']),
      finalTotal: parseJsonDouble(json['final_total']),
      amountPaid: parseJsonDouble(json['amount_paid']),
      createdAtLabel: formatIsoDateTime(json['created_at']),
      updatedAtLabel: formatIsoRelative(json['updated_at']),
      templateHistory: parseJsonMapList(json['template_history'])
          .map(OrderTemplateEvent.fromJson)
          .toList(),
      orderSource: (json['order_source'] ?? 'WhatsApp').toString(),
      deliveryAddress: deliveryAddr,
      deliveryPlaceLabel: placeLabel,
      deliveryMapsUrl: json['delivery_maps_url']?.toString(),
      requestedDatetime: json['requested_datetime']?.toString(),
      notes: (json['notes'] ??
              (json['custom_cake'] is Map
                  ? (json['custom_cake'] as Map)['notes']
                  : null) ??
              '')
          .toString(),
      cakeMessage: (json['cake_message'] ?? '').toString(),
      isEggless: json['is_eggless'] == true,
      customCake: json['custom_cake'] is Map<String, dynamic>
          ? CustomCakeReference.fromJson(
              json['custom_cake'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  bool get isCustomCake => customCake != null;

  int get totalQuantity => items.fold(0, (sum, item) => sum + item.quantity);

  double get amountDue => (finalTotal - amountPaid).clamp(0, double.infinity);

  String get itemsSummary {
    if (items.isEmpty) return 'No items';
    final first = items.first;
    final base = '${first.name} (${first.selectedWeight})';
    if (items.length == 1) {
      return first.quantity > 1 ? '$base × ${first.quantity}' : base;
    }
    return '$base + ${items.length - 1} more';
  }

  String get scheduleLabel => '$scheduledDate · $scheduledSlot';

  OrderRecord copyWith({
    List<OrderLineItem>? items,
    OrderFulfillmentType? fulfillmentType,
    String? scheduledDate,
    String? scheduledSlot,
    OrdersStatus? orderStatus,
    OrderPaymentStatus? paymentStatus,
    double? subtotal,
    double? finalTotal,
    String? updatedAtLabel,
    List<OrderTemplateEvent>? templateHistory,
    String? deliveryPlaceLabel,
    String? deliveryMapsUrl,
    String? notes,
    String? cakeMessage,
    bool? isEggless,
    double? amountPaid,
  }) {
    return OrderRecord(
      id: id,
      orderNumber: orderNumber,
      customerId: customerId,
      customerName: customerName,
      customerPhone: customerPhone,
      items: items ?? this.items,
      fulfillmentType: fulfillmentType ?? this.fulfillmentType,
      scheduledDate: scheduledDate ?? this.scheduledDate,
      scheduledSlot: scheduledSlot ?? this.scheduledSlot,
      orderStatus: orderStatus ?? this.orderStatus,
      paymentStatus: paymentStatus ?? this.paymentStatus,
      subtotal: subtotal ?? this.subtotal,
      additionalCharges: additionalCharges,
      discount: discount,
      finalTotal: finalTotal ?? this.finalTotal,
      createdAtLabel: createdAtLabel,
      updatedAtLabel: updatedAtLabel ?? this.updatedAtLabel,
      templateHistory: templateHistory ?? this.templateHistory,
      orderSource: orderSource,
      deliveryAddress: deliveryAddress,
      deliveryPlaceLabel: deliveryPlaceLabel ?? this.deliveryPlaceLabel,
      deliveryMapsUrl: deliveryMapsUrl ?? this.deliveryMapsUrl,
      requestedDatetime: requestedDatetime,
      notes: notes ?? this.notes,
      cakeMessage: cakeMessage ?? this.cakeMessage,
      isEggless: isEggless ?? this.isEggless,
      amountPaid: amountPaid ?? this.amountPaid,
      customCake: customCake,
    );
  }
}

@immutable
class OrdersFilterState {
  const OrdersFilterState({
    this.searchQuery = '',
    this.statusFilter,
    this.paymentFilter,
    this.fulfillmentFilter,
    this.dateFilter,
  });

  final String searchQuery;
  final OrdersStatus? statusFilter;
  final OrderPaymentStatus? paymentFilter;
  final OrderFulfillmentType? fulfillmentFilter;
  final String? dateFilter; // YYYY-MM-DD or 'TBD'

  bool get hasActiveFilters =>
      searchQuery.trim().isNotEmpty ||
      statusFilter != null ||
      paymentFilter != null ||
      fulfillmentFilter != null ||
      dateFilter != null;

  OrdersFilterState copyWith({
    String? searchQuery,
    OrdersStatus? statusFilter,
    bool clearStatus = false,
    OrderPaymentStatus? paymentFilter,
    bool clearPayment = false,
    OrderFulfillmentType? fulfillmentFilter,
    bool clearFulfillment = false,
    String? dateFilter,
    bool clearDate = false,
  }) {
    return OrdersFilterState(
      searchQuery: searchQuery ?? this.searchQuery,
      statusFilter: clearStatus ? null : (statusFilter ?? this.statusFilter),
      paymentFilter:
          clearPayment ? null : (paymentFilter ?? this.paymentFilter),
      fulfillmentFilter: clearFulfillment
          ? null
          : (fulfillmentFilter ?? this.fulfillmentFilter),
      dateFilter: clearDate ? null : (dateFilter ?? this.dateFilter),
    );
  }
}
