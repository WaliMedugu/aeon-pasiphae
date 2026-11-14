import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core_api.dart';
import 'screens/activity_screen.dart';
import 'screens/apps_screen.dart';
import 'screens/home_screen.dart';
import 'screens/pair_sheet.dart';
import 'screens/settings_screen.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Pasiphae's control panel. The phone-control core is native Kotlin and keeps
/// working when this UI isn't running; this app only shows and changes its state.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  runApp(const PasiphaeApp());
}

class PasiphaeApp extends StatelessWidget {
  const PasiphaeApp({super.key, this.api = const CoreApi()});

  final CoreApi api;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pasiphae',
      debugShowCheckedModeBanner: false,
      theme: Orbit.theme(),
      home: Shell(api: api),
    );
  }
}

/// Floating-nav shell over the starfield. Polls the core while visible so every
/// screen is live: connection, pause, approvals, and what Claude just did.
class Shell extends StatefulWidget {
  const Shell({super.key, required this.api});

  final CoreApi api;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _tab = 0;
  CoreStatus? _status;
  List<AuditEntry> _recent = const [];
  Timer? _poll;
  bool _pairSheetOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _refresh());
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkPairLink());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _checkPairLink();
    }
  }

  Future<void> _refresh() async {
    try {
      final s = await widget.api.status();
      final recent = await widget.api.audit(limit: 6);
      if (mounted) {
        setState(() {
          _status = s;
          _recent = recent;
        });
      }
    } catch (_) {
      // Native side not ready yet; the next tick retries.
    }
  }

  /// Opened from a pasiphae://pair link: confirm before pairing. A link alone
  /// must never be able to hand your phone to someone else's relay.
  Future<void> _checkPairLink() async {
    if (_pairSheetOpen) return; // a second link while one is showing must not stack sheets
    final link = await widget.api.pendingPairLink();
    if (link == null || !mounted) return;
    _pairSheetOpen = true;
    try {
      await showPairSheet(context, widget.api, initial: link);
    } finally {
      _pairSheetOpen = false;
    }
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final pages = [
      HomeScreen(api: widget.api, status: s, recent: _recent, onChanged: _refresh, onOpenActivity: () => setState(() => _tab = 2)),
      AppsScreen(api: widget.api, status: s, onChanged: _refresh),
      ActivityScreen(api: widget.api),
      SettingsScreen(api: widget.api, status: s, onChanged: _refresh),
    ];
    return Scaffold(
      extendBody: true,
      body: OrbitBackground(
        child: SafeArea(
          bottom: false,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 280),
            switchInCurve: Curves.easeOutCubic,
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: SlideTransition(position: Tween(begin: const Offset(0, 0.015), end: Offset.zero).animate(anim), child: child),
            ),
            child: KeyedSubtree(key: ValueKey(_tab), child: pages[_tab]),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: OrbitNav(
          index: _tab,
          onSelect: (i) => setState(() => _tab = i),
          items: [
            (Icons.brightness_3_rounded, 'Home', s?.pendingApprovals ?? 0),
            (Icons.grid_view_rounded, 'Apps', 0),
            (Icons.timeline_rounded, 'Activity', 0),
            (Icons.tune_rounded, 'Settings', 0),
          ],
        ),
      ),
    );
  }
}
