// =============================================================================
// FILE OVERVIEW: inquiry_record.dart
// =============================================================================
// Plain-English Summary:
//   This file defines the "blueprint" (data model) for every customer inquiry
//   inside BakeBridge. It tells the app what fields an inquiry has, what types
//   and statuses exist, how to translate raw JSON data from the backend API
//   into a Dart object (`fromJson`), and how to store active filter choices
//   (selected tab, search text, and status dropdown).
//
// How it fits into BakeBridge:
//   BakeBridge handles two kinds of customer inquiries from WhatsApp:
//     1. Custom Cake Quote Requests (customer sends cake details + photos and
//        waits for the bakery admin to send a price quote).
//     2. Support Messages / Tickets (customer asks a question or reports an
//        issue about an order; a human admin steps in while the WhatsApp bot
//        is paused).
//   The Repository creates InquiryRecord objects using this file, the Provider
//   keeps a list of them in memory, and the Inquiries Page draws them on screen.
// =============================================================================

import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

// -----------------------------------------------------------------------------
// ENUM: InquiryType
// WHAT: Lists the only two categories an inquiry can belong to.
// WHY:  Using an enum prevents typos (like writing "CustomCake" in one place
//       and "custom_cake" in another) and lets the UI show friendly labels.
// INPUTS/STATE:
//   - label:    Human-readable text shown on badges in the admin panel.
//   - apiValue: Exact lowercase text the backend server sends/expects.
// HOW:  Each enum item stores both its UI label and backend code.
// -----------------------------------------------------------------------------
enum InquiryType {
  // Customer wants a custom-designed cake priced by the baker.
  customCake('Custom Cake', 'custom_cake'),
  // Customer sent a general help/issue message via WhatsApp.
  support('Support', 'support');

  // Constructor that attaches a display label and backend API string to each value.
  const InquiryType(this.label, this.apiValue);
  final String label;
  final String apiValue;

  // ---------------------------------------------------------------------------
  // METHOD: fromApi
  // WHAT: Converts a raw value from the backend JSON into an InquiryType enum.
  // WHY:  The server sends plain text like "support", but Flutter code wants
  //       a strongly-typed InquiryType value.
  // INPUTS/STATE: `value` (dynamic raw JSON value; could be String or null).
  // HOW:
  //   1. Safely convert null to empty string, trim extra spaces, and lowercase.
  //   2. If it equals "support", return InquiryType.support.
  //   3. Otherwise default to InquiryType.customCake.
  // ---------------------------------------------------------------------------
  static InquiryType fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toLowerCase();
    if (normalized == 'support') return InquiryType.support;
    return InquiryType.customCake;
  }
}

// -----------------------------------------------------------------------------
// ENUM: InquiryTabFilter
// WHAT: Represents the three clickable category tabs at the top of the page.
// WHY:  Lets the admin view everything together, only custom cake quote
//       requests, or only WhatsApp support tickets.
// INPUTS/STATE: `label` — text printed inside each filter chip/tab.
// HOW:  The filter state holds one of these three values at any time.
// -----------------------------------------------------------------------------
enum InquiryTabFilter {
  all('All'),
  customCakes('Custom Cake Quotes'),
  support('Support Messages');

  const InquiryTabFilter(this.label);
  final String label;
}

// -----------------------------------------------------------------------------
// ENUM: InquiryStatus
// WHAT: Lists every possible lifecycle stage of an inquiry or support ticket.
// WHY:  Custom cake quotes and support tickets move through different stages,
//       and badges/buttons depend on the exact current stage.
// INPUTS/STATE:
//   - label:    Friendly badge text displayed to the admin.
//   - apiValue: Exact UPPERCASE status string used by the backend database.
// HOW:  First 4 statuses belong to custom cake quotes; last 3 belong to
//       support tickets.
// -----------------------------------------------------------------------------
enum InquiryStatus {
  // Custom cake: customer just sent details, baker still needs to quote a price.
  quotePending('New / Pending', 'QUOTE_PENDING'),
  // Custom cake: baker sent a price quote, waiting for customer to accept/reject.
  awaitingApproval('Quote Sent', 'AWAITING_CUSTOMER_APPROVAL'),
  // Custom cake: customer accepted the quote and an actual order was created.
  accepted('Accepted', 'ORDER_CREATED'),
  // Custom cake: baker declined the request or customer rejected it.
  declined('Declined', 'REJECTED'),
  // Support ticket: newly opened message waiting for admin action.
  open('Open', 'OPEN'),
  // Support ticket: admin handled the issue and marked it done.
  resolved('Resolved', 'RESOLVED'),
  // Support ticket: archived/closed conversation.
  closed('Closed', 'CLOSED');

  const InquiryStatus(this.label, this.apiValue);
  final String label;
  final String apiValue;

  // ---------------------------------------------------------------------------
  // GETTER: isOpenNeedingAttention
  // WHAT: Returns true if the inquiry still needs the admin to act on it.
  // WHY:  Powers the sidebar badge counter and the "Open Inquiries" KPI tile.
  // INPUTS/STATE: Uses `this` (the current InquiryStatus value).
  // HOW:  Returns true only for pending quote requests or open support tickets.
  // ---------------------------------------------------------------------------
  bool get isOpenNeedingAttention =>
      this == InquiryStatus.quotePending || this == InquiryStatus.open;

  // ---------------------------------------------------------------------------
  // METHOD: fromApi
  // WHAT: Converts a raw backend status string into an InquiryStatus enum.
  // WHY:  Ensures the app handles backend status codes safely without crashing.
  // INPUTS/STATE: `value` (dynamic value from JSON, e.g. "QUOTE_PENDING").
  // HOW:
  //   1. Turn null into '', trim spaces, and convert to UPPERCASE.
  //   2. Loop through every enum value to find a matching `apiValue`.
  //   3. If nothing matches (e.g. a new unknown status), fall back to `open`.
  // ---------------------------------------------------------------------------
  static InquiryStatus fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toUpperCase();
    for (final s in InquiryStatus.values) {
      if (s.apiValue == normalized) return s;
    }
    return InquiryStatus.open;
  }
}

// -----------------------------------------------------------------------------
// CLASS: InquiryRecord
// WHAT: Holds all information for a single custom cake quote request OR a
//       single WhatsApp support ticket.
// WHY:  Keeping one unified model lets both types appear in the same list,
//       search bar, and detail sheet cleanly.
// INPUTS/STATE:
//   - Required core fields: id, requestCode, type, status, customer details,
//     summary text, and formatted timestamps.
//   - Optional custom cake fields: weight, flavour, eggless flag, notes,
//     delivery/pickup info, reference photos, and quotation details.
//   - Optional support fields: issueDescription and humanHandoffActive flag.
// HOW:  All fields are `final` (immutable — cannot be edited directly). When
//       something changes, `copyWith()` creates a brand-new updated copy.
// -----------------------------------------------------------------------------
class InquiryRecord {
  const InquiryRecord({
    required this.id,
    required this.requestCode,
    required this.type,
    required this.status,
    required this.customerName,
    required this.customerPhone,
    required this.summary,
    required this.receivedAgo,
    required this.createdAtLabel,
    this.linkedOrderNumber,
    this.internalNote = '',
    // Custom cake quote fields
    this.weight,
    this.flavour,
    this.isEggless = false,
    this.notes = '',
    this.fulfillmentType,
    this.scheduledDate,
    this.scheduledSlot,
    this.deliveryPlaceLabel,
    this.deliveryMapsUrl,
    this.imageAssets = const [],
    this.imageUrls = const [],
    this.photoCaptions = const [],
    this.quotedPrice,
    this.quoteSummary = '',
    // Support ticket fields
    this.issueDescription = '',
    this.humanHandoffActive = false,
  });

  // Unique numeric ID from the database.
  final int id;
  // Human-readable code like "BB-CUSTOM-2A6137" or "SUP-1024".
  final String requestCode;
  // Whether this record is a custom cake request or a support ticket.
  final InquiryType type;
  // Current workflow stage (pending quote, open, resolved, etc.).
  final InquiryStatus status;
  // Customer's full name.
  final String customerName;
  // Customer's phone/WhatsApp number.
  final String customerPhone;
  // Short one-line summary shown in the list table and mobile cards.
  final String summary;
  // Relative time text like "8m ago" or "Yesterday".
  final String receivedAgo;
  // Full formatted date/time like "22 Dec, 2:18 PM".
  final String createdAtLabel;
  // Optional order number (e.g. "BB-1044") linked to a support ticket.
  final String? linkedOrderNumber;
  // Private note written by the admin (not shown to customers).
  final String internalNote;

  // Custom cake fields
  // Requested cake weight (e.g. "1.5 KG").
  final String? weight;
  // Requested cake flavour (e.g. "Red Velvet").
  final String? flavour;
  // True if customer asked for an eggless cake.
  final bool isEggless;
  // Extra custom instructions (message on cake, shape, theme, etc.).
  final String notes;
  // Delivery vs Pickup choice (reuses enum from orders feature).
  final OrderFulfillmentType? fulfillmentType;
  // Formatted date the customer needs the cake (e.g. "25 Dec").
  final String? scheduledDate;
  // Formatted time slot if the API sent a full timestamp (e.g. "6:00 PM").
  final String? scheduledSlot;
  // Friendly area/address text for a shared delivery pin.
  final String? deliveryPlaceLabel;
  // Google Maps link if the customer shared their delivery location pin.
  final String? deliveryMapsUrl;
  // Local bundled sample image paths (used in widget tests / sample data).
  final List<String> imageAssets;
  // Real web URLs of reference photos sent by the customer via WhatsApp.
  final List<String> imageUrls;
  // Optional captions describing each reference photo.
  final List<String> photoCaptions;
  // Price (in INR) quoted by the baker, or null if not quoted yet.
  final double? quotedPrice;
  // Optional cake description sent along with the quotation.
  final String quoteSummary;

  // Support fields
  // Full message/issue description sent by the customer.
  final String issueDescription;
  // True when the automated WhatsApp bot is paused for a human admin to reply.
  final bool humanHandoffActive;

  // Quick helper getter: returns true if this is a custom cake quote request.
  bool get isCustomCake => type == InquiryType.customCake;

  // Total number of reference photos (online URLs + local test assets).
  int get totalPhotoCount => imageUrls.length + imageAssets.length;

  // ---------------------------------------------------------------------------
  // FACTORY CONSTRUCTOR: InquiryRecord.fromJson
  // WHAT: Builds an InquiryRecord object from raw JSON received from the server.
  // WHY:  Backend APIs send data as Map<String, dynamic> (key-value pairs).
  //       This translator safely checks missing values and formats dates/lists
  //       so the rest of the UI gets clean, ready-to-display Dart data.
  // INPUTS/STATE: `json` — one inquiry map from `/api/v1/inquiries`.
  // HOW:
  //   1. Parse `required_date`: if it contains 'T' (an ISO date+time string),
  //      split it into separate date and time slot labels; else keep raw text.
  //   2. Grab `fulfilment_type` and `notes` for later checks.
  //   3. Map every JSON key to its Dart field using safe helper functions
  //      (`parseJsonInt`, `formatIsoRelative`, `parseJsonStringList`, etc.)
  //      so bad or missing fields never crash the app.
  // ---------------------------------------------------------------------------
  factory InquiryRecord.fromJson(Map<String, dynamic> json) {
    // Read the raw requested date field (may be null, a date, or full ISO datetime).
    final reqDateRaw = json['required_date'];
    String? scheduledDate;
    String? scheduledSlot;
    // Only parse if a non-empty date string was actually provided.
    if (reqDateRaw != null && reqDateRaw.toString().trim().isNotEmpty) {
      final rawStr = reqDateRaw.toString().trim();
      // Try parsing into a Dart DateTime object; returns null if format isn't standard.
      final parsed = DateTime.tryParse(rawStr);
      // Full ISO timestamps include 'T' (e.g. "2026-12-25T18:00:00Z") -> split date & time.
      if (parsed != null && rawStr.contains('T')) {
        // Record tuple returns ($1 = formatted date, $2 = formatted time slot).
        final pair = parseIsoDateAndSlot(rawStr);
        scheduledDate = pair.$1;
        scheduledSlot = pair.$2;
      } else {
        // Plain date string without a clock time -> keep it directly as the date label.
        scheduledDate = rawStr;
      }
    }

    // Read fulfillment mode (delivery/pickup) and customer notes from JSON.
    final fulfilmentRaw = json['fulfilment_type'];
    final notesStr = (json['notes'] ?? '').toString();

    // Construct and return the strongly-typed InquiryRecord.
    return InquiryRecord(
      // Safely convert id into an integer (handles int, String, or null).
      id: parseJsonInt(json['id']),
      // Fallback to empty string if request_code is missing.
      requestCode: (json['request_code'] ?? '').toString(),
      // Convert API type text ("custom_cake" / "support") to enum.
      type: InquiryType.fromApi(json['type']),
      // Convert API status text ("QUOTE_PENDING" / "OPEN" / etc.) to enum.
      status: InquiryStatus.fromApi(json['status']),
      // Default to generic "Customer" if the name is missing.
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      customerPhone: (json['customer_phone'] ?? '').toString(),
      summary: (json['summary'] ?? '').toString(),
      // Turn ISO timestamp into friendly relative label like "8m ago".
      receivedAgo: formatIsoRelative(json['created_at']),
      // Turn ISO timestamp into full readable label like "22 Dec, 2:18 PM".
      createdAtLabel: formatIsoDateTime(json['created_at']),
      // Keep null if no order number is attached (?. skips .toString() when null).
      linkedOrderNumber: json['linked_order_number']?.toString(),
      weight: json['weight']?.toString(),
      flavour: json['flavour']?.toString(),
      // Detect eggless preference by scanning the notes text case-insensitively.
      isEggless: notesStr.toLowerCase().contains('eggless'),
      notes: notesStr,
      // Only convert fulfilment_type to enum if it exists and is not empty.
      fulfillmentType: fulfilmentRaw == null || fulfilmentRaw.toString().isEmpty
          ? null
          : OrderFulfillmentType.fromApi(fulfilmentRaw),
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      deliveryMapsUrl: json['delivery_maps_url']?.toString(),
      // Safely turn JSON list into a clean List<String> of photo URLs.
      imageUrls: parseJsonStringList(json['image_urls']),
      // Convert quoted price into a double, or null if not quoted yet.
      quotedPrice: parseJsonNullableDouble(json['quoted_price']),
      issueDescription: (json['issue_description'] ?? '').toString(),
      // Strictly check `== true` so null/missing defaults safely to false.
      humanHandoffActive: json['human_handoff_active'] == true,
    );
  }

  // ---------------------------------------------------------------------------
  // GETTER: whatsappDirectUrl
  // WHAT: Builds a clickable `https://wa.me/...` link to message the customer.
  // WHY:  So admins can jump straight into a WhatsApp chat from a ticket.
  // INPUTS/STATE: Reads `customerPhone`.
  // HOW:  Strips every non-digit character (`+`, spaces, dashes) using RegExp
  //       and appends the clean digits to `https://wa.me/`.
  // ---------------------------------------------------------------------------
  String get whatsappDirectUrl {
    final digits = customerPhone.replaceAll(RegExp(r'[^0-9]'), '');
    return 'https://wa.me/$digits';
  }

  // ---------------------------------------------------------------------------
  // METHOD: copyWith
  // WHAT: Creates a duplicate of this InquiryRecord with selected fields updated.
  // WHY:  Because InquiryRecord fields are `final` (immutable), Riverpod needs a
  //       new object to notice state changed and redraw the UI.
  // INPUTS/STATE: Optional new values for status, note, quote, or handoff flag.
  // HOW:  For each changeable field, uses `newValue ?? this.oldValue` — if a
  //       new value is passed, use it; otherwise keep the existing one.
  // ---------------------------------------------------------------------------
  InquiryRecord copyWith({
    InquiryStatus? status,
    String? internalNote,
    double? quotedPrice,
    String? quoteSummary,
    bool? humanHandoffActive,
  }) {
    return InquiryRecord(
      id: id,
      requestCode: requestCode,
      type: type,
      status: status ?? this.status,
      customerName: customerName,
      customerPhone: customerPhone,
      summary: summary,
      receivedAgo: receivedAgo,
      createdAtLabel: createdAtLabel,
      linkedOrderNumber: linkedOrderNumber,
      internalNote: internalNote ?? this.internalNote,
      weight: weight,
      flavour: flavour,
      isEggless: isEggless,
      notes: notes,
      fulfillmentType: fulfillmentType,
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      deliveryPlaceLabel: deliveryPlaceLabel,
      deliveryMapsUrl: deliveryMapsUrl,
      imageAssets: imageAssets,
      imageUrls: imageUrls,
      photoCaptions: photoCaptions,
      quotedPrice: quotedPrice ?? this.quotedPrice,
      quoteSummary: quoteSummary ?? this.quoteSummary,
      issueDescription: issueDescription,
      humanHandoffActive: humanHandoffActive ?? this.humanHandoffActive,
    );
  }
}

// -----------------------------------------------------------------------------
// CLASS: InquiriesFilterState
// WHAT: Stores the admin's currently selected filters on the Inquiries page.
// WHY:  Keeping all 3 filters bundled in one immutable object makes it easy to
//       watch them via Riverpod and reset them all at once.
// INPUTS/STATE:
//   - tab:          Active category tab (All / Custom Cake Quotes / Support).
//   - searchQuery:  Text currently typed inside the search box.
//   - statusFilter: Specific status selected in the dropdown, or null for all.
// HOW:  `@immutable` tells Dart/Flutter that fields never change in place;
//       updates happen through `copyWith()`.
// -----------------------------------------------------------------------------
@immutable
class InquiriesFilterState {
  // Default state shows all tabs, empty search, and no status restriction.
  const InquiriesFilterState({
    this.tab = InquiryTabFilter.all,
    this.searchQuery = '',
    this.statusFilter,
  });

  final InquiryTabFilter tab;
  final String searchQuery;
  final InquiryStatus? statusFilter;

  // ---------------------------------------------------------------------------
  // GETTER: hasActiveFilters
  // WHAT: Tells the UI whether ANY filter is currently turned on.
  // WHY:  Controls whether the "Clear Filters" button is shown or hidden.
  // INPUTS/STATE: Reads `tab`, `searchQuery`, and `statusFilter`.
  // HOW:  Returns true if the tab isn't All, search isn't blank, or a status
  //       is picked.
  // ---------------------------------------------------------------------------
  bool get hasActiveFilters =>
      tab != InquiryTabFilter.all ||
      searchQuery.trim().isNotEmpty ||
      statusFilter != null;

  // ---------------------------------------------------------------------------
  // METHOD: copyWith
  // WHAT: Produces a new InquiriesFilterState with only chosen fields changed.
  // WHY:  Because `statusFilter` can be intentionally reset back to `null`,
  //       `clearStatus: true` solves the limitation of `statusFilter ?? this.statusFilter`
  //       (where passing null would otherwise keep the old value).
  // INPUTS/STATE: Optional tab, searchQuery, statusFilter, and clearStatus flag.
  // HOW:  Replaces only provided values; if `clearStatus` is true, forces
  //       `statusFilter` to null.
  // ---------------------------------------------------------------------------
  InquiriesFilterState copyWith({
    InquiryTabFilter? tab,
    String? searchQuery,
    InquiryStatus? statusFilter,
    bool clearStatus = false,
  }) {
    return InquiriesFilterState(
      tab: tab ?? this.tab,
      searchQuery: searchQuery ?? this.searchQuery,
      // Explicitly wipe statusFilter to null when clearStatus is requested.
      statusFilter: clearStatus ? null : (statusFilter ?? this.statusFilter),
    );
  }
}
