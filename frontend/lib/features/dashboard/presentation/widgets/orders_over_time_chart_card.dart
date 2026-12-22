import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

class OrdersOverTimeChartCard extends StatelessWidget {
  const OrdersOverTimeChartCard({
    super.key,
    required this.points,
    required this.selectedRange,
    required this.onRangeChanged,
  });

  final List<OrdersTimeSeriesPoint> points;
  final TimeRangeFilter selectedRange;
  final ValueChanged<TimeRangeFilter> onRangeChanged;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final totalOrders = points.fold<int>(0, (sum, p) => sum + p.orders);
    final totalRevenue = points.fold<double>(0, (sum, p) => sum + p.revenue);
    final maxOrders = points.isEmpty
        ? 10.0
        : points
            .map((p) => p.orders)
            .reduce((a, b) => a > b ? a : b)
            .toDouble();
    final chartMaxY = (maxOrders * 1.25).ceilToDouble().clamp(5.0, 99999.0);
    final yInterval = (chartMaxY / 4).ceilToDouble().clamp(1.0, 99999.0);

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
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: BakeBridgeColors.background,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: BakeBridgeColors.border),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: TimeRangeFilter.values.map((range) {
                      final isSelected = range == selectedRange;
                      return InkWell(
                        key: Key('range_tab_${range.name}'),
                        borderRadius: BorderRadius.circular(9),
                        onTap: () => onRangeChanged(range),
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
          RepaintBoundary(
            child: SizedBox(
              height: 240,
              child: LineChart(
                duration: const Duration(milliseconds: 120),
                LineChartData(
                minY: 0,
                maxY: chartMaxY,
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: yInterval,
                  getDrawingHorizontalLine: (_) => const FlLine(
                    color: BakeBridgeColors.divider,
                    strokeWidth: 1,
                  ),
                ),
                borderData: FlBorderData(show: false),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 36,
                      interval: yInterval,
                      getTitlesWidget: (value, meta) {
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
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: 1,
                      reservedSize: 28,
                      getTitlesWidget: (value, _) {
                        final idx = value.toInt();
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
                lineTouchData: LineTouchData(
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => BakeBridgeColors.text,
                    tooltipBorderRadius: BorderRadius.circular(10),
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((spot) {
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
                lineBarsData: [
                  LineChartBarData(
                    isCurved: true,
                    curveSmoothness: 0.28,
                    color: BakeBridgeColors.primary,
                    barWidth: 3,
                    isStrokeCapRound: true,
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
