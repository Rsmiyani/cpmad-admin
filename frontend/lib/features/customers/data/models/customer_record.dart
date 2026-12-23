// ============================================================================
// FILE OVERVIEW: customer_record.dart
// What this file does: Defines the data blueprints ("models") for a Customer
// and their saved WhatsApp delivery map pins.
// How it fits into BakeBridge: When the backend sends customer JSON, these
// classes parse it safely and provide handy extras like avatar initials
// ("AP" for "Aarav Patel") and repeat-customer detection.
// ============================================================================

import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

// ----------------------------------------------------------------------------
// WHAT: Represents a Google Maps location pin previously shared by a customer.
// WHY:  Lets the baker reopen a customer's saved delivery address in one tap.
// INPUTS/STATE: `label` (place name), `mapsUrl` (link), `orderNumber` (source order).
// HOW:  Parsed safely from JSON using `SavedDeliveryLocation.fromJson`.
// ----------------------------------------------------------------------------
class SavedDeliveryLocation {
  const SavedDeliveryLocation({
    required this.label,
    required this.mapsUrl,
    required this.orderNumber,
  });

  final String label;
  final String mapsUrl;
  final String orderNumber;

  // Factory constructor: converts JSON pin data into a SavedDeliveryLocation.
  factory SavedDeliveryLocation.fromJson(Map<String, dynamic> json) {
    return SavedDeliveryLocation(
      // Default label if the customer didn't send a place name with the pin.
      label: (json['label'] ?? 'Shared WhatsApp Pin').toString(),
      mapsUrl: (json['maps_url'] ?? '').toString(),
      orderNumber: (json['order_number'] ?? '').toString(),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Complete profile blueprint for one bakery customer in the directory.
// WHY:  Stores identity, spending totals, order history references, and saved
//       delivery locations in one clean Dart object.
// INPUTS/STATE: Contact details, order counts, `totalSpent`, formatted date
//               strings, optional full `orders` list, `orderNumbers`, `savedLocations`.
// HOW:  `fromJson` handles missing/null fields and normalizes the phone number
//       into a unique `customerKey` (used as Flutter widget keys).
// ----------------------------------------------------------------------------
class CustomerRecord {
  const CustomerRecord({
    required this.customerKey,
    required this.name,
    required this.phone,
    required this.totalOrders,
    required this.completedOrActiveOrders,
    required this.totalSpent,
    required this.lastOrderDateLabel,
    required this.lastActiveLabel,
    this.orders = const [],
    this.orderNumbers = const [],
    required this.savedLocations,
    this.id,
    this.address,
    this.email,
  });

  final int? id;
  final String customerKey;
  final String name;
  final String phone;
  final String? address;
  final String? email;
  final int totalOrders;
  final int completedOrActiveOrders;
  final double totalSpent;
  final String lastOrderDateLabel;
  final String lastActiveLabel;
  final List<OrderRecord> orders;
  final List<String> orderNumbers;
  final List<SavedDeliveryLocation> savedLocations;

  // Factory constructor: parses a JSON map from `/api/v1/customers`.
  factory CustomerRecord.fromJson(Map<String, dynamic> json) {
    // Support either 'whatsapp_number' (API) or 'phone' (alternate key).
    final phone = (json['whatsapp_number'] ?? json['phone'] ?? '').toString();
    // Strip all spaces so phone numbers make clean, consistent widget/lookup keys.
    final normalizedKey = phone.replaceAll(RegExp(r'\s+'), '');
    // Parse ID only when present; otherwise keep it null.
    final id = json['id'] == null ? null : parseJsonInt(json['id']);

    return CustomerRecord(
      id: id,
      // Prefer normalized phone as key; fall back to numeric ID string if phone is blank.
      customerKey: normalizedKey.isNotEmpty ? normalizedKey : '${id ?? 0}',
      name: (json['name'] ?? 'Customer').toString(),
      phone: phone,
      address: json['address']?.toString(),
      email: json['email']?.toString(),
      totalOrders: parseJsonInt(json['total_orders']),
      completedOrActiveOrders: parseJsonInt(json['active_orders']),
      totalSpent: parseJsonDouble(json['total_spent']),
      // Convert ISO timestamps (e.g. "2026-12-20T14:30:00Z") to readable text.
      lastOrderDateLabel: formatIsoDateTime(json['last_order_at']),
      lastActiveLabel: formatIsoRelative(json['last_active_at']),
      // Parse saved map pins and drop any broken entry whose URL is empty.
      savedLocations: parseJsonMapList(json['saved_locations'])
          .map(SavedDeliveryLocation.fromJson)
          .where((loc) => loc.mapsUrl.isNotEmpty)
          .toList(),
      // Safely convert JSON array of order reference strings.
      orderNumbers: parseJsonStringList(json['order_numbers']),
    );
  }

  // --------------------------------------------------------------------------
  // WHAT: Getter returning the list of order numbers linked to this customer.
  // WHY:  Real API responses send `order_numbers` strings, while sample data
  //       populates full `orders` objects — this unifies both seamlessly.
  // INPUTS/STATE: `orderNumbers` and `orders`.
  // HOW:  Returns `orderNumbers` if non-empty; otherwise extracts them from `orders`.
  // --------------------------------------------------------------------------
  List<String> get resolvedOrderNumbers {
    if (orderNumbers.isNotEmpty) return orderNumbers;
    return orders.map((o) => o.orderNumber).toList();
  }

  // Convenience check: true when the customer has ordered more than once.
  bool get isRepeatCustomer => totalOrders > 1;

  // --------------------------------------------------------------------------
  // WHAT: Computes 1–2 uppercase avatar initials from the customer's name.
  // WHY:  Displays neat circular initials like "AP" for "Aarav Patel".
  // INPUTS/STATE: `name`.
  // HOW:  Splits name on spaces (ignoring blanks). Empty -> 'C', single word ->
  //       first letter, two+ words -> first letter of first + last word.
  // --------------------------------------------------------------------------
  String get initials {
    // Split on one or more spaces and throw away empty pieces.
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'C';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }
}
