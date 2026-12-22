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
                      'Incoming WhatsApp orders awaiting approval (triggers order_confirmation)',
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: onViewAll ??
                    () => onActionTap('Full Orders queue will connect to Supabase next.'),
                child: const Text('View All'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ...List.generate(orders.length, (index) {
            final order = orders[index];
            return Padding(
              padding: EdgeInsets.only(bottom: index == orders.length - 1 ? 0 : 12),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: BakeBridgeColors.background,
                  borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                  border: Border.all(color: BakeBridgeColors.border),
                ),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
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
                              _FulfillmentChip(type: order.fulfillmentType),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            order.cakeSummary,
                            style: textTheme.bodySmall?.copyWith(
                              color: BakeBridgeColors.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${order.scheduledSlot} · ${order.phone} · ${order.receivedAgo}',
                            style: textTheme.labelSmall?.copyWith(
                              color: BakeBridgeColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          formatInr(order.amount),
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: BakeBridgeColors.text,
                          ),
                        ),
                        OutlinedButton(
                          onPressed: () {
                            if (onOpenOrder != null) {
                              onOpenOrder!(order.id);
                            } else {
                              onActionTap(
                                'Order details for ${order.id} will connect to Supabase next.',
                              );
                            }
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 38),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          child: const Text('Details'),
                        ),
                        ElevatedButton.icon(
                          onPressed: () => onActionTap(
                            'Confirming ${order.id} will send WhatsApp order_confirmation once Supabase is linked.',
                          ),
                          icon: const Icon(Icons.check_rounded, size: 16),
                          label: const Text('Confirm'),
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(0, 38),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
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
