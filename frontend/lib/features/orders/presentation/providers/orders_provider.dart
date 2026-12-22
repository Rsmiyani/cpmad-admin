import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
import 'package:bakebridge_admin/features/orders/data/orders_repository.dart';

final ordersRepositoryProvider = Provider<OrdersRepository>(
  (ref) => ApiOrdersRepository(ref.watch(apiClientProvider)),
);

final ordersFilterProvider = StateProvider<OrdersFilterState>(
  (ref) => const OrdersFilterState(),
);

class OrdersController extends StateNotifier<AsyncValue<List<OrderRecord>>> {
  OrdersController(this._repository) : super(const AsyncValue.loading()) {
    loadOrders();
  }

  final OrdersRepository _repository;

  Future<void> loadOrders() async {
    state = const AsyncValue.loading();
    try {
      final orders = await _repository.fetchOrders();
      if (!mounted) return;
      state = AsyncValue.data(orders);
    } catch (err, st) {
      if (!mounted) return;
      state = AsyncValue.error(err, st);
    }
  }

  /// Fetches fresh orders from the backend without flashing a full-screen spinner
  /// when existing orders are already displayed.
  Future<void> refreshSilently() async {
    if (!state.hasValue) {
      await loadOrders();
      return;
    }
    try {
      final orders = await _repository.fetchOrders();
      if (!mounted) return;
      state = AsyncValue.data(orders);
    } catch (_) {
      // Keep displaying existing orders on transient background refresh error.
    }
  }

  OrderRecord? _findByNumber(String orderNumber) {
    final list = state.valueOrNull;
    if (list == null) return null;
    for (final order in list) {
      if (order.orderNumber == orderNumber) return order;
    }
    return null;
  }

  void _applyUpdated(OrderRecord updated) {
    final currentList = state.valueOrNull;
    if (currentList == null) {
      state = AsyncValue.data([updated]);
      return;
    }
    var replaced = false;
    final nextList = currentList.map((order) {
      if (order.id == updated.id || order.orderNumber == updated.orderNumber) {
        replaced = true;
        return updated;
      }
      return order;
    }).toList();
    if (!replaced) {
      nextList.insert(0, updated);
    }
    state = AsyncValue.data(nextList);
  }

  OrderRecord _requireOrder(String orderNumber) {
    final existing = _findByNumber(orderNumber);
    if (existing == null) {
      throw ApiException('Order $orderNumber is not loaded.');
    }
    return existing;
  }

  Future<OrderRecord> confirmOrder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.confirmed,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> sendPaymentReminder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderPayment(
      order.id,
      paymentStatus: order.paymentStatus,
      sendReminder: true,
      note: 'Reminder sent for balance due',
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> markPaymentReceived(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderPayment(
      order.id,
      paymentStatus: OrderPaymentStatus.paid,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> startPreparing(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.preparing,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> markReady(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.ready,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> sendPickupReminder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.sendPickupReminder(order.id);
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> dispatchOrder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.dispatched,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> markDelivered(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.completed,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> modifyOrder(
    String orderNumber, {
    required String cakeMessage,
    required String notes,
    required double finalTotal,
  }) async {
    final order = _requireOrder(orderNumber);
    final combinedNote = [
      if (cakeMessage.trim().isNotEmpty) 'Cake message: ${cakeMessage.trim()}',
      if (notes.trim().isNotEmpty) notes.trim(),
    ].join(' · ');
    final updated = await _repository.modifyOrder(
      order.id,
      finalTotal: finalTotal,
      requestedDatetime: order.requestedDatetime,
      deliveryAddress: order.deliveryAddress,
      note: combinedNote.isEmpty ? null : combinedNote,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> rescheduleOrder(
    String orderNumber, {
    required String scheduledDate,
    required String scheduledSlot,
  }) async {
    final order = _requireOrder(orderNumber);
    final payloadDatetime = buildRequestedDateTimePayload(
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      fallbackIso: order.requestedDatetime,
    );
    final updated = await _repository.rescheduleOrder(
      order.id,
      requestedDatetime: payloadDatetime,
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> cancelOrder(
    String orderNumber, {
    String reason = '',
  }) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.cancelOrder(
      order.id,
      reason: reason.trim().isEmpty ? null : reason.trim(),
    );
    _applyUpdated(updated);
    return updated;
  }

  Future<OrderRecord> refundOrder(
    String orderNumber, {
    String note = '',
  }) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderPayment(
      order.id,
      paymentStatus: OrderPaymentStatus.refunded,
      note: note.trim().isEmpty ? 'Full refund marked' : note.trim(),
    );
    _applyUpdated(updated);
    return updated;
  }
}

final ordersControllerProvider =
    StateNotifierProvider<OrdersController, AsyncValue<List<OrderRecord>>>(
  (ref) => OrdersController(ref.watch(ordersRepositoryProvider)),
);

final filteredOrdersProvider = Provider<AsyncValue<List<OrderRecord>>>((ref) {
  final ordersAsync = ref.watch(ordersControllerProvider);
  final filter = ref.watch(ordersFilterProvider);

  return ordersAsync.whenData((orders) {
    final query = filter.searchQuery.trim().toLowerCase();
    return orders.where((order) {
      if (filter.statusFilter != null &&
          order.orderStatus != filter.statusFilter) {
        return false;
      }
      if (filter.paymentFilter != null &&
          order.paymentStatus != filter.paymentFilter) {
        return false;
      }
      if (filter.fulfillmentFilter != null &&
          order.fulfillmentType != filter.fulfillmentFilter) {
        return false;
      }
      if (query.isNotEmpty) {
        final matchesOrderNumber =
            order.orderNumber.toLowerCase().contains(query);
        final matchesName = order.customerName.toLowerCase().contains(query);
        final matchesPhone = order.customerPhone
            .replaceAll(' ', '')
            .toLowerCase()
            .contains(query.replaceAll(' ', ''));
        final matchesItems = order.items.any(
          (i) =>
              i.name.toLowerCase().contains(query) ||
              i.productCode.toLowerCase().contains(query),
        );
        if (!matchesOrderNumber &&
            !matchesName &&
            !matchesPhone &&
            !matchesItems) {
          return false;
        }
      }
      return true;
    }).toList();
  });
});

final orderByNumberProvider =
    Provider.family<AsyncValue<OrderRecord?>, String>((ref, orderNumber) {
  final target = orderNumber.trim().toUpperCase();
  return ref.watch(ordersControllerProvider).whenData((orders) {
    for (final order in orders) {
      if (order.orderNumber.toUpperCase() == target) {
        return order;
      }
    }
    return null;
  });
});
