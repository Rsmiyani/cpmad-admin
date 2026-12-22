import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_status_badges.dart';

class OrdersPage extends ConsumerStatefulWidget {
  const OrdersPage({super.key});

  @override
  ConsumerState<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends ConsumerState<OrdersPage> {
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = ref.read(ordersFilterProvider).searchQuery;
    Future.microtask(() {
      if (mounted) {
        ref.read(ordersControllerProvider.notifier).refreshSilently();
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allOrdersAsync = ref.watch(ordersControllerProvider);
    final filteredOrdersAsync = ref.watch(filteredOrdersProvider);
    final filter = ref.watch(ordersFilterProvider);
    final dateOptions = ref.watch(orderDateOptionsProvider);
    final checkedOrders = ref.watch(checkedOrdersProvider);
    final textTheme = Theme.of(context).textTheme;

    bool isUnchecked(OrderRecord o) =>
        o.orderStatus != OrdersStatus.completed &&
        o.orderStatus != OrdersStatus.cancelled &&
        !checkedOrders.contains(o.orderNumber.toUpperCase());

    void setFilter(OrdersFilterState next) {
      ref.read(ordersFilterProvider.notifier).state = next;
    }

    void clearAllFilters() {
      _searchCtrl.clear();
      setFilter(const OrdersFilterState());
    }

    Future<void> quickConfirm(OrderRecord order) async {
      try {
        await ref
            .read(ordersControllerProvider.notifier)
            .confirmOrder(order.orderNumber);
        if (!context.mounted) return;
        showAdminNotice(
          context,
          '${order.orderNumber} confirmed (order_confirmation).',
        );
      } catch (err) {
        if (!context.mounted) return;
        showAdminError(context, err.toString());
      }
    }

    return AdminPortalShell(
      activeSection: AdminNavSection.orders,
      pageTitle: 'Orders',
      pageSubtitle: 'Search, filter, update statuses, and send WhatsApp updates',
      headerActions: [
        IconButton(
          key: const Key('orders_refresh_button'),
          tooltip: 'Refresh orders',
          onPressed: allOrdersAsync.isLoading
              ? null
              : () => ref.read(ordersControllerProvider.notifier).loadOrders(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      body: allOrdersAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: BakeBridgeColors.primary),
        ),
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
        data: (allOrders) {
          final pendingCount =
              allOrders.where((o) => o.orderStatus == OrdersStatus.pending).length;
          final preparingCount =
              allOrders.where((o) => o.orderStatus == OrdersStatus.preparing).length;
          final readyCount =
              allOrders.where((o) => o.orderStatus == OrdersStatus.ready).length;
          final paymentDueCount = allOrders
              .where((o) =>
                  o.orderStatus != OrdersStatus.cancelled &&
                  (o.paymentStatus == OrderPaymentStatus.pending ||
                      o.paymentStatus == OrderPaymentStatus.partial))
              .length;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Summary filter cards
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _QuickStatTile(
                          label: 'Pending Confirmation',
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
                        _QuickStatTile(
                          label: 'Payment Pending / Partial',
                          count: paymentDueCount,
                          icon: Icons.currency_rupee_rounded,
                          accent: BakeBridgeColors.error,
                          softBg: BakeBridgeColors.errorSoft,
                          selected: filter.paymentFilter == OrderPaymentStatus.pending,
                          onTap: () => setFilter(
                            filter.paymentFilter == OrderPaymentStatus.pending
                                ? filter.copyWith(clearPayment: true)
                                : filter.copyWith(
                                    paymentFilter: OrderPaymentStatus.pending,
                                  ),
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
                          LayoutBuilder(
                            builder: (context, c) {
                              final wide = c.maxWidth >= 780;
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

                              final statusDropdown = _CompactDropdown<OrdersStatus?>(
                                key: const Key('orders_status_filter'),
                                label: 'Order Status',
                                value: filter.statusFilter,
                                items: [
                                  const DropdownMenuItem<OrdersStatus?>(
                                    value: null,
                                    child: Text('Active Orders'),
                                  ),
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

                              final effectiveDateOptions = <String>[
                                ...dateOptions,
                                if (filter.dateFilter != null &&
                                    !dateOptions.contains(filter.dateFilter!))
                                  filter.dateFilter!,
                              ];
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

                              final datePickerBtn = Tooltip(
                                message: 'Pick a specific date',
                                child: IconButton(
                                  key: const Key('orders_date_picker_button'),
                                  onPressed: () async {
                                    final now = DateTime.now();
                                    final initial = filter.dateFilter != null &&
                                            filter.dateFilter != 'TBD'
                                        ? (DateTime.tryParse(filter.dateFilter!) ??
                                            now)
                                        : now;
                                    final picked = await showDatePicker(
                                      context: context,
                                      initialDate: initial,
                                      firstDate: DateTime(now.year - 1),
                                      lastDate: DateTime(now.year + 2),
                                    );
                                    if (picked == null) return;
                                    setFilter(
                                      filter.copyWith(
                                        dateFilter: dateKeyFromDateTime(picked),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.calendar_month_outlined),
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
                                      ? 'Sorted by earliest due time · Completed hidden (use Status filter to view)'
                                      : 'Sorted by earliest due time',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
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
                              LayoutBuilder(
                                builder: (context, tableConstraints) {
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
                                                onQuickConfirm: order.orderStatus ==
                                                        OrdersStatus.pending
                                                    ? () => quickConfirm(order)
                                                    : null,
                                              ),
                                            ),
                                          )
                                          .toList(),
                                    );
                                  }

                                  return Column(
                                    children: [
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
                                              flex: 12,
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
                                              flex: 19,
                                              child: Text(
                                                'Items',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 15,
                                              child: Text(
                                                'Fulfilment',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 9,
                                              child: Text(
                                                'Total',
                                                textAlign: TextAlign.right,
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              flex: 9,
                                              child: Text(
                                                'Payment',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 10,
                                              child: Text(
                                                'Status',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 16,
                                              child: Text(
                                                'Action',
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
                                      ...orders.map(
                                        (order) => InkWell(
                                          onTap: () => context.go(
                                            '/orders/${order.orderNumber}',
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 12,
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
                                                  flex: 12,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment.start,
                                                    children: [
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
                                                      right: 8,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment.start,
                                                      children: [
                                                        Text(
                                                          order.customerName,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: textTheme.bodySmall
                                                              ?.copyWith(
                                                            fontWeight: FontWeight.w700,
                                                            color: BakeBridgeColors.text,
                                                          ),
                                                        ),
                                                        Text(
                                                          order.customerPhone,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: textTheme.labelSmall
                                                              ?.copyWith(
                                                            color: BakeBridgeColors
                                                                .textMuted,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 19,
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(
                                                      right: 8,
                                                    ),
                                                    child: Text(
                                                      order.itemsSummary,
                                                      maxLines: 2,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: textTheme.bodySmall
                                                          ?.copyWith(
                                                        color: BakeBridgeColors.text,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 15,
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(
                                                      right: 8,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment.start,
                                                      children: [
                                                        OrderFulfillmentChip(
                                                          type: order.fulfillmentType,
                                                        ),
                                                        const SizedBox(height: 3),
                                                        Text(
                                                          order.scheduleLabel,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: textTheme.labelSmall
                                                              ?.copyWith(
                                                            color: BakeBridgeColors
                                                                .textMuted,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 9,
                                                  child: Text(
                                                    formatInr(order.finalTotal),
                                                    textAlign: TextAlign.right,
                                                    style: textTheme.bodySmall?.copyWith(
                                                      fontWeight: FontWeight.w800,
                                                      color: BakeBridgeColors.text,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  flex: 9,
                                                  child: Align(
                                                    alignment: Alignment.centerLeft,
                                                    child: OrderPaymentChip(
                                                      status: order.paymentStatus,
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 10,
                                                  child: Align(
                                                    alignment: Alignment.centerLeft,
                                                    child: OrderStatusChip(
                                                      status: order.orderStatus,
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 16,
                                                  child: Wrap(
                                                    spacing: 6,
                                                    runSpacing: 6,
                                                    alignment: WrapAlignment.end,
                                                    children: [
                                                      if (order.orderStatus ==
                                                          OrdersStatus.pending)
                                                        ElevatedButton(
                                                          key: Key(
                                                            'quick_confirm_${order.orderNumber}',
                                                          ),
                                                          onPressed: () =>
                                                              quickConfirm(order),
                                                          style: ElevatedButton
                                                              .styleFrom(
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
                                                          child: const Text('Confirm'),
                                                        ),
                                                      OutlinedButton(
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
                                                    ],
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
            border: Border.all(
              color: selected ? accent : BakeBridgeColors.border,
              width: selected ? 1.8 : 1,
            ),
            boxShadow: BakeBridgeTheme.softShadow,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                    Text(
                      '$count',
                      style: textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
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
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
    );
  }
}

class _MobileOrderCard extends StatelessWidget {
  const _MobileOrderCard({
    required this.order,
    required this.onOpen,
    this.isUnread = false,
    this.onQuickConfirm,
  });

  final OrderRecord order;
  final VoidCallback onOpen;
  final bool isUnread;
  final VoidCallback? onQuickConfirm;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: BakeBridgeColors.background,
          borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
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
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: onOpen,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 38),
                    ),
                    child: const Text('View Details'),
                  ),
                ),
                if (onQuickConfirm != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: onQuickConfirm,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 38),
                      ),
                      child: const Text('Confirm'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
