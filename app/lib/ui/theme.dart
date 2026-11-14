import 'package:flutter/material.dart';

/// "Orbit", second edition. Pasiphae is a moon of Jupiter: a near-black sky,
/// white type, frosted glass, and one luminous accent (the moon's violet glow).
/// Everything else is greyscale, so color always means something:
/// violet = Pasiphae, mint = ready, amber = needs you, rose = stopped.
abstract final class Orbit {
  // Canvas
  static const space = Color(0xFF09090B);
  static const spaceHigh = Color(0xFF131316);
  static const nebula = Color(0xFF1C1A2B);

  // Glass and lines
  static const glass = Color(0x0FFFFFFF); // 6%
  static const glassHigh = Color(0x1AFFFFFF); // 10%
  static const hairline = Color(0x14FFFFFF); // 8%

  // Text
  static const ink = Color(0xFFF7F7F8);
  static const inkSoft = Color(0xFFA6A6AE);
  static const inkFaint = Color(0xFF66666E);

  // The one accent, and its glow
  static const violet = Color(0xFFAE9FFF);
  static const violetDeep = Color(0xFF6E56FF);
  static const pink = Color(0xFFF29BFF);
  static const glow = LinearGradient(colors: [Color(0xFF8C7BFF), Color(0xFFE48BFF)]);

  // Signals
  static const mint = Color(0xFF7CF2C0);
  static const amber = Color(0xFFFFB547);
  static const rose = Color(0xFFFF6A88);
  static const moon = Color(0xFFF6F3FF);

  // Light panel (the white "dashboard" card on the dark canvas)
  static const paper = Color(0xFFF4F4F6);
  static const paperInk = Color(0xFF0B0B0D);
  static const paperSoft = Color(0xFF8A8A92);

  static const radius = 28.0;
  static const radiusSmall = 18.0;

  static const font = 'Geist';
  static const mono = 'GeistMono';

  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(seedColor: violetDeep, brightness: Brightness.dark).copyWith(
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
    return ThemeData(
      colorScheme: scheme,
      fontFamily: font,
      scaffoldBackgroundColor: space,
      splashFactory: InkSparkle.splashFactory,
      textTheme: const TextTheme(
        // Big thin numbers and names, like a watch face.
        displayLarge: TextStyle(fontSize: 64, color: ink, fontWeight: FontWeight.w300, letterSpacing: -2.4, height: 1.0),
        displaySmall: TextStyle(fontSize: 44, color: ink, fontWeight: FontWeight.w300, letterSpacing: -1.6, height: 1.02),
        headlineMedium: TextStyle(fontSize: 32, color: ink, fontWeight: FontWeight.w500, letterSpacing: -1.0, height: 1.05),
        headlineSmall: TextStyle(fontSize: 26, color: ink, fontWeight: FontWeight.w500, letterSpacing: -0.7, height: 1.1),
        titleLarge: TextStyle(fontSize: 20, color: ink, fontWeight: FontWeight.w500, letterSpacing: -0.3),
        titleMedium: TextStyle(fontSize: 16, color: ink, fontWeight: FontWeight.w500, letterSpacing: -0.1),
        bodyLarge: TextStyle(fontSize: 16, color: inkSoft, height: 1.45),
        bodyMedium: TextStyle(fontSize: 14, color: inkSoft, height: 1.45),
        bodySmall: TextStyle(fontSize: 12.5, color: inkFaint, height: 1.4),
        labelLarge: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, letterSpacing: -0.1),
        labelSmall: TextStyle(fontSize: 13, color: inkSoft, fontWeight: FontWeight.w500, letterSpacing: -0.1),
      ),
      dividerTheme: const DividerThemeData(color: hairline, thickness: 1, space: 1),
      iconTheme: const IconThemeData(color: ink, size: 22),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: spaceHigh,
        contentTextStyle: const TextStyle(color: ink, fontFamily: font),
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
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(radiusSmall), borderSide: const BorderSide(color: violet, width: 1.2)),
      ),
      // Primary actions are white pills on black, like the references.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: ink,
          foregroundColor: space,
          disabledBackgroundColor: glassHigh,
          disabledForegroundColor: inkFaint,
          minimumSize: const Size.fromHeight(56),
          textStyle: const TextStyle(fontFamily: font, fontSize: 16, fontWeight: FontWeight.w500, letterSpacing: -0.2),
          shape: const StadiumBorder(),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: const BorderSide(color: hairline),
          minimumSize: const Size.fromHeight(56),
          textStyle: const TextStyle(fontFamily: font, fontSize: 16, fontWeight: FontWeight.w500),
          shape: const StadiumBorder(),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: violet, textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w500)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? space : inkSoft),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? ink : glassHigh),
        trackOutlineColor: const WidgetStatePropertyAll(hairline),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: spaceHigh,
        dragHandleColor: inkFaint,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: spaceHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: const BorderSide(color: hairline)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: spaceHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall), side: const BorderSide(color: hairline)),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {TargetPlatform.android: PredictiveBackPageTransitionsBuilder()}),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: ink, linearTrackColor: glass),
    );
  }
}
