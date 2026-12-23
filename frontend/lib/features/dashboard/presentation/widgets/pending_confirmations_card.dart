import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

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

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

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
              TextButton(
                onPressed: onViewAll ??
                    () => onActionTap('Opening Orders...'),
                child: const Text('View All'),
              ),
            ],
          ),
          const SizedBox(height: 16),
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
            LayoutBuilder(
              builder: (context, constraints) {
                final singleLine = constraints.maxWidth >= 760;
                return Column(
                  children: List.generate(orders.length, (index) {
                    final order = orders[index];
                    final metaParts = [
                      if (order.scheduledSlot.trim().isNotEmpty)
                        order.scheduledSlot.trim(),
                      if (order.phone.trim().isNotEmpty) order.phone.trim(),
                      if (order.receivedAgo.trim().isNotEmpty)
                        order.receivedAgo.trim(),
                    ];
                    final detailsBtn = OutlinedButton(
                      onPressed: () {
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
                        child: singleLine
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

class _FulfillmentChip extends StatelessWidget {
  const _FulfillmentChip({required this.type});

  final FulfillmentType type;

  @override
  Widget build(BuildContext context) {
    final isDelivery = type == FulfillmentType.delivery;
    final bg =
        isDelivery ? BakeBridgeColors.secondarySoft : BakeBridgeColors.successSoft;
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
