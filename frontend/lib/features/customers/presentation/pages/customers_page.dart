import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
import 'package:bakebridge_admin/features/customers/data/models/customer_record.dart';
import 'package:bakebridge_admin/features/customers/presentation/providers/customers_provider.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_status_badges.dart';

class CustomersPage extends ConsumerStatefulWidget {
  const CustomersPage({super.key});

  @override
  ConsumerState<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends ConsumerState<CustomersPage> {
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = ref.read(customersSearchProvider);
    Future.microtask(() {
      if (mounted) {
        ref.read(customersControllerProvider.notifier).refreshSilently();
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openMapsUrl(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      showAdminNotice(context, 'Could not open map link: $url');
    }
  }

  void _showCustomerDetailSheet(BuildContext context, CustomerRecord customer) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: BakeBridgeColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => _CustomerDetailSheet(
        customer: customer,
        onOpenOrder: (orderNumber) {
          Navigator.of(sheetContext).pop();
          context.go('/orders/$orderNumber');
        },
        onOpenMaps: (url) => _openMapsUrl(context, url),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allCustomersAsync = ref.watch(customersListProvider);
    final filteredAsync = ref.watch(filteredCustomersProvider);
    final query = ref.watch(customersSearchProvider);
    final textTheme = Theme.of(context).textTheme;

    void clearSearch() {
      _searchCtrl.clear();
      ref.read(customersSearchProvider.notifier).state = '';
    }

    return AdminPortalShell(
      activeSection: AdminNavSection.customers,
      pageTitle: 'Customers',
      pageSubtitle: 'Read-only directory populated from WhatsApp orders',
      headerBadgeText: 'Live Data',
      headerActions: [
        IconButton(
          key: const Key('customers_refresh_button'),
          tooltip: 'Refresh customers',
          onPressed: allCustomersAsync.isLoading
              ? null
              : () => ref
                  .read(customersControllerProvider.notifier)
                  .loadCustomers(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      body: allCustomersAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: BakeBridgeColors.primary),
        ),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  err.toString(),
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: BakeBridgeColors.error,
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => ref
                      .read(customersControllerProvider.notifier)
                      .loadCustomers(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (allCustomers) {
          final totalOrders =
              allCustomers.fold<int>(0, (sum, c) => sum + c.totalOrders);
          final totalSpent =
              allCustomers.fold<double>(0, (sum, c) => sum + c.totalSpent);
          final savedPinsCount =
              allCustomers.fold<int>(0, (sum, c) => sum + c.savedLocations.length);

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Summary KPI strip
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _CustomerStatCard(
                          label: 'Total Customers',
                          value: '${allCustomers.length}',
                          icon: Icons.people_alt_outlined,
                          accent: BakeBridgeColors.primaryHover,
                          softBg: BakeBridgeColors.primarySoft,
                        ),
                        _CustomerStatCard(
                          label: 'Total Orders',
                          value: '$totalOrders',
                          icon: Icons.receipt_long_outlined,
                          accent: BakeBridgeColors.secondaryAccent,
                          softBg: BakeBridgeColors.secondarySoft,
                        ),
                        _CustomerStatCard(
                          label: 'Total Spent (Active)',
                          value: formatInr(totalSpent),
                          icon: Icons.currency_rupee_rounded,
                          accent: BakeBridgeColors.success,
                          softBg: BakeBridgeColors.successSoft,
                        ),
                        _CustomerStatCard(
                          label: 'Saved Delivery Pins',
                          value: '$savedPinsCount',
                          icon: Icons.location_on_outlined,
                          accent: BakeBridgeColors.text,
                          softBg: BakeBridgeColors.background,
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // Search Bar Card
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: BakeBridgeColors.card,
                        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                        border: Border.all(color: BakeBridgeColors.border),
                        boxShadow: BakeBridgeTheme.softShadow,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('customers_search_field'),
                              controller: _searchCtrl,
                              onChanged: (val) {
                                ref.read(customersSearchProvider.notifier).state =
                                    val;
                              },
                              decoration: InputDecoration(
                                hintText:
                                    'Search customers by name or WhatsApp phone number...',
                                prefixIcon: const Icon(
                                  Icons.search_rounded,
                                  color: BakeBridgeColors.textMuted,
                                ),
                                suffixIcon: query.trim().isEmpty
                                    ? null
                                    : IconButton(
                                        key: const Key('clear_customers_search'),
                                        tooltip: 'Clear search',
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 18,
                                        ),
                                        onPressed: clearSearch,
                                      ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Customers Table / Mobile Cards
                    filteredAsync.when(
                      loading: () => const Center(
                        child: Padding(
                          padding: EdgeInsets.all(40),
                          child: CircularProgressIndicator(
                            color: BakeBridgeColors.primary,
                          ),
                        ),
                      ),
                      error: (err, _) => Center(child: Text(err.toString())),
                      data: (customers) => Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: BakeBridgeColors.card,
                          borderRadius:
                              BorderRadius.circular(BakeBridgeTheme.radius),
                          border: Border.all(color: BakeBridgeColors.border),
                          boxShadow: BakeBridgeTheme.softShadow,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 10,
                              runSpacing: 6,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Showing ${customers.length} of ${allCustomers.length} customers',
                                  style: textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  'Tap any customer to view past orders & delivery links',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            if (customers.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 40),
                                child: Column(
                                  children: [
                                    const Icon(
                                      Icons.person_search_outlined,
                                      size: 40,
                                      color: BakeBridgeColors.textSubtle,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'No customers match your search',
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    TextButton(
                                      onPressed: clearSearch,
                                      child: const Text('Clear Search'),
                                    ),
                                  ],
                                ),
                              )
                            else
                              LayoutBuilder(
                                builder: (context, tableConstraints) {
                                  if (tableConstraints.maxWidth < 780) {
                                    return Column(
                                      children: customers
                                          .map(
                                            (c) => Padding(
                                              padding: const EdgeInsets.only(bottom: 12),
                                              child: _MobileCustomerCard(
                                                customer: c,
                                                onTap: () =>
                                                    _showCustomerDetailSheet(
                                                  context,
                                                  c,
                                                ),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                    );
                                  }

                                  return Column(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 10,
                                        ),
                                        decoration: const BoxDecoration(
                                          border: Border(
                                            bottom: BorderSide(
                                              color: BakeBridgeColors.border,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              flex: 26,
                                              child: Text(
                                                'Customer',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 20,
                                              child: Text(
                                                'WhatsApp Phone',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 12,
                                              child: Text(
                                                'Past Orders',
                                                textAlign: TextAlign.center,
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 14,
                                              child: Text(
                                                'Total Spent',
                                                textAlign: TextAlign.right,
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              flex: 18,
                                              child: Text(
                                                'Last Order / Active',
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 12,
                                              child: Text(
                                                'History',
                                                textAlign: TextAlign.right,
                                                style: textTheme.labelMedium?.copyWith(
                                                  color: BakeBridgeColors.textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      ...customers.map(
                                        (c) => InkWell(
                                          key: Key('customer_row_${c.customerKey}'),
                                          onTap: () =>
                                              _showCustomerDetailSheet(context, c),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 14,
                                            ),
                                            decoration: const BoxDecoration(
                                              border: Border(
                                                bottom: BorderSide(
                                                  color: BakeBridgeColors.divider,
                                                ),
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  flex: 26,
                                                  child: Row(
                                                    children: [
                                                      CircleAvatar(
                                                        radius: 17,
                                                        backgroundColor:
                                                            BakeBridgeColors.primarySoft,
                                                        child: Text(
                                                          c.initials,
                                                          style: const TextStyle(
                                                            color: BakeBridgeColors
                                                                .primaryHover,
                                                            fontWeight: FontWeight.w800,
                                                            fontSize: 12,
                                                          ),
                                                        ),
                                                      ),
                                                      const SizedBox(width: 10),
                                                      Expanded(
                                                        child: Column(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment.start,
                                                          children: [
                                                            Text(
                                                              c.name,
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow.ellipsis,
                                                              style: textTheme.bodySmall
                                                                  ?.copyWith(
                                                                fontWeight:
                                                                    FontWeight.w800,
                                                              ),
                                                            ),
                                                            if (c.savedLocations
                                                                .isNotEmpty)
                                                              Text(
                                                                '${c.savedLocations.length} saved pin${c.savedLocations.length == 1 ? '' : 's'}',
                                                                style: textTheme
                                                                    .labelSmall
                                                                    ?.copyWith(
                                                                  color: BakeBridgeColors
                                                                      .textMuted,
                                                                ),
                                                              ),
                                                          ],
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 20,
                                                  child: Text(
                                                    c.phone,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: textTheme.bodySmall?.copyWith(
                                                      color: BakeBridgeColors.text,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 12,
                                                  child: Center(
                                                    child: Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                        horizontal: 10,
                                                        vertical: 3,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: BakeBridgeColors.background,
                                                        borderRadius:
                                                            BorderRadius.circular(999),
                                                        border: Border.all(
                                                          color: BakeBridgeColors.border,
                                                        ),
                                                      ),
                                                      child: Text(
                                                        '${c.totalOrders}',
                                                        style: textTheme.labelMedium
                                                            ?.copyWith(
                                                          fontWeight: FontWeight.w800,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 14,
                                                  child: Text(
                                                    formatInr(c.totalSpent),
                                                    textAlign: TextAlign.right,
                                                    style: textTheme.bodySmall?.copyWith(
                                                      fontWeight: FontWeight.w800,
                                                      color: BakeBridgeColors.text,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  flex: 18,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment.start,
                                                    children: [
                                                      Text(
                                                        c.lastOrderDateLabel,
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: textTheme.bodySmall
                                                            ?.copyWith(
                                                          color: BakeBridgeColors.text,
                                                          fontWeight: FontWeight.w600,
                                                        ),
                                                      ),
                                                      Text(
                                                        'Active ${c.lastActiveLabel}',
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: textTheme.labelSmall
                                                            ?.copyWith(
                                                          color: BakeBridgeColors
                                                              .textMuted,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 12,
                                                  child: Align(
                                                    alignment: Alignment.centerRight,
                                                    child: OutlinedButton(
                                                      key: Key(
                                                        'view_customer_${c.customerKey}',
                                                      ),
                                                      onPressed: () =>
                                                          _showCustomerDetailSheet(
                                                        context,
                                                        c,
                                                      ),
                                                      style: OutlinedButton.styleFrom(
                                                        minimumSize: const Size(0, 32),
                                                        padding:
                                                            const EdgeInsets.symmetric(
                                                          horizontal: 10,
                                                        ),
                                                        textStyle: const TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight: FontWeight.w700,
                                                        ),
                                                      ),
                                                      child: const Text('View'),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CustomerStatCard extends StatelessWidget {
  const _CustomerStatCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    required this.softBg,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color accent;
  final Color softBg;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 205),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(color: BakeBridgeColors.border),
        boxShadow: BakeBridgeTheme.softShadow,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: softBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 19, color: accent),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileCustomerCard extends StatelessWidget {
  const _MobileCustomerCard({
    required this.customer,
    required this.onTap,
  });

  final CustomerRecord customer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: BakeBridgeColors.background,
          borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
          border: Border.all(color: BakeBridgeColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: BakeBridgeColors.primarySoft,
                  child: Text(
                    customer.initials,
                    style: const TextStyle(
                      color: BakeBridgeColors.primaryHover,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        customer.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        customer.phone,
                        style: textTheme.labelSmall?.copyWith(
                          color: BakeBridgeColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  formatInr(customer.totalSpent),
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  '${customer.totalOrders} order${customer.totalOrders == 1 ? '' : 's'}',
                  style: textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: BakeBridgeColors.text,
                  ),
                ),
                Text(
                  'Last: ${customer.lastOrderDateLabel}',
                  style: textTheme.bodySmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: onTap,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 38),
                ),
                child: const Text('View Order History'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomerDetailSheet extends ConsumerWidget {
  const _CustomerDetailSheet({
    required this.customer,
    required this.onOpenOrder,
    required this.onOpenMaps,
  });

  final CustomerRecord customer;
  final ValueChanged<String> onOpenOrder;
  final ValueChanged<String> onOpenMaps;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final loadedOrders = ref.watch(ordersControllerProvider).valueOrNull ?? const [];
    final orderLookup = <String, OrderRecord>{
      for (final o in customer.orders) o.orderNumber.toUpperCase(): o,
      for (final o in loadedOrders) o.orderNumber.toUpperCase(): o,
    };
    final orderNumbers = customer.resolvedOrderNumbers;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
          maxWidth: 640,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: BakeBridgeColors.border,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: BakeBridgeColors.primarySoft,
                    child: Text(
                      customer.initials,
                      style: const TextStyle(
                        color: BakeBridgeColors.primaryHover,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          customer.name,
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          customer.phone,
                          style: textTheme.bodySmall?.copyWith(
                            color: BakeBridgeColors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  _DetailPill(
                    label: 'Past Orders',
                    value: '${customer.totalOrders}',
                  ),
                  _DetailPill(
                    label: 'Total Spent',
                    value: formatInr(customer.totalSpent),
                  ),
                  _DetailPill(
                    label: 'Last Active',
                    value: customer.lastActiveLabel,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Divider(height: 1),
              const SizedBox(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (customer.savedLocations.isNotEmpty) ...[
                        Text(
                          'Saved Delivery Locations',
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 10),
                        ...customer.savedLocations.map(
                          (loc) => Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: BakeBridgeColors.background,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: BakeBridgeColors.border),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.location_on_outlined,
                                  size: 18,
                                  color: BakeBridgeColors.secondaryAccent,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        loc.label,
                                        style: textTheme.bodySmall?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        'From order ${loc.orderNumber}',
                                        style: textTheme.labelSmall?.copyWith(
                                          color: BakeBridgeColors.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => onOpenMaps(loc.mapsUrl),
                                  child: const Text('Open Map'),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Text(
                        'Past Orders',
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (orderNumbers.isEmpty)
                        Text(
                          'No orders linked to this customer yet.',
                          style: textTheme.bodySmall?.copyWith(
                            color: BakeBridgeColors.textMuted,
                          ),
                        )
                      else
                        ...orderNumbers.map((orderNumber) {
                          final order = orderLookup[orderNumber.toUpperCase()];
                          if (order == null) {
                            return Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: BakeBridgeColors.background,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: BakeBridgeColors.border,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      orderNumber,
                                      style: textTheme.labelLarge?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: BakeBridgeColors.primaryHover,
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    key: Key('sheet_open_order_$orderNumber'),
                                    onPressed: () => onOpenOrder(orderNumber),
                                    child: const Text('Open Order'),
                                  ),
                                ],
                              ),
                            );
                          }
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: BakeBridgeColors.background,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: BakeBridgeColors.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${order.orderNumber} · ${order.createdAtLabel}',
                                        style: textTheme.labelLarge?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: BakeBridgeColors.primaryHover,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      formatInr(order.finalTotal),
                                      style: textTheme.labelLarge?.copyWith(
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  order.itemsSummary,
                                  style: textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        OrderStatusChip(status: order.orderStatus),
                                        const SizedBox(width: 6),
                                        OrderPaymentChip(
                                          status: order.paymentStatus,
                                        ),
                                      ],
                                    ),
                                    TextButton(
                                      key: Key(
                                        'sheet_open_order_${order.orderNumber}',
                                      ),
                                      onPressed: () =>
                                          onOpenOrder(order.orderNumber),
                                      child: const Text('Open Order'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        }),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailPill extends StatelessWidget {
  const _DetailPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: BakeBridgeColors.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: BakeBridgeColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: textTheme.labelSmall?.copyWith(
              color: BakeBridgeColors.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            value,
            style: textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
