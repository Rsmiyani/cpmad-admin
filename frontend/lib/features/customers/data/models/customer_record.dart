import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

class SavedDeliveryLocation {
  const SavedDeliveryLocation({
    required this.label,
    required this.mapsUrl,
    required this.orderNumber,
  });

  final String label;
  final String mapsUrl;
  final String orderNumber;

  factory SavedDeliveryLocation.fromJson(Map<String, dynamic> json) {
    return SavedDeliveryLocation(
      label: (json['label'] ?? 'Shared WhatsApp Pin').toString(),
      mapsUrl: (json['maps_url'] ?? '').toString(),
      orderNumber: (json['order_number'] ?? '').toString(),
    );
  }
}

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

  factory CustomerRecord.fromJson(Map<String, dynamic> json) {
    final phone = (json['whatsapp_number'] ?? json['phone'] ?? '').toString();
    final normalizedKey = phone.replaceAll(RegExp(r'\s+'), '');
    final id = json['id'] == null ? null : parseJsonInt(json['id']);

    return CustomerRecord(
      id: id,
      customerKey: normalizedKey.isNotEmpty ? normalizedKey : '${id ?? 0}',
      name: (json['name'] ?? 'Customer').toString(),
      phone: phone,
      address: json['address']?.toString(),
      email: json['email']?.toString(),
      totalOrders: parseJsonInt(json['total_orders']),
      completedOrActiveOrders: parseJsonInt(json['active_orders']),
      totalSpent: parseJsonDouble(json['total_spent']),
      lastOrderDateLabel: formatIsoDateTime(json['last_order_at']),
      lastActiveLabel: formatIsoRelative(json['last_active_at']),
      savedLocations: parseJsonMapList(json['saved_locations'])
          .map(SavedDeliveryLocation.fromJson)
          .where((loc) => loc.mapsUrl.isNotEmpty)
          .toList(),
      orderNumbers: parseJsonStringList(json['order_numbers']),
    );
  }

  List<String> get resolvedOrderNumbers {
    if (orderNumbers.isNotEmpty) return orderNumbers;
    return orders.map((o) => o.orderNumber).toList();
  }

  bool get isRepeatCustomer => totalOrders > 1;

  String get initials {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'C';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }
}
