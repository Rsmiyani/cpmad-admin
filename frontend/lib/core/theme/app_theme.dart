import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class BakeBridgeColors {
  const BakeBridgeColors._();

  static const Color primary = Color(0xFFFF8A00);
  static const Color primaryHover = Color(0xFFE67C00);
  static const Color primarySoft = Color(0xFFFFF0DB);

  static const Color text = Color(0xFF542D17);
  static const Color textMuted = Color(0xFF7D5A44);
  static const Color textSubtle = Color(0xFF9C7E6B);

  static const Color background = Color(0xFFFFF8EF);
  static const Color secondaryAccent = Color(0xFFF57591);
  static const Color secondarySoft = Color(0xFFFFEDF1);
  static const Color card = Color(0xFFFFFFFF);

  static const Color border = Color(0xFFECDCCB);
  static const Color divider = Color(0xFFF2E6D8);

  static const Color error = Color(0xFFC93B4B);
  static const Color errorSoft = Color(0xFFFDECEF);
  static const Color success = Color(0xFF2E7D4F);
  static const Color successSoft = Color(0xFFE9F5EE);
}

class BakeBridgeTheme {
  const BakeBridgeTheme._();

  static const double radius = 16.0;

  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: BakeBridgeColors.text.withValues(alpha: 0.045),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ];

  static ThemeData light({bool allowRuntimeFontFetching = true}) {
    GoogleFonts.config.allowRuntimeFetching = allowRuntimeFontFetching;

    final baseTextTheme = GoogleFonts.nunitoSansTextTheme().apply(
      bodyColor: BakeBridgeColors.text,
      displayColor: BakeBridgeColors.text,
    );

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

    final roundedShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: BakeBridgeColors.background,
      textTheme: baseTextTheme,
      cardTheme: CardThemeData(
        color: BakeBridgeColors.card,
        elevation: 0,
        shape: roundedShape.copyWith(
          side: const BorderSide(color: BakeBridgeColors.border, width: 1),
        ),
        margin: EdgeInsets.zero,
      ),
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
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: BakeBridgeColors.primary,
          foregroundColor: Colors.white,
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
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: BakeBridgeColors.primary,
          shape: roundedShape,
          textStyle: baseTextTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: BakeBridgeColors.divider,
        thickness: 1,
      ),
    );
  }
}
