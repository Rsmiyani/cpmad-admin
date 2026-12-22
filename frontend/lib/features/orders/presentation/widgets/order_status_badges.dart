import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

class OrderStatusChip extends StatelessWidget {
  const OrderStatusChip({super.key, required this.status});

  final OrdersStatus status;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (status) {
      OrdersStatus.pending => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      OrdersStatus.confirmed => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrdersStatus.preparing => (
          BakeBridgeColors.secondarySoft,
          BakeBridgeColors.secondaryAccent,
        ),
      OrdersStatus.ready => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrdersStatus.dispatched => (
          BakeBridgeColors.background,
          BakeBridgeColors.text,
        ),
      OrdersStatus.completed => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrdersStatus.cancelled => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
    };

    return _StatusPill(label: status.label, background: bg, foreground: fg);
  }
}

class OrderPaymentChip extends StatelessWidget {
  const OrderPaymentChip({super.key, required this.status});

  final OrderPaymentStatus status;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (status) {
      OrderPaymentStatus.paid => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      OrderPaymentStatus.partial => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      OrderPaymentStatus.pending => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
      OrderPaymentStatus.refunded => (
          BakeBridgeColors.background,
          BakeBridgeColors.textMuted,
        ),
    };

    return _StatusPill(label: status.label, background: bg, foreground: fg);
  }
}

class OrderFulfillmentChip extends StatelessWidget {
  const OrderFulfillmentChip({super.key, required this.type});

  final OrderFulfillmentType type;

  @override
  Widget build(BuildContext context) {
    final isDelivery = type == OrderFulfillmentType.delivery;
    return _StatusPill(
      label: type.label,
      background:
          isDelivery ? BakeBridgeColors.secondarySoft : BakeBridgeColors.successSoft,
      foreground:
          isDelivery ? BakeBridgeColors.secondaryAccent : BakeBridgeColors.success,
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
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
