import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/image_preview_dialog.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/inquiries/data/models/inquiry_record.dart';
import 'package:bakebridge_admin/features/inquiries/presentation/providers/inquiries_provider.dart';
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_status_badges.dart';

class InquiriesPage extends ConsumerStatefulWidget {
  const InquiriesPage({super.key});

  @override
  ConsumerState<InquiriesPage> createState() => _InquiriesPageState();
}

class _InquiriesPageState extends ConsumerState<InquiriesPage> {
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = ref.read(inquiriesFilterProvider).searchQuery;
    Future.microtask(() {
      if (mounted) {
        ref.read(inquiriesControllerProvider.notifier).refreshSilently();
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openExternalUrl(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      showAdminNotice(context, 'Could not open link: $url');
    }
  }

  void _openInquirySheet(BuildContext context, InquiryRecord inquiry) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: BakeBridgeColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => _InquiryDetailSheet(
        inquiry: inquiry,
        onOpenUrl: (url) => _openExternalUrl(context, url),
        onOpenOrder: (orderNumber) {
          Navigator.of(sheetCtx).pop();
          context.go('/orders/$orderNumber');
        },
        onSendQuote: (price, summary) async {
          try {
            await ref.read(inquiriesControllerProvider.notifier).sendQuotation(
                  inquiry.requestCode,
                  price: price,
                  summary: summary,
                );
            if (!sheetCtx.mounted) return;
            Navigator.of(sheetCtx).pop();
            if (!context.mounted) return;
            showAdminNotice(
              context,
              'Quotation ${formatInr(price)} sent for ${inquiry.requestCode}.',
            );
          } catch (err) {
            if (!context.mounted) return;
            showAdminError(context, err.toString());
          }
        },
        onDecline: (reason) async {
          try {
            await ref.read(inquiriesControllerProvider.notifier).declineInquiry(
                  inquiry.requestCode,
                  reason: reason,
                );
            if (!sheetCtx.mounted) return;
            Navigator.of(sheetCtx).pop();
            if (!context.mounted) return;
            showAdminNotice(
              context,
              '${inquiry.requestCode} marked Declined.',
            );
          } catch (err) {
            if (!context.mounted) return;
            showAdminError(context, err.toString());
          }
        },
        onResolve: (resumeBot, note) async {
          try {
            await ref.read(inquiriesControllerProvider.notifier).markResolved(
                  inquiry.requestCode,
                  resumeBot: resumeBot,
                  internalNote: note,
                );
            if (!sheetCtx.mounted) return;
            Navigator.of(sheetCtx).pop();
            if (!context.mounted) return;
            showAdminNotice(
              context,
              resumeBot
                  ? '${inquiry.requestCode} resolved & bot resumed.'
                  : '${inquiry.requestCode} marked resolved.',
            );
          } catch (err) {
            if (!context.mounted) return;
            showAdminError(context, err.toString());
          }
        },
        onSaveNote: (note) {
          ref.read(inquiriesControllerProvider.notifier).saveInternalNote(
                inquiry.requestCode,
                note,
              );
          showAdminNotice(context, 'Internal note saved.');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allAsync = ref.watch(inquiriesControllerProvider);
    final filteredAsync = ref.watch(filteredInquiriesProvider);
    final filter = ref.watch(inquiriesFilterProvider);
    final textTheme = Theme.of(context).textTheme;

    void setFilter(InquiriesFilterState next) {
      ref.read(inquiriesFilterProvider.notifier).state = next;
    }

    void clearAll() {
      _searchCtrl.clear();
      setFilter(const InquiriesFilterState());
    }

    return AdminPortalShell(
      activeSection: AdminNavSection.inquiries,
      pageTitle: 'Inquiries',
      pageSubtitle: 'Custom cake quote requests & WhatsApp support tickets',
      headerBadgeText: 'Live Data',
      headerActions: [
        IconButton(
          key: const Key('inquiries_refresh_button'),
          tooltip: 'Refresh inquiries',
          onPressed: allAsync.isLoading
              ? null
              : () => ref
                  .read(inquiriesControllerProvider.notifier)
                  .loadInquiries(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      body: allAsync.when(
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
                      .read(inquiriesControllerProvider.notifier)
                      .loadInquiries(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (allItems) {
          final openTotal =
              allItems.where((i) => i.status.isOpenNeedingAttention).length;
          final quotesPending = allItems
              .where((i) => i.status == InquiryStatus.quotePending)
              .length;
          final awaitingReply = allItems
              .where((i) => i.status == InquiryStatus.awaitingApproval)
              .length;
          final openSupport =
              allItems.where((i) => i.status == InquiryStatus.open).length;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Summary KPI Strip
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _InquiryKpiTile(
                          label: 'Open Inquiries',
                          count: openTotal,
                          icon: Icons.mark_chat_unread_outlined,
                          accent: BakeBridgeColors.primaryHover,
                          softBg: BakeBridgeColors.primarySoft,
                          selected: filter.tab == InquiryTabFilter.all &&
                              filter.statusFilter == null,
                          onTap: () => setFilter(
                            filter.copyWith(
                              tab: InquiryTabFilter.all,
                              clearStatus: true,
                            ),
                          ),
                        ),
                        _InquiryKpiTile(
                          label: 'Custom Quotes Pending',
                          count: quotesPending,
                          icon: Icons.cake_outlined,
                          accent: BakeBridgeColors.secondaryAccent,
                          softBg: BakeBridgeColors.secondarySoft,
                          selected:
                              filter.statusFilter == InquiryStatus.quotePending,
                          onTap: () => setFilter(
                            filter.copyWith(
                              tab: InquiryTabFilter.customCakes,
                              statusFilter: InquiryStatus.quotePending,
                            ),
                          ),
                        ),
                        _InquiryKpiTile(
                          label: 'Awaiting Customer Reply',
                          count: awaitingReply,
                          icon: Icons.hourglass_bottom_rounded,
                          accent: BakeBridgeColors.text,
                          softBg: BakeBridgeColors.background,
                          selected: filter.statusFilter ==
                              InquiryStatus.awaitingApproval,
                          onTap: () => setFilter(
                            filter.copyWith(
                              tab: InquiryTabFilter.customCakes,
                              statusFilter: InquiryStatus.awaitingApproval,
                            ),
                          ),
                        ),
                        _InquiryKpiTile(
                          label: 'Open Support Tickets',
                          count: openSupport,
                          icon: Icons.support_agent_rounded,
                          accent: BakeBridgeColors.error,
                          softBg: BakeBridgeColors.errorSoft,
                          selected: filter.statusFilter == InquiryStatus.open,
                          onTap: () => setFilter(
                            filter.copyWith(
                              tab: InquiryTabFilter.support,
                              statusFilter: InquiryStatus.open,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // 2. Tabs + Search & Status Filter
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: BakeBridgeColors.card,
                        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                        border: Border.all(color: BakeBridgeColors.border),
                        boxShadow: BakeBridgeTheme.softShadow,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: InquiryTabFilter.values.map((tab) {
                              final isSelected = filter.tab == tab;
                              return ChoiceChip(
                                key: Key('inquiries_tab_${tab.name}'),
                                label: Text(tab.label),
                                selected: isSelected,
                                onSelected: (_) => setFilter(
                                  filter.copyWith(tab: tab),
                                ),
                                selectedColor: BakeBridgeColors.primarySoft,
                                backgroundColor: BakeBridgeColors.background,
                                labelStyle: textTheme.labelLarge?.copyWith(
                                  color: isSelected
                                      ? BakeBridgeColors.primaryHover
                                      : BakeBridgeColors.textMuted,
                                  fontWeight: FontWeight.w800,
                                ),
                                side: BorderSide(
                                  color: isSelected
                                      ? BakeBridgeColors.primary
                                      : BakeBridgeColors.border,
                                ),
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 16),
                          LayoutBuilder(
                            builder: (context, c) {
                              final wide = c.maxWidth >= 700;
                              final search = TextField(
                                key: const Key('inquiries_search_field'),
                                controller: _searchCtrl,
                                onChanged: (val) =>
                                    setFilter(filter.copyWith(searchQuery: val)),
                                decoration: InputDecoration(
                                  hintText:
                                      'Search by Request ID, customer name, or phone...',
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    color: BakeBridgeColors.textMuted,
                                  ),
                                  suffixIcon: _searchCtrl.text.isEmpty
                                      ? null
                                      : IconButton(
                                          tooltip: 'Clear search',
                                          icon: const Icon(
                                            Icons.close_rounded,
                                            size: 18,
                                          ),
                                          onPressed: () {
                                            _searchCtrl.clear();
                                            setFilter(
                                              filter.copyWith(searchQuery: ''),
                                            );
                                          },
                                        ),
                                ),
                              );
                              final statusDrop =
                                  DropdownButtonFormField<InquiryStatus?>(
                                key: const Key('inquiries_status_filter'),
                                initialValue: filter.statusFilter,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Status',
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 14,
                                  ),
                                ),
                                items: [
                                  const DropdownMenuItem<InquiryStatus?>(
                                    value: null,
                                    child: Text('All Statuses'),
                                  ),
                                  ...InquiryStatus.values.map(
                                    (s) => DropdownMenuItem<InquiryStatus?>(
                                      value: s,
                                      child: Text(s.label),
                                    ),
                                  ),
                                ],
                                onChanged: (val) => setFilter(
                                  val == null
                                      ? filter.copyWith(clearStatus: true)
                                      : filter.copyWith(statusFilter: val),
                                ),
                              );

                              if (wide) {
                                return Row(
                                  children: [
                                    Expanded(flex: 7, child: search),
                                    const SizedBox(width: 12),
                                    Expanded(flex: 3, child: statusDrop),
                                  ],
                                );
                              }
                              return Column(
                                children: [
                                  search,
                                  const SizedBox(height: 12),
                                  statusDrop,
                                ],
                              );
                            },
                          ),
                          if (filter.hasActiveFilters) ...[
                            const SizedBox(height: 10),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                key: const Key('clear_inquiries_filters'),
                                onPressed: clearAll,
                                icon: const Icon(
                                  Icons.filter_alt_off_outlined,
                                  size: 16,
                                ),
                                label: const Text('Clear Filters'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // 3. Inquiries List Table / Mobile Cards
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
                      data: (items) => Container(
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
                                  'Showing ${items.length} of ${allItems.length} inquiries',
                                  style: textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  'Click any inquiry to review, quote, or reply on WhatsApp',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            if (items.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 40),
                                child: Column(
                                  children: [
                                    const Icon(
                                      Icons.inbox_outlined,
                                      size: 40,
                                      color: BakeBridgeColors.textSubtle,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'No inquiries match your filters',
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    TextButton(
                                      onPressed: clearAll,
                                      child: const Text('Reset Filters'),
                                    ),
                                  ],
                                ),
                              )
                            else
                              LayoutBuilder(
                                builder: (context, tableConstraints) {
                                  if (tableConstraints.maxWidth < 860) {
                                    return Column(
                                      children: items
                                          .map(
                                            (item) => Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 12,
                                              ),
                                              child: _MobileInquiryCard(
                                                inquiry: item,
                                                onTap: () => _openInquirySheet(
                                                  context,
                                                  item,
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
                                              flex: 19,
                                              child: Text(
                                                'Request / Type',
                                                style: textTheme.labelMedium
                                                    ?.copyWith(
                                                  color: BakeBridgeColors
                                                      .textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 18,
                                              child: Text(
                                                'Customer',
                                                style: textTheme.labelMedium
                                                    ?.copyWith(
                                                  color: BakeBridgeColors
                                                      .textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 25,
                                              child: Text(
                                                'Summary',
                                                style: textTheme.labelMedium
                                                    ?.copyWith(
                                                  color: BakeBridgeColors
                                                      .textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 13,
                                              child: Text(
                                                'Received',
                                                style: textTheme.labelMedium
                                                    ?.copyWith(
                                                  color: BakeBridgeColors
                                                      .textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 12,
                                              child: Text(
                                                'Status',
                                                style: textTheme.labelMedium
                                                    ?.copyWith(
                                                  color: BakeBridgeColors
                                                      .textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              flex: 13,
                                              child: Text(
                                                'Action',
                                                textAlign: TextAlign.right,
                                                style: textTheme.labelMedium
                                                    ?.copyWith(
                                                  color: BakeBridgeColors
                                                      .textMuted,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      ...items.map(
                                        (item) => InkWell(
                                          key: Key(
                                            'inquiry_row_${item.requestCode}',
                                          ),
                                          onTap: () =>
                                              _openInquirySheet(context, item),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 14,
                                            ),
                                            decoration: const BoxDecoration(
                                              border: Border(
                                                bottom: BorderSide(
                                                  color:
                                                      BakeBridgeColors.divider,
                                                ),
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  flex: 19,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        item.requestCode,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: textTheme
                                                            .labelLarge
                                                            ?.copyWith(
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          color: BakeBridgeColors
                                                              .primaryHover,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 3),
                                                      _InquiryTypeBadge(
                                                        type: item.type,
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 18,
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 8,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          item.customerName,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: textTheme
                                                              .bodySmall
                                                              ?.copyWith(
                                                            fontWeight:
                                                                FontWeight.w700,
                                                          ),
                                                        ),
                                                        Text(
                                                          item.customerPhone,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: textTheme
                                                              .labelSmall
                                                              ?.copyWith(
                                                            color:
                                                                BakeBridgeColors
                                                                    .textMuted,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 25,
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 8,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          item.summary,
                                                          maxLines: 2,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: textTheme
                                                              .bodySmall
                                                              ?.copyWith(
                                                            fontWeight:
                                                                FontWeight.w600,
                                                          ),
                                                        ),
                                                        if (item.deliveryMapsUrl !=
                                                            null)
                                                          Row(
                                                            mainAxisSize:
                                                                MainAxisSize
                                                                    .min,
                                                            children: [
                                                              const Icon(
                                                                Icons
                                                                    .location_on_outlined,
                                                                size: 13,
                                                                color: BakeBridgeColors
                                                                    .secondaryAccent,
                                                              ),
                                                              const SizedBox(
                                                                width: 2,
                                                              ),
                                                              Text(
                                                                'Pin shared',
                                                                style: textTheme
                                                                    .labelSmall
                                                                    ?.copyWith(
                                                                  color: BakeBridgeColors
                                                                      .secondaryAccent,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w700,
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 13,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        item.receivedAgo,
                                                        style: textTheme
                                                            .bodySmall
                                                            ?.copyWith(
                                                          fontWeight:
                                                              FontWeight.w700,
                                                        ),
                                                      ),
                                                      if (item.scheduledDate !=
                                                          null)
                                                        Text(
                                                          'Need: ${item.scheduledDate}',
                                                          style: textTheme
                                                              .labelSmall
                                                              ?.copyWith(
                                                            color:
                                                                BakeBridgeColors
                                                                    .textMuted,
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 12,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child: _InquiryStatusBadge(
                                                      status: item.status,
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 13,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerRight,
                                                    child: item.status ==
                                                            InquiryStatus
                                                                .quotePending
                                                        ? ElevatedButton(
                                                            key: Key(
                                                              'action_open_${item.requestCode}',
                                                            ),
                                                            onPressed: () =>
                                                                _openInquirySheet(
                                                              context,
                                                              item,
                                                            ),
                                                            style: ElevatedButton
                                                                .styleFrom(
                                                              minimumSize:
                                                                  const Size(
                                                                0,
                                                                32,
                                                              ),
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                horizontal: 10,
                                                              ),
                                                              textStyle:
                                                                  const TextStyle(
                                                                fontSize: 11.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                              ),
                                                            ),
                                                            child: const Text(
                                                              'Send Quote',
                                                            ),
                                                          )
                                                        : OutlinedButton(
                                                            key: Key(
                                                              'action_open_${item.requestCode}',
                                                            ),
                                                            onPressed: () =>
                                                                _openInquirySheet(
                                                              context,
                                                              item,
                                                            ),
                                                            style: OutlinedButton
                                                                .styleFrom(
                                                              minimumSize:
                                                                  const Size(
                                                                0,
                                                                32,
                                                              ),
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                horizontal: 12,
                                                              ),
                                                              textStyle:
                                                                  const TextStyle(
                                                                fontSize: 11.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                              ),
                                                            ),
                                                            child: const Text(
                                                              'Review',
                                                            ),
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

class _InquiryKpiTile extends StatelessWidget {
  const _InquiryKpiTile({
    required this.label,
    required this.count,
    required this.icon,
    required this.accent,
    required this.softBg,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final IconData icon;
  final Color accent;
  final Color softBg;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: BakeBridgeColors.card,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        child: Container(
          constraints: const BoxConstraints(minWidth: 205),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
            border: Border.all(
              color: selected ? accent : BakeBridgeColors.border,
              width: selected ? 1.8 : 1,
            ),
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
                      '$count',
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
        ),
      ),
    );
  }
}

class _InquiryTypeBadge extends StatelessWidget {
  const _InquiryTypeBadge({required this.type});

  final InquiryType type;

  @override
  Widget build(BuildContext context) {
    final isCustom = type == InquiryType.customCake;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: isCustom
            ? BakeBridgeColors.secondarySoft
            : BakeBridgeColors.primarySoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        type.label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: isCustom
                  ? BakeBridgeColors.secondaryAccent
                  : BakeBridgeColors.primaryHover,
              fontWeight: FontWeight.w800,
              fontSize: 10,
            ),
      ),
    );
  }
}

class _InquiryStatusBadge extends StatelessWidget {
  const _InquiryStatusBadge({required this.status});

  final InquiryStatus status;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (status) {
      InquiryStatus.quotePending => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
        ),
      InquiryStatus.awaitingApproval => (
          BakeBridgeColors.background,
          BakeBridgeColors.text,
        ),
      InquiryStatus.accepted => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      InquiryStatus.declined => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
      InquiryStatus.open => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
        ),
      InquiryStatus.resolved => (
          BakeBridgeColors.successSoft,
          BakeBridgeColors.success,
        ),
      InquiryStatus.closed => (
          BakeBridgeColors.background,
          BakeBridgeColors.textMuted,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        status.label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w800,
              fontSize: 10.5,
            ),
      ),
    );
  }
}

class _MobileInquiryCard extends StatelessWidget {
  const _MobileInquiryCard({
    required this.inquiry,
    required this.onTap,
  });

  final InquiryRecord inquiry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isQuotePending = inquiry.status == InquiryStatus.quotePending;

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
                Expanded(
                  child: Text(
                    inquiry.requestCode,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: BakeBridgeColors.primaryHover,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  inquiry.receivedAgo,
                  style: textTheme.labelSmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${inquiry.customerName} · ${inquiry.customerPhone}',
              style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              inquiry.summary,
              style: textTheme.bodySmall?.copyWith(
                color: BakeBridgeColors.textMuted,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _InquiryTypeBadge(type: inquiry.type),
                _InquiryStatusBadge(status: inquiry.status),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: isQuotePending
                  ? ElevatedButton(
                      onPressed: onTap,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 38),
                      ),
                      child: const Text('Send Quote'),
                    )
                  : OutlinedButton(
                      onPressed: onTap,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 38),
                      ),
                      child: const Text('Review'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InquiryDetailSheet extends StatefulWidget {
  const _InquiryDetailSheet({
    required this.inquiry,
    required this.onOpenUrl,
    required this.onOpenOrder,
    required this.onSendQuote,
    required this.onDecline,
    required this.onResolve,
    required this.onSaveNote,
  });

  final InquiryRecord inquiry;
  final ValueChanged<String> onOpenUrl;
  final ValueChanged<String> onOpenOrder;
  final Future<void> Function(double price, String summary) onSendQuote;
  final Future<void> Function(String reason) onDecline;
  final Future<void> Function(bool resumeBot, String note) onResolve;
  final ValueChanged<String> onSaveNote;

  @override
  State<_InquiryDetailSheet> createState() => _InquiryDetailSheetState();
}

class _InquiryDetailSheetState extends State<_InquiryDetailSheet> {
  final _quoteFormKey = GlobalKey<FormState>();
  late final TextEditingController _priceCtrl;
  late final TextEditingController _summaryCtrl;
  late final TextEditingController _noteCtrl;
  bool _resumeBot = true;
  bool _isSubmitting = false;

  Future<void> _runAction(Future<void> Function() action) async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _priceCtrl = TextEditingController(
      text: widget.inquiry.quotedPrice == null
          ? ''
          : widget.inquiry.quotedPrice!.round().toString(),
    );
    _summaryCtrl = TextEditingController(
      text: widget.inquiry.quoteSummary.isNotEmpty
          ? widget.inquiry.quoteSummary
          : (widget.inquiry.isCustomCake
              ? '${widget.inquiry.weight ?? ''} ${widget.inquiry.flavour ?? 'Custom Cake'}'
                  .trim()
              : ''),
    );
    _noteCtrl = TextEditingController(text: widget.inquiry.internalNote);
  }

  @override
  void dispose() {
    _priceCtrl.dispose();
    _summaryCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inquiry = widget.inquiry;
    final textTheme = Theme.of(context).textTheme;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.9,
          maxWidth: 680,
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            16,
            24,
            24 + MediaQuery.of(context).viewInsets.bottom,
          ),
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
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              inquiry.requestCode,
                              style: textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            _InquiryTypeBadge(type: inquiry.type),
                            _InquiryStatusBadge(status: inquiry.status),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${inquiry.customerName} · ${inquiry.customerPhone} · ${inquiry.createdAtLabel}',
                          style: textTheme.bodySmall?.copyWith(
                            color: BakeBridgeColors.textMuted,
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
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: inquiry.isCustomCake
                      ? _buildCustomCakeBody(inquiry, textTheme)
                      : _buildSupportBody(inquiry, textTheme),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCustomCakeBody(InquiryRecord inquiry, TextTheme textTheme) {
    final canQuote = inquiry.status == InquiryStatus.quotePending ||
        inquiry.status == InquiryStatus.awaitingApproval;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (inquiry.totalPhotoCount > 0) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  'Reference Photos (${inquiry.totalPhotoCount})',
                  style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                'Tap photo to enlarge',
                style: textTheme.labelSmall?.copyWith(
                  color: BakeBridgeColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ...List.generate(
                inquiry.imageUrls.length,
                (i) => ClickableCakeThumbnail(
                  key: Key('inquiry_photo_url_$i'),
                  imageUrl: inquiry.imageUrls[i],
                  onTap: () => showImagePreviewDialog(
                    context,
                    imageUrls: inquiry.imageUrls,
                    imageAssets: inquiry.imageAssets,
                    initialIndex: i,
                    title: 'Inquiry ${inquiry.requestCode}',
                    captions: inquiry.photoCaptions,
                  ),
                ),
              ),
              ...List.generate(
                inquiry.imageAssets.length,
                (i) => ClickableCakeThumbnail(
                  key: Key('inquiry_photo_asset_$i'),
                  imageAsset: inquiry.imageAssets[i],
                  onTap: () => showImagePreviewDialog(
                    context,
                    imageUrls: inquiry.imageUrls,
                    imageAssets: inquiry.imageAssets,
                    initialIndex: inquiry.imageUrls.length + i,
                    title: 'Inquiry ${inquiry.requestCode}',
                    captions: inquiry.photoCaptions,
                  ),
                ),
              ),
            ],
          ),
          if (inquiry.photoCaptions.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...inquiry.photoCaptions.map(
              (c) => Text(
                '“$c”',
                style: textTheme.bodySmall?.copyWith(
                  color: BakeBridgeColors.textMuted,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
        ],
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: BakeBridgeColors.background,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: BakeBridgeColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Cake Specifications',
                style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (inquiry.weight != null)
                    _SpecPill(label: 'Weight', value: inquiry.weight!),
                  if (inquiry.flavour != null)
                    _SpecPill(label: 'Flavour', value: inquiry.flavour!),
                  _SpecPill(
                    label: 'Preference',
                    value: inquiry.isEggless ? 'Eggless' : 'Regular',
                  ),
                  if (inquiry.fulfillmentType != null)
                    OrderFulfillmentChip(type: inquiry.fulfillmentType!),
                ],
              ),
              if (inquiry.notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  inquiry.notes,
                  style: textTheme.bodySmall?.copyWith(
                    color: BakeBridgeColors.text,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              if (inquiry.scheduledDate != null)
                Text(
                  'Requested Slot: ${inquiry.scheduledDate}${inquiry.scheduledSlot == null ? '' : ' · ${inquiry.scheduledSlot}'}',
                  style: textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (inquiry.deliveryMapsUrl != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => widget.onOpenUrl(inquiry.deliveryMapsUrl!),
                  icon: const Icon(Icons.location_on_outlined, size: 17),
                  label: Text(
                    inquiry.deliveryPlaceLabel ?? 'Open in Google Maps',
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (canQuote) ...[
          Text(
            'Send Price Quotation',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          Text(
            'Sends a quotation to the customer on WhatsApp with Accept / Reject buttons.',
            style: textTheme.bodySmall?.copyWith(
              color: BakeBridgeColors.textMuted,
            ),
          ),
          const SizedBox(height: 12),
          Form(
            key: _quoteFormKey,
            child: Column(
              children: [
                TextFormField(
                  key: const Key('inquiry_quote_price_field'),
                  controller: _priceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Quoted Price (₹)',
                    hintText: 'e.g., 2400',
                  ),
                  validator: (val) {
                    final parsed = double.tryParse((val ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a valid price greater than 0.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _summaryCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Cake Summary / Note (optional)',
                    hintText: 'e.g., 1.5 KG Eggless Red Velvet Custom',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              ElevatedButton.icon(
                key: const Key('send_quotation_button'),
                onPressed: _isSubmitting
                    ? null
                    : () {
                        if (!_quoteFormKey.currentState!.validate()) return;
                        _runAction(
                          () => widget.onSendQuote(
                            double.parse(_priceCtrl.text.trim()),
                            _summaryCtrl.text,
                          ),
                        );
                      },
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.send_rounded, size: 17),
                label: Text(_isSubmitting ? 'Sending...' : 'Send Quotation'),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('decline_inquiry_button'),
                onPressed: _isSubmitting
                    ? null
                    : () => _runAction(() => widget.onDecline(_noteCtrl.text)),
                icon: const Icon(Icons.cancel_outlined, size: 17),
                label: const Text('Decline / Cannot Fulfill'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: BakeBridgeColors.error,
                  side: BorderSide(
                    color: BakeBridgeColors.error.withValues(alpha: 0.45),
                  ),
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
              ),
            ],
          ),
        ] else if (inquiry.quotedPrice != null) ...[
          Text(
            'Quoted Price: ${formatInr(inquiry.quotedPrice!)}',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        ],
      ],
    );
  }

  Widget _buildSupportBody(InquiryRecord inquiry, TextTheme textTheme) {
    final isOpen = inquiry.status == InquiryStatus.open;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: BakeBridgeColors.background,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: BakeBridgeColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Customer Message',
                style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                inquiry.issueDescription,
                style: textTheme.bodyMedium?.copyWith(
                  color: BakeBridgeColors.text,
                ),
              ),
              if (inquiry.linkedOrderNumber != null) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => widget.onOpenOrder(inquiry.linkedOrderNumber!),
                  icon: const Icon(Icons.receipt_long_outlined, size: 17),
                  label: Text('Open Order ${inquiry.linkedOrderNumber}'),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const Key('support_internal_note_field'),
          controller: _noteCtrl,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Internal Admin Note',
            hintText: 'e.g., Called customer, confirmed 5 PM delivery',
          ),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          value: _resumeBot,
          onChanged: (v) => setState(() => _resumeBot = v ?? true),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          activeColor: BakeBridgeColors.primary,
          title: Text(
            'Resume automated WhatsApp bot when resolved (human_handoff = false)',
            style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (isOpen)
              ElevatedButton.icon(
                key: const Key('mark_support_resolved_button'),
                onPressed: _isSubmitting
                    ? null
                    : () => _runAction(
                          () => widget.onResolve(_resumeBot, _noteCtrl.text),
                        ),
                icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
                label: const Text('Mark Resolved'),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                ),
              ),
            OutlinedButton.icon(
              key: const Key('open_whatsapp_chat_button'),
              onPressed: () => widget.onOpenUrl(inquiry.whatsappDirectUrl),
              icon: const Icon(Icons.chat_outlined, size: 17),
              label: const Text('Open in WhatsApp'),
              style: OutlinedButton.styleFrom(
                foregroundColor: BakeBridgeColors.success,
                side: BorderSide(
                  color: BakeBridgeColors.success.withValues(alpha: 0.5),
                ),
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
            ),
            if (!isOpen)
              OutlinedButton.icon(
                onPressed: () => widget.onSaveNote(_noteCtrl.text),
                icon: const Icon(Icons.save_outlined, size: 17),
                label: const Text('Save Note'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _SpecPill extends StatelessWidget {
  const _SpecPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: BakeBridgeColors.border),
      ),
      child: Text(
        '$label: $value',
        style: textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w800,
          color: BakeBridgeColors.text,
        ),
      ),
    );
  }
}
