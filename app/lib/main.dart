import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'assist.dart';
import 'core_api.dart';
import 'screens/activity_screen.dart';
import 'screens/apps_screen.dart';
import 'screens/assistant_screen.dart';
import 'screens/home_screen.dart';
import 'screens/onboarding.dart';
import 'screens/pair_sheet.dart';
import 'screens/profile_screen.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/icons.dart';
import 'ui/safety_net.dart';
import 'ui/startup.dart';
import 'summon.dart';

/// Pasiphae's control panel. The phone-control core is native Kotlin and keeps
/// working when this UI isn't running; this app only shows and changes its state.
Future<void> main([List<String> args = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();
  installSafetyNet();
  await Account.instance.init();
  // Windows: the hotkey starts a second, small copy of the app that is only the summon screen.
  if (onPc && args.contains('--summon')) {
    try {
      Account.instance.adoptPc(await const CoreApi().status());
    } catch (_) {}
    runApp(const SummonApp());
    return;
  }
  if (!onPc) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const PasiphaeApp());
}

/// Long-press power (Pasiphae as the phone's assistant) starts here instead.
@pragma('vm:entry-point')
Future<void> assistMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  installSafetyNet();
  await Account.instance.init();
  runApp(const AssistApp());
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
      home: onPc ? StartupSequence(child: Shell(api: api)) : Shell(api: api),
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
  bool _onboardingChecked = false;
  StreamSubscription<void>? _accountSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _poll = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _refresh(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkPairLink());
    _accountSub = Account.instance.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _accountSub?.cancel();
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
      if (onPc) Account.instance.adoptPc(s);
      if (mounted) {
        setState(() {
          _status = s;
          _recent = recent;
        });
        _maybeOnboard(s);
      }
    } catch (_) {
      // Native side not ready yet; the next tick retries.
    }
  }

  /// First run on an unlinked phone: walk through sign-in and setup once.
  void _maybeOnboard(CoreStatus s) {
    if (_onboardingChecked) return;
    _onboardingChecked = true;
    if (Account.instance.onboarded || s.paired || _pairSheetOpen) return;
    showOnboarding(context, widget.api).then((_) => _refresh());
  }

  /// Opened from a pasiphae://pair link: confirm before pairing. A link alone
  /// must never be able to hand your phone to someone else's relay.
  Future<void> _checkPairLink() async {
    // A second link while one is showing must not stack sheets.
    if (_pairSheetOpen) return;
    if (onPc) return;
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
    // The nav floats over content; it steps aside while the keyboard is up.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final navSpace = keyboard ? 0.0 : 90 + MediaQuery.paddingOf(context).bottom;
    final pages = [
      HomeScreen(
        api: widget.api,
        status: s,
        recent: _recent,
        onChanged: _refresh,
        onOpenActivity: () => setState(() => _tab = 1),
        onAsk: () => setState(() => _tab = 2),
        onProfile: () => setState(() => _tab = onPc ? 3 : 4),
      ),
      ActivityScreen(api: widget.api),
      AssistantScreen(api: widget.api, status: s, bottomSpace: navSpace),
      // Per-app trust levels are a phone thing; a PC has fixed off-limits rules (shown in Profile).
      if (!onPc) AppsScreen(api: widget.api, status: s, onChanged: _refresh),
      ProfileScreen(api: widget.api, status: s, onChanged: _refresh),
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
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.015),
                  end: Offset.zero,
                ).animate(anim),
                child: child,
              ),
            ),
            // A desktop window can be any width: keep the phone-shaped column centred.
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: KeyedSubtree(key: ValueKey(_tab), child: pages[_tab]),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: keyboard
          ? null
          : SafeArea(
              top: false,
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: OrbitNav(
                index: _tab,
                onSelect: (i) => setState(() => _tab = i),
                glow: 2,
                items: [
                  (Ic.home, Ic.homeOn, 'Home', s?.pendingApprovals ?? 0),
                  (Ic.activity, Ic.activityOn, 'Activity', 0),
                  (Ic.ask, Ic.askOn, 'Ask Pasiphae', 0),
                  if (!onPc) (Ic.apps, Ic.apps, 'Apps', 0),
                  (Ic.profile, Ic.profileOn, 'Profile', 0),
                ],
              ),
                ),
              ),
            ),
    );
  }
}
