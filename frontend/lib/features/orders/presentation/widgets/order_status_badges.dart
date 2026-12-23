// ============================================================================
// FILE OVERVIEW:
// This file holds the small, colorful rounded pill badges ("chips") that show
// an order's stage (Pending, Preparing, Ready...), payment status (Paid,
// Partial, Pending, Refunded), and fulfilment type (Pickup or Delivery).
// Both the Orders list page and the Order Detail page reuse these widgets so
// colors stay consistent everywhere across BakeBridge.
// ============================================================================

// Core Flutter UI widgets (Container, Text, StatelessWidget, Color, etc.).
import 'package:flutter/material.dart';

// BakeBridge's central brand color palette so we never hardcode random hex codes.
import 'package:bakebridge_admin/core/theme/app_theme.dart';
// Order enums (OrdersStatus, OrderPaymentStatus, OrderFulfillmentType).
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

// ----------------------------------------------------------------------------
// WIDGET: OrderStatusChip
// WHAT: Draws a color-coded pill badge showing the current order workflow stage.
// WHY: Lets bakery staff scan a busy table and instantly spot Pending,
//      Preparing, Ready, Completed, or Cancelled orders by color.
// INPUTS/STATE: `status` (an OrdersStatus enum). Stateless — no internal state.
// HOW: Uses Dart's `switch` expression to pick a (background, text) color pair
//      matching the status, then hands it to the shared `_StatusPill` helper.
// ----------------------------------------------------------------------------
class OrderStatusChip extends StatelessWidget {
  // Constructor accepting the order status enum to display.
  const OrderStatusChip({super.key, required this.status});

  // The status value driving both the label text and badge colors.
  final OrdersStatus status;

  @override
  Widget build(BuildContext context) {
    // Choose a soft background color (bg) and matching strong text color (fg).
    final (bg, fg) = switch (status) {
      // Pending uses warm primary accent to draw attention.
      OrdersStatus.pending => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      // Confirmed uses soft green to signal the order is accepted.
      OrdersStatus.confirmed => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      // Preparing uses secondary accent so kitchen work stands out.
      OrdersStatus.preparing => (
          BakeBridgeColors.secondarySoft,
          BakeBridgeColors.secondaryAccent,
        ),
      // Ready uses soft green to signal it is done baking.
      OrdersStatus.ready => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      // Dispatched uses neutral background with dark text.
      OrdersStatus.dispatched => (
          BakeBridgeColors.background,
          BakeBridgeColors.text,
        ),
      // Completed uses soft green for finished orders.
      OrdersStatus.completed => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      // Cancelled uses soft red so problems stand out immediately.
      OrdersStatus.cancelled => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
    };

    // Draw the pill badge using the chosen text and color pair.
    return _StatusPill(label: status.label, background: bg, foreground: fg);
  }
}

// ----------------------------------------------------------------------------
// WIDGET: OrderPaymentChip
// WHAT: Draws a color-coded pill badge showing an order's payment state.
// WHY: Helps the owner immediately see who has paid, paid partially, still
//      owes money, or received a refund.
// INPUTS/STATE: `status` (an OrderPaymentStatus enum). Stateless.
// HOW: Maps each of the 4 payment enum values to a (background, text) pair
//      and renders `_StatusPill`.
// ----------------------------------------------------------------------------
class OrderPaymentChip extends StatelessWidget {
  // Constructor accepting the payment status enum.
  const OrderPaymentChip({super.key, required this.status});

  // Payment status determining the badge label and colors.
  final OrderPaymentStatus status;

  @override
  Widget build(BuildContext context) {
    // Pick soft background + contrasting text color based on payment status.
    final (bg, fg) = switch (status) {
      // Green = fully paid.
      OrderPaymentStatus.paid => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      // Warm accent = partial advance received.
      OrderPaymentStatus.partial => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      // Red = unpaid / payment still pending.
      OrderPaymentStatus.pending => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
      // Muted grey = refunded back to customer.
      OrderPaymentStatus.refunded => (
          BakeBridgeColors.background,
          BakeBridgeColors.textMuted,
        ),
    };

    // Render the shared rounded pill widget.
    return _StatusPill(label: status.label, background: bg, foreground: fg);
  }
}

// ----------------------------------------------------------------------------
// WIDGET: OrderFulfillmentChip
// WHAT: Draws a pill badge showing whether an order is "Pickup" or "Delivery".
// WHY: Bakers and dispatchers need to tell pickup vs delivery apart at a glance.
// INPUTS/STATE: `type` (an OrderFulfillmentType enum). Stateless.
// HOW: Checks if `type` is delivery (secondary color) or pickup (green color),
//      then passes the label and colors into `_StatusPill`.
// ----------------------------------------------------------------------------
class OrderFulfillmentChip extends StatelessWidget {
  // Constructor accepting Pickup or Delivery enum.
  const OrderFulfillmentChip({super.key, required this.type});

  // Fulfillment type to show.
  final OrderFulfillmentType type;

  @override
  Widget build(BuildContext context) {
    // Store true if Delivery, false if Pickup.
    final isDelivery = type == OrderFulfillmentType.delivery;
    // Delivery gets secondary tint; Pickup gets green tint.
    return _StatusPill(
      label: type.label,
      background:
          isDelivery ? BakeBridgeColors.secondarySoft : BakeBridgeColors.successSoft,
      foreground:
          isDelivery ? BakeBridgeColors.secondaryAccent : BakeBridgeColors.success,
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _StatusPill (private helper used only inside this file)
// WHAT: The reusable rounded pill container shared by all 3 badge widgets above.
// WHY: Avoids copy-pasting the same padding, border radius, and text styling
//      three separate times (DRY: Don't Repeat Yourself).
// INPUTS/STATE: label text, background color, and foreground (text) color.
// HOW: Wraps a bold small `Text` widget inside a `Container` with a huge
//      borderRadius (999) so the sides become perfectly round capsule ends.
// ----------------------------------------------------------------------------
class _StatusPill extends StatelessWidget {
  // Private constructor; only widgets in this file can create _StatusPill.
  const _StatusPill({
    required this.label,
    required this.background,
    required this.foreground,
  });

  // Text shown inside the pill.
  final String label;
  // Pill fill color.
  final Color background;
  // Text color inside the pill.
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    // Container adds spacing around the text and paints the rounded capsule.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        // 999 creates a full pill/capsule shape on any height.
        borderRadius: BorderRadius.circular(999),
      ),
      // Displays the label using the app's small label style, made bold and compact.
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w800,
              fontSize: 11,
            ),
      ),
    );
  }
}
