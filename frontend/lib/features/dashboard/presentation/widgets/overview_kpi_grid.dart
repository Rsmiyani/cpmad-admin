import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

class OverviewKpiGrid extends StatelessWidget {
  const OverviewKpiGrid({
    super.key,
    required this.data,
  });

  final DashboardOverviewData data;

  @override
  Widget build(BuildContext context) {
    final cards = [
      _KpiCardData(
        label: 'Pending Confirmations',
        value: '${data.pendingConfirmationsCount}',
        subtitle: 'Awaiting WhatsApp approval',
        icon: Icons.pending_actions_rounded,
        accentColor: BakeBridgeColors.primary,
        softColor: BakeBridgeColors.primarySoft,
        highlight: true,
      ),
      _KpiCardData(
        label: 'Orders Received Today',
        value: '${data.ordersTodayCount}',
        subtitle: data.ordersTodayDeltaText,
        icon: Icons.shopping_bag_outlined,
        accentColor: BakeBridgeColors.text,
        softColor: BakeBridgeColors.background,
      ),
      _KpiCardData(
        label: 'Next 2 Days',
        value: '${data.twoDayPickupsCount + data.twoDayDeliveriesCount}',
        subtitle:
            '${data.twoDayPickupsCount} Pickups · ${data.twoDayDeliveriesCount} Deliveries',
        icon: Icons.event_available_outlined,
        accentColor: BakeBridgeColors.secondaryAccent,
        softColor: BakeBridgeColors.secondarySoft,
      ),
      _KpiCardData(
        label: 'Revenue This Month',
        value: formatInr(data.monthlyRevenue),
        subtitle: data.monthlyRevenueDeltaText,
        icon: Icons.account_balance_wallet_outlined,
        accentColor: BakeBridgeColors.success,
        softColor: BakeBridgeColors.successSoft,
      ),
      _KpiCardData(
        label: 'Pending Payments',
        value: formatInr(data.pendingPaymentsAmount),
        subtitle: '${data.openInquiriesCount} open inquiries',
        icon: Icons.payments_outlined,
        accentColor: BakeBridgeColors.primaryHover,
        softColor: BakeBridgeColors.primarySoft,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final int columns;
        if (width >= 1060) {
          columns = 5;
        } else if (width >= 680) {
          columns = 3;
        } else if (width >= 420) {
          columns = 2;
        } else {
          columns = 1;
        }

        const spacing = 14.0;
        final cardWidth = (width - (spacing * (columns - 1))) / columns;

        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: cards
              .map(
                (item) => SizedBox(
                  width: cardWidth,
                  child: _KpiCard(item: item),
                ),
              )
              .toList(),
        );
      },
    );
  }
}

class _KpiCardData {
  const _KpiCardData({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
    required this.softColor,
    this.highlight = false,
  });

  final String label;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final Color softColor;
  final bool highlight;
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({required this.item});

  final _KpiCardData item;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(
          color: item.highlight
              ? BakeBridgeColors.primary.withValues(alpha: 0.45)
              : BakeBridgeColors.border,
          width: item.highlight ? 1.4 : 1,
        ),
        boxShadow: BakeBridgeTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: item.softColor,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  item.icon,
                  size: 19,
                  color: item.accentColor,
                ),
              ),
              const Spacer(),
              if (item.highlight)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: BakeBridgeColors.primarySoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'Action',
                    style: textTheme.labelSmall?.copyWith(
                      color: BakeBridgeColors.primaryHover,
                      fontWeight: FontWeight.w800,
                      fontSize: 10.5,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            item.value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: BakeBridgeColors.text,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            item.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelLarge?.copyWith(
              color: BakeBridgeColors.text,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            item.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: BakeBridgeColors.textMuted,
              fontSize: 11.5,
            ),
          ),
        ],
      ),
    );
  }
}
