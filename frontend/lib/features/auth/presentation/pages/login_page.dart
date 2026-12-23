// FILE OVERVIEW:
// The main `/login` screen container. It does not contain form inputs itself;
// instead, it arranges the screen responsively using `LayoutBuilder`:
//   - Desktop/Tablet: split screen with cake image slider (`LoginSliderSection`) on the left
//     and the sign-in form card (`LoginFormSection`) on the right.
//   - Mobile: clean single-column layout showing only the sign-in form card.
// Connects to: `app_router.dart` (`/login`), `login_slider_section.dart`, and `login_form_section.dart`.

import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/login_form_section.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/login_slider_section.dart';

// WHAT: Responsive wrapper page for the BakeBridge Admin login screen.
// WHY: Adapts smoothly between wide laptop screens, tablets, and narrow phones.
// INPUTS/STATE: Stateless — layout depends only on available screen width from `LayoutBuilder`.
// HOW: Checks `constraints.maxWidth`: >=1024px (desktop 52/48 split), 720-1023px (tablet 45/55 split),
//      or <720px (mobile single scrollable card).
class LoginPage extends StatelessWidget {
  const LoginPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BakeBridgeColors.background,
      // `LayoutBuilder` gives us the exact pixel width available so we can pick the right layout.
      body: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final isDesktop = width >= 1024;
          final isTablet = width >= 720 && width < 1024;

          // Wide screens: show the decorative cake slider beside the login form.
          if (isDesktop || isTablet) {
            // `flex` controls width percentage (desktop: 52% slider / 48% form; tablet: 45% / 55%).
            final sliderFlex = isDesktop ? 52 : 45;
            final formFlex = 100 - sliderFlex;
            return Row(
              children: [
                // Left side: auto-playing cake showcase slider.
                Expanded(
                  flex: sliderFlex,
                  child: const Padding(
                    padding: EdgeInsets.all(20),
                    child: LoginSliderSection(),
                  ),
                ),
                // Right side: centered, scrollable login form card.
                Expanded(
                  flex: formFlex,
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 32,
                      ),
                      child: const LoginFormSection(),
                    ),
                  ),
                ),
              ],
            );
          }

          // Mobile layout: prioritize the login form cleanly
          return SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 28,
                ),
                child: const LoginFormSection(),
              ),
            ),
          );
        },
      ),
    );
  }
}
