import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Vellum": Pasiphae's design system (the class keeps its old name, Orbit).
///
/// Paper and ink with one pigment. The ground is warm vellum, never pure white;
/// text is carbon ink; the one accent is woad, the indigo dye of a night sky,
/// for Pasiphae itself. Colours are named after things on a desk, not in a server room.
/// Colour always means something:
///   woad  = Pasiphae          moss  = ready
///   ochre = needs you         brick = stopped
///
/// Two voices in type: Source Serif 4 is Pasiphae speaking (replies, titles, the
/// greeting); Geist is the interface and you. Sentence case everywhere.
/// No glass, glows or shadows: surfaces are separated by tone and a hairline.
abstract final class Orbit {
  /// Which half of the palette is live. Set by [Looks] before the app builds;
  /// the whole tree is rebuilt when it flips, so every getter reads the new value.
  static bool dark = false;

  static Color _p(int light, int night) => Color(dark ? night : light);

  // Ground and surfaces
  static Color get space => _p(0xFFF7F5F0, 0xFF1C1B19); // vellum / night paper
  static Color get spaceHigh => _p(0xFFFFFDFA, 0xFF262522); // sheets, dialogs, raised paper
  static Color get nebula => _p(0xFFEFECE4, 0xFF2D2C29); // linen: panels, your bubble

  // Filled controls and lines
  static Color get glass => _p(0xFFEFEBE3, 0xFF302F2B);
  static Color get glassHigh => _p(0xFFE4DFD4, 0xFF3B3A35);
  static Color get hairline => _p(0xFFDDD8CC, 0xFF3A3833);

  // Ink
  static Color get ink => _p(0xFF1C1B18, 0xFFF3F1EA);
  static Color get inkSoft => _p(0xFF57544C, 0xFFB8B4A9);
  static Color get inkFaint => _p(0xFF74716A, 0xFF8F8B81);

  // The one pigment (lifted at night so it reads on dark paper)
  static Color get violet => _p(0xFF3F4FA0, 0xFF95A3E6);
  static Color get violetDeep => _p(0xFF2E3A7E, 0xFF7484D2);
  static Color get pink => _p(0xFF8C97CF, 0xFFC2CAF0);
  static LinearGradient get glow => LinearGradient(colors: [violet, pink]);

  // Signals
  static Color get mint => _p(0xFF4A7340, 0xFF93BB84); // moss
  static Color get amber => _p(0xFF9E5F0E, 0xFFDDA552); // ochre
  static Color get rose => _p(0xFFAD3A2D, 0xFFE58A7C); // brick
  /// Text and marks that sit on a solid woad fill.
  static Color get moon => _p(0xFFFFFDF7, 0xFF1C1B19);

  // Inverse panel: carbon card on vellum by day, vellum card on night paper.
  static Color get paper => _p(0xFF1C1B18, 0xFFF3F1EA);
  static Color get paperInk => _p(0xFFF7F5F0, 0xFF1C1B18);
  static Color get paperSoft => _p(0xFFA9A59A, 0xFF6A665E);

  /// The brand pair never changes with the theme (app icon, logo tile).
  static const brandWoad = Color(0xFF3F4FA0);
  static const brandMoon = Color(0xFFFFFDF7);


  static const radius = 16.0; // cards
  static const radiusSmall = 10.0; // controls

  static const font = 'Geist';
  static const serif = 'SourceSerif4';
  static const mono = 'GeistMono';

  /// Pasiphae's own voice: replies and anything it says to you.
  static TextStyle get voice => TextStyle(fontFamily: serif, fontSize: 17.5, height: 1.5, color: ink, letterSpacing: -0.1);

  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(seedColor: violet, brightness: dark ? Brightness.dark : Brightness.light).copyWith(
      surface: space,
      surfaceContainerHighest: nebula,
      primary: violet,
      onPrimary: moon,
      secondary: mint,
      tertiary: amber,
      error: rose,
      onSurface: ink,
      onSurfaceVariant: inkSoft,
      outline: hairline,
      outlineVariant: hairline,
    );
    final display = TextStyle(fontFamily: serif, color: ink, fontWeight: FontWeight.w400);
    return ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      colorScheme: scheme,
      fontFamily: font,
      scaffoldBackgroundColor: space,
      canvasColor: space,
      splashFactory: InkRipple.splashFactory,
      highlightColor: ink.withValues(alpha: 0.04),
      splashColor: ink.withValues(alpha: 0.06),
      textTheme: TextTheme(
        // Display and headlines are Pasiphae's serif voice; everything working is sans.
        displayLarge: display.copyWith(fontSize: 56, letterSpacing: -1.6, height: 1.02),
        displaySmall: display.copyWith(fontSize: 40, letterSpacing: -1.0, height: 1.06),
        headlineMedium: display.copyWith(fontSize: 31, letterSpacing: -0.6, height: 1.1),
        headlineSmall: display.copyWith(fontSize: 25, letterSpacing: -0.4, height: 1.15),
        titleLarge: TextStyle(fontSize: 19, color: ink, fontWeight: FontWeight.w500, letterSpacing: -0.3),
        titleMedium: TextStyle(fontSize: 16, color: ink, fontWeight: FontWeight.w500, letterSpacing: -0.1),
        bodyLarge: TextStyle(fontSize: 16, color: inkSoft, height: 1.5),
        bodyMedium: TextStyle(fontSize: 14.5, color: inkSoft, height: 1.5),
        bodySmall: TextStyle(fontSize: 13, color: inkFaint, height: 1.4),
        labelLarge: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, letterSpacing: -0.1),
        labelSmall: TextStyle(fontSize: 13, color: inkSoft, fontWeight: FontWeight.w500, letterSpacing: 0),
      ),
      dividerTheme: DividerThemeData(color: hairline, thickness: 1, space: 1),
      iconTheme: IconThemeData(color: ink, size: 22),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: paper,
        contentTextStyle: TextStyle(color: paperInk, fontFamily: font, fontSize: 14.5),
        actionTextColor: pink,
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: spaceHigh,
        labelStyle: TextStyle(color: inkSoft),
        hintStyle: TextStyle(color: inkFaint),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: hairline)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: hairline)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: inkSoft, width: 1.2)),
      ),
      // Primary action = inverse fill: carbon on vellum. Colour is kept for meaning.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: ink,
          foregroundColor: space,
          disabledBackgroundColor: glassHigh,
          disabledForegroundColor: inkFaint,
          minimumSize: const Size.fromHeight(52),
          elevation: 0,
          textStyle: TextStyle(fontFamily: font, fontSize: 16, fontWeight: FontWeight.w500, letterSpacing: -0.2),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall + 2)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          backgroundColor: spaceHigh,
          side: BorderSide(color: hairline),
          minimumSize: const Size.fromHeight(52),
          textStyle: TextStyle(fontFamily: font, fontSize: 16, fontWeight: FontWeight.w500),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall + 2)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: violet, textStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w500)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? moon : inkFaint),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? ink : glass),
        trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? ink : hairline),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? ink : Colors.transparent),
        checkColor: WidgetStatePropertyAll(space),
        side: BorderSide(color: inkFaint, width: 1.4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: spaceHigh,
        surfaceTintColor: Colors.transparent,
        dragHandleColor: hairline,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: spaceHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleTextStyle: display.copyWith(fontSize: 24, letterSpacing: -0.4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius + 4), side: BorderSide(color: hairline)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: spaceHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSmall), side: BorderSide(color: hairline)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: paper, borderRadius: BorderRadius.circular(8)),
        textStyle: TextStyle(color: paperInk, fontFamily: font, fontSize: 13),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {TargetPlatform.android: PredictiveBackPageTransitionsBuilder()}),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: ink, linearTrackColor: glass),
    );
  }
}

enum Appearance { system, light, dark }

/// Light, dark, or follow the phone. Remembered on this device.
class Looks extends ChangeNotifier {
  Looks._();
  static final instance = Looks._();

  Appearance mode = Appearance.system;
  SharedPreferences? _prefs;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    mode = Appearance.values.asNameMap()[_prefs?.getString('appearance')] ?? Appearance.system;
  }

  void set(Appearance m) {
    mode = m;
    _prefs?.setString('appearance', m.name);
    notifyListeners();
  }

  bool resolve(Brightness platform) => switch (mode) {
        Appearance.light => false,
        Appearance.dark => true,
        Appearance.system => platform == Brightness.dark,
      };
}

/// Puts the right half of the palette live and rebuilds everything under it when
/// the phone's theme or the Appearance setting changes.
class LooksScope extends StatefulWidget {
  const LooksScope({super.key, required this.builder});

  final WidgetBuilder builder;

  @override
  State<LooksScope> createState() => _LooksScopeState();
}

class _LooksScopeState extends State<LooksScope> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Looks.instance.addListener(_changed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Looks.instance.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _changed();

  void _changed() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final platform = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final dark = Looks.instance.resolve(platform);
    Orbit.dark = dark;
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    ));
    // A new key rebuilds the whole tree, so const widgets pick up the new palette too.
    return KeyedSubtree(key: ValueKey(dark), child: Builder(builder: widget.builder));
  }
}
