// ============================================================================
// FILE OVERVIEW:
// This file builds the main "Orders" list screen in BakeBridge.
// What the bakery owner can do here:
//   - View quick summary stat cards (Awaiting Payment, Preparing, Ready) that
//     also act as clickable one-tap status filters.
//   - Search by order ID, customer name, phone number, or cake name/code.
//   - Filter by Due Date (dropdown OR calendar date picker), Order Status,
//     Payment Status, and Fulfilment type (Pickup / Delivery).
//   - See an orange unread dot next to active orders not yet opened.
//   - View orders sorted earliest-due first in a desktop table (>= 860px wide)
//     OR mobile stacked cards (< 860px wide).
//   - Tap any order to jump to `/orders/<orderNumber>` (Order Detail page).
// ============================================================================

// Core Flutter UI widgets (Scaffold, Row, Column, TextField, DatePicker, etc.).
import 'package:flutter/material.dart';
// Riverpod widgets (ConsumerStatefulWidget, ConsumerState) so this page reacts to providers.
import 'package:flutter_riverpod/flutter_riverpod.dart';
// GoRouter for clean URL navigation like `context.go('/orders/BB-1048')`.
import 'package:go_router/go_router.dart';

// BakeBridge brand colors, soft shadows, and shared corner radius.
import 'package:bakebridge_admin/core/theme/app_theme.dart';
// Shared portal layout wrapper (sidebar navigation, header bar, mobile drawer).
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
// Provides the `formatInr()` helper to format money like "₹1,850".
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
// Order data models, enums, and OrdersFilterState.
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
// Riverpod providers for loading, filtering, sorting, and tracking checked orders.
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';
// Reusable colored status/payment/fulfilment pill badges.
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_status_badges.dart';

// ----------------------------------------------------------------------------
// WIDGET: OrdersPage (ConsumerStatefulWidget)
// WHAT: The full Orders management screen.
// WHY: Needs `StatefulWidget` to hold and properly dispose the `_searchCtrl`
//      text controller, and `Consumer` so it can watch Riverpod providers.
// INPUTS/STATE: None passed in; reads orders and filter state from Riverpod.
// HOW: Delegates state and UI rendering to `_OrdersPageState`.
// ----------------------------------------------------------------------------
class OrdersPage extends ConsumerStatefulWidget {
  const OrdersPage({super.key});

  @override
  ConsumerState<OrdersPage> createState() => _OrdersPageState();
}

// ----------------------------------------------------------------------------
// STATE: _OrdersPageState
// WHAT: Manages the search input controller, triggers a silent background
//       refresh when the page opens, and builds the entire Orders UI.
// WHY: Keeping the search box text synced with Riverpod ensures filters
//      survive navigating into an Order Detail page and coming back.
// INPUTS/STATE:
//   - `_searchCtrl`: Controls the text typed inside the search bar.
//   - Watched providers: ordersControllerProvider, filteredOrdersProvider,
//     ordersFilterProvider, orderDateOptionsProvider, checkedOrdersProvider.
// HOW:
//   1. `initState()` restores any saved search text and triggers `refreshSilently()`.
//   2. `dispose()` cleans up `_searchCtrl` to prevent memory leaks.
//   3. `build()` handles loading/error/data states, renders stat cards,
//      responsive filter bar + date picker, and responsive table vs mobile cards.
// ----------------------------------------------------------------------------
class _OrdersPageState extends ConsumerState<OrdersPage> {
  // Controller reading/clearing the text typed into the search bar.
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    // Restore previous search text if user navigated away and returned.
    _searchCtrl.text = ref.read(ordersFilterProvider).searchQuery;
    // Schedule a silent refresh right after initState finishes (avoids changing
    // Riverpod state while Flutter is still building the very first frame).
    Future.microtask(() {
      // Safety check: only refresh if this screen is still mounted on screen.
      if (mounted) {
        ref.read(ordersControllerProvider.notifier).refreshSilently();
      }
    });
  }

  @override
  void dispose() {
    // Always dispose TextEditingControllers to free browser/device memory.
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Raw full list from the backend (used for header counts + loading/error states).
    final allOrdersAsync = ref.watch(ordersControllerProvider);
    // Filtered and priority-sorted orders list produced by `filteredOrdersProvider`.
    final filteredOrdersAsync = ref.watch(filteredOrdersProvider);
    // Current search + dropdown selections.
    final filter = ref.watch(ordersFilterProvider);
    // Unique due-date strings available in the Date filter dropdown.
    final dateOptions = ref.watch(orderDateOptionsProvider);
    // Set of uppercase order numbers the admin has already opened/viewed.
    final checkedOrders = ref.watch(checkedOrdersProvider);
    final textTheme = Theme.of(context).textTheme;

    // Helper returning true when an active order should display the orange unread dot.
    bool isUnchecked(OrderRecord o) =>
        o.orderStatus != OrdersStatus.completed &&
        o.orderStatus != OrdersStatus.cancelled &&
        !checkedOrders.contains(o.orderNumber.toUpperCase());

    // Shorthand to replace the Riverpod filter state with a new immutable object.
    void setFilter(OrdersFilterState next) {
      ref.read(ordersFilterProvider.notifier).state = next;
    }

    // Clears the search bar text box AND resets all dropdown filters to defaults.
    void clearAllFilters() {
      _searchCtrl.clear();
      setFilter(const OrdersFilterState());
    }

    // Wraps the screen inside the standard BakeBridge sidebar + top header shell.
    return AdminPortalShell(
      activeSection: AdminNavSection.orders,
      pageTitle: 'Orders',
      pageSubtitle: 'Search, filter, update statuses, and send WhatsApp updates',
      headerActions: [
        // Manual refresh icon button; disabled (`null`) while already loading.
        IconButton(
          key: const Key('orders_refresh_button'),
          tooltip: 'Refresh orders',
          onPressed: allOrdersAsync.isLoading
              ? null
              : () => ref.read(ordersControllerProvider.notifier).loadOrders(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      // `AsyncValue.when` cleanly renders 3 states: loading, error, or data.
      body: allOrdersAsync.when(
        // State 1: First load in progress — show centered spinning circle.
        loading: () => const Center(
          child: CircularProgressIndicator(color: BakeBridgeColors.primary),
        ),
        // State 2: Network/API failure — show error message and Retry button.
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  err.toString(),
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: BakeBridgeColors.error,
                  ),
                ),
                const SizedBox(height: 12),
                // Lets the user re-try fetching orders without refreshing the browser.
                OutlinedButton.icon(
                  onPressed: () =>
                      ref.read(ordersControllerProvider.notifier).loadOrders(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        // State 3: Orders loaded successfully — draw stats, filters, and list.
        data: (allOrders) {
          // Count orders in each key stage for the 3 top summary stat cards.
          final pendingCount =
              allOrders.where((o) => o.orderStatus == OrdersStatus.pending).length;
          final preparingCount =
              allOrders.where((o) => o.orderStatus == OrdersStatus.preparing).length;
          final readyCount =
              allOrders.where((o) => o.orderStatus == OrdersStatus.ready).length;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              // Cap content width on ultra-wide monitors for easier reading.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Summary filter cards (Wrap moves tiles to the next line on narrow screens).
                    // Summary filter cards
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        // Clicking toggles filtering by Pending (click again clears).
                        _QuickStatTile(
                          label: 'Awaiting Payment',
                          count: pendingCount,
                          icon: Icons.hourglass_top_rounded,
                          accent: BakeBridgeColors.primaryHover,
                          softBg: BakeBridgeColors.primarySoft,
                          selected: filter.statusFilter == OrdersStatus.pending,
                          onTap: () => setFilter(
                            filter.statusFilter == OrdersStatus.pending
                                ? filter.copyWith(clearStatus: true)
                                : filter.copyWith(statusFilter: OrdersStatus.pending),
                          ),
                        ),
                        // Clicking toggles filtering by Preparing.
                        _QuickStatTile(
                          label: 'Preparing',
                          count: preparingCount,
                          icon: Icons.bakery_dining_rounded,
                          accent: BakeBridgeColors.secondaryAccent,
                          softBg: BakeBridgeColors.secondarySoft,
                          selected: filter.statusFilter == OrdersStatus.preparing,
                          onTap: () => setFilter(
                            filter.statusFilter == OrdersStatus.preparing
                                ? filter.copyWith(clearStatus: true)
                                : filter.copyWith(statusFilter: OrdersStatus.preparing),
                          ),
                        ),
                        // Clicking toggles filtering by Ready.
                        _QuickStatTile(
                          label: 'Ready for Pickup / Dispatch',
                          count: readyCount,
                          icon: Icons.inventory_2_outlined,
                          accent: BakeBridgeColors.success,
                          softBg: BakeBridgeColors.successSoft,
                          selected: filter.statusFilter == OrdersStatus.ready,
                          onTap: () => setFilter(
                            filter.statusFilter == OrdersStatus.ready
                                ? filter.copyWith(clearStatus: true)
                                : filter.copyWith(statusFilter: OrdersStatus.ready),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // Search & Filters Card
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: BakeBridgeColors.card,
                        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                        border: Border.all(color: BakeBridgeColors.border),
                        boxShadow: BakeBridgeTheme.softShadow,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // LayoutBuilder measures available width to switch between
                          // single-row desktop filters (>= 780px) and stacked mobile filters.
                          LayoutBuilder(
                            builder: (context, c) {
                              final wide = c.maxWidth >= 780;
                              // Live search box updating Riverpod on every keystroke.
                              final searchField = TextField(
                                key: const Key('orders_search_field'),
                                controller: _searchCtrl,
                                onChanged: (val) =>
                                    setFilter(filter.copyWith(searchQuery: val)),
                                decoration: InputDecoration(
                                  hintText:
                                      'Search by Order ID, customer name, phone, or cake code...',
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    color: BakeBridgeColors.textMuted,
                                  ),
                                  // Only show the 'X' clear button when text is typed.
                                  suffixIcon: _searchCtrl.text.isEmpty
                                      ? null
                                      : IconButton(
                                          tooltip: 'Clear search',
                                          icon: const Icon(Icons.close_rounded, size: 18),
                                          onPressed: () {
                                            _searchCtrl.clear();
                                            setFilter(filter.copyWith(searchQuery: ''));
                                          },
                                        ),
                                ),
                              );

                              // Dropdown to switch from "Active Orders" (default) to any specific status.
                              final statusDropdown = _CompactDropdown<OrdersStatus?>(
                                key: const Key('orders_status_filter'),
                                label: 'Order Status',
                                value: filter.statusFilter,
                                items: [
                                  const DropdownMenuItem<OrdersStatus?>(
                                    value: null,
                                    child: Text('Active Orders'),
                                  ),
                                  // Generates one dropdown option for each of the 7 OrdersStatus values.
                                  ...OrdersStatus.values.map(
                                    (s) => DropdownMenuItem<OrdersStatus?>(
                                      value: s,
                                      child: Text(s.label),
                                    ),
                                  ),
                                ],
                                onChanged: (val) => setFilter(
                                  val == null
                                      ? filter.copyWith(clearStatus: true)
                                      : filter.copyWith(statusFilter: val),
                                ),
                              );

                              // Ensure a calendar-picked date still appears in the dropdown
                              // even if no active orders exist on that exact day.
                              final effectiveDateOptions = <String>[
                                ...dateOptions,
                                if (filter.dateFilter != null &&
                                    !dateOptions.contains(filter.dateFilter!))
                                  filter.dateFilter!,
                              ];
                              // Dropdown listing "All Dates" plus every available order date key.
                              final dateDropdown = _CompactDropdown<String?>(
                                key: const Key('orders_date_filter'),
                                label: 'Date',
                                value: filter.dateFilter,
                                items: [
                                  const DropdownMenuItem<String?>(
                                    value: null,
                                    child: Text('All Dates'),
                                  ),
                                  ...effectiveDateOptions.map(
                                    (k) => DropdownMenuItem<String?>(
                                      value: k,
                                      child: Text(formatOrderDateFilterLabel(k)),
                                    ),
                                  ),
                                ],
                                onChanged: (val) => setFilter(
                                  val == null
                                      ? filter.copyWith(clearDate: true)
                                      : filter.copyWith(dateFilter: val),
                                ),
                              );

                              // Calendar icon button opening Flutter's built-in `showDatePicker`.
                              final datePickerBtn = Tooltip(
                                message: 'Pick a specific date',
                                child: IconButton(
                                  key: const Key('orders_date_picker_button'),
                                  onPressed: () async {
                                    final now = DateTime.now();
                                    // Pre-select the currently filtered date when valid, else today.
                                    final initial = filter.dateFilter != null &&
                                            filter.dateFilter != 'TBD'
                                        ? (DateTime.tryParse(filter.dateFilter!) ??
                                            now)
                                        : now;
                                    // Pause until the user picks a date or cancels the calendar popup.
                                    final picked = await showDatePicker(
                                      context: context,
                                      initialDate: initial,
                                      firstDate: DateTime(now.year - 1),
                                      lastDate: DateTime(now.year + 2),
                                    );
                                    // Do nothing if user dismissed the calendar popup.
                                    if (picked == null) return;
                                    // Convert picked DateTime into 'YYYY-MM-DD' and apply filter.
                                    setFilter(
                                      filter.copyWith(
                                        dateFilter: dateKeyFromDateTime(picked),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.calendar_month_outlined),
                                  // Highlight icon & border when a date filter is currently active.
                                  color: filter.dateFilter != null
                                      ? BakeBridgeColors.primaryHover
                                      : BakeBridgeColors.textMuted,
                                  style: IconButton.styleFrom(
                                    side: BorderSide(
                                      color: filter.dateFilter != null
                                          ? BakeBridgeColors.primary
                                          : BakeBridgeColors.border,
                                    ),
                                    minimumSize: const Size(46, 48),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        BakeBridgeTheme.radius,
                                      ),
                                    ),
                                  ),
                                ),
                              );

                              // Dropdown filtering by Pending, Partial, Paid, or Refunded.
                              final paymentDropdown =
                                  _CompactDropdown<OrderPaymentStatus?>(
                                key: const Key('orders_payment_filter'),
                                label: 'Payment',
                                value: filter.paymentFilter,
                                items: [
                                  const DropdownMenuItem<OrderPaymentStatus?>(
                                    value: null,
                                    child: Text('All Payments'),
                                  ),
                                  ...OrderPaymentStatus.values.map(
                                    (p) => DropdownMenuItem<OrderPaymentStatus?>(
                                      value: p,
                                      child: Text(p.label),
                                    ),
                                  ),
                                ],
                                onChanged: (val) => setFilter(
                                  val == null
                                      ? filter.copyWith(clearPayment: true)
                                      : filter.copyWith(paymentFilter: val),
                                ),
                              );

                              // Dropdown filtering by Pickup or Delivery.
                              final fulfilmentDropdown =
                                  _CompactDropdown<OrderFulfillmentType?>(
                                key: const Key('orders_fulfillment_filter'),
                                label: 'Fulfilment',
                                value: filter.fulfillmentFilter,
                                items: [
                                  const DropdownMenuItem<OrderFulfillmentType?>(
                                    value: null,
                                    child: Text('All Types'),
                                  ),
                                  ...OrderFulfillmentType.values.map(
                                    (f) => DropdownMenuItem<OrderFulfillmentType?>(
                                      value: f,
                                      child: Text(f.label),
                                    ),
                                  ),
                                ],
                                onChanged: (val) => setFilter(
                                  val == null
                                      ? filter.copyWith(clearFulfillment: true)
                                      : filter.copyWith(fulfillmentFilter: val),
                                ),
                              );

                              // Desktop filter layout: everything neatly in one horizontal Row.
                              if (wide) {
                                return Row(
                                  children: [
                                    Expanded(flex: 3, child: searchField),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: dateDropdown),
                                    const SizedBox(width: 6),
                                    datePickerBtn,
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: statusDropdown),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: paymentDropdown),
                                    const SizedBox(width: 10),
                                    Expanded(flex: 2, child: fulfilmentDropdown),
                                  ],
                                );
                              }

                              // Mobile/tablet filter layout: search on top, dropdowns wrapping below.
                              return Column(
                                children: [
                                  searchField,
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 12,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      SizedBox(width: 180, child: dateDropdown),
                                      datePickerBtn,
                                      SizedBox(width: 180, child: statusDropdown),
                                      SizedBox(width: 180, child: paymentDropdown),
                                      SizedBox(width: 180, child: fulfilmentDropdown),
                                    ],
                                  ),
                                ],
                              );
                            },
                          ),
                          // Only show the "Clear Filters" bar when at least one filter is active.
                          if (filter.hasActiveFilters) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Text(
                                  'Active filters applied',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const Spacer(),
                                TextButton.icon(
                                  key: const Key('clear_orders_filters_button'),
                                  onPressed: clearAllFilters,
                                  icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
                                  label: const Text('Clear Filters'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Orders Table / Mobile Cards
                    filteredOrdersAsync.when(
                      loading: () => const Center(
                        child: Padding(
                          padding: EdgeInsets.all(40),
                          child: CircularProgressIndicator(
                            color: BakeBridgeColors.primary,
                          ),
                        ),
                      ),
                      error: (err, _) => Center(child: Text(err.toString())),
                      data: (orders) => Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: BakeBridgeColors.card,
                          borderRadius:
                              BorderRadius.circular(BakeBridgeTheme.radius),
                          border: Border.all(color: BakeBridgeColors.border),
                          boxShadow: BakeBridgeTheme.softShadow,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Header showing match count and reminding user of priority sorting.
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Showing ${orders.length} of ${allOrders.length} orders',
                                  style: textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: BakeBridgeColors.text,
                                  ),
                                ),
                                Text(
                                  filter.statusFilter == null
                                      ? 'Earliest due first · Active orders only'
                                      : 'Earliest due first',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            // Friendly empty state when search/filters match zero orders.
                            if (orders.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 40),
                                child: Column(
                                  children: [
                                    const Icon(
                                      Icons.search_off_rounded,
                                      size: 40,
                                      color: BakeBridgeColors.textSubtle,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'No orders match your current filters',
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    TextButton(
                                      onPressed: clearAllFilters,
                                      child: const Text('Reset Filters'),
                                    ),
                                  ],
                                ),
                              )
                            else
                              // Responsive switch: mobile cards (< 860px) vs desktop table (>= 860px).
                              LayoutBuilder(
                                builder: (context, tableConstraints) {
                                  // Narrow screen -> render stacked `_MobileOrderCard` widgets.
                                  if (tableConstraints.maxWidth < 860) {
                                    return Column(
                                      children: orders
                                          .map(
                                            (order) => Padding(
                                              padding: const EdgeInsets.only(bottom: 12),
                                              child: _MobileOrderCard(
                                                order: order,
                                                isUnread: isUnchecked(order),
                                                onOpen: () => context.go(
                                                  '/orders/${order.orderNumber}',
                                                ),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                    );
                                  }

                                  // Wide desktop screen -> render column headers + clickable table rows.
                                  return Column(
                                    children: [
                                      // Table column header row using proportional `flex` widths.
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 10,
                                        ),
                                        decoration: const BoxDecoration(
                                          border: Border(
                                            bottom: BorderSide(
                                              color: BakeBridgeColors.border,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              flex: 13,
                                              child: Text(
                                                'Order',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 16,
                                              child: Text(
                                                'Customer',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 25,
                                              child: Text(
                                                'Item',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 20,
                                              child: Text(
                                                'Due',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 10,
                                              child: Text(
                                                'Total',
                                                textAlign: TextAlign.right,
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 16),
                                            Expanded(
                                              flex: 11,
                                              child: Text(
                                                'Status',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 8,
                                              child: Text(
                                                '',
                                                textAlign: TextAlign.right,
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      // Maps each filtered OrderRecord into a clickable desktop table row.
                                      ...orders.map(
                                        (order) => InkWell(
                                          // Clicking anywhere on the row navigates to that order's detail page.
                                          onTap: () => context.go(
                                            '/orders/${order.orderNumber}',
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 13,
                                            ),
                                            decoration: const BoxDecoration(
                                              border: Border(
                                                bottom: BorderSide(
                                                  color: BakeBridgeColors.divider,
                                                ),
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  flex: 13,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment.start,
                                                    children: [
                                                      // Show a tiny orange dot if this active order hasn't been opened yet.
                                                      Row(
                                                        mainAxisSize: MainAxisSize.min,
                                                        children: [
                                                          if (isUnchecked(order)) ...[
                                                            Container(
                                                              key: Key(
                                                                'unread_dot_${order.orderNumber}',
                                                              ),
                                                              width: 8,
                                                              height: 8,
                                                              decoration: const BoxDecoration(
                                                                color: BakeBridgeColors.primary,
                                                                shape: BoxShape.circle,
                                                              ),
                                                            ),
                                                            const SizedBox(width: 6),
                                                          ],
                                                          Flexible(
                                                            child: Text(
                                                              order.orderNumber,
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: textTheme.labelLarge
                                                                  ?.copyWith(
                                                                fontWeight: FontWeight.w800,
                                                                color: BakeBridgeColors
                                                                    .primaryHover,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                      // Show a small "Custom" tag beneath the order ID if it has custom cake data.
                                                      if (order.isCustomCake)
                                                        Container(
                                                          margin: const EdgeInsets.only(
                                                            top: 3,
                                                          ),
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                            horizontal: 6,
                                                            vertical: 1,
                                                          ),
                                                          decoration: BoxDecoration(
                                                            color: BakeBridgeColors
                                                                .secondarySoft,
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                              6,
                                                            ),
                                                          ),
                                                          child: Text(
                                                            'Custom',
                                                            style: textTheme.labelSmall
                                                                ?.copyWith(
                                                              color: BakeBridgeColors
                                                                  .secondaryAccent,
                                                              fontWeight: FontWeight.w800,
                                                              fontSize: 9.5,
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 16,
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(
                                                      right: 12,
                                                    ),
                                                    child: Text(
                                                      order.customerName,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: textTheme.bodySmall
                                                          ?.copyWith(
                                                        fontWeight: FontWeight.w700,
                                                        color: BakeBridgeColors.text,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 25,
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(
                                                      right: 12,
                                                    ),
                                                    child: Text(
                                                      order.itemsSummary,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: textTheme.bodySmall
                                                          ?.copyWith(
                                                        color: BakeBridgeColors.text,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 20,
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(
                                                      right: 12,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment.start,
                                                      children: [
                                                        Text(
                                                          order.scheduleLabel,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: textTheme.bodySmall
                                                              ?.copyWith(
                                                            fontWeight: FontWeight.w600,
                                                            color: BakeBridgeColors.text,
                                                          ),
                                                        ),
                                                        Text(
                                                          order.fulfillmentType.label,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: textTheme.labelSmall
                                                              ?.copyWith(
                                                            color: order.fulfillmentType ==
                                                                    OrderFulfillmentType
                                                                        .delivery
                                                                ? BakeBridgeColors
                                                                    .secondaryAccent
                                                                : BakeBridgeColors
                                                                    .success,
                                                            fontWeight: FontWeight.w700,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 10,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment.end,
                                                    children: [
                                                      Text(
                                                        formatInr(order.finalTotal),
                                                        textAlign: TextAlign.right,
                                                        style: textTheme.bodySmall
                                                            ?.copyWith(
                                                          fontWeight: FontWeight.w800,
                                                          color: BakeBridgeColors.text,
                                                        ),
                                                      ),
                                                      // Show a quick red sub-label below price if payment isn't marked Paid.
                                                      if (order.paymentStatus !=
                                                          OrderPaymentStatus.paid)
                                                        Text(
                                                          order.paymentStatus ==
                                                                  OrderPaymentStatus
                                                                      .refunded
                                                              ? 'Refunded'
                                                              : 'Unpaid',
                                                          style: textTheme.labelSmall
                                                              ?.copyWith(
                                                            fontSize: 10.5,
                                                            fontWeight: FontWeight.w700,
                                                            color: BakeBridgeColors.error,
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                const SizedBox(width: 16),
                                                Expanded(
                                                  flex: 11,
                                                  child: Align(
                                                    alignment: Alignment.centerLeft,
                                                    child: OrderStatusChip(
                                                      status: order.orderStatus,
                                                    ),
                                                  ),
                                                ),
                                                // Explicit "Details" button navigating to the same detail route.
                                                Expanded(
                                                  flex: 8,
                                                  child: Align(
                                                    alignment: Alignment.centerRight,
                                                    child: OutlinedButton(
                                                      key: Key(
                                                        'view_order_${order.orderNumber}',
                                                      ),
                                                      onPressed: () => context.go(
                                                        '/orders/${order.orderNumber}',
                                                      ),
                                                      style: OutlinedButton.styleFrom(
                                                        minimumSize:
                                                            const Size(0, 32),
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                          horizontal: 10,
                                                        ),
                                                        textStyle: const TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                        ),
                                                      ),
                                                      child: const Text('Details'),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _QuickStatTile (private)
// WHAT: A clickable summary card at the top of the Orders page showing a count
//       (e.g., "3 Preparing").
// WHY: Doubles as both a quick KPI overview and a one-tap status filter button.
// INPUTS/STATE: label, count, icon, accent/softBg colors, selected flag, onTap.
// HOW: Thickens and colors the border when `selected` is true so the owner can
//      see which quick filter is currently active.
// ----------------------------------------------------------------------------
class _QuickStatTile extends StatelessWidget {
  const _QuickStatTile({
    required this.label,
    required this.count,
    required this.icon,
    required this.accent,
    required this.softBg,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final IconData icon;
  final Color accent;
  final Color softBg;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // Material + InkWell gives a smooth ripple effect when tapped.
    return Material(
      color: BakeBridgeColors.card,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        child: Container(
          constraints: const BoxConstraints(minWidth: 210),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
            // Highlight border with accent color and thicker stroke when selected.
            border: Border.all(
              color: selected ? accent : BakeBridgeColors.border,
              width: selected ? 1.8 : 1,
            ),
            boxShadow: BakeBridgeTheme.softShadow,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Soft tinted icon square on the left side.
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: softBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 19, color: accent),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Big bold numeric count.
                    Text(
                      '$count',
                      style: textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    // Description label beneath the number.
                    Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _CompactDropdown<T> (private generic reusable dropdown)
// WHAT: Thin wrapper around Flutter's `DropdownButtonFormField<T>`.
// WHY: All 4 filter dropdowns (Date, Status, Payment, Fulfilment) share the
//      exact same padding and label styling; `<T>` lets it work with any type.
// INPUTS/STATE: label, current value, list of DropdownMenuItems, onChanged callback.
// HOW: Uses `isExpanded: true` so long text never overflows horizontally.
// ----------------------------------------------------------------------------
class _CompactDropdown<T> extends StatelessWidget {
  const _CompactDropdown({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<T>(
      initialValue: value,
      items: items,
      onChanged: onChanged,
      // Stretch text area to fill available width and avoid overflow warnings.
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _MobileOrderCard (private)
// WHAT: Card layout showing one order on narrow screens (< 860px wide).
// WHY: A 7-column desktop table would squish horribly on phones; cards stack
//      everything neatly with full-width "View Details" tap targets.
// INPUTS/STATE: `order`, `onOpen` callback, and `isUnread` flag.
// HOW: Shows orange unread dot + tinted border if unopened, price, cake
//      summary, phone/schedule, status/payment/fulfilment pills, and button.
// ----------------------------------------------------------------------------
class _MobileOrderCard extends StatelessWidget {
  const _MobileOrderCard({
    required this.order,
    required this.onOpen,
    this.isUnread = false,
  });

  final OrderRecord order;
  final VoidCallback onOpen;
  final bool isUnread;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // Whole card is tappable via InkWell to open Order Detail page.
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: BakeBridgeColors.background,
          borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
          // Give unread active orders a subtle primary-colored border highlight.
          border: Border.all(
            color: isUnread
                ? BakeBridgeColors.primary.withValues(alpha: 0.55)
                : BakeBridgeColors.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Orange unread dot when the admin hasn't opened this order yet.
                if (isUnread) ...[
                  Container(
                    key: Key('unread_dot_${order.orderNumber}'),
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: BakeBridgeColors.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                // Order number + customer name (ellipsizes if very long).
                Expanded(
                  child: Text(
                    '${order.orderNumber} · ${order.customerName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: BakeBridgeColors.text,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Formatted rupee total aligned on the right.
                Text(
                  formatInr(order.finalTotal),
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: BakeBridgeColors.text,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              order.itemsSummary,
              style: textTheme.bodySmall?.copyWith(
                color: BakeBridgeColors.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${order.customerPhone} · ${order.scheduleLabel}',
              style: textTheme.labelSmall?.copyWith(
                color: BakeBridgeColors.textMuted,
              ),
            ),
            const SizedBox(height: 10),
            // Three reusable status chips wrapping cleanly if screen is very narrow.
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                OrderStatusChip(status: order.orderStatus),
                OrderPaymentChip(status: order.paymentStatus),
                OrderFulfillmentChip(type: order.fulfillmentType),
              ],
            ),
            const SizedBox(height: 12),
            // Full-width button so mobile users have an easy tap target.
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: onOpen,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 38),
                ),
                child: const Text('View Details'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
