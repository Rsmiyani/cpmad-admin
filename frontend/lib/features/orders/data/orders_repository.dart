import 'package:dio/dio.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

abstract class OrdersRepository {
  Future<List<OrderRecord>> fetchOrders();

  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  });

  Future<OrderRecord> updateOrderPayment(
    int orderId, {
    required OrderPaymentStatus paymentStatus,
    bool sendReminder = false,
    String? note,
  });

  Future<OrderRecord> modifyOrder(
    int orderId, {
    required double finalTotal,
    String? requestedDatetime,
    String? deliveryAddress,
    String? note,
  });

  Future<OrderRecord> rescheduleOrder(
    int orderId, {
    required String requestedDatetime,
  });

  Future<OrderRecord> sendPickupReminder(int orderId);

  Future<OrderRecord> cancelOrder(
    int orderId, {
    String? reason,
  });
}

class ApiOrdersRepository implements OrdersRepository {
  const ApiOrdersRepository(this._apiClient);

  final ApiClient _apiClient;

  @override
  Future<List<OrderRecord>> fetchOrders() async {
    try {
      final response = await _apiClient.dio.get<List<dynamic>>('/api/v1/orders');
      return parseJsonMapList(response.data)
          .map(OrderRecord.fromJson)
          .toList();
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to load orders.');
    }
  }

  @override
  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  }) async {
    try {
      final response = await _apiClient.dio.patch<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/status',
        data: {
          'status': status.apiValue,
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to update order status.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to update order status.');
    }
  }

  @override
  Future<OrderRecord> updateOrderPayment(
    int orderId, {
    required OrderPaymentStatus paymentStatus,
    bool sendReminder = false,
    String? note,
  }) async {
    try {
      final response = await _apiClient.dio.patch<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/payment',
        data: {
          'payment_status': paymentStatus.apiValue,
          'send_reminder': sendReminder,
          if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to update payment status.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to update payment status.');
    }
  }

  @override
  Future<OrderRecord> modifyOrder(
    int orderId, {
    required double finalTotal,
    String? requestedDatetime,
    String? deliveryAddress,
    String? note,
  }) async {
    try {
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/modify',
        data: {
          'final_total': finalTotal,
          if (requestedDatetime != null && requestedDatetime.trim().isNotEmpty)
            'requested_datetime': requestedDatetime.trim(),
          if (deliveryAddress != null && deliveryAddress.trim().isNotEmpty)
            'delivery_address': deliveryAddress.trim(),
          if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to modify order.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to modify order.');
    }
  }

  @override
  Future<OrderRecord> rescheduleOrder(
    int orderId, {
    required String requestedDatetime,
  }) async {
    try {
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/reschedule',
        data: {
          'requested_datetime': requestedDatetime.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to reschedule order.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to reschedule order.');
    }
  }

  @override
  Future<OrderRecord> sendPickupReminder(int orderId) async {
    try {
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/pickup-reminder',
      );
      return _parseOrderResponse(
        response.data,
        'Unable to send pickup reminder.',
      );
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to send pickup reminder.');
    }
  }

  @override
  Future<OrderRecord> cancelOrder(
    int orderId, {
    String? reason,
  }) async {
    try {
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/cancel',
        data: {
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to cancel order.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to cancel order.');
    }
  }

  OrderRecord _parseOrderResponse(Map<String, dynamic>? data, String fallback) {
    if (data == null) {
      throw ApiException(fallback);
    }
    return OrderRecord.fromJson(data);
  }
}

/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleOrdersRepository implements OrdersRepository {
  SampleOrdersRepository() : _orders = _seedOrders();

  final List<OrderRecord> _orders;

  @override
  Future<List<OrderRecord>> fetchOrders() async {
    return List<OrderRecord>.unmodifiable(_orders);
  }

  String _nowLabel() {
    final now = DateTime.now();
    final hour12 = now.hour == 0 ? 12 : (now.hour > 12 ? now.hour - 12 : now.hour);
    final minute = now.minute.toString().padLeft(2, '0');
    final period = now.hour >= 12 ? 'PM' : 'AM';
    return 'Today, $hour12:$minute $period';
  }

  OrderRecord _appendEvent(
    OrderRecord order,
    WhatsAppOrderTemplate template, {
    String? note,
  }) {
    final event = OrderTemplateEvent(
      templateName: template.templateName,
      actionLabel: template.actionLabel,
      status: 'queued_preview',
      sentAtLabel: _nowLabel(),
      note: note,
    );
    return order.copyWith(
      updatedAtLabel: 'Just now',
      templateHistory: [event, ...order.templateHistory],
    );
  }

  OrderRecord _replace(int orderId, OrderRecord Function(OrderRecord) updater) {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) {
      throw ApiException('Order $orderId not found.');
    }
    final updated = updater(_orders[idx]);
    _orders[idx] = updated;
    return updated;
  }

  @override
  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  }) async {
    final template = switch (status) {
      OrdersStatus.confirmed => WhatsAppOrderTemplate.orderConfirmation,
      OrdersStatus.preparing => WhatsAppOrderTemplate.orderPreparing,
      OrdersStatus.ready => WhatsAppOrderTemplate.orderReady,
      OrdersStatus.dispatched => WhatsAppOrderTemplate.orderDispatched,
      OrdersStatus.cancelled => WhatsAppOrderTemplate.orderCancelled,
      _ => WhatsAppOrderTemplate.orderModified,
    };
    return _replace(
      orderId,
      (o) => _appendEvent(o.copyWith(orderStatus: status), template, note: reason),
    );
  }

  @override
  Future<OrderRecord> updateOrderPayment(
    int orderId, {
    required OrderPaymentStatus paymentStatus,
    bool sendReminder = false,
    String? note,
  }) async {
    if (sendReminder) {
      return _replace(
        orderId,
        (o) => _appendEvent(
          o,
          WhatsAppOrderTemplate.paymentPending,
          note: note ?? 'Reminder sent for balance due',
        ),
      );
    }
    final isRefund = paymentStatus == OrderPaymentStatus.refunded;
    final template = isRefund
        ? WhatsAppOrderTemplate.refundProcessed
        : WhatsAppOrderTemplate.paymentReceived;
    return _replace(
      orderId,
      (o) => _appendEvent(
        o.copyWith(
          paymentStatus: paymentStatus,
          amountPaid: isRefund
              ? 0
              : (paymentStatus == OrderPaymentStatus.paid
                  ? o.finalTotal
                  : o.amountPaid),
        ),
        template,
        note: note,
      ),
    );
  }

  @override
  Future<OrderRecord> modifyOrder(
    int orderId, {
    required double finalTotal,
    String? requestedDatetime,
    String? deliveryAddress,
    String? note,
  }) async {
    return _replace(
      orderId,
      (o) => _appendEvent(
        o.copyWith(
          finalTotal: finalTotal,
          subtotal: finalTotal,
          notes: note == null ? o.notes : note.trim(),
          deliveryPlaceLabel: deliveryAddress ?? o.deliveryPlaceLabel,
        ),
        WhatsAppOrderTemplate.orderModified,
        note: note ?? 'Details / total updated',
      ),
    );
  }

  @override
  Future<OrderRecord> rescheduleOrder(
    int orderId, {
    required String requestedDatetime,
  }) async {
    final (dateLabel, slotLabel) = parseIsoDateAndSlot(requestedDatetime);
    return _replace(
      orderId,
      (o) => _appendEvent(
        o.copyWith(
          scheduledDate: dateLabel,
          scheduledSlot: slotLabel,
        ),
        WhatsAppOrderTemplate.orderRescheduled,
        note: '$dateLabel · $slotLabel',
      ),
    );
  }

  @override
  Future<OrderRecord> sendPickupReminder(int orderId) async {
    return _replace(
      orderId,
      (o) => _appendEvent(
        o,
        WhatsAppOrderTemplate.pickupReminder,
        note: 'Slot: ${o.scheduleLabel}',
      ),
    );
  }

  @override
  Future<OrderRecord> cancelOrder(
    int orderId, {
    String? reason,
  }) async {
    final trimmed = (reason ?? '').trim();
    return _replace(
      orderId,
      (o) => _appendEvent(
        o.copyWith(
          orderStatus: OrdersStatus.cancelled,
          notes: trimmed.isEmpty
              ? o.notes
              : (o.notes.isEmpty
                  ? 'Cancelled: $trimmed'
                  : '${o.notes}\nCancelled: $trimmed'),
        ),
        WhatsAppOrderTemplate.orderCancelled,
        note: trimmed.isEmpty ? null : trimmed,
      ),
    );
  }

  static List<OrderRecord> seedOrders() => _seedOrders();

  static List<OrderRecord> _seedOrders() {
    return [
      const OrderRecord(
        id: 1048,
        orderNumber: 'BB-1048',
        customerName: 'Aarav Patel',
        customerPhone: '+91 98250 11234',
        orderStatus: OrdersStatus.pending,
        paymentStatus: OrderPaymentStatus.pending,
        fulfillmentType: OrderFulfillmentType.delivery,
        scheduledDate: 'Today',
        scheduledSlot: '6:30 PM – 7:30 PM',
        deliveryPlaceLabel: 'Navrangpura Home, Ahmedabad',
        deliveryMapsUrl: 'https://www.google.com/maps?q=23.0225,72.5714',
        cakeMessage: 'Happy Birthday Aarohi!',
        notes: 'Please keep frosting lightly sweet and include 1 golden topper.',
        isEggless: true,
        subtotal: 1850,
        finalTotal: 1850,
        amountPaid: 0,
        createdAtLabel: '22 Dec, 2:14 PM',
        updatedAtLabel: '8m ago',
        items: [
          OrderLineItem(
            productCode: 'GK-01',
            name: 'Chocolate Truffle',
            selectedWeight: '1.5 KG',
            quantity: 1,
            unitPrice: 1850,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_received',
            actionLabel: 'Order Received',
            status: 'read',
            sentAtLabel: '22 Dec, 2:14 PM',
          ),
        ],
      ),
      const OrderRecord(
        id: 1047,
        orderNumber: 'BB-1047',
        customerName: 'Priya Sharma',
        customerPhone: '+91 98981 44520',
        orderStatus: OrdersStatus.pending,
        paymentStatus: OrderPaymentStatus.pending,
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: 'Tomorrow',
        scheduledSlot: '11:00 AM',
        cakeMessage: 'Happy 10th Anniversary Mom & Dad',
        notes: 'Custom two-tier pastel rose design from WhatsApp reference.',
        isEggless: true,
        subtotal: 2900,
        finalTotal: 2900,
        amountPaid: 0,
        createdAtLabel: '22 Dec, 1:52 PM',
        updatedAtLabel: '24m ago',
        customCake: CustomCakeReference(
          requestCode: 'BB-CUSTOM-2A6137',
          flavour: 'Red Velvet',
          photoCaptions: ['Soft blush buttercream with fresh roses and pearls'],
          imageAssets: [
            'assets/images/cat-anniversary.webp',
            'assets/images/cat-birthday.webp',
          ],
        ),
        items: [
          OrderLineItem(
            productCode: 'CUSTOM',
            name: 'Floral Anniversary Tier',
            selectedWeight: '2 KG',
            quantity: 1,
            unitPrice: 2900,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_received',
            actionLabel: 'Order Received',
            status: 'delivered',
            sentAtLabel: '22 Dec, 1:52 PM',
          ),
        ],
      ),
      const OrderRecord(
        id: 1046,
        orderNumber: 'BB-1046',
        customerName: 'Devanshi Mehta',
        customerPhone: '+91 97123 77890',
        orderStatus: OrdersStatus.confirmed,
        paymentStatus: OrderPaymentStatus.partial,
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: 'Tomorrow',
        scheduledSlot: '4:00 PM',
        cakeMessage: 'Cheers to 21!',
        notes: 'Advance ₹500 received via UPI. Balance on pickup.',
        isEggless: false,
        subtotal: 1150,
        finalTotal: 1150,
        amountPaid: 500,
        createdAtLabel: '22 Dec, 12:30 PM',
        updatedAtLabel: '42m ago',
        items: [
          OrderLineItem(
            productCode: 'GK-39',
            name: 'Black Forest Classic',
            selectedWeight: '1 KG',
            quantity: 1,
            unitPrice: 1150,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_received',
            actionLabel: 'Order Received',
            status: 'read',
            sentAtLabel: '22 Dec, 12:30 PM',
          ),
          OrderTemplateEvent(
            templateName: 'order_confirmation',
            actionLabel: 'Confirm Order',
            status: 'read',
            sentAtLabel: '22 Dec, 12:36 PM',
          ),
          OrderTemplateEvent(
            templateName: 'payment_pending',
            actionLabel: 'Payment Reminder',
            status: 'sent',
            sentAtLabel: '22 Dec, 1:05 PM',
            note: 'Balance ₹650 pending',
          ),
        ],
      ),
      const OrderRecord(
        id: 1045,
        orderNumber: 'BB-1045',
        customerName: 'Neha Desai',
        customerPhone: '+91 98790 66211',
        orderStatus: OrdersStatus.confirmed,
        paymentStatus: OrderPaymentStatus.paid,
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: 'Today',
        scheduledSlot: '7:00 PM',
        cakeMessage: 'Happy Anniversary',
        notes: 'Include knife & 2 sparkle candles.',
        isEggless: true,
        subtotal: 3200,
        finalTotal: 3200,
        amountPaid: 3200,
        createdAtLabel: '22 Dec, 10:12 AM',
        updatedAtLabel: '1h ago',
        items: [
          OrderLineItem(
            productCode: 'GK-76',
            name: 'Rose Buttercream Anniversary',
            selectedWeight: '2 KG',
            quantity: 1,
            unitPrice: 3200,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_received',
            actionLabel: 'Order Received',
            status: 'read',
            sentAtLabel: '22 Dec, 10:12 AM',
          ),
          OrderTemplateEvent(
            templateName: 'order_confirmation',
            actionLabel: 'Confirm Order',
            status: 'read',
            sentAtLabel: '22 Dec, 10:18 AM',
          ),
          OrderTemplateEvent(
            templateName: 'payment_received',
            actionLabel: 'Mark Payment Received',
            status: 'read',
            sentAtLabel: '22 Dec, 10:40 AM',
          ),
        ],
      ),
      const OrderRecord(
        id: 1044,
        orderNumber: 'BB-1044',
        customerName: 'Rohan Joshi',
        customerPhone: '+91 99044 23876',
        orderStatus: OrdersStatus.preparing,
        paymentStatus: OrderPaymentStatus.partial,
        fulfillmentType: OrderFulfillmentType.delivery,
        scheduledDate: 'Today',
        scheduledSlot: '8:00 PM – 9:00 PM',
        deliveryPlaceLabel: 'CG Road Flat, Ahmedabad',
        deliveryMapsUrl: 'https://maps.app.goo.gl/custom123',
        cakeMessage: 'Best Dad Ever',
        notes: 'Extra dark chocolate shavings on top.',
        isEggless: false,
        subtotal: 1250,
        finalTotal: 1250,
        amountPaid: 600,
        createdAtLabel: '22 Dec, 9:05 AM',
        updatedAtLabel: '35m ago',
        items: [
          OrderLineItem(
            productCode: 'GK-89',
            name: 'Black Forest Drip',
            selectedWeight: '1 KG',
            quantity: 1,
            unitPrice: 1250,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_confirmation',
            actionLabel: 'Confirm Order',
            status: 'read',
            sentAtLabel: '22 Dec, 9:15 AM',
          ),
          OrderTemplateEvent(
            templateName: 'order_preparing',
            actionLabel: 'Start Preparing',
            status: 'delivered',
            sentAtLabel: '22 Dec, 1:40 PM',
          ),
        ],
      ),
      const OrderRecord(
        id: 1043,
        orderNumber: 'BB-1043',
        customerName: 'Kavya Nair',
        customerPhone: '+91 96870 33109',
        orderStatus: OrdersStatus.ready,
        paymentStatus: OrderPaymentStatus.paid,
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: 'Today',
        scheduledSlot: '4:30 PM',
        cakeMessage: 'Happy Birthday Kavya',
        notes: 'Customer requested box ribbon in pink.',
        isEggless: true,
        subtotal: 2150,
        finalTotal: 2150,
        amountPaid: 2150,
        createdAtLabel: '21 Dec, 6:40 PM',
        updatedAtLabel: '18m ago',
        items: [
          OrderLineItem(
            productCode: 'GK-124',
            name: 'Birthday Berry Tier',
            selectedWeight: '1.5 KG',
            quantity: 1,
            unitPrice: 2150,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_ready',
            actionLabel: 'Mark Ready',
            status: 'read',
            sentAtLabel: '22 Dec, 2:00 PM',
          ),
          OrderTemplateEvent(
            templateName: 'pickup_reminder',
            actionLabel: 'Send Pickup Reminder',
            status: 'delivered',
            sentAtLabel: '22 Dec, 2:10 PM',
          ),
        ],
      ),
      const OrderRecord(
        id: 1042,
        orderNumber: 'BB-1042',
        customerName: 'Siddharth Shah',
        customerPhone: '+91 94260 55412',
        orderStatus: OrdersStatus.dispatched,
        paymentStatus: OrderPaymentStatus.paid,
        fulfillmentType: OrderFulfillmentType.delivery,
        scheduledDate: 'Today',
        scheduledSlot: '3:45 PM – 4:15 PM',
        deliveryPlaceLabel: 'Satellite Society Gate 2, Ahmedabad',
        deliveryMapsUrl: 'https://www.google.com/maps?q=23.0301,72.5175',
        cakeMessage: 'Congratulations!',
        notes: '2 identical cakes for office celebration.',
        isEggless: true,
        subtotal: 3100,
        finalTotal: 3100,
        amountPaid: 3100,
        createdAtLabel: '21 Dec, 4:15 PM',
        updatedAtLabel: '12m ago',
        items: [
          OrderLineItem(
            productCode: 'GK-125',
            name: 'Belgian Dark Chocolate',
            selectedWeight: '1 KG',
            quantity: 2,
            unitPrice: 1550,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_dispatched',
            actionLabel: 'Dispatch',
            status: 'read',
            sentAtLabel: '22 Dec, 2:15 PM',
          ),
        ],
      ),
      const OrderRecord(
        id: 1040,
        orderNumber: 'BB-1040',
        customerName: 'Meera Kulkarni',
        customerPhone: '+91 98241 90876',
        orderStatus: OrdersStatus.cancelled,
        paymentStatus: OrderPaymentStatus.refunded,
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: '21 Dec',
        scheduledSlot: '5:00 PM',
        cakeMessage: 'Happy Birthday!',
        notes: 'Customer cancelled due to travel change. Refunded via UPI.',
        isEggless: true,
        subtotal: 950,
        finalTotal: 950,
        amountPaid: 0,
        createdAtLabel: '20 Dec, 3:20 PM',
        updatedAtLabel: 'Yesterday',
        items: [
          OrderLineItem(
            productCode: 'GK-30',
            name: 'Classic Pineapple Fresh Cream',
            selectedWeight: '1 KG',
            quantity: 1,
            unitPrice: 950,
          ),
        ],
        templateHistory: [
          OrderTemplateEvent(
            templateName: 'order_cancelled',
            actionLabel: 'Cancel',
            status: 'read',
            sentAtLabel: '20 Dec, 7:10 PM',
          ),
          OrderTemplateEvent(
            templateName: 'refund_processed',
            actionLabel: 'Refund',
            status: 'read',
            sentAtLabel: '20 Dec, 7:45 PM',
          ),
        ],
      ),
    ];
  }
}
