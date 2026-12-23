// ============================================================================
// FILE OVERVIEW:
// This file is the "messenger" (data layer / Repository) between the Flutter
// Orders screens and the backend server.
// Think of it like a waiter who takes your request ("fetch all orders",
// "confirm order #1048", "cancel order"), walks to the kitchen (the backend
// API using Dio HTTP requests), and brings back clean OrderRecord objects.
// It defines:
//   1. `OrdersRepository`: an abstract contract listing every order action.
//   2. `ApiOrdersRepository`: the real live implementation using HTTP calls.
//   3. `SampleOrdersRepository`: a fake in-memory copy used ONLY for tests
//      and local UI previews without a running server.
// ============================================================================

// Dio is the HTTP client library used to make GET / PATCH / POST API calls.
import 'package:dio/dio.dart';

// Our app's configured Dio wrapper (base URL, auth headers, timeouts).
import 'package:bakebridge_admin/core/network/api_client.dart';
// Shared helpers for parsing JSON lists, formatting errors, and dates.
import 'package:bakebridge_admin/core/network/api_helpers.dart';
// Order data models and enums (OrderRecord, OrdersStatus, WhatsAppOrderTemplate).
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

// ----------------------------------------------------------------------------
// ABSTRACT CLASS: OrdersRepository
// WHAT: A contract/interface listing all 7 operations the Orders feature can do.
// WHY: Lets Riverpod providers and UI pages talk to "any OrdersRepository"
//      without caring whether data comes from the live server or fake test data.
// INPUTS/STATE: None — abstract classes only declare method signatures.
// HOW: Real classes (`ApiOrdersRepository` and `SampleOrdersRepository`) use
//      `implements OrdersRepository` and fill in the actual logic.
// ----------------------------------------------------------------------------
abstract class OrdersRepository {
  // Downloads and returns the full list of orders.
  Future<List<OrderRecord>> fetchOrders();

  // Moves an order to a new status (e.g., confirmed, preparing, ready, completed).
  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  });

  // Updates an order's payment status OR sends a payment reminder WhatsApp message.
  Future<OrderRecord> updateOrderPayment(
    int orderId, {
    required OrderPaymentStatus paymentStatus,
    bool sendReminder = false,
    String? note,
  });

  // Edits an order's total price and optionally date, address, or note.
  Future<OrderRecord> modifyOrder(
    int orderId, {
    required double finalTotal,
    String? requestedDatetime,
    String? deliveryAddress,
    String? note,
  });

  // Moves an order to a different pickup/delivery date and time slot.
  Future<OrderRecord> rescheduleOrder(
    int orderId, {
    required String requestedDatetime,
  });

  // Tells the backend to send the `pickup_reminder` WhatsApp template.
  Future<OrderRecord> sendPickupReminder(int orderId);

  // Cancels an order with an optional cancellation reason.
  Future<OrderRecord> cancelOrder(
    int orderId, {
    String? reason,
  });
}

// ----------------------------------------------------------------------------
// CLASS: ApiOrdersRepository
// WHAT: The REAL production repository that talks to BakeBridge's REST API.
// WHY: Keeps all network URLs, HTTP verbs (GET/PATCH/POST), JSON payloads, and
//      error translation in one place instead of scattering them in UI widgets.
// INPUTS/STATE: Takes an `ApiClient` (which holds the configured Dio instance).
// HOW: Every method is `async` (returns a Future because network calls take
//      time), uses `await` to wait for the server reply, parses JSON via
//      `OrderRecord.fromJson()`, and catches `DioException` to turn ugly
//      technical errors into readable messages via `mapApiDioError()`.
// ----------------------------------------------------------------------------
class ApiOrdersRepository implements OrdersRepository {
  // Constructor injecting the shared ApiClient dependency.
  const ApiOrdersRepository(this._apiClient);

  // Private reference to our configured HTTP client.
  final ApiClient _apiClient;

  // --------------------------------------------------------------------------
  // METHOD: fetchOrders
  // WHAT: Loads all orders from GET /api/v1/orders.
  // WHY: Feeds the Orders list page, dashboard badges, and detail page.
  // INPUTS/STATE: No arguments; uses `_apiClient.dio`.
  // HOW: Awaits a GET request expecting a JSON list, converts every map item
  //      into an OrderRecord, and translates any Dio network error.
  // --------------------------------------------------------------------------
  @override
  Future<List<OrderRecord>> fetchOrders() async {
    try {
      // Send HTTP GET request and pause (`await`) until the server replies.
      final response = await _apiClient.dio.get<List<dynamic>>('/api/v1/orders');
      // Convert the raw JSON array into a List<OrderRecord>.
      return parseJsonMapList(response.data)
          .map(OrderRecord.fromJson)
          .toList();
    } on DioException catch (e) {
      // Convert network/HTTP failures (timeout, 401, 500) into a clean ApiException.
      throw mapApiDioError(e, fallback: 'Unable to load orders.');
    }
  }

  // --------------------------------------------------------------------------
  // METHOD: updateOrderStatus
  // WHAT: Updates an order's stage via PATCH /api/v1/orders/{id}/status.
  // WHY: Used for Confirm, Start Preparing, Mark Ready, Dispatch, and Delivered.
  //      The backend also triggers the matching WhatsApp template notification.
  // INPUTS/STATE: orderId (DB id), required status enum, optional reason text.
  // HOW: Sends a JSON body with `status` (and `reason` only if non-empty),
  //      then parses and returns the updated OrderRecord from the server.
  // --------------------------------------------------------------------------
  @override
  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  }) async {
    try {
      // HTTP PATCH updates just the status field of one specific order.
      final response = await _apiClient.dio.patch<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/status',
        data: {
          // Send the exact uppercase API code (e.g., 'CONFIRMED').
          'status': status.apiValue,
          // Collection-if: only include `reason` key when text was provided.
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        },
      );
      // Validate non-null body and convert JSON back into OrderRecord.
      return _parseOrderResponse(response.data, 'Unable to update order status.');
    } on DioException catch (e) {
      // Turn Dio error into a user-friendly ApiException message.
      throw mapApiDioError(e, fallback: 'Unable to update order status.');
    }
  }

  // --------------------------------------------------------------------------
  // METHOD: updateOrderPayment
  // WHAT: Updates payment status OR sends a payment reminder via PATCH.
  // WHY: Handles 3 actions through one endpoint: Payment Reminder, Mark Paid,
  //      and Refund Processed (plus their WhatsApp templates on the backend).
  // INPUTS/STATE: orderId, paymentStatus enum, sendReminder flag, optional note.
  // HOW: Sends `payment_status`, `send_reminder`, and optional `note` to
  //      `/api/v1/orders/{id}/payment`, then returns the updated OrderRecord.
  // --------------------------------------------------------------------------
  @override
  Future<OrderRecord> updateOrderPayment(
    int orderId, {
    required OrderPaymentStatus paymentStatus,
    bool sendReminder = false,
    String? note,
  }) async {
    try {
      // PATCH the order's payment record on the server.
      final response = await _apiClient.dio.patch<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/payment',
        data: {
          // Send exact backend code (e.g., 'PAID' or 'REFUNDED').
          'payment_status': paymentStatus.apiValue,
          // Tells backend whether to send `payment_pending` reminder message.
          'send_reminder': sendReminder,
          // Include note only if non-empty (e.g., UPI ref number).
          if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to update payment status.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to update payment status.');
    }
  }

  // --------------------------------------------------------------------------
  // METHOD: modifyOrder
  // WHAT: Saves edited order details (total, date/time, address, note) via POST.
  // WHY: Lets the bakery adjust price/cake message/notes after ordering and
  //      triggers the `order_modified` WhatsApp template.
  // INPUTS/STATE: orderId, finalTotal, optional requestedDatetime/address/note.
  // HOW: Sends only provided optional fields to `/api/v1/orders/{id}/modify`
  //      and returns the refreshed OrderRecord.
  // --------------------------------------------------------------------------
  @override
  Future<OrderRecord> modifyOrder(
    int orderId, {
    required double finalTotal,
    String? requestedDatetime,
    String? deliveryAddress,
    String? note,
  }) async {
    try {
      // POST the modified values to the backend.
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/modify',
        data: {
          'final_total': finalTotal,
          // Only attach optional fields if they actually contain text.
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

  // --------------------------------------------------------------------------
  // METHOD: rescheduleOrder
  // WHAT: Changes an order's pickup/delivery date & time via POST.
  // WHY: Updates the schedule on the backend and sends `order_rescheduled`
  //      to the customer on WhatsApp.
  // INPUTS/STATE: orderId and formatted `requestedDatetime` string.
  // HOW: Posts `requested_datetime` to `/api/v1/orders/{id}/reschedule` and
  //      parses the returned OrderRecord.
  // --------------------------------------------------------------------------
  @override
  Future<OrderRecord> rescheduleOrder(
    int orderId, {
    required String requestedDatetime,
  }) async {
    try {
      // Send the rescheduled date/time string to the server.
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

  // --------------------------------------------------------------------------
  // METHOD: sendPickupReminder
  // WHAT: Triggers a pickup reminder WhatsApp message for a ready order.
  // WHY: Reminds customers who ordered store pickup to come collect their cake.
  // INPUTS/STATE: orderId only (no request body needed).
  // HOW: Posts to `/api/v1/orders/{id}/pickup-reminder` and returns the updated
  //      order (including the new template history entry).
  // --------------------------------------------------------------------------
  @override
  Future<OrderRecord> sendPickupReminder(int orderId) async {
    try {
      // Trigger the pickup reminder endpoint.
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

  // --------------------------------------------------------------------------
  // METHOD: cancelOrder
  // WHAT: Cancels an order on the backend via POST /api/v1/orders/{id}/cancel.
  // WHY: Marks status as CANCELLED and fires the `order_cancelled` template.
  // INPUTS/STATE: orderId and optional `reason` string.
  // HOW: Posts optional reason text and converts the reply to OrderRecord.
  // --------------------------------------------------------------------------
  @override
  Future<OrderRecord> cancelOrder(
    int orderId, {
    String? reason,
  }) async {
    try {
      // Send the cancellation request with optional reason.
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/orders/$orderId/cancel',
        data: {
          // Omit reason completely if blank so JSON stays clean.
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        },
      );
      return _parseOrderResponse(response.data, 'Unable to cancel order.');
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to cancel order.');
    }
  }

  // --------------------------------------------------------------------------
  // HELPER: _parseOrderResponse (private)
  // WHAT: Checks that the server sent back a JSON object and converts it.
  // WHY: Avoids repeating `if (data == null) throw ApiException(...)` in all
  //      6 mutation methods above.
  // INPUTS/STATE: nullable JSON map `data` and a friendly `fallback` message.
  // HOW: Throws ApiException if null, else calls `OrderRecord.fromJson(data)`.
  // --------------------------------------------------------------------------
  OrderRecord _parseOrderResponse(Map<String, dynamic>? data, String fallback) {
    // Guard against an unexpectedly empty server response.
    if (data == null) {
      throw ApiException(fallback);
    }
    // Convert raw JSON map into a strongly-typed OrderRecord.
    return OrderRecord.fromJson(data);
  }
}

// ----------------------------------------------------------------------------
// CLASS: SampleOrdersRepository
// WHAT: A fake, in-memory version of `OrdersRepository` filled with realistic
//       demo bakery orders (Aarav Patel, Priya Sharma, Devanshi Mehta, etc.).
// WHY: Lets developers run automated widget tests and preview the UI locally
//      without needing the backend database or WhatsApp API running.
// INPUTS/STATE: `_orders` is a mutable in-memory List seeded by `_seedOrders()`.
// HOW: Every action finds the order by ID, creates a modified copy with a fake
//      `'queued_preview'` WhatsApp template event prepended to history, saves
//      it back into `_orders`, and returns it immediately.
// ----------------------------------------------------------------------------
/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleOrdersRepository implements OrdersRepository {
  // Initializes `_orders` with the hardcoded list of demo bakery orders.
  SampleOrdersRepository() : _orders = _seedOrders();

  // In-memory "fake database table" holding the current demo orders.
  final List<OrderRecord> _orders;

  // Returns a read-only snapshot so callers cannot accidentally mutate `_orders`.
  @override
  Future<List<OrderRecord>> fetchOrders() async {
    return List<OrderRecord>.unmodifiable(_orders);
  }

  // Formats the current clock time as "Today, 3:05 PM" for fake history logs.
  String _nowLabel() {
    final now = DateTime.now();
    // Convert 24-hour clock (0..23) into 12-hour clock (1..12).
    final hour12 = now.hour == 0 ? 12 : (now.hour > 12 ? now.hour - 12 : now.hour);
    // Ensure single-digit minutes show a leading zero (e.g., "05").
    final minute = now.minute.toString().padLeft(2, '0');
    final period = now.hour >= 12 ? 'PM' : 'AM';
    return 'Today, $hour12:$minute $period';
  }

  // Prepends a fake WhatsApp template event (using our 12-template enum) onto
  // an order's history list and refreshes `updatedAtLabel` to "Just now".
  OrderRecord _appendEvent(
    OrderRecord order,
    WhatsAppOrderTemplate template, {
    String? note,
  }) {
    // Build the simulated WhatsApp message log item.
    final event = OrderTemplateEvent(
      templateName: template.templateName,
      actionLabel: template.actionLabel,
      status: 'queued_preview',
      sentAtLabel: _nowLabel(),
      note: note,
    );
    // Insert the newest event at index 0 using the spread operator (`...`).
    return order.copyWith(
      updatedAtLabel: 'Just now',
      templateHistory: [event, ...order.templateHistory],
    );
  }

  // Finds an order by ID, runs the `updater` callback to transform it, saves
  // the new copy back into `_orders`, and returns it.
  OrderRecord _replace(int orderId, OrderRecord Function(OrderRecord) updater) {
    // Locate the matching order's position in the list (-1 if missing).
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) {
      throw ApiException('Order $orderId not found.');
    }
    // Create the updated copy and store it in place of the old one.
    final updated = updater(_orders[idx]);
    _orders[idx] = updated;
    return updated;
  }

  // Simulates changing order status and picks the matching WhatsApp template.
  @override
  Future<OrderRecord> updateOrderStatus(
    int orderId, {
    required OrdersStatus status,
    String? reason,
  }) async {
    // Map each status change to the right Meta-approved WhatsApp template.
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

  // Simulates either sending a payment reminder OR recording paid/refunded status.
  @override
  Future<OrderRecord> updateOrderPayment(
    int orderId, {
    required OrderPaymentStatus paymentStatus,
    bool sendReminder = false,
    String? note,
  }) async {
    // If just reminding, keep payment status unchanged and log payment_pending.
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
    // Decide between refund_processed and payment_received templates.
    final isRefund = paymentStatus == OrderPaymentStatus.refunded;
    final template = isRefund
        ? WhatsAppOrderTemplate.refundProcessed
        : WhatsAppOrderTemplate.paymentReceived;
    return _replace(
      orderId,
      (o) => _appendEvent(
        o.copyWith(
          paymentStatus: paymentStatus,
          // Reset amountPaid to 0 on refund, or set to full total when marked paid.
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

  // Simulates editing total/notes/address and logs the `order_modified` template.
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

  // Simulates rescheduling an order and logs `order_rescheduled`.
  @override
  Future<OrderRecord> rescheduleOrder(
    int orderId, {
    required String requestedDatetime,
  }) async {
    // Split the requested date/time back into display date and slot labels.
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

  // Simulates sending the `pickup_reminder` template for a pickup order.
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

  // Simulates cancelling an order, appending the reason into notes, and logging it.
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
          // Append "Cancelled: <reason>" on a new line if old notes exist.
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

  // Public wrapper so tests can access a fresh copy of the demo seed orders.
  static List<OrderRecord> seedOrders() => _seedOrders();

  // Returns 8 realistic sample orders covering every stage (Pending, Custom
  // Cake, Confirmed partial/paid, Preparing, Ready, Dispatched, Cancelled).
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
