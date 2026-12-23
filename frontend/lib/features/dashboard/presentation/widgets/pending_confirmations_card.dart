// ============================================================================
// FILE OVERVIEW: pending_confirmations_card.dart
// What this file does: Displays the list of orders waiting for customer payment
// or confirmation, along with a count badge, a "View All" link, and a "Details"
// button on every order row.
// How it fits into BakeBridge: Appears at the bottom of the Admin Dashboard so
// the baker can jump straight into any pending order. Adapts automatically from
// a neat single-line desktop table row (>= 760px) to stacked mobile cards.
// ============================================================================

import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: Full-width dashboard card listing orders awaiting confirmation/payment.
// WHY:  Helps the admin quickly spot unpaid orders and open their details page.
// INPUTS/STATE:
//   - `orders`: preview list of PendingOrderItem rows to show.
//   - `totalPendingCount`: total count shown inside the orange number badge.
//   - `onActionTap`: fallback callback for showing a toast message.
//   - `onViewAll`: optional callback for the "View All" button (goes to /orders).
//   - `onOpenOrder`: optional callback with order ID (goes to /orders/:id).
// HOW:  Draws header + badge + View All button, handles the empty state, and
//       uses LayoutBuilder to pick wide single-line Rows vs compact Columns.
// ----------------------------------------------------------------------------
class PendingConfirmationsCard extends StatelessWidget {
  const PendingConfirmationsCard({
    super.key,
    required this.orders,
    required this.totalPendingCount,
    required this.onActionTap,
    this.onViewAll,
    this.onOpenOrder,
  });

  final List<PendingOrderItem> orders;
  final int totalPendingCount;
  final ValueChanged<String> onActionTap;
  final VoidCallback? onViewAll;
  final ValueChanged<String>? onOpenOrder;

  // --------------------------------------------------------------------------
  // WHAT: Renders the Pending Confirmations card and responsive order rows.
  // WHY:  Keeps the order queue readable on both desktop monitors and phones.
  // INPUTS/STATE: `orders`, `totalPendingCount`, and navigation callbacks.
  // HOW:  Shows a calm "All caught up" message when empty; otherwise builds one
  //       card/row per order with a Details button wired to onOpenOrder.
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
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Pending Confirmations',
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: BakeBridgeColors.text,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: BakeBridgeColors.primarySoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$totalPendingCount',
                            style: textTheme.labelSmall?.copyWith(
                              color: BakeBridgeColors.primaryHover,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Orders awaiting customer payment (confirmed automatically once paid)',
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              // "View All" button navigates to the full Orders page (or fallback notice).
              TextButton(
                onPressed: onViewAll ??
                    () => onActionTap('Opening Orders...'),
                child: const Text('View All'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Friendly empty state when no orders are pending.
          if (orders.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'All caught up — no orders waiting for confirmation.',
                style: textTheme.bodySmall?.copyWith(
                  color: BakeBridgeColors.textMuted,
                ),
              ),
            )
          else
            // Measure available width to choose desktop single-line rows vs mobile cards.
            LayoutBuilder(
              builder: (context, constraints) {
                // Wide screen (760px or more) displays all fields in one neat horizontal row.
                final singleLine = constraints.maxWidth >= 760;
                return Column(
                  children: List.generate(orders.length, (index) {
                    final order = orders[index];
                    // Collect only non-empty metadata pieces for the mobile card subtitle.
                    final metaParts = [
                      if (order.scheduledSlot.trim().isNotEmpty)
                        order.scheduledSlot.trim(),
                      if (order.phone.trim().isNotEmpty) order.phone.trim(),
                      if (order.receivedAgo.trim().isNotEmpty)
                        order.receivedAgo.trim(),
                    ];
                    // Shared "Details" button reused in both desktop and mobile layouts.
                    final detailsBtn = OutlinedButton(
                      onPressed: () {
                        // Prefer navigating directly to /orders/<id> if provided.
                        if (onOpenOrder != null) {
                          onOpenOrder!(order.id);
                        } else {
                          onActionTap('Order details for ${order.id}');
                        }
                      },
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      child: const Text('Details'),
                    );

                    return Padding(
                      padding: EdgeInsets.only(
                        bottom: index == orders.length - 1 ? 0 : 10,
                      ),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: BakeBridgeColors.background,
                          borderRadius:
                              BorderRadius.circular(BakeBridgeTheme.radius),
                          border: Border.all(color: BakeBridgeColors.border),
                        ),
                        // Responsive switch: horizontal Row on desktop, stacked Column on mobile.
                        child: singleLine
                            // --- DESKTOP LAYOUT: single horizontal line ---
                            ? Row(
                                children: [
                                  SizedBox(
                                    width: 96,
                                    child: Text(
                                      order.id,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.labelLarge?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: BakeBridgeColors.primaryHover,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    flex: 2,
                                    child: Text(
                                      order.customerName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.labelLarge?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: BakeBridgeColors.text,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  _FulfillmentChip(type: order.fulfillmentType),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    flex: 3,
                                    child: Text(
                                      order.cakeSummary.isEmpty
                                          ? 'Order items'
                                          : order.cakeSummary,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.bodySmall?.copyWith(
                                        color: BakeBridgeColors.text,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    flex: 2,
                                    child: Text(
                                      order.scheduledSlot.isEmpty
                                          ? 'TBD'
                                          : order.scheduledSlot,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.labelSmall?.copyWith(
                                        color: BakeBridgeColors.textMuted,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  SizedBox(
                                    width: 72,
                                    child: Text(
                                      formatInr(order.amount),
                                      textAlign: TextAlign.right,
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: BakeBridgeColors.text,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  detailsBtn,
                                ],
                              )
                            // --- MOBILE LAYOUT: vertically stacked card ---
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        order.id,
                                        style: textTheme.labelLarge?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: BakeBridgeColors.primaryHover,
                                        ),
                                      ),
                                      Text(
                                        order.customerName,
                                        style: textTheme.labelLarge?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: BakeBridgeColors.text,
                                        ),
                                      ),
                                      _FulfillmentChip(
                                        type: order.fulfillmentType,
                                      ),
                                    ],
                                  ),
                                  if (order.cakeSummary.trim().isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      order.cakeSummary,
                                      style: textTheme.bodySmall?.copyWith(
                                        color: BakeBridgeColors.text,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                  if (metaParts.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      metaParts.join(' · '),
                                      style: textTheme.labelSmall?.copyWith(
                                        color: BakeBridgeColors.textMuted,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        formatInr(order.amount),
                                        style: textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: BakeBridgeColors.text,
                                        ),
                                      ),
                                      detailsBtn,
                                    ],
                                  ),
                                ],
                              ),
                      ),
                    );
                  }),
                );
              },
            ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WHAT: Small colored pill badge showing "Delivery" or "Pickup".
// WHY:  Lets the baker distinguish deliveries from store pickups in a split second.
// INPUTS/STATE: `type` — FulfillmentType enum (delivery or pickup).
// HOW:  Uses secondary color for Delivery and green (success) color for Pickup.
// ----------------------------------------------------------------------------
class _FulfillmentChip extends StatelessWidget {
  const _FulfillmentChip({required this.type});

  final FulfillmentType type;

  @override
  Widget build(BuildContext context) {
    final isDelivery = type == FulfillmentType.delivery;
    // Choose soft background color based on Delivery vs Pickup.
    final bg =
        isDelivery ? BakeBridgeColors.secondarySoft : BakeBridgeColors.successSoft;
    // Choose matching dark foreground text color for readability.
    final fg = isDelivery
        ? BakeBridgeColors.secondaryAccent
        : BakeBridgeColors.success;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        type.label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w800,
              fontSize: 10.5,
            ),
      ),
    );
  }
}
