// ============================================================================
// FILE OVERVIEW: overview_kpi_grid.dart
// What this file does: Renders the row of 5 headline KPI (Key Performance
// Indicator) stat cards at the top of the Admin Dashboard:
//   1. Pending Confirmations (highlighted with an "Action" badge)
//   2. Orders Received Today
//   3. Next 2 Days (Pickups + Deliveries combined)
//   4. Revenue This Month (formatted in ₹)
//   5. Pending Payments (formatted in ₹)
// How it fits into BakeBridge: Automatically rearranges those 5 cards into
// 5, 3, 2, or 1 columns depending on how wide the screen is.
// ============================================================================

import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: Responsive grid displaying the 5 headline KPI summary cards.
// WHY:  Gives the bakery admin the most important business numbers immediately
//       at the top of the dashboard on both wide desktops and small phones.
// INPUTS/STATE: `data` — DashboardOverviewData containing the raw counts/amounts.
// HOW:  Prepares a list of 5 `_KpiCardData` descriptions, then uses
//       LayoutBuilder to measure screen width and calculate exact equal widths
//       for 5 columns (desktop), 3 (tablet), 2 (large phone), or 1 (tiny phone).
// ----------------------------------------------------------------------------
class OverviewKpiGrid extends StatelessWidget {
  const OverviewKpiGrid({
    super.key,
    required this.data,
  });

  final DashboardOverviewData data;

  // --------------------------------------------------------------------------
  // WHAT: Builds the list of 5 KPI cards and places them in a responsive Wrap.
  // WHY:  Avoids fixed widths that would overflow on phones or look tiny on PCs.
  // INPUTS/STATE: Reads KPI fields from `data`.
  // HOW:  Computes `columns` from `constraints.maxWidth`, calculates exact
  //       `cardWidth` subtracting the 14px gaps, and wraps each card in SizedBox.
  // --------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    // Define the content and color theme for each of the 5 KPI cards.
    final cards = [
      _KpiCardData(
        label: 'Pending Confirmations',
        value: '${data.pendingConfirmationsCount}',
        subtitle: 'Awaiting WhatsApp approval',
        icon: Icons.pending_actions_rounded,
        accentColor: BakeBridgeColors.primary,
        softColor: BakeBridgeColors.primarySoft,
        // Marks this card visually with an orange border and "Action" pill.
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

    // LayoutBuilder reads the exact pixel width available to this grid.
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // Responsive breakpoints: choose how many cards fit per row.
        final int columns;
        if (width >= 1060) {
          columns = 5; // Wide desktop: all 5 KPIs in one single row.
        } else if (width >= 680) {
          columns = 3; // Tablet / small laptop: 3 cards per row.
        } else if (width >= 420) {
          columns = 2; // Standard phone: 2 cards per row.
        } else {
          columns = 1; // Very narrow screen: 1 card per row.
        }

        const spacing = 14.0;
        // Subtract total gap width between cards, then divide equally by columns.
        final cardWidth = (width - (spacing * (columns - 1))) / columns;

        // Wrap flows cards across rows automatically with even horizontal/vertical gaps.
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

// ----------------------------------------------------------------------------
// WHAT: Simple private blueprint holding the text, icon, and colors for 1 KPI card.
// WHY:  Keeps the card UI reusable instead of copy-pasting the same Container 5 times.
// INPUTS/STATE: label, value, subtitle, icon, accentColor, softColor, highlight.
// HOW:  Passed directly into `_KpiCard`.
// ----------------------------------------------------------------------------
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

// ----------------------------------------------------------------------------
// WHAT: Private visual card widget displaying one KPI metric.
// WHY:  Every KPI card shares the same clean design, icon badge, and typography.
// INPUTS/STATE: `item` — a `_KpiCardData` instance.
// HOW:  Draws a rounded card (with a thicker orange border and "Action" pill if
//       `item.highlight` is true), an icon box, big bold value, label, and subtitle.
// ----------------------------------------------------------------------------
class _KpiCard extends StatelessWidget {
  const _KpiCard({required this.item});

  final _KpiCardData item;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    // White rounded card; switches to highlighted orange border for urgent KPIs.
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
              // Soft-tinted rounded square behind the metric icon.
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
              // Pushes the optional "Action" pill all the way to the right edge.
              const Spacer(),
              // Collection-if: only draw the "Action" pill when highlight is true.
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
