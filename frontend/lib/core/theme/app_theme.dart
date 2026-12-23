// FILE OVERVIEW:
// Defines the entire visual design system (brand colors, shadows, rounded corners,
// font family, and default button/input/card styles) for BakeBridge Admin.
// Connects to: `main.dart` applies `BakeBridgeTheme.light()` globally, and almost
// every page/widget reads `BakeBridgeColors` directly for consistent styling.

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// WHAT: Palette of named brand color constants used across the whole app.
// WHY: Changing a color here updates it everywhere automatically instead of editing hex codes in 50 files.
// INPUTS/STATE: Only `static const Color` values (`0xFF...` means fully opaque hex color).
// HOW: Reference directly like `BakeBridgeColors.primary`.
class BakeBridgeColors {
  // Private constructor prevents creating an instance (`BakeBridgeColors()`).
  const BakeBridgeColors._();

  // Brand primary orange shades (main buttons, active states, highlights).
  static const Color primary = Color(0xFFFF8A00);
  static const Color primaryHover = Color(0xFFE67C00);
  static const Color primarySoft = Color(0xFFFFF0DB);

  // Warm brown text shades (easier on the eyes than harsh pure black).
  static const Color text = Color(0xFF542D17);
  static const Color textMuted = Color(0xFF7D5A44);
  static const Color textSubtle = Color(0xFF9C7E6B);

  // Page background (warm cream), pink secondary accent (badges), and white cards.
  static const Color background = Color(0xFFFFF8EF);
  static const Color secondaryAccent = Color(0xFFF57591);
  static const Color secondarySoft = Color(0xFFFFEDF1);
  static const Color card = Color(0xFFFFFFFF);

  // Soft tan borders and horizontal divider lines.
  static const Color border = Color(0xFFECDCCB);
  static const Color divider = Color(0xFFF2E6D8);

  // Semantic colors for error alerts (red/rose) and success messages (green).
  static const Color error = Color(0xFFC93B4B);
  static const Color errorSoft = Color(0xFFFDECEF);
  static const Color success = Color(0xFF2E7D4F);
  static const Color successSoft = Color(0xFFE9F5EE);
}

// WHAT: Builds the complete Material 3 `ThemeData` and shared styling tokens for the app.
// WHY: Gives every card, text box, button, and divider one unified rounded bakery aesthetic.
// INPUTS/STATE: Optional `allowRuntimeFontFetching` flag (can be set `false` in offline tests).
// HOW: Combines `BakeBridgeColors`, Google Font `Nunito Sans`, and component themes inside `light()`.
class BakeBridgeTheme {
  const BakeBridgeTheme._();

  // Standard corner roundness (16px) reused on cards, inputs, buttons, and snackbars.
  static const double radius = 16.0;

  // Soft, subtle drop shadow used under floating cards (like the login card).
  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: BakeBridgeColors.text.withValues(alpha: 0.045),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ];

  // WHAT: Creates and returns the light mode `ThemeData` used by `MaterialApp.router`.
  // WHY: Sets global defaults once so individual pages stay clean and concise.
  // INPUTS/STATE: `allowRuntimeFontFetching` controls whether Google Fonts downloads fonts over the internet.
  // HOW: Configures typography, Material 3 color scheme, cards, text inputs, buttons, and dividers.
  static ThemeData light({bool allowRuntimeFontFetching = true}) {
    // Allow or block downloading fonts at runtime (tests turn this off to avoid network calls).
    GoogleFonts.config.allowRuntimeFetching = allowRuntimeFontFetching;

    // Apply the Nunito Sans Google Font and default warm brown text color across all text styles.
    final baseTextTheme = GoogleFonts.nunitoSansTextTheme().apply(
      bodyColor: BakeBridgeColors.text,
      displayColor: BakeBridgeColors.text,
    );

    // Core Material color mapping connecting semantic roles (primary, surface, error) to our brand palette.
    const colorScheme = ColorScheme.light(
      primary: BakeBridgeColors.primary,
      onPrimary: Colors.white,
      secondary: BakeBridgeColors.secondaryAccent,
      onSecondary: Colors.white,
      surface: BakeBridgeColors.card,
      onSurface: BakeBridgeColors.text,
      error: BakeBridgeColors.error,
      onError: Colors.white,
      outline: BakeBridgeColors.border,
    );

    // Reusable 16px rounded rectangle border shared across cards and buttons.
    final roundedShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
    );

    return ThemeData(
      // Enables modern Material 3 styling rules.
      useMaterial3: true,
      colorScheme: colorScheme,
      // Warm cream background behind every Scaffold page.
      scaffoldBackgroundColor: BakeBridgeColors.background,
      textTheme: baseTextTheme,
      // Default Card appearance: white, flat (elevation 0), 1px tan border.
      cardTheme: CardThemeData(
        color: BakeBridgeColors.card,
        elevation: 0,
        shape: roundedShape.copyWith(
          side: const BorderSide(color: BakeBridgeColors.border, width: 1),
        ),
        margin: EdgeInsets.zero,
      ),
      // Default TextFormField/TextField appearance for normal, focused, and error states.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: BakeBridgeColors.card,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        hintStyle: baseTextTheme.bodyMedium?.copyWith(
          color: BakeBridgeColors.textSubtle,
        ),
        labelStyle: baseTextTheme.bodyMedium?.copyWith(
          color: BakeBridgeColors.textMuted,
          fontWeight: FontWeight.w600,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: const BorderSide(color: BakeBridgeColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: const BorderSide(color: BakeBridgeColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: const BorderSide(color: BakeBridgeColors.primary, width: 1.8),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: const BorderSide(color: BakeBridgeColors.error, width: 1.4),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: const BorderSide(color: BakeBridgeColors.error, width: 1.8),
        ),
      ),
      // Default primary solid orange button style (full width, 52px tall).
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: BakeBridgeColors.primary,
          foregroundColor: Colors.white,
          // Slightly faded orange when disabled (e.g. while loading/busy).
          disabledBackgroundColor: BakeBridgeColors.primary.withValues(alpha: 0.45),
          disabledForegroundColor: Colors.white,
          elevation: 0,
          minimumSize: const Size(double.infinity, 52),
          shape: roundedShape,
          textStyle: baseTextTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            fontSize: 15,
            letterSpacing: 0.2,
          ),
        ),
      ),
      // Default secondary bordered button style (used for Logout, filters, etc.).
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: BakeBridgeColors.text,
          side: const BorderSide(color: BakeBridgeColors.border),
          minimumSize: const Size(0, 48),
          shape: roundedShape,
          textStyle: baseTextTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      // Default borderless text link button style (orange text).
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: BakeBridgeColors.primary,
          shape: roundedShape,
          textStyle: baseTextTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      // Default thin horizontal line style.
      dividerTheme: const DividerThemeData(
        color: BakeBridgeColors.divider,
        thickness: 1,
      ),
    );
  }
}
