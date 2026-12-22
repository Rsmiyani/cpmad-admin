import 'package:dio/dio.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/customers/data/models/customer_record.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
import 'package:bakebridge_admin/features/orders/data/orders_repository.dart';

abstract class CustomersRepository {
  Future<List<CustomerRecord>> fetchCustomers();
}

class ApiCustomersRepository implements CustomersRepository {
  const ApiCustomersRepository(this._apiClient);

  final ApiClient _apiClient;

  @override
  Future<List<CustomerRecord>> fetchCustomers() async {
    try {
      final response =
          await _apiClient.dio.get<List<dynamic>>('/api/v1/customers');
      return parseJsonMapList(response.data)
          .map(CustomerRecord.fromJson)
          .toList();
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to load customers.');
    }
  }
}

/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleCustomersRepository implements CustomersRepository {
  const SampleCustomersRepository();

  @override
  Future<List<CustomerRecord>> fetchCustomers() async {
    return aggregateCustomersFromOrders(SampleOrdersRepository.seedOrders());
  }

  static List<CustomerRecord> aggregateCustomersFromOrders(
    List<OrderRecord> orders,
  ) {
    final grouped = <String, List<OrderRecord>>{};
    for (final order in orders) {
      final normalizedPhone = order.customerPhone.replaceAll(RegExp(r'\s+'), '');
      grouped.putIfAbsent(normalizedPhone, () => []).add(order);
    }

    final customers = <CustomerRecord>[];
    for (final entry in grouped.entries) {
      final customerOrders = List<OrderRecord>.from(entry.value)
        ..sort((a, b) => b.id.compareTo(a.id));
      final latest = customerOrders.first;

      double totalSpent = 0;
      var activeCount = 0;
      final locations = <SavedDeliveryLocation>[];
      final seenUrls = <String>{};

      for (final order in customerOrders) {
        if (order.orderStatus != OrdersStatus.cancelled &&
            order.paymentStatus != OrderPaymentStatus.refunded) {
          totalSpent += order.finalTotal;
          activeCount += 1;
        }
        final url = order.deliveryMapsUrl;
        if (url != null && url.isNotEmpty && seenUrls.add(url)) {
          locations.add(
            SavedDeliveryLocation(
              label: (order.deliveryPlaceLabel?.trim().isNotEmpty ?? false)
                  ? order.deliveryPlaceLabel!.trim()
                  : 'Shared WhatsApp Pin',
              mapsUrl: url,
              orderNumber: order.orderNumber,
            ),
          );
        }
      }

      customers.add(
        CustomerRecord(
          customerKey: entry.key,
          name: latest.customerName,
          phone: latest.customerPhone,
          totalOrders: customerOrders.length,
          completedOrActiveOrders: activeCount,
          totalSpent: totalSpent,
          lastOrderDateLabel: latest.createdAtLabel,
          lastActiveLabel: latest.updatedAtLabel,
          orders: customerOrders,
          orderNumbers: customerOrders.map((o) => o.orderNumber).toList(),
          savedLocations: locations,
        ),
      );
    }

    customers.sort((a, b) {
      final bySpent = b.totalSpent.compareTo(a.totalSpent);
      if (bySpent != 0) return bySpent;
      return b.totalOrders.compareTo(a.totalOrders);
    });
    return customers;
  }
}
