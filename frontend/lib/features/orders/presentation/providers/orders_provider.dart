// ============================================================================
// FILE OVERVIEW:
// This file is the "brain" (state management layer using Riverpod) for the
// entire Orders feature in BakeBridge.
// What it manages:
//   - Fetching and updating orders from the backend (`OrdersController`).
//   - Remembering which orders the admin has already opened on this device
//     (`CheckedOrdersNotifier` using `shared_preferences`) for the unread badge.
//   - Counting unchecked active orders (`uncheckedOrdersCountProvider`).
//   - Parsing fuzzy dates/times ("Today", "Tomorrow", "21 Dec", "6:30 PM")
//     so orders can be sorted priority-wise (earliest due first, TBD last).
//   - Filtering orders by search query, status, payment, fulfilment, and date.
//   - Looking up one single order by its order number for the detail page.
// ============================================================================

// Provides MissingPluginException so we can safely ignore storage errors in tests.
import 'package:flutter/services.dart';
// Riverpod state management library (Provider, StateProvider, StateNotifier).
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Local key-value storage library to remember opened orders across restarts.
import 'package:shared_preferences/shared_preferences.dart';

// Shared API helper functions (ApiException, datetime payload builder).
import 'package:bakebridge_admin/core/network/api_helpers.dart';
// Provides `apiClientProvider` (configured Dio HTTP client).
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
// Data models and filter state class.
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
// Repository interface and real API implementation.
import 'package:bakebridge_admin/features/orders/data/orders_repository.dart';

// ----------------------------------------------------------------------------
// PROVIDER: ordersRepositoryProvider
// WHAT: Supplies the active `OrdersRepository` (real API by default).
// WHY: Using a Riverpod Provider lets tests easily override this with
//      `SampleOrdersRepository` without changing any UI code.
// INPUTS/STATE: Watches `apiClientProvider` to get the configured Dio client.
// HOW: Constructs and returns `ApiOrdersRepository(apiClient)`.
// ----------------------------------------------------------------------------
final ordersRepositoryProvider = Provider<OrdersRepository>(
  (ref) => ApiOrdersRepository(ref.watch(apiClientProvider)),
);

// ----------------------------------------------------------------------------
// PROVIDER: ordersFilterProvider
// WHAT: Stores the current `OrdersFilterState` (search text + dropdown filters).
// WHY: Any widget (OrdersPage, date dropdown provider, filtered list provider)
//      can read or update filters and stay automatically synchronized.
// INPUTS/STATE: Starts as an empty `OrdersFilterState()` (no active filters).
// HOW: `StateProvider` holds a single replaceable value; changing `.state`
//      automatically rebuilds every widget watching it.
// ----------------------------------------------------------------------------
final ordersFilterProvider = StateProvider<OrdersFilterState>(
  (ref) => const OrdersFilterState(),
);

// ----------------------------------------------------------------------------
// CLASS: OrdersController (Riverpod StateNotifier)
// WHAT: Holds the live list of all orders inside an `AsyncValue` (loading /
//       data / error) and exposes action methods (confirm, paid, prepare, etc.).
// WHY: Centralizes every order API call so the UI only needs to call one clean
//      method like `notifier.confirmOrder('BB-1048')` and Riverpod updates
//      every screen showing that order instantly.
// INPUTS/STATE:
//   - `_repository`: Used to call the backend API.
//   - `state`: `AsyncValue<List<OrderRecord>>` representing Loading, Loaded,
//              or Error state.
// HOW:
//   1. Constructor starts in `loading` state and immediately calls `loadOrders()`.
//   2. `refreshSilently()` refreshes in the background without flashing a spinner.
//   3. Action methods find the order, call the repo, and patch the updated
//      order directly into `state` via `_applyUpdated()` (no full reload lag).
// ----------------------------------------------------------------------------
class OrdersController extends StateNotifier<AsyncValue<List<OrderRecord>>> {
  // Starts in loading state and immediately kicks off the initial fetch.
  OrdersController(this._repository) : super(const AsyncValue.loading()) {
    loadOrders();
  }

  // The repository messenger (live API or sample repo during tests).
  final OrdersRepository _repository;

  // Fetches all orders from the server and shows a full loading spinner.
  Future<void> loadOrders() async {
    // Switch UI into loading spinner state.
    state = const AsyncValue.loading();
    try {
      // Wait for the backend API response.
      final orders = await _repository.fetchOrders();
      // Safety check: stop if this controller was already closed while waiting.
      if (!mounted) return;
      // Save the fresh list and tell listening widgets to rebuild.
      state = AsyncValue.data(orders);
    } catch (err, st) {
      // Stop if disposed while the request failed.
      if (!mounted) return;
      // Store the error + stack trace so the UI can show a Retry button.
      state = AsyncValue.error(err, st);
    }
  }

  // Silently re-downloads orders when the Orders page opens so old cached
  // orders stay visible instead of flashing a loading spinner.
  /// Fetches fresh orders from the backend without flashing a full-screen spinner
  /// when existing orders are already displayed.
  Future<void> refreshSilently() async {
    // If nothing is loaded yet, fall back to the normal loading spinner flow.
    if (!state.hasValue) {
      await loadOrders();
      return;
    }
    try {
      // Fetch latest orders in the background.
      final orders = await _repository.fetchOrders();
      if (!mounted) return;
      // Quietly replace the displayed list with fresh data.
      state = AsyncValue.data(orders);
    } catch (_) {
      // Keep displaying existing orders on transient background refresh error.
    }
  }

  // Searches the currently loaded list for a matching `orderNumber` (or null).
  OrderRecord? _findByNumber(String orderNumber) {
    final list = state.valueOrNull;
    if (list == null) return null;
    for (final order in list) {
      if (order.orderNumber == orderNumber) return order;
    }
    return null;
  }

  // Replaces one single updated order inside our in-memory list so the UI
  // refreshes immediately without re-downloading every order again.
  void _applyUpdated(OrderRecord updated) {
    final currentList = state.valueOrNull;
    // If there was no list yet, start a new list with this order.
    if (currentList == null) {
      state = AsyncValue.data([updated]);
      return;
    }
    var replaced = false;
    // Build a new list replacing the order that matches by id or orderNumber.
    final nextList = currentList.map((order) {
      if (order.id == updated.id || order.orderNumber == updated.orderNumber) {
        replaced = true;
        return updated;
      }
      return order;
    }).toList();
    // If the order wasn't already in the list, insert it at the top.
    if (!replaced) {
      nextList.insert(0, updated);
    }
    // Emit the new list so Riverpod notifies every listening widget.
    state = AsyncValue.data(nextList);
  }

  // Helper that fetches a loaded order by number or throws a clear error.
  OrderRecord _requireOrder(String orderNumber) {
    final existing = _findByNumber(orderNumber);
    if (existing == null) {
      throw ApiException('Order $orderNumber is not loaded.');
    }
    return existing;
  }

  // Step 1: Moves order from Pending -> Confirmed and sends `order_confirmation`.
  Future<OrderRecord> confirmOrder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.confirmed,
    );
    _applyUpdated(updated);
    return updated;
  }

  // Step 2a: Sends a WhatsApp `payment_pending` reminder without changing status.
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

  // Step 2b: Marks payment as PAID and triggers `payment_received`.
  Future<OrderRecord> markPaymentReceived(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderPayment(
      order.id,
      paymentStatus: OrderPaymentStatus.paid,
    );
    _applyUpdated(updated);
    return updated;
  }

  // Step 3: Moves order to Preparing and triggers `order_preparing`.
  Future<OrderRecord> startPreparing(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.preparing,
    );
    _applyUpdated(updated);
    return updated;
  }

  // Step 4: Moves order to Ready and triggers `order_ready`.
  Future<OrderRecord> markReady(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.ready,
    );
    _applyUpdated(updated);
    return updated;
  }

  // Step 5 (Pickup flow): Sends `pickup_reminder` to remind customer to collect.
  Future<OrderRecord> sendPickupReminder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.sendPickupReminder(order.id);
    _applyUpdated(updated);
    return updated;
  }

  // Step 5 (Delivery flow): Marks Dispatched and triggers `order_dispatched`.
  Future<OrderRecord> dispatchOrder(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.dispatched,
    );
    _applyUpdated(updated);
    return updated;
  }

  // Final step: Marks order as Completed (handed over / delivered).
  Future<OrderRecord> markDelivered(String orderNumber) async {
    final order = _requireOrder(orderNumber);
    final updated = await _repository.updateOrderStatus(
      order.id,
      status: OrdersStatus.completed,
    );
    _applyUpdated(updated);
    return updated;
  }

  // Other Action: Updates cake message, notes, and total price via API.
  Future<OrderRecord> modifyOrder(
    String orderNumber, {
    required String cakeMessage,
    required String notes,
    required double finalTotal,
  }) async {
    final order = _requireOrder(orderNumber);
    // Combine non-empty cake message and notes into one clean note string.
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

  // Other Action: Moves the order to a new pickup/delivery date and time slot.
  Future<OrderRecord> rescheduleOrder(
    String orderNumber, {
    required String scheduledDate,
    required String scheduledSlot,
  }) async {
    final order = _requireOrder(orderNumber);
    // Convert friendly text like "Tomorrow" + "5:00 PM" into the backend payload format.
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

  // Other Action: Cancels the order with an optional reason.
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

  // Other Action: Marks payment as Refunded with an optional note/reference ID.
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

// ----------------------------------------------------------------------------
// PROVIDER: ordersControllerProvider
// WHAT: Exposes the single shared `OrdersController` and its `AsyncValue` list.
// WHY: All screens watch this provider to stay in sync whenever orders load or
//      change.
// INPUTS/STATE: Watches `ordersRepositoryProvider` so it rebuilds if overridden.
// HOW: Riverpod creates one `OrdersController` instance and disposes it when
//      no longer needed.
// ----------------------------------------------------------------------------
final ordersControllerProvider =
    StateNotifierProvider<OrdersController, AsyncValue<List<OrderRecord>>>(
  (ref) => OrdersController(ref.watch(ordersRepositoryProvider)),
);

// Key name used inside the browser/phone's SharedPreferences local storage.
const _checkedOrdersPrefsKey = 'bakebridge_checked_orders_v1';

// ----------------------------------------------------------------------------
// CLASS: CheckedOrdersNotifier
// WHAT: Tracks which order numbers (e.g., {"BB-1048", "BB-1047"}) the bakery
//       admin has opened/viewed on this device.
// WHY: Powers the orange "unread dot" on the Orders list and the sidebar badge
//      count, so staff never miss a newly arrived order.
// INPUTS/STATE: `state` is a `Set<String>` (unique uppercase order numbers).
// HOW:
//   - On startup, `_load()` reads the saved list from `SharedPreferences`.
//   - When the admin opens an order detail page, `markChecked()` immediately
//     updates memory AND saves the updated list permanently to local storage.
//   - Catches `MissingPluginException` so automated tests without device
//     storage still pass cleanly.
// ----------------------------------------------------------------------------
class CheckedOrdersNotifier extends StateNotifier<Set<String>> {
  // Starts with an empty set, then immediately loads saved IDs from disk.
  CheckedOrdersNotifier() : super(const <String>{}) {
    _load();
  }

  // Loads previously opened order numbers from device/browser local storage.
  Future<void> _load() async {
    try {
      // Open SharedPreferences local storage.
      final prefs = await SharedPreferences.getInstance();
      // Read the saved string list under our versioned key.
      final saved = prefs.getStringList(_checkedOrdersPrefsKey);
      // Bail out if widget/provider was disposed or nothing was saved yet.
      if (!mounted || saved == null) return;
      // Merge saved uppercase IDs into state using Set spread syntax.
      state = {...state, ...saved.map((e) => e.toUpperCase())};
    } on MissingPluginException {
      // Safe no-op in headless widget tests without plugin registration.
    } catch (_) {
      // Ignore storage read failures gracefully.
    }
  }

  // Marks one order number as "seen/checked" both in memory and in storage.
  Future<void> markChecked(String orderNumber) async {
    // Normalize casing and whitespace so "bb-1048" and "BB-1048" match.
    final key = orderNumber.trim().toUpperCase();
    // Skip work if empty or already marked as checked.
    if (key.isEmpty || state.contains(key)) return;
    // Create a brand-new Set (immutable update) so Riverpod triggers rebuilds.
    final next = {...state, key};
    // Update UI instantly before waiting for disk storage write.
    state = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Persist the updated list so the badge stays accurate after refresh.
      await prefs.setStringList(_checkedOrdersPrefsKey, next.toList());
    } on MissingPluginException {
      // Safe no-op in headless widget tests.
    } catch (_) {
      // Keep in-memory state if persistence fails.
    }
  }
}

// Riverpod provider exposing the Set of checked/opened order numbers.
final checkedOrdersProvider =
    StateNotifierProvider<CheckedOrdersNotifier, Set<String>>(
  (ref) => CheckedOrdersNotifier(),
);

// ----------------------------------------------------------------------------
// PROVIDER: uncheckedOrdersCountProvider
// WHAT: Computes the number shown on the sidebar "Orders" unread badge.
// WHY: Alerts the bakery owner to new active orders they haven't opened yet.
// INPUTS/STATE: Watches both `ordersControllerProvider` and `checkedOrdersProvider`.
// HOW: Counts orders that are NOT Completed, NOT Cancelled, and NOT inside the
//      `checked` set.
// ----------------------------------------------------------------------------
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

// Lookup table turning short/full English month names into month numbers (1-12).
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

// Short month names ordered index 0 = Jan ... index 11 = Dec for display labels.
const List<String> _monthShortNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

// Regex matching dates like "21 Dec" or "5 January".
final _dayMonthPattern = RegExp(
  r'\b(\d{1,2})\s+(jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december)\b',
  caseSensitive: false,
);
// Regex matching dates like "Dec 21" or "January 5".
final _monthDayPattern = RegExp(
  r'\b(jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december)\s+(\d{1,2})\b',
  caseSensitive: false,
);
// Regex matching 12-hour times like "6:30 PM" or "11 AM".
final _time12Pattern = RegExp(
  r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b',
  caseSensitive: false,
);

// Converts a DateTime into a sortable key string like "2026-12-23".
String _toDateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

// ----------------------------------------------------------------------------
// HELPER: _parseStartDate
// WHAT: Figures out the calendar date (year, month, day) of an order even if
//       it's stored as "Today", "Tomorrow", "21 Dec", or an ISO timestamp.
// WHY: Needed for both the Date filter dropdown and priority-wise sorting.
// INPUTS/STATE: `order` and reference `base` ("now" date).
// HOW: Checks ISO format first, then relative words ("day after tomorrow",
//      "tomorrow", "today"), then regexes for "21 Dec" / "Dec 21". Rolls into
//      next year if a parsed month/day appears more than 180 days in the past.
// ----------------------------------------------------------------------------
DateTime? _parseStartDate(OrderRecord order, DateTime base) {
  // 1. Best case: backend sent a full ISO timestamp containing 'T' (e.g., 2026-12-23T18:30:00).
  final isoRaw = order.requestedDatetime?.trim();
  if (isoRaw != null && isoRaw.contains('T')) {
    final iso = DateTime.tryParse(isoRaw)?.toLocal();
    if (iso != null) return DateTime(iso.year, iso.month, iso.day);
  }

  // 2. Fallback: inspect human-readable text like "Today", "Tomorrow", "21 Dec".
  final combined = '${order.scheduledDate} ${order.requestedDatetime ?? ''}'.trim();
  final lower = combined.toLowerCase();
  // Return null for empty or "TBD" dates so they sort to the bottom.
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

  // 3. Try matching "21 Dec" first, then "Dec 21".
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
  // Handle year wrap-around (e.g., in December, "5 Jan" means NEXT year's January).
  if (base.difference(candidate).inDays > 180) {
    candidate = DateTime(base.year + 1, month, day);
  }
  return candidate;
}

// ----------------------------------------------------------------------------
// HELPER: _parseStartTime
// WHAT: Extracts the starting (hour, minute) in 24-hour time from an order.
// WHY: Lets two orders on the same day sort chronologically (e.g., 11 AM before
//      6:30 PM).
// INPUTS/STATE: `order`.
// HOW: Checks ISO timestamp first, then regex-parses 12-hour slot text like
//      "6:30 PM – 7:30 PM". Returns (23, 59) if no time is specified so untimed
//      orders appear after timed ones on the same day.
// ----------------------------------------------------------------------------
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
    // Convert 12-hour AM/PM into 24-hour clock (1 PM -> 13, 12 AM -> 0).
    if (ampm == 'pm' && hour != 12) hour += 12;
    if (ampm == 'am' && hour == 12) hour = 0;
    return (hour, minute);
  }
  // No time found -> treat as end-of-day (11:59 PM) when sorting.
  return (23, 59);
}

// Combines parsed date + parsed time into one comparable DateTime (or null for TBD).
DateTime? parseOrderScheduleDateTime(OrderRecord order, {DateTime? now}) {
  final base = (now ?? DateTime.now()).toLocal();
  final dateOnly = _parseStartDate(order, base);
  if (dateOnly == null) return null;
  final (hour, minute) = _parseStartTime(order);
  return DateTime(dateOnly.year, dateOnly.month, dateOnly.day, hour, minute);
}

// Returns the filter key string ("YYYY-MM-DD" or "TBD") for an order's due date.
String orderDateKey(OrderRecord order, {DateTime? now}) {
  final base = (now ?? DateTime.now()).toLocal();
  final dateOnly = _parseStartDate(order, base);
  if (dateOnly == null) return 'TBD';
  return _toDateKey(dateOnly);
}

// Turns a date key like "2026-12-23" into a friendly dropdown label ("Today (23 Dec)").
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

// Public wrapper converting a picked calendar DateTime into a 'YYYY-MM-DD' key.
String dateKeyFromDateTime(DateTime date) => _toDateKey(date);

// ----------------------------------------------------------------------------
// PROVIDER: orderDateOptionsProvider
// WHAT: Builds the sorted list of unique due dates for the Date filter dropdown.
// WHY: Only shows dates that actually have orders (plus 'TBD' at the end if
//      any order lacks a date), keeping the dropdown short and relevant.
// INPUTS/STATE: Watches `ordersControllerProvider` and `ordersFilterProvider`.
// HOW: Loops orders (ignoring Completed when status filter is default), gathers
//      keys in a Set to deduplicate, sorts chronologically, and appends 'TBD'.
// ----------------------------------------------------------------------------
final orderDateOptionsProvider = Provider<List<String>>((ref) {
  final orders = ref.watch(ordersControllerProvider).valueOrNull ?? const [];
  final filter = ref.watch(ordersFilterProvider);
  // Set automatically guarantees each date appears only once.
  final keys = <String>{};
  for (final order in orders) {
    // Match default list behavior: exclude Completed orders unless explicitly viewed.
    if (filter.statusFilter == null &&
        order.orderStatus == OrdersStatus.completed) {
      continue;
    }
    keys.add(orderDateKey(order));
  }
  // ISO strings ('YYYY-MM-DD') sort naturally in chronological order!
  final sorted = keys.where((k) => k != 'TBD').toList()..sort();
  // Always keep 'TBD' (no date) at the very end of the dropdown.
  if (keys.contains('TBD')) sorted.add('TBD');
  return sorted;
});

// ----------------------------------------------------------------------------
// PROVIDER: filteredOrdersProvider
// WHAT: Produces the final filtered AND priority-sorted orders list shown on
//       the Orders page.
// WHY: Keeps heavy search/filter/sort math out of the UI `build()` method so
//      the screen code stays readable and reactive.
// INPUTS/STATE: Watches `ordersControllerProvider` and `ordersFilterProvider`.
// HOW:
//   1. Filters out Completed orders by default (unless explicitly chosen).
//   2. Applies status, payment, fulfilment, and date dropdown filters.
//   3. Matches search text against order number, name, phone (ignoring spaces),
//      or any cake item's name / product code.
//   4. Sorts earliest scheduled date/time FIRST (highest priority), TBD LAST,
//      and breaks ties by numeric order ID.
// ----------------------------------------------------------------------------
final filteredOrdersProvider = Provider<AsyncValue<List<OrderRecord>>>((ref) {
  final ordersAsync = ref.watch(ordersControllerProvider);
  final filter = ref.watch(ordersFilterProvider);

  // `.whenData()` transforms the loaded list while preserving loading/error states.
  return ordersAsync.whenData((orders) {
    // Lowercase & trim the search query once before checking every order.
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
      // Check payment filter dropdown if one is selected.
      if (filter.paymentFilter != null &&
          order.paymentStatus != filter.paymentFilter) {
        return false;
      }
      // Check pickup/delivery dropdown if one is selected.
      if (filter.fulfillmentFilter != null &&
          order.fulfillmentType != filter.fulfillmentFilter) {
        return false;
      }
      // Check selected date filter key if one is selected.
      if (filter.dateFilter != null &&
          orderDateKey(order) != filter.dateFilter) {
        return false;
      }
      // Run case-insensitive text search when search bar is non-empty.
      if (query.isNotEmpty) {
        final matchesOrderNumber =
            order.orderNumber.toLowerCase().contains(query);
        final matchesName = order.customerName.toLowerCase().contains(query);
        // Strip spaces from phone numbers so "9825011234" matches "+91 98250 11234".
        final matchesPhone = order.customerPhone
            .replaceAll(' ', '')
            .toLowerCase()
            .contains(query.replaceAll(' ', ''));
        // Check if ANY cake inside the order matches by name or product code.
        final matchesItems = order.items.any(
          (i) =>
              i.name.toLowerCase().contains(query) ||
              i.productCode.toLowerCase().contains(query),
        );
        // Exclude this order only if NONE of the 4 fields matched.
        if (!matchesOrderNumber &&
            !matchesName &&
            !matchesPhone &&
            !matchesItems) {
          return false;
        }
      }
      // Passed every filter check — keep this order!
      return true;
    }).toList();

    // Priority-wise sorting: earliest scheduled date/time first, TBD last.
    final now = DateTime.now();
    filtered.sort((a, b) {
      final da = parseOrderScheduleDateTime(a, now: now);
      final db = parseOrderScheduleDateTime(b, now: now);
      // Both orders have valid dates/times -> compare chronologically.
      if (da != null && db != null) {
        final cmp = da.compareTo(db);
        if (cmp != 0) return cmp;
      } else if (da != null && db == null) {
        // Orders WITH a date always come before TBD orders.
        return -1;
      } else if (da == null && db != null) {
        return 1;
      }
      // Tie-breaker: lower database ID first (older order placed first).
      return a.id.compareTo(b.id);
    });
    return filtered;
  });
});

// ----------------------------------------------------------------------------
// PROVIDER: orderByNumberProvider (Riverpod Provider.family)
// WHAT: Looks up one single `OrderRecord?` by its `orderNumber` (e.g., "BB-1048").
// WHY: `OrderDetailPage` receives just the order number from the URL
//      (`/orders/BB-1048`) and watches this provider to stay live-updated.
// INPUTS/STATE: Parameter `orderNumber` passed via `.family`.
// HOW: Watches `ordersControllerProvider`, loops through orders ignoring case,
//      and returns the match (or null if not found).
// ----------------------------------------------------------------------------
final orderByNumberProvider =
    Provider.family<AsyncValue<OrderRecord?>, String>((ref, orderNumber) {
  final target = orderNumber.trim().toUpperCase();
  return ref.watch(ordersControllerProvider).whenData((orders) {
    for (final order in orders) {
      if (order.orderNumber.toUpperCase() == target) {
        return order;
      }
    }
    // Returning null lets the detail page show a friendly "Order not found" screen.
    return null;
  });
});
