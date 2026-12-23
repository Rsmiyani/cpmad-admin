// ============================================================================
// FILE OVERVIEW:
// This file is the "blueprint" (data model) for every BakeBridge order.
// Think of it like a blank order form with labeled boxes for order ID,
// customer name, cakes ordered, price, delivery slot, payment status, etc.
// Whenever the backend server sends raw JSON text, this file converts it into
// neat, strongly-typed Dart objects that the Orders list and Order Detail
// screens can safely display without typos.
// ============================================================================

// Gives us Flutter's @immutable annotation so Flutter knows filter objects
// should not be secretly changed in place.
import 'package:flutter/material.dart';

// Shared helper functions that safely convert raw JSON values (numbers,
// dates, lists) into Dart types without crashing the app.
import 'package:bakebridge_admin/core/network/api_helpers.dart';

// ----------------------------------------------------------------------------
// ENUM: OrdersStatus
// WHAT: A fixed list of all possible stages a cake order can be in.
// WHY: Prevents spelling mistakes (like "pennding" vs "pending") and keeps
//      the admin UI label in sync with the exact word the backend expects.
// INPUTS/STATE: Each value stores two strings:
//   - label: Friendly text shown to the bakery owner (e.g., "Preparing").
//   - apiValue: Exact uppercase code the backend API sends/expects.
// HOW: `fromApi()` normalizes incoming backend text and matches it to one of
//      these 7 stages; if anything unknown arrives, it safely falls back to
//      `pending` so the app never crashes.
// ----------------------------------------------------------------------------
enum OrdersStatus {
  // Customer placed the order; waiting for bakery owner to confirm.
  pending('Pending', 'PENDING'),
  // Owner accepted the order; waiting for payment (if unpaid) or baking.
  confirmed('Confirmed', 'CONFIRMED'),
  // Bakers are actively making the cake.
  preparing('Preparing', 'PREPARING'),
  // Cake is finished and waiting for customer pickup or rider dispatch.
  ready('Ready', 'READY'),
  // Cake has left the bakery with a delivery rider.
  dispatched('Dispatched', 'DISPATCHED'),
  // Order is fully handed over / delivered (hidden from default active list).
  completed('Completed', 'COMPLETED'),
  // Order was called off and will not be fulfilled.
  cancelled('Cancelled', 'CANCELLED');

  // Constructor that pairs each enum entry with its UI label and API code.
  const OrdersStatus(this.label, this.apiValue);
  // Pretty text displayed inside badges, dropdowns, and buttons.
  final String label;
  // Exact text code used when talking to the backend server.
  final String apiValue;

  // Converts any raw value from the backend JSON into an OrdersStatus enum.
  static OrdersStatus fromApi(dynamic value) {
    // Turn null into empty string, trim spaces, and force UPPERCASE to compare safely.
    final normalized = (value ?? '').toString().trim().toUpperCase();
    // Loop through all 7 allowed statuses to look for an exact apiValue match.
    for (final s in OrdersStatus.values) {
      if (s.apiValue == normalized) return s;
    }
    // Safe fallback if the backend sends an empty or unrecognized status.
    return OrdersStatus.pending;
  }
}

// ----------------------------------------------------------------------------
// ENUM: OrderPaymentStatus
// WHAT: Fixed list of the 4 payment states an order can have.
// WHY: Lets the dashboard quickly highlight unpaid orders, partial advances,
//      fully paid orders, and refunds with consistent colors and rules.
// INPUTS/STATE: `label` for screen display, `apiValue` for backend API sync.
// HOW: `fromApi()` accepts both "PENDING" and "PAYMENT_PENDING" from the API,
//      checks all enum values, and falls back to `pending` if unrecognized.
// ----------------------------------------------------------------------------
enum OrderPaymentStatus {
  // No payment has been recorded yet.
  pending('Pending', 'PAYMENT_PENDING'),
  // Customer paid an advance/token amount; balance is still due.
  partial('Partial', 'PARTIAL'),
  // Full order total has been paid.
  paid('Paid', 'PAID'),
  // Money was returned to the customer (usually after cancellation).
  refunded('Refunded', 'REFUNDED');

  // Constructor linking each payment state to its display label and API code.
  const OrderPaymentStatus(this.label, this.apiValue);
  // Friendly word shown in payment chips and filter dropdowns.
  final String label;
  // Exact string code the backend API uses.
  final String apiValue;

  // Safely parses a payment status string coming from backend JSON.
  static OrderPaymentStatus fromApi(dynamic value) {
    // Clean up whitespace and uppercase the value before comparing.
    final normalized = (value ?? '').toString().trim().toUpperCase();
    // Some backend responses may say 'PENDING' instead of 'PAYMENT_PENDING'.
    if (normalized == 'PENDING' || normalized == 'PAYMENT_PENDING') {
      return OrderPaymentStatus.pending;
    }
    // Check the remaining enum values (partial, paid, refunded) for a match.
    for (final s in OrderPaymentStatus.values) {
      if (s.apiValue == normalized) return s;
    }
    // Safe default if nothing matched.
    return OrderPaymentStatus.pending;
  }
}

// ----------------------------------------------------------------------------
// ENUM: OrderFulfillmentType
// WHAT: Tracks whether the customer picks up the cake or gets it delivered.
// WHY: Changes the order workflow steps (e.g., Pickup has a Pickup Reminder,
//      while Delivery has Dispatch + a Google Maps link).
// INPUTS/STATE: `label` ("Pickup"/"Delivery") and lowercase `apiValue`.
// HOW: `fromApi()` lowercases the backend value; returns `delivery` only if
//      it literally says "delivery", otherwise defaults to `pickup`.
// ----------------------------------------------------------------------------
enum OrderFulfillmentType {
  // Customer comes to the bakery to collect the cake.
  pickup('Pickup', 'pickup'),
  // Bakery sends the cake to the customer's address.
  delivery('Delivery', 'delivery');

  // Constructor storing both display label and API string.
  const OrderFulfillmentType(this.label, this.apiValue);
  // Word displayed on badges and dropdowns.
  final String label;
  // Lowercase string used by the backend API.
  final String apiValue;

  // Converts raw JSON fulfillment text into the enum.
  static OrderFulfillmentType fromApi(dynamic value) {
    // Normalize to lowercase and remove extra spaces.
    final normalized = (value ?? '').toString().trim().toLowerCase();
    // Match delivery explicitly; default everything else to pickup.
    if (normalized == 'delivery') return OrderFulfillmentType.delivery;
    return OrderFulfillmentType.pickup;
  }
}

// ----------------------------------------------------------------------------
// ENUM: WhatsAppOrderTemplate
// WHAT: Lists all 12 Meta-approved WhatsApp utility message templates.
// WHY: WhatsApp Business API requires pre-approved template names for
//      automated messages. Putting all 12 here avoids typos and maps each
//      template to its bakery admin button label.
// INPUTS/STATE:
//   - templateName: Exact template ID registered with Meta/WhatsApp.
//   - actionLabel: Human-friendly action name shown in logs/history.
// HOW: Used mainly by repositories and history events to record which
//      automated WhatsApp message was triggered for an order action.
// ----------------------------------------------------------------------------
/// All 12 Meta-approved WhatsApp Utility templates mapped to admin actions.
enum WhatsAppOrderTemplate {
  // 1. Sent automatically when a customer first submits an order.
  orderReceived('order_received', 'Order Received'),
  // 2. Sent when the admin taps "Confirm" to accept the order.
  orderConfirmation('order_confirmation', 'Confirm Order'),
  // 3. Sent when the admin sends a nudge asking for pending payment.
  paymentPending('payment_pending', 'Payment Reminder'),
  // 4. Sent when the admin marks full payment as received.
  paymentReceived('payment_received', 'Mark Payment Received'),
  // 5. Sent when baking starts.
  orderPreparing('order_preparing', 'Start Preparing'),
  // 6. Sent when the cake is baked and boxed.
  orderReady('order_ready', 'Mark Ready'),
  // 7. Sent to remind a pickup customer to collect their ready cake.
  pickupReminder('pickup_reminder', 'Send Pickup Reminder'),
  // 8. Sent when a delivery order leaves with the rider.
  orderDispatched('order_dispatched', 'Dispatch'),
  // 9. Sent when the admin edits cake message, notes, or total.
  orderModified('order_modified', 'Modify'),
  // 10. Sent when the admin changes the delivery/pickup date or slot.
  orderRescheduled('order_rescheduled', 'Reschedule'),
  // 11. Sent when the admin cancels the order.
  orderCancelled('order_cancelled', 'Cancel'),
  // 12. Sent when the admin marks a refund as processed.
  refundProcessed('refund_processed', 'Refund');

  // Constructor pairing Meta's template ID with our friendly UI label.
  const WhatsAppOrderTemplate(this.templateName, this.actionLabel);
  // Exact WhatsApp template name registered on Meta.
  final String templateName;
  // Readable label for the admin dashboard.
  final String actionLabel;
}

// ----------------------------------------------------------------------------
// CLASS: OrderLineItem
// WHAT: Represents a single cake/product row inside an order (like one line
//       on a shopping bill).
// WHY: An order can contain multiple cakes or quantities (e.g., 2 × Belgian
//      Dark Chocolate 1 KG). Each row stores a "snapshot" of the name and
//      price from the moment the customer ordered, so later menu price changes
//      do not corrupt old invoices.
// INPUTS/STATE: productCode, name, selectedWeight, quantity, unitPrice, and
//               optional precomputed _lineTotal.
// HOW: `lineTotal` returns the server's total if present, else multiplies
//      `unitPrice * quantity`. `fromJson()` safely reads backend JSON keys.
// ----------------------------------------------------------------------------
class OrderLineItem {
  // Constructor creating an immutable line item.
  const OrderLineItem({
    required this.productCode,
    required this.name,
    required this.selectedWeight,
    required this.quantity,
    required this.unitPrice,
    this._lineTotal,
  });

  // Short catalog code like "GK-01" or "CUSTOM".
  final String productCode;
  // Cake/product name frozen at order time.
  final String name;
  // Chosen size/weight like "1 KG" or "1.5 KG".
  final String selectedWeight;
  // How many units of this cake were ordered.
  final int quantity;
  // Price of one unit frozen at order time.
  final double unitPrice;
  // Optional total sent directly by the backend (private field via underscore).
  final double? _lineTotal;

  // Returns backend line total if available; otherwise calculates price × qty.
  double get lineTotal => _lineTotal ?? (unitPrice * quantity);

  // Factory constructor: builds an OrderLineItem from a raw JSON map.
  factory OrderLineItem.fromJson(Map<String, dynamic> json) {
    // Parse quantity as an integer; default to 1 if missing/invalid.
    final qty = parseJsonInt(json['quantity'], fallback: 1);
    // Prefer the snapshot price; fall back to `unit_price` if older format.
    final unit = parseJsonDouble(
      json['unit_price_snapshot'] ?? json['unit_price'],
    );
    // Build and return the Dart object with null-safe fallbacks.
    return OrderLineItem(
      // Default to empty string if product_code is missing.
      productCode: (json['product_code'] ?? '').toString(),
      // Prefer snapshot name, then `name`, then generic 'Item'.
      name: (json['product_name_snapshot'] ?? json['name'] ?? 'Item').toString(),
      // Weight label string (empty if omitted).
      selectedWeight: (json['selected_weight'] ?? '').toString(),
      quantity: qty,
      unitPrice: unit,
      // Use server's line_total when provided; otherwise compute unit * qty.
      lineTotal: json['line_total'] != null
          ? parseJsonDouble(json['line_total'])
          : unit * qty,
    );
  }
}

// ----------------------------------------------------------------------------
// CLASS: CustomCakeReference
// WHAT: Holds extra details for custom-designed cakes (flavour, customer
//       reference photos, captions, and notes).
// WHY: Custom cakes aren't regular menu items—bakers need to inspect the
//      inspiration photos customers sent on WhatsApp before baking.
// INPUTS/STATE: requestCode, flavour, photoCaptions, imageAssets (local sample
//               images for previews/tests), imageUrls (live server URLs), notes.
// HOW: `totalPhotoCount` adds remote URLs + local assets. `fromJson()` parses
//      the backend's custom_cake JSON object into lists and strings.
// ----------------------------------------------------------------------------
class CustomCakeReference {
  // Constructor with empty-list/empty-string defaults for optional fields.
  const CustomCakeReference({
    required this.requestCode,
    required this.flavour,
    this.photoCaptions = const [],
    this.imageAssets = const [],
    this.imageUrls = const [],
    this.notes = '',
  });

  // Unique tracking code for the custom request (e.g., "BB-CUSTOM-2A6137").
  final String requestCode;
  // Requested cake flavour (e.g., "Red Velvet").
  final String flavour;
  // Short descriptions attached to the customer's inspiration photos.
  final List<String> photoCaptions;
  // Local bundled asset paths (used in sample/test mode).
  final List<String> imageAssets;
  // Online HTTP image links returned by the backend server.
  final List<String> imageUrls;
  // Extra custom-design instructions from the customer.
  final String notes;

  // Combined count of online photos and local preview asset photos.
  int get totalPhotoCount => imageUrls.length + imageAssets.length;

  // Factory constructor: converts raw JSON into a CustomCakeReference object.
  factory CustomCakeReference.fromJson(Map<String, dynamic> json) {
    return CustomCakeReference(
      requestCode: (json['request_code'] ?? '').toString(),
      // Default label if flavour text is absent.
      flavour: (json['flavour'] ?? 'Custom Cake').toString(),
      // Safely convert dynamic JSON arrays into List<String>.
      photoCaptions: parseJsonStringList(json['photo_captions']),
      imageUrls: parseJsonStringList(json['image_urls']),
      notes: (json['notes'] ?? '').toString(),
    );
  }
}

// ----------------------------------------------------------------------------
// CLASS: OrderTemplateEvent
// WHAT: One log entry recording a WhatsApp template message sent for an order.
// WHY: Keeps an audit trail showing which updates were sent, when, and whether
//      they were delivered, read, failed, or queued in preview mode.
// INPUTS/STATE: templateName, actionLabel, status, sentAtLabel, optional note.
// HOW: `fromJson()` extracts strings and turns the ISO timestamp into a
//      readable date/time string like "22 Dec, 2:14 PM".
// ----------------------------------------------------------------------------
class OrderTemplateEvent {
  // Constructor for a single WhatsApp message log item.
  const OrderTemplateEvent({
    required this.templateName,
    required this.actionLabel,
    required this.status,
    required this.sentAtLabel,
    this.note,
  });

  // Technical Meta template ID (e.g., "order_ready").
  final String templateName;
  // Human-readable action name (e.g., "Mark Ready").
  final String actionLabel;
  // Delivery state of that WhatsApp message.
  final String status; // queued_preview | sent | delivered | read | failed
  // Pre-formatted timestamp shown in the UI.
  final String sentAtLabel;
  // Optional extra context (like a cancellation reason or refund ref).
  final String? note;

  // Factory constructor: parses one history event object from backend JSON.
  factory OrderTemplateEvent.fromJson(Map<String, dynamic> json) {
    return OrderTemplateEvent(
      templateName: (json['template_name'] ?? '').toString(),
      // Fall back to template_name if action_label is missing.
      actionLabel: (json['action_label'] ?? json['template_name'] ?? '').toString(),
      // Default status to 'sent' if omitted.
      status: (json['status'] ?? 'sent').toString(),
      // Convert raw ISO timestamp into friendly text; default to 'Just now'.
      sentAtLabel: formatIsoDateTime(json['sent_at'], fallback: 'Just now'),
      note: json['note']?.toString(),
    );
  }
}

// ----------------------------------------------------------------------------
// CLASS: OrderRecord
// WHAT: The master object representing one complete BakeBridge order.
// WHY: Bundles customer info, cakes ordered, pricing, schedule, delivery map
//      link, payment status, custom cake photos, and WhatsApp message history
//      into one neat package passed across the entire Orders feature.
// INPUTS/STATE: Required core fields (id, orderNumber, items, statuses, totals)
//               plus optional fields (deliveryMapsUrl, notes, customCake, etc.).
// HOW:
//   - `fromJson()` parses the entire backend JSON payload safely.
//   - Helper getters compute `isCustomCake`, `totalQuantity`, `amountDue`,
//     `itemsSummary`, and `scheduleLabel` on the fly.
//   - `copyWith()` creates a modified copy without mutating the original
//     (important for clean Riverpod state updates).
// ----------------------------------------------------------------------------
class OrderRecord {
  // Main constructor setting all order properties.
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

  // Database numeric ID used in API URLs like /api/v1/orders/1048/status.
  final int id;
  // Human-facing order code like "BB-1048".
  final String orderNumber;
  // Optional backend database ID of the customer.
  final int? customerId;
  // Customer's full name.
  final String customerName;
  // Customer's WhatsApp phone number.
  final String customerPhone;
  // List of cake line items included in this order.
  final List<OrderLineItem> items;
  // Pickup vs Delivery enum.
  final OrderFulfillmentType fulfillmentType;
  // Friendly date text such as "Today", "Tomorrow", or "21 Dec".
  final String scheduledDate;
  // Friendly time window such as "6:30 PM – 7:30 PM".
  final String scheduledSlot;
  // Current workflow stage enum (Pending -> Completed / Cancelled).
  final OrdersStatus orderStatus;
  // Current payment stage enum (Pending / Partial / Paid / Refunded).
  final OrderPaymentStatus paymentStatus;
  // Price before extra charges or discounts.
  final double subtotal;
  // Any extra charges (e.g., delivery fee or topper charge).
  final double additionalCharges;
  // Any discount subtracted from subtotal.
  final double discount;
  // Final amount the customer owes.
  final double finalTotal;
  // Formatted creation time (e.g., "22 Dec, 2:14 PM").
  final String createdAtLabel;
  // Relative last-updated time (e.g., "8m ago").
  final String updatedAtLabel;
  // Chronological log of WhatsApp template updates for this order.
  final List<OrderTemplateEvent> templateHistory;
  // Where the order originated (defaults to "WhatsApp").
  final String orderSource;
  // Full raw delivery address string, if delivery.
  final String? deliveryAddress;
  // Short friendly place name shown in the UI, if delivery.
  final String? deliveryPlaceLabel;
  // Google Maps URL to open the customer's shared location pin.
  final String? deliveryMapsUrl;
  // Raw ISO date/time string from the backend (kept for sorting & updates).
  final String? requestedDatetime;
  // Extra baking or delivery instructions from the customer.
  final String notes;
  // Text to be piped/written on the cake (e.g., "Happy Birthday Aarohi!").
  final String cakeMessage;
  // True if the cake must be prepared eggless.
  final bool isEggless;
  // Total amount the customer has already paid.
  final double amountPaid;
  // Non-null only when this order is a custom-designed cake with references.
  final CustomCakeReference? customCake;

  // Factory constructor: turns a raw JSON map from the API into an OrderRecord.
  factory OrderRecord.fromJson(Map<String, dynamic> json) {
    // Split the ISO datetime string into separate friendly date and time-slot strings.
    final (scheduledDate, scheduledSlot) =
        parseIsoDateAndSlot(json['requested_datetime']);
    // Read the raw delivery address text (null if not present).
    final deliveryAddr = json['delivery_address']?.toString();
    // Read the short location label if backend sent one.
    final placeLabelRaw = json['delivery_place_label']?.toString();
    // Prefer the non-empty place label; otherwise fall back to full delivery address.
    final placeLabel = (placeLabelRaw != null && placeLabelRaw.trim().isNotEmpty)
        ? placeLabelRaw.trim()
        : ((deliveryAddr != null && deliveryAddr.trim().isNotEmpty)
            ? deliveryAddr.trim()
            : null);

    // Construct and return the fully populated OrderRecord.
    return OrderRecord(
      id: parseJsonInt(json['id']),
      orderNumber: (json['order_number'] ?? '').toString(),
      // Only parse customer_id if the backend actually sent a value.
      customerId: json['customer_id'] == null
          ? null
          : parseJsonInt(json['customer_id']),
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      customerPhone: (json['customer_phone'] ?? '').toString(),
      // Convert every JSON map inside `items` into an OrderLineItem object.
      items: parseJsonMapList(json['items'])
          .map(OrderLineItem.fromJson)
          .toList(),
      // Convert raw text strings into our safe Dart enums.
      fulfillmentType: OrderFulfillmentType.fromApi(json['fulfilment_type']),
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      orderStatus: OrdersStatus.fromApi(json['order_status']),
      paymentStatus: OrderPaymentStatus.fromApi(json['payment_status']),
      // Safely parse all money amounts into doubles (default 0 if missing).
      subtotal: parseJsonDouble(json['subtotal']),
      additionalCharges: parseJsonDouble(json['additional_charges']),
      discount: parseJsonDouble(json['discount']),
      finalTotal: parseJsonDouble(json['final_total']),
      amountPaid: parseJsonDouble(json['amount_paid']),
      // Turn ISO timestamps into readable labels for the UI.
      createdAtLabel: formatIsoDateTime(json['created_at']),
      updatedAtLabel: formatIsoRelative(json['updated_at']),
      // Convert every JSON map inside `template_history` into an OrderTemplateEvent.
      templateHistory: parseJsonMapList(json['template_history'])
          .map(OrderTemplateEvent.fromJson)
          .toList(),
      orderSource: (json['order_source'] ?? 'WhatsApp').toString(),
      deliveryAddress: deliveryAddr,
      deliveryPlaceLabel: placeLabel,
      deliveryMapsUrl: json['delivery_maps_url']?.toString(),
      requestedDatetime: json['requested_datetime']?.toString(),
      // If top-level `notes` is missing, try peeking inside `custom_cake.notes`.
      notes: (json['notes'] ??
              (json['custom_cake'] is Map
                  ? (json['custom_cake'] as Map)['notes']
                  : null) ??
              '')
          .toString(),
      cakeMessage: (json['cake_message'] ?? '').toString(),
      // Strictly treat only boolean true as eggless.
      isEggless: json['is_eggless'] == true,
      // Parse nested custom cake reference only if it is a valid JSON object.
      customCake: json['custom_cake'] is Map<String, dynamic>
          ? CustomCakeReference.fromJson(
              json['custom_cake'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  // Convenience check: true when this order has custom cake details attached.
  bool get isCustomCake => customCake != null;

  // Adds up the quantity across every line item (e.g., 1 + 2 = 3 cakes).
  int get totalQuantity => items.fold(0, (sum, item) => sum + item.quantity);

  // Remaining unpaid balance; `.clamp(0, ...)` prevents showing negative numbers.
  double get amountDue => (finalTotal - amountPaid).clamp(0, double.infinity);

  // Builds a short one-line summary for the Orders table (e.g., "Chocolate Truffle (1.5 KG) + 1 more").
  String get itemsSummary {
    if (items.isEmpty) return 'No items';
    // Always display the first cake's name and weight.
    final first = items.first;
    final base = '${first.name} (${first.selectedWeight})';
    if (items.length == 1) {
      // Show "× N" when the customer ordered more than 1 of that single item.
      return first.quantity > 1 ? '$base × ${first.quantity}' : base;
    }
    // Otherwise summarize how many extra distinct line items exist.
    return '$base + ${items.length - 1} more';
  }

  // Joins the date and time slot with a middle dot for clean display.
  String get scheduleLabel => '$scheduledDate · $scheduledSlot';

  // Creates a clone of this OrderRecord with only the specified fields replaced.
  // Any parameter left null keeps the existing value (`?? this.field`).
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

// ----------------------------------------------------------------------------
// CLASS: OrdersFilterState
// WHAT: Holds the user's current search text and dropdown filter selections
//       on the Orders page.
// WHY: Marked `@immutable` so every filter change creates a brand-new state
//      object—making Riverpod detect changes reliably and rebuild the list.
// INPUTS/STATE: searchQuery, statusFilter, paymentFilter, fulfillmentFilter,
//               dateFilter (formatted as 'YYYY-MM-DD' or 'TBD').
// HOW: `hasActiveFilters` checks if any filter is on. `copyWith()` updates
//      one filter or explicitly resets one back to null via `clear*` flags.
// ----------------------------------------------------------------------------
@immutable
class OrdersFilterState {
  // Default constructor starts with empty search and all filters cleared (null).
  const OrdersFilterState({
    this.searchQuery = '',
    this.statusFilter,
    this.paymentFilter,
    this.fulfillmentFilter,
    this.dateFilter,
  });

  // Text typed into the search bar.
  final String searchQuery;
  // Selected order status filter (null = default "Active Orders").
  final OrdersStatus? statusFilter;
  // Selected payment status filter (null = All Payments).
  final OrderPaymentStatus? paymentFilter;
  // Selected pickup/delivery filter (null = All Types).
  final OrderFulfillmentType? fulfillmentFilter;
  // Selected date key filter (null = All Dates).
  final String? dateFilter; // YYYY-MM-DD or 'TBD'

  // True if the search bar has text or at least one dropdown filter is active.
  bool get hasActiveFilters =>
      searchQuery.trim().isNotEmpty ||
      statusFilter != null ||
      paymentFilter != null ||
      fulfillmentFilter != null ||
      dateFilter != null;

  // Builds a new OrdersFilterState with updated or cleared filter fields.
  // Because passing null normally means "keep old value", we use explicit
  // boolean flags (like `clearStatus: true`) when we truly want to reset a field.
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
      // Reset to null if clearStatus is true; otherwise replace or keep old value.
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
