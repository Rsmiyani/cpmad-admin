// ============================================================================
// FILE OVERVIEW: top_categories_chart_card.dart
// What this file does: Displays a donut (ring) chart showing the most popular
// cake categories (like Birthday, Chocolate, Anniversary) plus a legend below it.
// How it fits into BakeBridge: A reusable dashboard visualization widget built
// with the `fl_chart` package so the baker can see at a glance which flavors
// and cake types sell the most this month.
// ============================================================================

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: Stateless widget card containing a donut chart and a color legend.
// WHY:  Helps the bakery owner spot best-selling cake categories visually.
// INPUTS/STATE: `categories` — list of CakeCategoryStat items (name, count, %, color).
// HOW:  Adds up total orders, draws a PieChart with a hollow center (making it
//       a donut chart), overlays the total in the middle using a Stack, and
//       lists each category row underneath with its matching color square.
// ----------------------------------------------------------------------------
class TopCategoriesChartCard extends StatelessWidget {
  const TopCategoriesChartCard({
    super.key,
    required this.categories,
  });

  // The list of cake category stats passed in from the dashboard data.
  final List<CakeCategoryStat> categories;

  // --------------------------------------------------------------------------
  // WHAT: Builds the card UI, donut chart, center label, and legend list.
  // WHY:  Flutter calls `build` to describe what should appear on screen.
  // INPUTS/STATE: `context` for theme/text styles; `categories` from widget.
  // HOW:  Uses `fold` to sum all category orders, `Stack` to place the total
  //       text right inside the donut hole, and `categories.map` to draw legend rows.
  // --------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // `fold` starts at 0 and adds up `c.orders` for every category in the list.
    final totalOrders = categories.fold<int>(0, (sum, c) => sum + c.orders);

    // Outer white rounded card with border and subtle drop shadow.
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
          Text(
            'Top Cake Categories',
            style: textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: BakeBridgeColors.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Distribution across $totalOrders monthly orders',
            style: textTheme.bodySmall?.copyWith(
              color: BakeBridgeColors.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 20),
          // RepaintBoundary tells Flutter to isolate chart painting so other
          // parts of the screen don't needlessly redraw when the chart animates.
          RepaintBoundary(
            child: SizedBox(
              height: 165,
              // Stack layers widgets on top of each other: the donut ring underneath
              // and the total order count centered inside the hollow hole.
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // fl_chart widget that draws the circular donut chart.
                  PieChart(
                    // Smooth 120ms transition animation when slice values change.
                    duration: const Duration(milliseconds: 120),
                    PieChartData(
                    // Leaves a 48px empty circle in the middle (turns pie into donut).
                    centerSpaceRadius: 48,
                    // Small white gap between adjacent colored slices.
                    sectionsSpace: 3,
                    // Start drawing the first slice at 12 o'clock (top) instead of 3 o'clock.
                    startDegreeOffset: -90,
                    // Turn each CakeCategoryStat into one colored wedge/slice.
                    sections: categories.map((cat) {
                      return PieChartSectionData(
                        // Slice size is proportional to the number of orders.
                        value: cat.orders.toDouble(),
                        // Convert the stored hex integer (e.g. 0xFFFF8A00) to a Flutter Color.
                        color: Color(cat.colorHex),
                        // Thickness of the colored ring.
                        radius: 26,
                        // Hide text inside slices because we show a clean legend below.
                        showTitle: false,
                      );
                    }).toList(),
                  ),
                ),
                // Center text floating inside the hollow middle of the donut.
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$totalOrders',
                      style: textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    Text(
                      'Orders',
                      style: textTheme.labelSmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          ),
          const SizedBox(height: 18),
          // Spread operator (...) inserts one legend row widget per category.
          ...categories.map(
            (cat) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  // Small colored square dot matching that category's chart slice.
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(cat.colorHex),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Category name stretches to take all remaining horizontal space.
                  Expanded(
                    child: Text(
                      cat.name,
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  // Exact order count for this category.
                  Text(
                    '${cat.orders}',
                    style: textTheme.bodySmall?.copyWith(
                      color: BakeBridgeColors.text,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Fixed-width percentage column so all numbers align vertically.
                  SizedBox(
                    width: 36,
                    child: Text(
                      '${cat.percentage.round()}%',
                      textAlign: TextAlign.right,
                      style: textTheme.labelSmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
