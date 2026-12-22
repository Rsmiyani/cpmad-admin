import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/data/models/admin_user.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';
import 'package:bakebridge_admin/features/inquiries/presentation/providers/inquiries_provider.dart';

enum AdminNavSection { dashboard, orders, customers, inquiries }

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

class AdminPortalShell extends ConsumerWidget {
  const AdminPortalShell({
    super.key,
    required this.activeSection,
    required this.pageTitle,
    required this.pageSubtitle,
    required this.body,
    this.mobileTitle,
    this.headerBadgeText = 'Live Data',
    this.headerActions = const [],
  });

  final AdminNavSection activeSection;
  final String pageTitle;
  final String pageSubtitle;
  final String? mobileTitle;
  final String? headerBadgeText;
  final List<Widget> headerActions;
  final Widget body;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authControllerProvider);
    final openInquiriesCount = ref.watch(openInquiriesCountProvider);
    final admin = authState.adminUser;

    void handleNotice(String message) => showAdminNotice(context, message);
    void handleSignOut() => ref.read(authControllerProvider.notifier).signOut();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktopOrTablet = constraints.maxWidth >= 960;

        if (isDesktopOrTablet) {
          return Scaffold(
            backgroundColor: BakeBridgeColors.background,
            body: Row(
              children: [
                _AdminSidebar(
                  activeSection: activeSection,
                  admin: admin,
                  isBusy: authState.isBusy,
                  openInquiriesCount: openInquiriesCount,
                  onSignOut: handleSignOut,
                  onModuleNotice: handleNotice,
                  closeDrawerOnTap: false,
                ),
                Expanded(
                  child: Column(
                    children: [
                      _DesktopTopBar(
                        title: pageTitle,
                        subtitle: pageSubtitle,
                        badgeText: headerBadgeText,
                        actions: headerActions,
                        admin: admin,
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
              openInquiriesCount: openInquiriesCount,
              onSignOut: handleSignOut,
              onModuleNotice: handleNotice,
              closeDrawerOnTap: true,
            ),
          ),
          body: body,
        );
      },
    );
  }
}

class _DesktopTopBar extends StatelessWidget {
  const _DesktopTopBar({
    required this.title,
    required this.subtitle,
    required this.admin,
    required this.isBusy,
    required this.onSignOut,
    this.badgeText,
    this.actions = const [],
  });

  final String title;
  final String subtitle;
  final String? badgeText;
  final List<Widget> actions;
  final AdminUser? admin;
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
          if (badgeText != null) ...[
            Builder(
              builder: (_) {
                final isLive = badgeText!.toLowerCase().contains('live');
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isLive
                        ? BakeBridgeColors.successSoft
                        : BakeBridgeColors.primarySoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isLive) ...[
                        const Icon(
                          Icons.circle,
                          size: 8,
                          color: BakeBridgeColors.success,
                        ),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        badgeText!,
                        style: textTheme.labelSmall?.copyWith(
                          color: isLive
                              ? BakeBridgeColors.success
                              : BakeBridgeColors.primaryHover,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(width: 10),
          ],
          if (admin != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: BakeBridgeColors.successSoft,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.verified_user_outlined,
                    size: 15,
                    color: BakeBridgeColors.success,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    admin!.displayRole,
                    style: textTheme.labelMedium?.copyWith(
                      color: BakeBridgeColors.success,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
          ],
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

class _AdminSidebar extends StatelessWidget {
  const _AdminSidebar({
    required this.activeSection,
    required this.admin,
    required this.isBusy,
    required this.openInquiriesCount,
    required this.onSignOut,
    required this.onModuleNotice,
    required this.closeDrawerOnTap,
  });

  final AdminNavSection activeSection;
  final AdminUser? admin;
  final bool isBusy;
  final int openInquiriesCount;
  final VoidCallback onSignOut;
  final ValueChanged<String> onModuleNotice;
  final bool closeDrawerOnTap;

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

    return Container(
      width: 260,
      decoration: const BoxDecoration(
        color: BakeBridgeColors.card,
        border: Border(
          right: BorderSide(color: BakeBridgeColors.border),
        ),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BakeBridgeLogo(height: 52),
                  const SizedBox(height: 12),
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
            const Divider(height: 1),
            const SizedBox(height: 16),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: [
                  _SidebarNavItem(
                    key: const Key('nav_dashboard'),
                    icon: Icons.dashboard_rounded,
                    label: 'Dashboard',
                    isActive: activeSection == AdminNavSection.dashboard,
                    onTap: () => _navigate(context, AdminNavSection.dashboard, '/dashboard'),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    key: const Key('nav_orders'),
                    icon: Icons.receipt_long_rounded,
                    label: 'Orders',
                    isActive: activeSection == AdminNavSection.orders,
                    onTap: () => _navigate(context, AdminNavSection.orders, '/orders'),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    key: const Key('nav_customers'),
                    icon: Icons.people_rounded,
                    label: 'Customers',
                    isActive: activeSection == AdminNavSection.customers,
                    onTap: () => _navigate(context, AdminNavSection.customers, '/customers'),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    key: const Key('nav_inquiries'),
                    icon: Icons.mark_chat_unread_outlined,
                    label: 'Inquiries',
                    isActive: activeSection == AdminNavSection.inquiries,
                    badge: openInquiriesCount > 0 ? '$openInquiriesCount' : null,
                    onTap: () => _navigate(context, AdminNavSection.inquiries, '/inquiries'),
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    icon: Icons.chat_outlined,
                    label: 'WhatsApp Logs',
                    badge: 'Soon',
                    onTap: () {
                      if (closeDrawerOnTap) Navigator.of(context).pop();
                      onModuleNotice(
                        'WhatsApp template logs & resend tools will connect next.',
                      );
                    },
                  ),
                  const SizedBox(height: 6),
                  _SidebarNavItem(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    badge: 'Soon',
                    onTap: () {
                      if (closeDrawerOnTap) Navigator.of(context).pop();
                      onModuleNotice(
                        'Settings & Audit Logs viewer will be added next.',
                      );
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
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
                        border: Border.all(color: BakeBridgeColors.border),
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
                              crossAxisAlignment: CrossAxisAlignment.start,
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
      ),
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.badge,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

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
