// FILE OVERVIEW:
// Reusable widget that displays the BakeBridge brand logo image consistently
// across the login card, 2FA screen, forgot/reset password pages, sidebar, and mobile app bar.
// Connects to: `assets/images/logo.webp` and nearly every page in the app.

import 'package:flutter/material.dart';

// WHAT: Renders the BakeBridge logo image at a requested height.
// WHY: Wrapping `Image.asset` in one reusable widget avoids repeating the asset path and accessibility label.
// INPUTS/STATE: Optional `height` (defaults to 72px); stateless.
// HOW: Uses `Semantics` for screen-reader accessibility and `BoxFit.contain` so the logo never stretches/crops.
class BakeBridgeLogo extends StatelessWidget {
  const BakeBridgeLogo({
    super.key,
    this.height = 72,
  });

  // Desired height in logical pixels; width scales automatically to keep aspect ratio.
  final double height;

  @override
  Widget build(BuildContext context) {
    // Provides a spoken description for screen readers / accessibility tools.
    return Semantics(
      label: 'BakeBridge logo',
      image: true,
      // Loads the bundled WebP logo file with crisp high-quality scaling.
      child: Image.asset(
        'assets/images/logo.webp',
        height: height,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
      ),
    );
  }
}
