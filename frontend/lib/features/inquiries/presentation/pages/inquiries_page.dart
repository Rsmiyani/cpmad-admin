// =============================================================================
// FILE OVERVIEW: inquiries_page.dart
// =============================================================================
// Plain-English Summary:
//   This file builds the entire "Inquiries" screen inside the BakeBridge admin
//   panel. It displays two kinds of customer messages in one inbox:
//     1. Custom Cake Quote Requests (with reference photo lightbox previews,
//        cake details, Google Maps pin link, price quote form, and decline button).
//     2. WhatsApp Support Messages / Tickets (with customer message, linked
//        order shortcut, internal note box, "Resume Bot" checkbox, "Mark
//        Resolved" button, and direct "Open in WhatsApp" button).
//
// How it fits into BakeBridge:
//   It reads live data and filters from Riverpod providers (`inquiries_provider.dart`),
//   renders a responsive dashboard (clickable KPI cards, tabs, search bar,
//   status dropdown, desktop table vs mobile cards), and opens a bottom sheet
//   (`_InquiryDetailSheet`) whenever the admin clicks any row or card.
// =============================================================================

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

// -----------------------------------------------------------------------------
// WIDGET: InquiriesPage
// WHAT: Main page widget for reviewing and responding to customer inquiries.
// WHY:  `ConsumerStatefulWidget` gives us BOTH:
//         1. Riverpod access (`ref`) to watch/read providers.
//         2. Local lifecycle hooks (`initState`/`dispose`) to manage the search
//            box controller and run a silent refresh when opening the page.
// INPUTS/STATE: No constructor inputs; reads state from Riverpod providers.
// HOW:  Creates `_InquiriesPageState` to hold the search TextEditingController
//       and build the full screen layout.
// -----------------------------------------------------------------------------
class InquiriesPage extends ConsumerStatefulWidget {
  const InquiriesPage({super.key});

  @override
  ConsumerState<InquiriesPage> createState() => _InquiriesPageState();
}

// -----------------------------------------------------------------------------
// STATE CLASS: _InquiriesPageState
// WHAT: Holds local UI helpers (search controller, bottom sheet launcher, URL
//       opener) and renders the Inquiries screen.
// WHY:  Keeps interactive logic close to the page while business/API state stays
//       in `InquiriesController`.
// INPUTS/STATE: `_searchCtrl` — tracks the text inside the search bar.
// HOW:
//   - On load (`initState`): copies any remembered search text into the box and
//     quietly refreshes inquiries in the background.
//   - On close (`dispose`): frees the search controller to prevent memory leaks.
//   - On tap (`_openInquirySheet`): slides up the detail sheet for that item.
// -----------------------------------------------------------------------------
class _InquiriesPageState extends ConsumerState<InquiriesPage> {
  // Controller that reads/writes/clears the text inside the search TextField.
  final _searchCtrl = TextEditingController();

  // Runs ONCE when this page is first created.
  @override
  void initState() {
    super.initState();
    // Restore the previous search text if the admin had filtered earlier.
    _searchCtrl.text = ref.read(inquiriesFilterProvider).searchQuery;
    // Schedule a silent background refresh right after the first frame starts.
    Future.microtask(() {
      // Safety check: only call Riverpod if the page is still on screen.
      if (mounted) {
        ref.read(inquiriesControllerProvider.notifier).refreshSilently();
      }
    });
  }

  // Runs when the admin leaves this page permanently.
  @override
  void dispose() {
    // Always dispose TextEditingControllers to avoid wasting memory.
    _searchCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // METHOD: _openExternalUrl
  // WHAT: Opens a web link (like Google Maps pin or WhatsApp `wa.me` chat)
  //       outside the app in the browser or WhatsApp app.
  // WHY:  Gives admins one-click navigation to the customer's location or chat.
  // INPUTS/STATE: `context` (for showing a notice if launch fails), `url`.
  // HOW:
  //   1. Safely parse the string into a `Uri` (returns null if invalid).
  //   2. `await launchUrl(..., externalApplication)` asks the OS to open it.
  //   3. If launching failed and the widget is still visible, show a notice.
  // ---------------------------------------------------------------------------
  Future<void> _openExternalUrl(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    // Check `context.mounted` after `await` before showing UI feedback.
    if (!ok && context.mounted) {
      showAdminNotice(context, 'Could not open link: $url');
    }
  }

  // ---------------------------------------------------------------------------
  // METHOD: _openInquirySheet
  // WHAT: Opens the slide-up bottom sheet (`_InquiryDetailSheet`) showing full
  //       details, photos, quotation form, or support ticket actions.
  // WHY:  Keeps the main table compact and uncluttered while giving admins a
  //       focused space to quote, decline, or resolve one inquiry at a time.
  // INPUTS/STATE: `context` (page context) and `inquiry` (the clicked record).
  // HOW:  Passes callback functions into `_InquiryDetailSheet` so the sheet
  //       stays reusable and all Riverpod + navigation + snackbar logic stays
  //       together right here.
  // ---------------------------------------------------------------------------
  void _openInquirySheet(BuildContext context, InquiryRecord inquiry) {
    showModalBottomSheet<void>(
      context: context,
      // Lets the sheet grow tall (up to 90% height) and move up for the keyboard.
      isScrollControlled: true,
      backgroundColor: BakeBridgeColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => _InquiryDetailSheet(
        inquiry: inquiry,
        // Forward external URL button taps (Maps / WhatsApp) to `_openExternalUrl`.
        onOpenUrl: (url) => _openExternalUrl(context, url),
        // Close the bottom sheet first, then navigate to the linked order page.
        onOpenOrder: (orderNumber) {
          Navigator.of(sheetCtx).pop();
          context.go('/orders/$orderNumber');
        },
        // Callback triggered when the admin clicks "Send Quotation".
        onSendQuote: (price, summary) async {
          try {
            // Send the price quote to the backend API and update Riverpod state.
            await ref.read(inquiriesControllerProvider.notifier).sendQuotation(
                  inquiry.requestCode,
                  price: price,
                  summary: summary,
                );
            // Make sure the bottom sheet is still open before trying to close it.
            if (!sheetCtx.mounted) return;
            Navigator.of(sheetCtx).pop();
            // Confirm success with a toast/notice on the main page.
            if (!context.mounted) return;
            showAdminNotice(
              context,
              'Quotation ${formatInr(price)} sent for ${inquiry.requestCode}.',
            );
          } catch (err) {
            // If the API fails, show the error message (sheet stays open to retry).
            if (!context.mounted) return;
            showAdminError(context, err.toString());
          }
        },
        // Callback triggered when the admin clicks "Decline / Cannot Fulfill".
        onDecline: (reason) async {
          try {
            // Call the decline API and update the row status to Declined.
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
        // Callback triggered when the admin clicks "Mark Resolved" on a ticket.
        onResolve: (resumeBot, note) async {
          try {
            // Resolve the ticket on the backend (and optionally resume the bot).
            await ref.read(inquiriesControllerProvider.notifier).markResolved(
                  inquiry.requestCode,
                  resumeBot: resumeBot,
                  internalNote: note,
                );
            if (!sheetCtx.mounted) return;
            Navigator.of(sheetCtx).pop();
            if (!context.mounted) return;
            // Show different confirmation text depending on the "Resume bot" toggle.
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
        // Callback triggered when saving a note on an already-resolved ticket.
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

  // ---------------------------------------------------------------------------
  // METHOD: build
  // WHAT: Draws the full Inquiries screen inside the shared admin shell.
  // WHY:  Re-runs automatically whenever Riverpod data or filters change.
  // INPUTS/STATE: Watches all inquiries, filtered inquiries, and current filter.
  // HOW:
  //   - Handles 3 `AsyncValue` states via `.when()`: loading spinner, error
  //     message with Retry button, and the loaded data view.
  //   - Loaded data renders 3 sections:
  //       1. Clickable KPI summary tiles (also act as quick filter shortcuts).
  //       2. Category tabs + search box + status dropdown + Clear Filters.
  //       3. Responsive list: desktop table (>= 860px) or mobile cards (< 860px).
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    // Watch the full raw list (used for KPI totals and refresh button lock).
    final allAsync = ref.watch(inquiriesControllerProvider);
    // Watch the filtered list (already narrowed by tab, status, and search).
    final filteredAsync = ref.watch(filteredInquiriesProvider);
    // Watch active filter choices so tabs/dropdowns highlight the selection.
    final filter = ref.watch(inquiriesFilterProvider);
    final textTheme = Theme.of(context).textTheme;

    // Small helper to replace the current filter state in Riverpod.
    void setFilter(InquiriesFilterState next) {
      ref.read(inquiriesFilterProvider.notifier).state = next;
    }

    // Resets both the visual search TextField AND all Riverpod filters.
    void clearAll() {
      _searchCtrl.clear();
      setFilter(const InquiriesFilterState());
    }

    return AdminPortalShell(
      activeSection: AdminNavSection.inquiries,
      pageTitle: 'Inquiries',
      pageSubtitle: 'Custom cake quote requests & WhatsApp support tickets',
      headerActions: [
        // Top-right manual Refresh button (disabled while a load is running).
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
      // Switch cleanly between loading spinner, error screen, and real content.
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
                // Lets the admin manually try loading inquiries again after a failure.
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
          // Compute live KPI tile counts from the FULL (unfiltered) inquiry list.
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
              // Caps content width on very wide monitors so lines stay readable.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Summary KPI Strip
                    // Wrap automatically moves tiles onto a second row on smaller screens.
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        // Clicking "Open Inquiries" resets to All tabs with no status filter.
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
                        // Quick-filter tile: jumps to Custom Cakes -> New / Pending.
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
                        // Quick-filter tile: jumps to Custom Cakes -> Quote Sent.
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
                        // Quick-filter tile: jumps to Support Messages -> Open.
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
                          // Build one clickable ChoiceChip per InquiryTabFilter value.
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
                          // LayoutBuilder checks available width to make the filter bar responsive.
                          LayoutBuilder(
                            builder: (context, c) {
                              // Side-by-side on wide screens (>= 700px); stacked on narrow screens.
                              final wide = c.maxWidth >= 700;
                              // Live search bar: updates Riverpod filter on every keystroke.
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
                                  // Show an "X" clear button only when search text is not empty.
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
                              // Dropdown to filter by any InquiryStatus (or null = All Statuses).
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
                                  // Generate one dropdown option per enum value automatically.
                                  ...InquiryStatus.values.map(
                                    (s) => DropdownMenuItem<InquiryStatus?>(
                                      value: s,
                                      child: Text(s.label),
                                    ),
                                  ),
                                ],
                                // Selecting "All Statuses" passes null -> use clearStatus: true.
                                onChanged: (val) => setFilter(
                                  val == null
                                      ? filter.copyWith(clearStatus: true)
                                      : filter.copyWith(statusFilter: val),
                                ),
                              );

                              // Desktop/tablet: 70% search bar, 30% status dropdown in a Row.
                              if (wide) {
                                return Row(
                                  children: [
                                    Expanded(flex: 7, child: search),
                                    const SizedBox(width: 12),
                                    Expanded(flex: 3, child: statusDrop),
                                  ],
                                );
                              }
                              // Mobile/narrow: stack search bar above status dropdown.
                              return Column(
                                children: [
                                  search,
                                  const SizedBox(height: 12),
                                  statusDrop,
                                ],
                              );
                            },
                          ),
                          // Only show the "Clear Filters" button when at least one filter is active.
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
                            // Header bar showing how many inquiries match the current filters.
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
                            // Empty-state message when filters exclude every inquiry.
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
                              // Responsive switch: cards on narrow screens (< 860px), table on wide screens.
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

                                  // Desktop layout: column header row + clickable data rows.
                                  return Column(
                                    children: [
                                      // Table column headers (flex ratios add up to 100%).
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
                                      // Render one clickable table row per matching inquiry.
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
                                                        // Show a small indicator when the customer shared a delivery Maps pin.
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
                                                      // Optional line showing when the customer needs their cake.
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
                                                    // Show a primary "Send Quote" button for pending custom cake requests,
                                                    // and a subtle "Review" button for everything else.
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

// -----------------------------------------------------------------------------
// WIDGET: _InquiryKpiTile
// WHAT: A clickable statistic card at the top of the Inquiries page showing a
//       big count, label, and colored icon.
// WHY:  Gives admins an instant at-a-glance summary AND doubles as a quick
//       filter button when tapped.
// INPUTS/STATE: label, count, icon, accent/softBg colors, selected highlight, onTap.
// HOW:  Draws a rounded card inside `InkWell` (for tap ripple); switches border
//       color/thickness when `selected` is true.
// -----------------------------------------------------------------------------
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
    // Material + InkWell give native ripple feedback when the admin taps a tile.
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
            // Highlight the active filter tile with a thicker accent border.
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

// -----------------------------------------------------------------------------
// WIDGET: _InquiryTypeBadge
// WHAT: Small rounded pill badge displaying "Custom Cake" or "Support".
// WHY:  Helps admins visually distinguish quote requests from support messages
//       at a glance in both the table and detail sheet.
// INPUTS/STATE: `type` (InquiryType enum).
// HOW:  Picks secondary color for Custom Cake and primary color for Support.
// -----------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// WIDGET: _InquiryStatusBadge
// WHAT: Color-coded pill badge showing the inquiry's current workflow status
//       (e.g. "New / Pending", "Quote Sent", "Open", "Resolved").
// WHY:  Colors communicate urgency instantly (red for Open/Declined, green for
//       Accepted/Resolved, warm highlight for Pending).
// INPUTS/STATE: `status` (InquiryStatus enum).
// HOW:  Uses Dart's `switch` expression to pick a `(background, foreground)`
//       color pair for every single InquiryStatus value.
// -----------------------------------------------------------------------------
class _InquiryStatusBadge extends StatelessWidget {
  const _InquiryStatusBadge({required this.status});

  final InquiryStatus status;

  @override
  Widget build(BuildContext context) {
    // Map each status to its soft background color and bold text color.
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

// -----------------------------------------------------------------------------
// WIDGET: _MobileInquiryCard
// WHAT: Card-style layout for one inquiry on narrow/mobile screens (< 860px).
// WHY:  Wide 6-column tables overflow or look cramped on phones, so we stack
//       each inquiry neatly into a touch-friendly card with a full-width button.
// INPUTS/STATE: `inquiry` record and `onTap` callback to open the detail sheet.
// HOW:  Shows request code + time on row 1, customer info, summary, type/status
//       badges, and either "Send Quote" or "Review".
// -----------------------------------------------------------------------------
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
    // Determines whether the full-width CTA says "Send Quote" or "Review".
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

// -----------------------------------------------------------------------------
// WIDGET: _InquiryDetailSheet
// WHAT: Slide-up modal bottom sheet for inspecting and acting on one inquiry.
// WHY:  It is a `StatefulWidget` because it manages its own form inputs
//       (price, summary, internal note), the "Resume bot" checkbox, and a
//       loading/double-click lock (`_isSubmitting`).
// INPUTS/STATE:
//   - `inquiry`:     The selected InquiryRecord.
//   - `onOpenUrl`:   Opens Google Maps or WhatsApp link externally.
//   - `onOpenOrder`: Jumps to the linked order detail page.
//   - `onSendQuote`: Async callback to submit a custom cake quote.
//   - `onDecline`:   Async callback to decline a custom cake request.
//   - `onResolve`:   Async callback to mark a support ticket resolved.
//   - `onSaveNote`:  Saves an admin note locally for resolved tickets.
// HOW:  Renders a shared header (code, badges, close button), then calls either
//       `_buildCustomCakeBody` or `_buildSupportBody` based on `inquiry.isCustomCake`.
// -----------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// STATE CLASS: _InquiryDetailSheetState
// WHAT: Holds form validation key, text controllers, checkbox state, and the
//       double-click submission lock inside the detail bottom sheet.
// WHY:  Prevents duplicate API calls if an admin taps a button twice quickly,
//       and pre-fills fields cleanly from the selected inquiry.
// INPUTS/STATE:
//   - `_quoteFormKey`: Validates the price quote form before submitting.
//   - `_priceCtrl`, `_summaryCtrl`, `_noteCtrl`: Text box controllers.
//   - `_resumeBot`:    Checkbox value for resuming the automated WhatsApp bot.
//   - `_isSubmitting`: Double-click lock & spinner flag while an API call runs.
// HOW:  Initializes controllers in `initState`, cleans them up in `dispose`,
//       and wraps async buttons with `_runAction(...)`.
// -----------------------------------------------------------------------------
class _InquiryDetailSheetState extends State<_InquiryDetailSheet> {
  // Key connected to the Form widget so we can trigger `.validate()`.
  final _quoteFormKey = GlobalKey<FormState>();
  // Pre-filled controllers created in `initState()`.
  late final TextEditingController _priceCtrl;
  late final TextEditingController _summaryCtrl;
  late final TextEditingController _noteCtrl;
  // Default checked: hand conversation back to the WhatsApp bot on resolve.
  bool _resumeBot = true;
  // Double-click lock: true while sending quote, declining, or resolving.
  bool _isSubmitting = false;

  // ---------------------------------------------------------------------------
  // METHOD: _runAction
  // WHAT: Runs any async button action safely with a double-click lock & spinner.
  // WHY:  Without this lock, double-tapping "Send Quotation" or "Mark Resolved"
  //       could send duplicate WhatsApp messages or API requests.
  // INPUTS/STATE: `action` — async callback to run; toggles `_isSubmitting`.
  // HOW:
  //   1. If an action is already running (`_isSubmitting == true`), exit early.
  //   2. Set `_isSubmitting = true` to disable buttons and show a spinner.
  //   3. `await action()` inside `try ... finally`.
  //   4. `finally` ALWAYS unlocks `_isSubmitting = false` even if an error is
  //      thrown (as long as the sheet is still `mounted`).
  // ---------------------------------------------------------------------------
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

  // Runs once when the bottom sheet opens to pre-fill text boxes.
  @override
  void initState() {
    super.initState();
    // Pre-fill existing quoted price (rounded to whole rupees), or blank if none.
    _priceCtrl = TextEditingController(
      text: widget.inquiry.quotedPrice == null
          ? ''
          : widget.inquiry.quotedPrice!.round().toString(),
    );
    // Pre-fill quote summary; for new custom cakes auto-build from weight + flavour.
    _summaryCtrl = TextEditingController(
      text: widget.inquiry.quoteSummary.isNotEmpty
          ? widget.inquiry.quoteSummary
          : (widget.inquiry.isCustomCake
              ? '${widget.inquiry.weight ?? ''} ${widget.inquiry.flavour ?? 'Custom Cake'}'
                  .trim()
              : ''),
    );
    // Pre-fill any existing internal admin note.
    _noteCtrl = TextEditingController(text: widget.inquiry.internalNote);
  }

  // Clean up all 3 text controllers when the bottom sheet closes.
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
        // Limits sheet height to 90% of screen and max width to 680px on desktop.
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.9,
          maxWidth: 680,
        ),
        child: Padding(
          // Extra bottom padding (`viewInsets.bottom`) lifts form fields above the keyboard.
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
              // Small decorative drag handle bar at the top of the bottom sheet.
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
              // Sheet header: request code, type/status badges, customer info, close X.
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
                  // Close button dismisses the bottom sheet without saving/sending.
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
              // Scrollable body switches between Custom Cake UI and Support Ticket UI.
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

  // ---------------------------------------------------------------------------
  // METHOD: _buildCustomCakeBody
  // WHAT: Renders the body content for a Custom Cake Quote Request.
  // WHY:  Custom cakes need reference photo previews, cake specs, optional
  //       Maps location pin, and the price quotation / decline form.
  // INPUTS/STATE: `inquiry` record and `textTheme`.
  // HOW:
  //   1. Shows photo thumbnails (network URLs + local test assets) that open
  //      the full-screen swipeable lightbox (`showImagePreviewDialog`) on tap.
  //   2. Displays cake specs (weight, flavour, eggless, delivery/pickup, slot).
  //   3. If status is `quotePending` or `awaitingApproval`, shows the validated
  //      quotation form with "Send Quotation" and "Decline" buttons.
  //   4. Otherwise (already accepted/declined), shows the saved quoted price.
  // ---------------------------------------------------------------------------
  Widget _buildCustomCakeBody(InquiryRecord inquiry, TextTheme textTheme) {
    // Allow sending or updating a quote only while request is still pending/awaiting reply.
    final canQuote = inquiry.status == InquiryStatus.quotePending ||
        inquiry.status == InquiryStatus.awaitingApproval;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Only show the Reference Photos section if the customer uploaded at least 1 photo.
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
          // Render clickable thumbnails for BOTH live URLs and bundled test assets.
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              // Online photos sent via WhatsApp.
              ...List.generate(
                inquiry.imageUrls.length,
                (i) => ClickableCakeThumbnail(
                  key: Key('inquiry_photo_url_$i'),
                  imageUrl: inquiry.imageUrls[i],
                  // Opens the full-screen photo lightbox starting at tapped photo `i`.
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
              // Local bundled sample photos (used in tests/previews).
              ...List.generate(
                inquiry.imageAssets.length,
                (i) => ClickableCakeThumbnail(
                  key: Key('inquiry_photo_asset_$i'),
                  imageAsset: inquiry.imageAssets[i],
                  // Offset index by imageUrls.length so the lightbox opens the right asset.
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
          // Display any optional italic captions describing the reference photos.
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
        // Box summarizing all cake specifications requested by the customer.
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
              // Pill badges showing weight, flavour, eggless preference, and fulfillment mode.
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
              // Button to open the customer's shared delivery location pin in Google Maps.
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
        // Show the editable quotation form only when quoting is still allowed.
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
          // Form widget enables validation when "Send Quotation" is pressed.
          Form(
            key: _quoteFormKey,
            child: Column(
              children: [
                // Price input field (numeric keyboard, allows decimals).
                TextFormField(
                  key: const Key('inquiry_quote_price_field'),
                  controller: _priceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Quoted Price (₹)',
                    hintText: 'e.g., 2400',
                  ),
                  // Validation rule: must be a valid positive number > 0.
                  validator: (val) {
                    final parsed = double.tryParse((val ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a valid price greater than 0.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                // Optional cake description sent along with the WhatsApp quote.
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
          // Action buttons: Send Quotation (primary) and Decline (outlined red).
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              ElevatedButton.icon(
                key: const Key('send_quotation_button'),
                // Disable button while submitting to prevent duplicate quotes.
                onPressed: _isSubmitting
                    ? null
                    : () {
                        // Stop immediately if price validation fails.
                        if (!_quoteFormKey.currentState!.validate()) return;
                        _runAction(
                          () => widget.onSendQuote(
                            double.parse(_priceCtrl.text.trim()),
                            _summaryCtrl.text,
                          ),
                        );
                      },
                // Swap the send icon for a small spinner while the API request runs.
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
                // Also locked during `_isSubmitting` so both buttons can't fire together.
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
        // Read-only summary if the quote was already accepted or declined.
        ] else if (inquiry.quotedPrice != null) ...[
          Text(
            'Quoted Price: ${formatInr(inquiry.quotedPrice!)}',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // METHOD: _buildSupportBody
  // WHAT: Renders the body content for a WhatsApp Support Message / Ticket.
  // WHY:  Support tickets need the full customer message, a shortcut to any
  //       linked order, an internal admin note box, a checkbox to resume the
  //       automated bot, and buttons to resolve or reply on WhatsApp.
  // INPUTS/STATE: `inquiry` record and `textTheme`.
  // HOW:  Shows "Mark Resolved" only while ticket status is `open`; after it's
  //       resolved, shows "Save Note" so admins can still update notes locally.
  // ---------------------------------------------------------------------------
  Widget _buildSupportBody(InquiryRecord inquiry, TextTheme textTheme) {
    final isOpen = inquiry.status == InquiryStatus.open;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Card showing the exact message/issue sent by the customer.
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
              // Shortcut button to jump straight to the order mentioned in the ticket.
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
        // Multi-line text box for internal admin notes (private, not sent to customer).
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
        // Checkbox deciding if resolving this ticket turns the automated bot back on.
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
        // Action buttons row: Mark Resolved (if open), Open in WhatsApp, Save Note (if closed/resolved).
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (isOpen)
              ElevatedButton.icon(
                key: const Key('mark_support_resolved_button'),
                // Locked with `_isSubmitting` to stop double-taps while API runs.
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
            // Opens a direct `https://wa.me/...` chat with the customer's number.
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
            // Shown once the ticket is already resolved so admins can update their note.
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

// -----------------------------------------------------------------------------
// WIDGET: _SpecPill
// WHAT: Small bordered label chip displaying a "Key: Value" cake detail
//       (e.g. "Weight: 1.5 KG", "Flavour: Red Velvet", "Preference: Eggless").
// WHY:  Makes custom cake specifications easy to scan quickly before quoting.
// INPUTS/STATE: `label` (field name) and `value` (field value).
// HOW:  Draws a rounded card-colored container with bold single-line text.
// -----------------------------------------------------------------------------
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
