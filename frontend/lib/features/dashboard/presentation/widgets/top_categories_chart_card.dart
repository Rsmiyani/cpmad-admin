import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

class TopCategoriesChartCard extends StatelessWidget {
  const TopCategoriesChartCard({
    super.key,
    required this.categories,
  });

  final List<CakeCategoryStat> categories;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final totalOrders = categories.fold<int>(0, (sum, c) => sum + c.orders);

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
          RepaintBoundary(
            child: SizedBox(
              height: 165,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  PieChart(
                    duration: const Duration(milliseconds: 120),
                    PieChartData(
                    centerSpaceRadius: 48,
                    sectionsSpace: 3,
                    startDegreeOffset: -90,
                    sections: categories.map((cat) {
                      return PieChartSectionData(
                        value: cat.orders.toDouble(),
                        color: Color(cat.colorHex),
                        radius: 26,
                        showTitle: false,
                      );
                    }).toList(),
                  ),
                ),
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
          ...categories.map(
            (cat) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(cat.colorHex),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      cat.name,
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '${cat.orders}',
                    style: textTheme.bodySmall?.copyWith(
                      color: BakeBridgeColors.text,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 8),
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
