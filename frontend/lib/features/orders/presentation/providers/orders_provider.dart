import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

const _checkedOrdersPrefsKey = 'bakebridge_checked_orders_v1';

class CheckedOrdersNotifier extends StateNotifier<Set<String>> {
  CheckedOrdersNotifier() : super(const <String>{}) {
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_checkedOrdersPrefsKey);
      if (!mounted || saved == null) return;
      state = {...state, ...saved.map((e) => e.toUpperCase())};
    } on MissingPluginException {
      // Safe no-op in headless widget tests without plugin registration.
    } catch (_) {
      // Ignore storage read failures gracefully.
    }
  }

  Future<void> markChecked(String orderNumber) async {
    final key = orderNumber.trim().toUpperCase();
    if (key.isEmpty || state.contains(key)) return;
    final next = {...state, key};
    state = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_checkedOrdersPrefsKey, next.toList());
    } on MissingPluginException {
      // Safe no-op in headless widget tests.
    } catch (_) {
      // Keep in-memory state if persistence fails.
    }
  }
}

final checkedOrdersProvider =
    StateNotifierProvider<CheckedOrdersNotifier, Set<String>>(
  (ref) => CheckedOrdersNotifier(),
);

/// Strictly unchecked/unopened active orders (excludes Completed & Cancelled).
final uncheckedOrdersCountProvider = Provider<int>((ref) {
  final orders = ref.watch(ordersControllerProvider).valueOrNull ?? const [];
  final checked = ref.watch(checkedOrdersProvider);
  return orders
      .where(
        (o) =>
            o.orderStatus != OrdersStatus.completed &&
            o.orderStatus != OrdersStatus.cancelled &&
            !checked.contains(o.orderNumber.toUpperCase()),
      )
      .length;
});

const Map<String, int> _monthLookup = {
  'jan': 1, 'january': 1,
  'feb': 2, 'february': 2,
  'mar': 3, 'march': 3,
  'apr': 4, 'april': 4,
  'may': 5,
  'jun': 6, 'june': 6,
  'jul': 7, 'july': 7,
  'aug': 8, 'august': 8,
  'sep': 9, 'sept': 9, 'september': 9,
  'oct': 10, 'october': 10,
  'nov': 11, 'november': 11,
  'dec': 12, 'december': 12,
};

const List<String> _monthShortNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

final _dayMonthPattern = RegExp(
  r'\b(\d{1,2})\s+(jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december)\b',
  caseSensitive: false,
);
final _monthDayPattern = RegExp(
  r'\b(jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december)\s+(\d{1,2})\b',
  caseSensitive: false,
);
final _time12Pattern = RegExp(
  r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b',
  caseSensitive: false,
);

String _toDateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime? _parseStartDate(OrderRecord order, DateTime base) {
  final isoRaw = order.requestedDatetime?.trim();
  if (isoRaw != null && isoRaw.contains('T')) {
    final iso = DateTime.tryParse(isoRaw)?.toLocal();
    if (iso != null) return DateTime(iso.year, iso.month, iso.day);
  }

  final combined = '${order.scheduledDate} ${order.requestedDatetime ?? ''}'.trim();
  final lower = combined.toLowerCase();
  if (lower.isEmpty || lower.startsWith('tbd')) return null;
  if (lower.contains('day after tomorrow')) {
    final d = base.add(const Duration(days: 2));
    return DateTime(d.year, d.month, d.day);
  }
  if (lower.contains('tomorrow')) {
    final d = base.add(const Duration(days: 1));
    return DateTime(d.year, d.month, d.day);
  }
  if (lower.contains('today')) {
    return DateTime(base.year, base.month, base.day);
  }

  int? day;
  int? month;
  final dm = _dayMonthPattern.firstMatch(combined);
  if (dm != null) {
    day = int.tryParse(dm.group(1)!);
    month = _monthLookup[dm.group(2)!.toLowerCase()];
  } else {
    final md = _monthDayPattern.firstMatch(combined);
    if (md != null) {
      month = _monthLookup[md.group(1)!.toLowerCase()];
      day = int.tryParse(md.group(2)!);
    }
  }
  if (day == null || month == null) return null;
  var candidate = DateTime(base.year, month, day);
  if (base.difference(candidate).inDays > 180) {
    candidate = DateTime(base.year + 1, month, day);
  }
  return candidate;
}

(int, int) _parseStartTime(OrderRecord order) {
  final isoRaw = order.requestedDatetime?.trim();
  if (isoRaw != null && isoRaw.contains('T')) {
    final iso = DateTime.tryParse(isoRaw)?.toLocal();
    if (iso != null) return (iso.hour, iso.minute);
  }
  final slotText = '${order.scheduledSlot} ${order.requestedDatetime ?? ''}';
  final m = _time12Pattern.firstMatch(slotText);
  if (m != null) {
    var hour = int.tryParse(m.group(1)!) ?? 0;
    final minute = int.tryParse(m.group(2) ?? '0') ?? 0;
    final ampm = m.group(3)!.toLowerCase();
    if (ampm == 'pm' && hour != 12) hour += 12;
    if (ampm == 'am' && hour == 12) hour = 0;
    return (hour, minute);
  }
  return (23, 59);
}

DateTime? parseOrderScheduleDateTime(OrderRecord order, {DateTime? now}) {
  final base = (now ?? DateTime.now()).toLocal();
  final dateOnly = _parseStartDate(order, base);
  if (dateOnly == null) return null;
  final (hour, minute) = _parseStartTime(order);
  return DateTime(dateOnly.year, dateOnly.month, dateOnly.day, hour, minute);
}

String orderDateKey(OrderRecord order, {DateTime? now}) {
  final base = (now ?? DateTime.now()).toLocal();
  final dateOnly = _parseStartDate(order, base);
  if (dateOnly == null) return 'TBD';
  return _toDateKey(dateOnly);
}

String formatOrderDateFilterLabel(String key, {DateTime? now}) {
  if (key == 'TBD') return 'No Date (TBD)';
  final parsed = DateTime.tryParse(key);
  if (parsed == null) return key;
  final base = (now ?? DateTime.now()).toLocal();
  final today = DateTime(base.year, base.month, base.day);
  final tomorrow = today.add(const Duration(days: 1));
  final target = DateTime(parsed.year, parsed.month, parsed.day);
  final short = '${parsed.day} ${_monthShortNames[parsed.month - 1]}';
  if (target == today) return 'Today ($short)';
  if (target == tomorrow) return 'Tomorrow ($short)';
  return short;
}

String dateKeyFromDateTime(DateTime date) => _toDateKey(date);

final orderDateOptionsProvider = Provider<List<String>>((ref) {
  final orders = ref.watch(ordersControllerProvider).valueOrNull ?? const [];
  final filter = ref.watch(ordersFilterProvider);
  final keys = <String>{};
  for (final order in orders) {
    if (filter.statusFilter == null &&
        order.orderStatus == OrdersStatus.completed) {
      continue;
    }
    keys.add(orderDateKey(order));
  }
  final sorted = keys.where((k) => k != 'TBD').toList()..sort();
  if (keys.contains('TBD')) sorted.add('TBD');
  return sorted;
});

final filteredOrdersProvider = Provider<AsyncValue<List<OrderRecord>>>((ref) {
  final ordersAsync = ref.watch(ordersControllerProvider);
  final filter = ref.watch(ordersFilterProvider);

  return ordersAsync.whenData((orders) {
    final query = filter.searchQuery.trim().toLowerCase();
    final filtered = orders.where((order) {
      // Hide Completed orders by default; show them only when explicitly filtered.
      if (filter.statusFilter == null) {
        if (order.orderStatus == OrdersStatus.completed) {
          return false;
        }
      } else if (order.orderStatus != filter.statusFilter) {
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
      if (filter.dateFilter != null &&
          orderDateKey(order) != filter.dateFilter) {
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

    // Priority-wise sorting: earliest scheduled date/time first, TBD last.
    final now = DateTime.now();
    filtered.sort((a, b) {
      final da = parseOrderScheduleDateTime(a, now: now);
      final db = parseOrderScheduleDateTime(b, now: now);
      if (da != null && db != null) {
        final cmp = da.compareTo(db);
        if (cmp != 0) return cmp;
      } else if (da != null && db == null) {
        return -1;
      } else if (da == null && db != null) {
        return 1;
      }
      return a.id.compareTo(b.id);
    });
    return filtered;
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
