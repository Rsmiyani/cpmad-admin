// ============================================================================
// FILE OVERVIEW: recent_orders_card.dart
// What this file does: Displays a "Recent Orders" summary table on desktop and
// tappable order cards on mobile, showing Order ID, customer, cake, delivery
// type, scheduled time, payment status badge, order status badge, and amount.
// How it fits into BakeBridge: A reusable dashboard widget allowing the admin
// to review the latest WhatsApp & bakery orders and tap any row to open it.
// ============================================================================

import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: Dashboard card displaying recent orders as a table (desktop) or list (mobile).
// WHY:  Gives a quick overview of the newest orders along with status/payment badges.
// INPUTS/STATE:
//   - `orders`: list of RecentOrderRow items.
//   - `onOrderTap`: fallback callback showing a notice message.
//   - `onViewAll`: optional callback for the "Open Orders" button.
//   - `onOpenOrder`: optional callback to navigate straight to `/orders/:id`.
// HOW:  Uses LayoutBuilder: screens narrower than 740px render `_MobileOrderTile`
//       cards; wider screens render a horizontally scrollable `DataTable`.
// ----------------------------------------------------------------------------
class RecentOrdersCard extends StatelessWidget {
  const RecentOrdersCard({
    super.key,
    required this.orders,
    required this.onOrderTap,
    this.onViewAll,
    this.onOpenOrder,
  });

  final List<RecentOrderRow> orders;
  final ValueChanged<String> onOrderTap;
  final VoidCallback? onViewAll;
  final ValueChanged<String>? onOpenOrder;

  // --------------------------------------------------------------------------
  // WHAT: Builds the header row and switches between mobile tiles and DataTable.
  // WHY:  Ensures wide data tables never squeeze awkwardly on phone screens.
  // INPUTS/STATE: `orders` and click callbacks.
  // HOW:  Checks `constraints.maxWidth < 740` inside LayoutBuilder and builds
  //       the matching layout with clickable rows/cards.
  // --------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    // Outer white rounded card container.
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(color: BakeBridgeColors.border),
        boxShadow: BakeBridgeTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recent Orders',
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Latest WhatsApp & bakery orders with payment status',
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // "Open Orders" action button (falls back to a placeholder notice if null).
              TextButton(
                onPressed: onViewAll ??
                    () => onOrderTap('Order Management page will connect next.'),
                child: const Text('Open Orders'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // LayoutBuilder adapts the widget tree based on available width.
          LayoutBuilder(
            builder: (context, constraints) {
              // --- MOBILE LAYOUT (< 740px): tappable stacked cards ---
              if (constraints.maxWidth < 740) {
                return Column(
                  children: orders
                      .map(
                        (row) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _MobileOrderTile(
                            row: row,
                            onTap: () {
                              if (onOpenOrder != null) {
                                onOpenOrder!(row.id);
                              } else {
                                onOrderTap(
                                  'Order details for ${row.id} will connect to Supabase next.',
                                );
                              }
                            },
                          ),
                        ),
                      )
                      .toList(),
                );
              }

              // --- DESKTOP LAYOUT (>= 740px): horizontally scrollable DataTable ---
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                // Guarantees the table spans at least the full card width.
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: DataTable(
                    headingRowHeight: 42,
                    dataRowMinHeight: 54,
                    dataRowMaxHeight: 58,
                    horizontalMargin: 12,
                    columnSpacing: 22,
                    headingTextStyle: textTheme.labelMedium?.copyWith(
                      color: BakeBridgeColors.textMuted,
                      fontWeight: FontWeight.w800,
                    ),
                    columns: const [
                      DataColumn(label: Text('Order ID')),
                      DataColumn(label: Text('Customer')),
                      DataColumn(label: Text('Cake')),
                      DataColumn(label: Text('Type')),
                      DataColumn(label: Text('Scheduled')),
                      DataColumn(label: Text('Payment')),
                      DataColumn(label: Text('Status')),
                      DataColumn(label: Text('Amount'), numeric: true),
                    ],
                    // Convert each RecentOrderRow into a clickable table row.
                    rows: orders.map((row) {
                      return DataRow(
                        // Fires when the admin clicks anywhere on this row.
                        onSelectChanged: (_) {
                          if (onOpenOrder != null) {
                            onOpenOrder!(row.id);
                          } else {
                            onOrderTap(
                              'Order details for ${row.id} will connect to Supabase next.',
                            );
                          }
                        },
                        cells: [
                          DataCell(
                            Text(
                              row.id,
                              style: textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: BakeBridgeColors.primaryHover,
                              ),
                            ),
                          ),
                          DataCell(
                            Text(
                              row.customerName,
                              style: textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: BakeBridgeColors.text,
                              ),
                            ),
                          ),
                          DataCell(
                            Text(
                              row.cakeName,
                              style: textTheme.bodySmall?.copyWith(
                                color: BakeBridgeColors.text,
                              ),
                            ),
                          ),
                          DataCell(Text(row.fulfillmentType.label)),
                          DataCell(
                            Text(
                              row.scheduledDate,
                              style: textTheme.bodySmall?.copyWith(
                                color: BakeBridgeColors.textMuted,
                              ),
                            ),
                          ),
                          DataCell(_PaymentBadge(status: row.paymentStatus)),
                          DataCell(_OrderStatusBadge(status: row.orderStatus)),
                          DataCell(
                            Text(
                              formatInr(row.amount),
                              style: textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: BakeBridgeColors.text,
                              ),
                            ),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Compact mobile card representing one recent order.
// WHY:  Wide spreadsheet-style tables are hard to read on phones.
// INPUTS/STATE: `row` (RecentOrderRow) and `onTap` callback.
// HOW:  Wraps a bordered Container in InkWell for tap feedback and shows ID,
//       customer, price, cake details, and both status badges cleanly.
// ----------------------------------------------------------------------------
class _MobileOrderTile extends StatelessWidget {
  const _MobileOrderTile({required this.row, required this.onTap});

  final RecentOrderRow row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: BakeBridgeColors.background,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: BakeBridgeColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${row.id} · ${row.customerName}',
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
                  formatInr(row.amount),
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: BakeBridgeColors.text,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${row.cakeName} · ${row.fulfillmentType.label} · ${row.scheduledDate}',
              style: textTheme.bodySmall?.copyWith(
                color: BakeBridgeColors.textMuted,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _OrderStatusBadge(status: row.orderStatus),
                _PaymentBadge(status: row.paymentStatus),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Colored pill badge showing an order's stage (Pending, Preparing, etc.).
// WHY:  Visual color coding lets staff scan order progress instantly.
// INPUTS/STATE: `status` — OrderStatus enum.
// HOW:  Uses a switch expression returning a `(bg, fg)` color pair per status.
// ----------------------------------------------------------------------------
class _OrderStatusBadge extends StatelessWidget {
  const _OrderStatusBadge({required this.status});

  final OrderStatus status;

  @override
  Widget build(BuildContext context) {
    // Pick soft background + contrasting text color for each OrderStatus.
    final (bg, fg) = switch (status) {
      OrderStatus.pending => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      OrderStatus.confirmed => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrderStatus.preparing => (
          BakeBridgeColors.secondarySoft,
          BakeBridgeColors.secondaryAccent,
        ),
      OrderStatus.ready => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrderStatus.dispatched => (
          BakeBridgeColors.background,
          BakeBridgeColors.text,
        ),
      OrderStatus.completed => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrderStatus.cancelled => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        status.label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w800,
              fontSize: 11,
            ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Colored pill badge showing payment status (Paid, Partial, Pending, Refunded).
// WHY:  Immediately flags unpaid (red) vs partially paid (orange) vs paid (green) orders.
// INPUTS/STATE: `status` — PaymentStatus enum.
// HOW:  Switch expression maps each enum case to a `(bg, fg)` color pair.
// ----------------------------------------------------------------------------
class _PaymentBadge extends StatelessWidget {
  const _PaymentBadge({required this.status});

  final PaymentStatus status;

  @override
  Widget build(BuildContext context) {
    // Pick soft background + contrasting text color for each PaymentStatus.
    final (bg, fg) = switch (status) {
      PaymentStatus.paid => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      PaymentStatus.partial => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      PaymentStatus.pending => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
      PaymentStatus.refunded => (
          BakeBridgeColors.background,
          BakeBridgeColors.textMuted,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        status.label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w800,
              fontSize: 11,
            ),
      ),
    );
  }
}
