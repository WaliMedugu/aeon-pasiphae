import 'package:flutter/material.dart';

/// "Orbit": Pasiphae is a moon of Jupiter. Deep-space canvas, frosted glass,
/// one violet accent for presence, amber for "paused / needs you", mint for
/// "ready", rose for "blocked / failed". Dark by design: the moon is the light.
abstract final class Orbit {
  // Canvas
  static const space = Color(0xFF06050C);
  static const spaceHigh = Color(0xFF0D0B19);
  static const nebula = Color(0xFF1B1440);

  // Glass
  static const glass = Color(0x0FFFFFFF); // 6%
  static const glassHigh = Color(0x1AFFFFFF); // 10%
  static const hairline = Color(0x1FFFFFFF); // 12%

  // Text
  static const ink = Color(0xFFF3F0FF);
  static const inkSoft = Color(0xFFB4AED1);
  static const inkFaint = Color(0xFF6F6A8F);

  // Signals
  static const violet = Color(0xFF9B8CFF);
  static const violetDeep = Color(0xFF5B45F0);
  static const mint = Color(0xFF5EF2C0);
  static const amber = Color(0xFFFFB547);
  static const rose = Color(0xFFFF6A88);
  static const moon = Color(0xFFF4EFFF);

  static const radius = 24.0;
  static const radiusSmall = 16.0;

  static const mono = 'monospace';

  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(
      seedColor: violetDeep,
      brightness: Brightness.dark,
    ).copyWith(
      surface: space,
      primary: violet,
      onPrimary: space,
      secondary: mint,
      tertiary: amber,
      error: rose,
      onSurface: ink,
      onSurfaceVariant: inkSoft,
      outline: hairline,
    );
    const display = TextStyle(color: ink, fontWeight: FontWeight.w600, letterSpacing: -0.8, height: 1.05);
    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: space,
      splashFactory: InkSparkle.splashFactory,
      textTheme: const TextTheme(
        displaySmall: TextStyle(fontSize: 40, color: ink, fontWeight: FontWeight.w600, letterSpacing: -1.2, height: 1.0),
        headlineMedium: TextStyle(fontSize: 30, color: ink, fontWeight: FontWeight.w600, letterSpacing: -0.8),
        headlineSmall: display,
        titleLarge: TextStyle(fontSize: 20, color: ink, fontWeight: FontWeight.w600, letterSpacing: -0.3),
        titleMedium: TextStyle(fontSize: 16, color: ink, fontWeight: FontWeight.w600),
        bodyLarge: TextStyle(fontSize: 16, color: inkSoft, height: 1.45),
        bodyMedium: TextStyle(fontSize: 14, color: inkSoft, height: 1.45),
        bodySmall: TextStyle(fontSize: 12, color: inkFaint, height: 1.4),
        labelSmall: TextStyle(fontSize: 11, color: inkFaint, letterSpacing: 1.6, fontWeight: FontWeight.w600),
      ),
      dividerTheme: const DividerThemeData(color: hairline, thickness: 1, space: 1),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: spaceHigh,
        contentTextStyle: const TextStyle(color: ink),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall), side: const BorderSide(color: hairline)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: glass,
        labelStyle: const TextStyle(color: inkSoft),
        hintStyle: const TextStyle(color: inkFaint),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(radiusSmall), borderSide: const BorderSide(color: hairline)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(radiusSmall), borderSide: const BorderSide(color: hairline)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(radiusSmall), borderSide: const BorderSide(color: violet, width: 1.4)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: violet,
          foregroundColor: space,
          minimumSize: const Size.fromHeight(54),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: violet, textStyle: const TextStyle(fontWeight: FontWeight.w600)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? space : inkSoft),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? violet : glassHigh),
        trackOutlineColor: const WidgetStatePropertyAll(hairline),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: spaceHigh,
        dragHandleColor: inkFaint,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: spaceHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: const BorderSide(color: hairline)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: spaceHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall), side: const BorderSide(color: hairline)),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: violet, linearTrackColor: glass),
    );
  }
}
