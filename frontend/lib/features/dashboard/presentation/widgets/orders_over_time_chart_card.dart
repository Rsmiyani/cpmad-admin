// ============================================================================
// FILE OVERVIEW: orders_over_time_chart_card.dart
// What this file does: Draws an interactive curved line chart showing how many
// orders came in over time, along with Daily / Weekly / Monthly switcher tabs
// and summary totals (orders count & revenue in INR).
// How it fits into BakeBridge: Powered by the `fl_chart` package, this is the
// main analytics chart on the Admin Dashboard. Hovering or tapping any dot
// reveals a dark tooltip showing exact orders and revenue for that period.
// ============================================================================

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: Card widget displaying the "Orders Over Time" line chart & range tabs.
// WHY:  Lets the bakery owner visually track busy vs slow days/weeks/months.
// INPUTS/STATE:
//   - `points`: list of OrdersTimeSeriesPoint data points to plot.
//   - `selectedRange`: currently active TimeRangeFilter tab (daily/weekly/monthly).
//   - `onRangeChanged`: callback fired when the user clicks a different tab.
// HOW:  Sums total orders and revenue, computes neat Y-axis headroom & grid
//       spacing, builds the animated pill tabs, and renders fl_chart's LineChart.
// ----------------------------------------------------------------------------
class OrdersOverTimeChartCard extends StatelessWidget {
  const OrdersOverTimeChartCard({
    super.key,
    required this.points,
    required this.selectedRange,
    required this.onRangeChanged,
  });

  final List<OrdersTimeSeriesPoint> points;
  final TimeRangeFilter selectedRange;
  // ValueChanged<T> is just a shorthand for `void Function(T value)`.
  final ValueChanged<TimeRangeFilter> onRangeChanged;

  // --------------------------------------------------------------------------
  // WHAT: Calculates chart totals/scales and builds the header, tabs, and chart.
  // WHY:  Dynamic Y-axis scaling ensures the curve looks balanced whether the
  //       bakery had 5 orders or 500 orders.
  // INPUTS/STATE: `context`, `points`, `selectedRange`.
  // HOW:
  //   1. `fold` totals orders and revenue across all visible points.
  //   2. `reduce` finds the highest single order count (defaults to 10 if empty).
  //   3. Adds 25% breathing room above the peak (`chartMaxY`) and splits into ~4
  //      horizontal grid intervals (`yInterval`).
  //   4. Draws the title + tabs + LineChart inside a rounded white card.
  // --------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // Add up total orders across all dots currently shown on the chart.
    final totalOrders = points.fold<int>(0, (sum, p) => sum + p.orders);
    // Add up total revenue across all dots currently shown on the chart.
    final totalRevenue = points.fold<double>(0, (sum, p) => sum + p.revenue);
    // Find the tallest point so we can scale the vertical axis (Y-axis) nicely.
    final maxOrders = points.isEmpty
        ? 10.0
        : points
            .map((p) => p.orders)
            .reduce((a, b) => a > b ? a : b)
            .toDouble();
    // Give 25% extra headroom above the tallest dot (clamped to a safe range).
    final chartMaxY = (maxOrders * 1.25).ceilToDouble().clamp(5.0, 99999.0);
    // Place about 4 horizontal gridlines evenly between 0 and chartMaxY.
    final yInterval = (chartMaxY / 4).ceilToDouble().clamp(1.0, 99999.0);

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
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Orders Over Time',
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: BakeBridgeColors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$totalOrders orders · ${formatInr(totalRevenue)} revenue (${selectedRange.label.toLowerCase()})',
                    style: textTheme.bodySmall?.copyWith(
                      color: BakeBridgeColors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              // Pill container holding the Daily / Weekly / Monthly switcher tabs.
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: BakeBridgeColors.background,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: BakeBridgeColors.border),
                ),
                // Horizontal scroll prevents overflow on very narrow mobile screens.
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    // Loop over all 3 enum values (daily, weekly, monthly).
                    children: TimeRangeFilter.values.map((range) {
                      final isSelected = range == selectedRange;
                      // InkWell makes each tab clickable with a ripple effect.
                      return InkWell(
                        key: Key('range_tab_${range.name}'),
                        borderRadius: BorderRadius.circular(9),
                        // Notify parent DashboardPage to update Riverpod state.
                        onTap: () => onRangeChanged(range),
                        // Smoothly animates the orange background when switching tabs.
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? BakeBridgeColors.primary
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Text(
                            range.label,
                            style: textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: isSelected
                                  ? Colors.white
                                  : BakeBridgeColors.textMuted,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          // RepaintBoundary keeps chart redraws isolated for smooth performance.
          RepaintBoundary(
            child: SizedBox(
              height: 240,
              // fl_chart widget that draws the smooth curved line graph.
              child: LineChart(
                duration: const Duration(milliseconds: 120),
                LineChartData(
                // Vertical axis always starts at 0 and ends at chartMaxY.
                minY: 0,
                maxY: chartMaxY,
                // Show faint horizontal guide lines only (no vertical grid clutter).
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: yInterval,
                  getDrawingHorizontalLine: (_) => const FlLine(
                    color: BakeBridgeColors.divider,
                    strokeWidth: 1,
                  ),
                ),
                // Hide outer box border around the chart area for a modern look.
                borderData: FlBorderData(show: false),
                // Configure labels shown on all 4 sides of the chart.
                titlesData: FlTitlesData(
                  // Hide top and right labels.
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  // Left (Y-axis): shows order count numbers at each grid interval.
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 36,
                      interval: yInterval,
                      getTitlesWidget: (value, meta) {
                        // Skip the very top number so it doesn't sit cramped on the edge.
                        if (value == meta.max) return const SizedBox.shrink();
                        return Text(
                          value.toInt().toString(),
                          style: textTheme.labelSmall?.copyWith(
                            color: BakeBridgeColors.textSubtle,
                            fontWeight: FontWeight.w600,
                          ),
                        );
                      },
                    ),
                  ),
                  // Bottom (X-axis): maps integer index 0,1,2... to "Mon","Tue",etc.
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: 1,
                      reservedSize: 28,
                      getTitlesWidget: (value, _) {
                        final idx = value.toInt();
                        // Guard against out-of-range index values.
                        if (idx < 0 || idx >= points.length) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            points[idx].label,
                            style: textTheme.labelSmall?.copyWith(
                              color: BakeBridgeColors.textMuted,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                // Interactive tooltip shown when hovering/tapping a point on the chart.
                lineTouchData: LineTouchData(
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => BakeBridgeColors.text,
                    tooltipBorderRadius: BorderRadius.circular(10),
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((spot) {
                        // Use the dot's X index to look up the matching label, orders, and revenue.
                        final point = points[spot.x.toInt()];
                        return LineTooltipItem(
                          '${point.label}: ${point.orders} orders\n${formatInr(point.revenue)}',
                          const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                            height: 1.4,
                          ),
                        );
                      }).toList();
                    },
                  ),
                ),
                // The actual orange curved line series plotted on the graph.
                lineBarsData: [
                  LineChartBarData(
                    // Smooth out sharp zig-zag angles between dots into a gentle curve.
                    isCurved: true,
                    curveSmoothness: 0.28,
                    color: BakeBridgeColors.primary,
                    barWidth: 3,
                    isStrokeCapRound: true,
                    // Draws hollow white circles with an orange ring at every data point.
                    dotData: FlDotData(
                      show: true,
                      getDotPainter: (spot, percent, bar, index) =>
                          FlDotCirclePainter(
                        radius: 4,
                        color: Colors.white,
                        strokeWidth: 2.5,
                        strokeColor: BakeBridgeColors.primary,
                      ),
                    ),
                    // Soft fading orange gradient shaded underneath the line.
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          BakeBridgeColors.primary.withValues(alpha: 0.22),
                          BakeBridgeColors.primary.withValues(alpha: 0.01),
                        ],
                      ),
                    ),
                    // Convert each item into an (x, y) FlSpot coordinate: x = index, y = orders.
                    spots: List.generate(
                      points.length,
                      (i) => FlSpot(i.toDouble(), points[i].orders.toDouble()),
                    ),
                  ),
                ],
              ),
            ),
            ),
          ),
        ],
      ),
    );
  }
}
