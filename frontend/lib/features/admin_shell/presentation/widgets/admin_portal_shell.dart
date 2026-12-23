// FILE OVERVIEW:
// Shared layout wrapper (frame) for every logged-in admin page (Dashboard, Orders, Customers, Inquiries).
// Provides the collapsible left sidebar on desktop/tablet, the slide-out drawer on mobile,
// the top bar with title/actions/Logout button, live notification badges polled every 45 seconds,
// and snackbar helpers (`showAdminNotice`, `showAdminError`).
// Connects to: `auth_provider.dart` (admin info & sign out), `orders_provider.dart`, `inquiries_provider.dart`,
// and GoRouter (`context.go(...)`).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';
import 'package:bakebridge_admin/features/inquiries/presentation/providers/inquiries_provider.dart';
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';

// Enum listing the 4 main sidebar sections so each page can highlight its active tab.
enum AdminNavSection { dashboard, orders, customers, inquiries }

// WHAT: Simple Riverpod provider storing whether the desktop sidebar is collapsed (narrow icons) or expanded.
// WHY: Keeping it in a provider remembers the collapsed state when navigating between pages.
// INPUTS/STATE: Boolean (`false` = expanded 260px, `true` = collapsed 76px).
// HOW: Toggled via `ref.read(sidebarCollapsedProvider.notifier).state = !isCollapsed`.
final sidebarCollapsedProvider = StateProvider<bool>((ref) => false);

// WHAT: Shows a dark floating popup message (snackbar) at the bottom of the screen for success/info notices.
// WHY: Reusable helper so every page shows consistent toast feedback.
// INPUTS/STATE: `context` (current widget tree location), `message` (text to show).
// HOW: Clears any existing snackbar first so messages don't stack up, then shows the new floating SnackBar.
void showAdminNotice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      backgroundColor: BakeBridgeColors.text,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      ),
    ),
  );
}

// WHAT: Shows a red floating error popup message (snackbar) at the bottom of the screen.
// WHY: Clearly highlights failures like network errors or invalid form actions.
// INPUTS/STATE: `context` and error `message`.
// HOW: Replaces any active snackbar with a red `BakeBridgeColors.error` floating SnackBar.
void showAdminError(BuildContext context, String message) {
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      backgroundColor: BakeBridgeColors.error,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      ),
    ),
  );
}

// WHAT: Reusable page frame widget wrapping Dashboard, Orders, Customers, and Inquiries.
// WHY: Prevents repeating the sidebar, top bar, mobile drawer, and badge polling code on every screen.
// INPUTS/STATE: `activeSection` (which tab is highlighted), `pageTitle`, `pageSubtitle`, `body` (page content),
//               plus optional mobile title, leading back button, and header action buttons.
// HOW: Extends `ConsumerStatefulWidget` because it needs both Riverpod (`ref`) AND lifecycle hooks (`initState`/`dispose`)
//      for a periodic background timer.
class AdminPortalShell extends ConsumerStatefulWidget {
  const AdminPortalShell({
    super.key,
    required this.activeSection,
    required this.pageTitle,
    required this.pageSubtitle,
    required this.body,
    this.mobileTitle,
    this.headerLeading,
    this.headerActions = const [],
  });

  final AdminNavSection activeSection;
  final String pageTitle;
  final String pageSubtitle;
  final String? mobileTitle;
  final Widget? headerLeading;
  final List<Widget> headerActions;
  final Widget body;

  @override
  ConsumerState<AdminPortalShell> createState() => _AdminPortalShellState();
}

// State class holding the 45-second background polling timer for unread orders/inquiries badges.
class _AdminPortalShellState extends ConsumerState<AdminPortalShell> {
  // Repeating timer that refreshes sidebar badge counts silently in the background.
  Timer? _badgePollTimer;

  // Runs once when the shell first appears on screen.
  @override
  void initState() {
    super.initState();
    // Every 45 seconds, ask orders and inquiries providers to silently fetch updated counts.
    _badgePollTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      // `mounted` safety check: stop if this widget is no longer on screen.
      if (!mounted) return;
      // `ref.read` triggers a one-time method call inside a timer callback (never use `watch` in callbacks).
      ref.read(ordersControllerProvider.notifier).refreshSilently();
      ref.read(inquiriesControllerProvider.notifier).refreshSilently();
    });
  }

  // Runs when the shell is removed from the screen (e.g., logging out).
  @override
  void dispose() {
    // Cancel the timer so it doesn't keep firing and leaking memory after logout.
    _badgePollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeSection = widget.activeSection;
    final pageTitle = widget.pageTitle;
    final pageSubtitle = widget.pageSubtitle;
    final mobileTitle = widget.mobileTitle;
    final headerLeading = widget.headerLeading;
    final headerActions = widget.headerActions;
    final body = widget.body;

    // `ref.watch` subscribes to state changes so the UI automatically redraws when any of these update.
    final authState = ref.watch(authControllerProvider);
    final uncheckedOrdersCount = ref.watch(uncheckedOrdersCountProvider);
    final openInquiriesCount = ref.watch(openInquiriesCountProvider);
    final isCollapsed = ref.watch(sidebarCollapsedProvider);
    final admin = authState.adminUser;

    // Action callbacks use `ref.read` because button taps trigger actions instead of watching state.
    void handleSignOut() => ref.read(authControllerProvider.notifier).signOut();
    void handleToggleSidebar() =>
        ref.read(sidebarCollapsedProvider.notifier).state = !isCollapsed;

    // `LayoutBuilder` measures the available screen width so we can adapt between desktop and mobile layouts.
    return LayoutBuilder(
      builder: (context, constraints) {
        // Breakpoint: 960px and wider gets the fixed side-by-side desktop layout; smaller gets a mobile drawer.
        final isDesktopOrTablet = constraints.maxWidth >= 960;

        // Desktop / Tablet layout: persistent sidebar on the left, top bar + page body on the right.
        if (isDesktopOrTablet) {
          return Scaffold(
            backgroundColor: BakeBridgeColors.background,
            body: Row(
              children: [
                _AdminSidebar(
                  activeSection: activeSection,
                  admin: admin,
                  isBusy: authState.isBusy,
                  uncheckedOrdersCount: uncheckedOrdersCount,
                  openInquiriesCount: openInquiriesCount,
                  isCollapsed: isCollapsed,
                  onToggleCollapse: handleToggleSidebar,
                  onSignOut: handleSignOut,
                  closeDrawerOnTap: false,
                ),
                Expanded(
                  child: Column(
                    children: [
                      _DesktopTopBar(
                        leading: headerLeading,
                        title: pageTitle,
                        subtitle: pageSubtitle,
                        actions: headerActions,
                        isBusy: authState.isBusy,
                        onSignOut: handleSignOut,
                      ),
                      Expanded(child: body),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        // Mobile layout: AppBar with hamburger menu button + slide-out Drawer containing the same sidebar.
        return Scaffold(
          backgroundColor: BakeBridgeColors.background,
          appBar: AppBar(
            backgroundColor: BakeBridgeColors.card,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleSpacing: 0,
            title: Row(
              children: [
                const BakeBridgeLogo(height: 36),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    mobileTitle ?? pageTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: BakeBridgeColors.text,
                    ),
                  ),
                ),
              ],
            ),
            // Quick logout icon button in the mobile top bar (disabled while an auth request is busy).
            actions: [
              IconButton(
                key: const Key('mobile_logout_button'),
                tooltip: 'Sign Out',
                onPressed: authState.isBusy ? null : handleSignOut,
                icon: const Icon(
                  Icons.logout_rounded,
                  color: BakeBridgeColors.text,
                ),
              ),
            ],
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(1),
              child: Divider(height: 1),
            ),
          ),
          drawer: Drawer(
            backgroundColor: BakeBridgeColors.card,
            child: _AdminSidebar(
              activeSection: activeSection,
              admin: admin,
              isBusy: authState.isBusy,
              uncheckedOrdersCount: uncheckedOrdersCount,
              openInquiriesCount: openInquiriesCount,
              isCollapsed: false,
              onSignOut: handleSignOut,
              closeDrawerOnTap: true,
            ),
          ),
          body: body,
        );
      },
    );
  }
}

// WHAT: Horizontal header bar displayed above the page body on desktop/tablet screens.
// WHY: Shows the current page's title, subtitle, optional page-specific buttons, and a quick Logout button.
// INPUTS/STATE: `title`, `subtitle`, optional `leading` widget, `actions`, `isBusy`, and `onSignOut`.
// HOW: Uses a fixed-height 76px white `Container` with a bottom border and a `Row` of text and buttons.
class _DesktopTopBar extends StatelessWidget {
  const _DesktopTopBar({
    required this.title,
    required this.subtitle,
    required this.isBusy,
    required this.onSignOut,
    this.leading,
    this.actions = const [],
  });

  final Widget? leading;
  final String title;
  final String subtitle;
  final List<Widget> actions;
  final bool isBusy;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      decoration: const BoxDecoration(
        color: BakeBridgeColors.card,
        border: Border(
          bottom: BorderSide(color: BakeBridgeColors.border),
        ),
      ),
      child: Row(
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          ...actions.map(
            (w) => Padding(
              padding: const EdgeInsets.only(right: 10),
              child: w,
            ),
          ),
          // Logout button placed on the right end of the desktop top bar.
          OutlinedButton.icon(
            key: const Key('topbar_logout_button'),
            onPressed: isBusy ? null : onSignOut,
            icon: const Icon(Icons.logout_rounded, size: 17),
            label: const Text('Logout'),
          ),
        ],
      ),
    );
  }
}

// WHAT: Vertical navigation panel showing the BakeBridge logo, page links with live badges,
//       admin profile card, collapse button, and Sign Out button.
// WHY: Reused inside BOTH the desktop fixed sidebar and the mobile slide-out Drawer.
// INPUTS/STATE: `activeSection`, `admin`, `isBusy`, badge counts, `isCollapsed`, callbacks, and `closeDrawerOnTap`.
// HOW: Animates width between 260px (expanded) and 76px (collapsed) with `AnimatedContainer`.
class _AdminSidebar extends StatelessWidget {
  const _AdminSidebar({
    required this.activeSection,
    required this.admin,
    required this.isBusy,
    required this.uncheckedOrdersCount,
    required this.openInquiriesCount,
    required this.isCollapsed,
    required this.onSignOut,
    required this.closeDrawerOnTap,
    this.onToggleCollapse,
  });

  final AdminNavSection activeSection;
  final AdminUser? admin;
  final bool isBusy;
  final int uncheckedOrdersCount;
  final int openInquiriesCount;
  final bool isCollapsed;
  final VoidCallback onSignOut;
  final VoidCallback? onToggleCollapse;
  final bool closeDrawerOnTap;

  // WHAT: Handles tapping a sidebar navigation link.
  // WHY: On mobile we must close the slide-out drawer first; we also avoid reloading the same page unnecessarily.
  // INPUTS/STATE: `context`, target `section`, and URL `route`.
  // HOW: Pops the drawer if open, ignores repeat taps (except `/orders` so detail views return to the list),
  //      then navigates via `context.go(route)`.
  void _navigate(BuildContext context, AdminNavSection section, String route) {
    if (closeDrawerOnTap) {
      Navigator.of(context).pop();
    }
    if (activeSection == section && route != '/orders') {
      return;
    }
    context.go(route);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    // Smoothly animates the sidebar width when collapsing or expanding (180 milliseconds).
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: isCollapsed ? 76 : 260,
      decoration: const BoxDecoration(
        color: BakeBridgeColors.card,
        border: Border(
          right: BorderSide(color: BakeBridgeColors.border),
        ),
      ),
      // Inner `LayoutBuilder` prevents text overflow errors during the brief animation between 260px and 76px.
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 180;
          return SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (compact)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 18, 12, 14),
                    child: Column(
                      children: [
                        const BakeBridgeLogo(height: 36),
                        if (onToggleCollapse != null) ...[
                          const SizedBox(height: 10),
                          Tooltip(
                            message: 'Expand sidebar',
                            child: IconButton(
                              key: const Key('sidebar_toggle_button'),
                              onPressed: onToggleCollapse,
                              icon: const Icon(Icons.chevron_right_rounded),
                              color: BakeBridgeColors.textMuted,
                              style: IconButton.styleFrom(
                                backgroundColor: BakeBridgeColors.background,
                                side: const BorderSide(
                                  color: BakeBridgeColors.border,
                                ),
                                minimumSize: const Size(36, 36),
                                padding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 14, 18),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const BakeBridgeLogo(height: 50),
                              const SizedBox(height: 10),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: BakeBridgeColors.primarySoft,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  'ADMIN PORTAL',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.labelSmall?.copyWith(
                                    color: BakeBridgeColors.primaryHover,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.8,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (onToggleCollapse != null)
                          Tooltip(
                            message: 'Collapse sidebar',
                            child: IconButton(
                              key: const Key('sidebar_toggle_button'),
                              onPressed: onToggleCollapse,
                              icon: const Icon(Icons.chevron_left_rounded),
                              color: BakeBridgeColors.textMuted,
                              style: IconButton.styleFrom(
                                backgroundColor: BakeBridgeColors.background,
                                side: const BorderSide(
                                  color: BakeBridgeColors.border,
                                ),
                                minimumSize: const Size(34, 34),
                                padding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                const Divider(height: 1),
                const SizedBox(height: 16),
                // Scrollable middle area containing the 4 navigation links.
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
                    children: [
                      _SidebarNavItem(
                        key: const Key('nav_dashboard'),
                        icon: Icons.dashboard_rounded,
                        label: 'Dashboard',
                        isActive: activeSection == AdminNavSection.dashboard,
                        isCollapsed: compact,
                        onTap: () => _navigate(
                          context,
                          AdminNavSection.dashboard,
                          '/dashboard',
                        ),
                      ),
                      const SizedBox(height: 6),
                      _SidebarNavItem(
                        key: const Key('nav_orders'),
                        icon: Icons.receipt_long_rounded,
                        label: 'Orders',
                        isActive: activeSection == AdminNavSection.orders,
                        isCollapsed: compact,
                        badge: uncheckedOrdersCount > 0
                            ? '$uncheckedOrdersCount'
                            : null,
                        onTap: () => _navigate(
                          context,
                          AdminNavSection.orders,
                          '/orders',
                        ),
                      ),
                      const SizedBox(height: 6),
                      _SidebarNavItem(
                        key: const Key('nav_customers'),
                        icon: Icons.people_rounded,
                        label: 'Customers',
                        isActive: activeSection == AdminNavSection.customers,
                        isCollapsed: compact,
                        onTap: () => _navigate(
                          context,
                          AdminNavSection.customers,
                          '/customers',
                        ),
                      ),
                      const SizedBox(height: 6),
                      _SidebarNavItem(
                        key: const Key('nav_inquiries'),
                        icon: Icons.mark_chat_unread_outlined,
                        label: 'Inquiries',
                        isActive: activeSection == AdminNavSection.inquiries,
                        isCollapsed: compact,
                        badge: openInquiriesCount > 0 ? '$openInquiriesCount' : null,
                        onTap: () => _navigate(
                          context,
                          AdminNavSection.inquiries,
                          '/inquiries',
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // Bottom footer showing the signed-in admin's initials/name/email and Sign Out button.
                Padding(
                  padding: EdgeInsets.all(compact ? 12 : 16),
                  child: compact
                      ? Column(
                          children: [
                            if (admin != null) ...[
                              Tooltip(
                                message: '${admin!.fullName}\n${admin!.email}',
                                child: CircleAvatar(
                                  radius: 18,
                                  backgroundColor: BakeBridgeColors.primary,
                                  child: Text(
                                    admin!.initials,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                            ],
                            Tooltip(
                              message: 'Sign Out',
                              child: IconButton(
                                key: const Key('sidebar_logout_button'),
                                onPressed: isBusy ? null : onSignOut,
                                icon: const Icon(Icons.logout_rounded, size: 19),
                                color: BakeBridgeColors.text,
                                style: IconButton.styleFrom(
                                  side: const BorderSide(
                                    color: BakeBridgeColors.border,
                                  ),
                                  minimumSize: const Size(42, 42),
                                ),
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (admin != null) ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: BakeBridgeColors.background,
                                  borderRadius: BorderRadius.circular(
                                    BakeBridgeTheme.radius,
                                  ),
                                  border: Border.all(
                                    color: BakeBridgeColors.border,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 18,
                                      backgroundColor: BakeBridgeColors.primary,
                                      child: Text(
                                        admin!.initials,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w800,
                                          fontSize: 13,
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
                                            admin!.fullName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: textTheme.labelLarge?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          Text(
                                            admin!.email,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: textTheme.bodySmall?.copyWith(
                                              color: BakeBridgeColors.textMuted,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                                              // Sign Out button at the bottom of the expanded sidebar.
                            OutlinedButton.icon(
                              key: const Key('sidebar_logout_button'),
                              onPressed: isBusy ? null : onSignOut,
                              icon: const Icon(Icons.logout_rounded, size: 18),
                              label: const Text('Sign Out'),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// WHAT: A single clickable row/icon button inside the sidebar (e.g., Dashboard, Orders, Customers, Inquiries).
// WHY: Encapsulates active orange highlight styling, hover/ripple feedback, tooltip, and pink notification badge.
// INPUTS/STATE: `icon`, `label`, `onTap`, `isActive`, `isCollapsed`, and optional `badge` number text.
// HOW: Renders a compact icon-only tile with a floating dot badge when collapsed, or a full icon + label + pill row when expanded.
class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.isCollapsed = false,
    this.badge,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;
  final bool isCollapsed;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    if (isCollapsed) {
      return Tooltip(
        message: badge != null ? '$label ($badge)' : label,
        child: Material(
          color: isActive ? BakeBridgeColors.primarySoft : Colors.transparent,
          borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
          child: InkWell(
            borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
            onTap: onTap,
            child: SizedBox(
              height: 46,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(
                    icon,
                    size: 21,
                    color: isActive
                        ? BakeBridgeColors.primaryHover
                        : BakeBridgeColors.textMuted,
                  ),
                  if (badge != null)
                    Positioned(
                      top: 6,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: BakeBridgeColors.secondaryAccent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          badge!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: isActive ? BakeBridgeColors.primarySoft : Colors.transparent,
      borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: isActive
                    ? BakeBridgeColors.primaryHover
                    : BakeBridgeColors.textMuted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
                    color: isActive
                        ? BakeBridgeColors.text
                        : BakeBridgeColors.textMuted,
                  ),
                ),
              ),
              if (badge != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: BakeBridgeColors.secondarySoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badge!,
                    style: textTheme.labelSmall?.copyWith(
                      color: BakeBridgeColors.secondaryAccent,
                      fontWeight: FontWeight.w800,
                      fontSize: 10.5,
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
