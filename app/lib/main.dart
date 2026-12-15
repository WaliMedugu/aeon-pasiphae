import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'assist.dart';
import 'core_api.dart';
import 'island_mirror.dart';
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
import 'ui/mark.dart';
import 'ui/orb.dart';
import 'screens/learned_screen.dart';
import 'ui/safety_net.dart';
import 'ui/startup.dart';
import 'summon.dart';

/// Pasiphae's control panel. The phone-control core is native Kotlin and keeps
/// working when this UI isn't running; this app only shows and changes its state.
Future<void> main([List<String> args = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();
  installSafetyNet();
  await Account.instance.init();
  await Looks.instance.load();
  // Windows: the hotkey starts a second, small copy of the app that is only the summon screen.
  if (onPc && args.contains('--summon')) {
    try {
      Account.instance.adoptPc(await const CoreApi().status());
    } catch (_) {}
    runApp(const SummonApp());
    return;
  }
  if (!onPc) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const PasiphaeApp());
}

/// Long-press power (Pasiphae as the phone's assistant) starts here instead.
@pragma('vm:entry-point')
Future<void> assistMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  installSafetyNet();
  await Account.instance.init();
  await Looks.instance.load();
  runApp(const AssistApp());
}

class PasiphaeApp extends StatelessWidget {
  const PasiphaeApp({super.key, this.api = const CoreApi()});

  final CoreApi api;

  @override
  Widget build(BuildContext context) {
    return LooksScope(
      builder: (_) => MaterialApp(
        title: 'Pasiphae',
        debugShowCheckedModeBanner: false,
        theme: Orbit.theme(),
        home: onPc ? StartupSequence(child: Shell(api: api)) : Shell(api: api),
      ),
    );
  }
}

/// The app's frame, laid out the way a conversation app is: the chat is home;
/// everything else lives in the sidebar. The top bar's centre is Pasiphae's
/// state ("Ready ⌄"), one tap from Pause. Polls the core while visible so every
/// page is live: connection, pause, approvals, and what Claude just did.
class Shell extends StatefulWidget {
  const Shell({super.key, required this.api});

  final CoreApi api;

  @override
  State<Shell> createState() => _ShellState();
}

enum Place { chat, status, activity, apps, account }

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  Place _place = Place.chat;
  CoreStatus? _status;
  List<AuditEntry> _recent = const [];
  Timer? _poll;
  bool _pairSheetOpen = false;
  bool _onboardingChecked = false;
  StreamSubscription<void>? _accountSub;
  final _scaffold = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _refresh());
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkPairLink());
    _accountSub = Account.instance.changes.listen((_) {
      if (mounted) setState(() {});
    });
    AssistantSession.instance.addListener(_sessionChanged);
    IslandMirror.instance.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AssistantSession.instance.removeListener(_sessionChanged);
    _poll?.cancel();
    _accountSub?.cancel();
    super.dispose();
  }

  void _sessionChanged() {
    if (mounted) setState(() {});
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

  void _go(Place p) {
    Navigator.of(context).maybePop(); // close the sidebar if it's open
    setState(() => _place = p);
  }

  void _newTask() {
    final s = AssistantSession.instance;
    if (!s.running) s.clear();
    setState(() => _place = Place.chat);
  }

  Future<void> _openStatus() async {
    HapticFeedback.selectionClick();
    final open = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _StatusSheet(api: widget.api, initial: _status, onChanged: _refresh),
    );
    if (open == true) setState(() => _place = Place.status);
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final approvals = s?.pendingApprovals ?? 0;
    final page = switch (_place) {
      Place.chat => AssistantScreen(api: widget.api, status: s, bottomSpace: 0),
      Place.status => HomeScreen(
          api: widget.api,
          status: s,
          recent: _recent,
          onChanged: _refresh,
          onOpenActivity: () => setState(() => _place = Place.activity),
          onAsk: () => setState(() => _place = Place.chat),
          onProfile: () => setState(() => _place = Place.account),
        ),
      Place.activity => ActivityScreen(api: widget.api),
      Place.apps => AppsScreen(api: widget.api, status: s, onChanged: _refresh),
      Place.account => ProfileScreen(api: widget.api, status: s, onChanged: _refresh),
    };
    final title = switch (_place) {
      Place.chat => null,
      Place.status => 'Status',
      Place.activity => 'Activity',
      Place.apps => 'Apps',
      Place.account => 'Account',
    };
    return PopScope(
      // Back from any page returns to the chat before it leaves the app.
      canPop: _place == Place.chat,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _place = Place.chat);
      },
      child: Scaffold(
        key: _scaffold,
        backgroundColor: Orbit.space,
        drawerScrimColor: Colors.black.withValues(alpha: Orbit.dark ? 0.5 : 0.25),
        drawer: _Sidebar(
          place: _place,
          status: s,
          onGo: _go,
          onNewTask: () {
            Navigator.of(context).maybePop();
            _newTask();
          },
          onSettings: () {
            Navigator.of(context).maybePop();
            SubPage.push(context, SettingsPage(api: widget.api, onChanged: _refresh));
          },
          onLearned: () {
            Navigator.of(context).maybePop();
            SubPage.push(context, const LearnedScreen());
          },
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: TopBar(
                      leading: Badge(
                        isLabelVisible: approvals > 0,
                        backgroundColor: Orbit.amber,
                        textColor: Orbit.space,
                        offset: const Offset(-6, 6),
                        label: Text('$approvals'),
                        child: IconCircle(icon: Ic.menu, tooltip: 'Open menu', onTap: () => _scaffold.currentState?.openDrawer()),
                      ),
                      title: title,
                      center: title == null && s != null ? _StatePill(status: s, onTap: _openStatus) : null,
                      trailing: [
                        if (_place == Place.chat && AssistantSession.instance.chat.isNotEmpty && !AssistantSession.instance.running)
                          IconCircle(icon: Ic.newTask, tooltip: 'New task', onTap: _newTask),
                      ],
                    ),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      switchInCurve: Curves.easeOutCubic,
                      transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: child),
                      child: KeyedSubtree(key: ValueKey(_place), child: page),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "Pasiphae · Ready ⌄": the top bar's centre on the chat, like a model picker.
/// The dot is the state colour; tapping opens the status sheet (Pause lives there).
class _StatePill extends StatelessWidget {
  const _StatePill({required this.status, required this.onTap});

  final CoreStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final v = StateView.of(status);
    final color = switch (v.orb) {
      OrbState.ready => Orbit.mint,
      OrbState.acting => Orbit.violet,
      OrbState.paused => Orbit.amber,
      OrbState.offline || OrbState.off => Orbit.inkFaint,
    };
    return Semantics(
      button: true,
      label: 'Pasiphae, ${v.title}. Show status and pause',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Pasiphae', style: TextStyle(fontFamily: Orbit.serif, fontSize: 19, color: Orbit.ink, letterSpacing: -0.3)),
              const SizedBox(width: 10),
              Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(v.title, style: TextStyle(fontSize: 14, color: Orbit.inkSoft)),
              const SizedBox(width: 2),
              Icon(Ic.caretDown, size: 16, color: Orbit.inkSoft),
            ],
          ),
        ),
      ),
    );
  }
}

/// The status sheet: where Pasiphae is, Pause, and what's waiting for you.
class _StatusSheet extends StatefulWidget {
  const _StatusSheet({required this.api, required this.initial, required this.onChanged});

  final CoreApi api;
  final CoreStatus? initial;
  final VoidCallback onChanged;

  @override
  State<_StatusSheet> createState() => _StatusSheetState();
}

class _StatusSheetState extends State<_StatusSheet> {
  late CoreStatus? _s = widget.initial;

  Future<void> _reload() async {
    widget.onChanged();
    try {
      final s = await widget.api.status();
      if (mounted) setState(() => _s = s);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final t = Theme.of(context).textTheme;
    if (s == null) return const SizedBox(height: 200, child: Center(child: CircularProgressIndicator()));
    final v = StateView.of(s);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                PresenceOrb(state: v.orb, size: 72),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(v.title, style: t.headlineSmall),
                      const SizedBox(height: 4),
                      Text(v.body, style: t.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            if (s.serviceOn) PauseButton(api: widget.api, paused: s.paused, onChanged: _reload),
            if (s.pendingApprovals > 0) ...[
              const SizedBox(height: 10),
              GlassCard(
                tint: Orbit.amber,
                padding: const EdgeInsets.fromLTRB(14, 4, 10, 4),
                child: OrbitRow(
                  icon: Ic.hand,
                  iconColor: Orbit.amber,
                  title: s.pendingApprovals == 1 ? '1 request needs your OK' : '${s.pendingApprovals} requests need your OK',
                  subtitle: 'Open the Pasiphae notification to approve or deny.',
                ),
              ),
            ],
            const SizedBox(height: 8),
            TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Open status and setup')),
          ],
        ),
      ),
    );
  }
}

/// The sidebar: the lockup, a new task, the places, what you asked recently,
/// and you at the bottom.
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.place,
    required this.status,
    required this.onGo,
    required this.onNewTask,
    required this.onSettings,
    required this.onLearned,
  });

  final Place place;
  final CoreStatus? status;
  final ValueChanged<Place> onGo;
  final VoidCallback onNewTask;
  final VoidCallback onSettings;
  final VoidCallback onLearned;

  @override
  Widget build(BuildContext context) {
    final acct = Account.instance;
    final asked = AssistantSession.instance.chat.where((m) => m.role == 'user').map((m) => m.text).toList().reversed.take(8).toList();
    Widget item(IconData icon, String label, VoidCallback onTap, {bool selected = false, int badge = 0}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
          child: Material(
            color: selected ? Orbit.glass : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () {
                HapticFeedback.selectionClick();
                onTap();
              },
              child: Semantics(
                selected: selected,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  child: Row(
                    children: [
                      Icon(icon, size: 22, color: selected ? Orbit.ink : Orbit.inkSoft),
                      const SizedBox(width: 14),
                      Expanded(child: Text(label, style: TextStyle(fontSize: 16, color: Orbit.ink, fontWeight: selected ? FontWeight.w500 : FontWeight.w400))),
                      if (badge > 0) Pill('$badge waiting', color: Orbit.amber),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
    return Drawer(
      backgroundColor: Orbit.space,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
      width: math.min(MediaQuery.sizeOf(context).width * 0.84, 340),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
              child: Row(
                children: [
                  const Crescent(size: 26),
                  const SizedBox(width: 8),
                  Text('Pasiphae', style: TextStyle(fontFamily: Orbit.serif, fontSize: 25, color: Orbit.ink, letterSpacing: -0.5)),
                ],
              ),
            ),
            item(Ic.newTask, 'New task', onNewTask),
            item(Ic.ask, 'Chat', () => onGo(Place.chat), selected: place == Place.chat),
            item(Ic.status, 'Status', () => onGo(Place.status), selected: place == Place.status, badge: status?.pendingApprovals ?? 0),
            item(Ic.activity, 'Activity', () => onGo(Place.activity), selected: place == Place.activity),
            if (!onPc) item(Ic.apps, 'Apps', () => onGo(Place.apps), selected: place == Place.apps),
            item(Ic.route, 'Learned routes', onLearned),
            item(Ic.settings, 'Settings', onSettings),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 6),
              child: Text('Recent', style: TextStyle(fontSize: 13.5, color: Orbit.inkFaint, fontWeight: FontWeight.w500)),
            ),
            Expanded(
              child: asked.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      child: Text('What you ask shows up here.', style: TextStyle(fontSize: 14, color: Orbit.inkFaint)),
                    )
                  : ListView(
                      padding: EdgeInsets.zero,
                      children: [
                        for (final q in asked)
                          InkWell(
                            onTap: () => onGo(Place.chat),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 9),
                              child: Text(q, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, color: Orbit.inkSoft)),
                            ),
                          ),
                      ],
                    ),
            ),
            Divider(color: Orbit.hairline, height: 1),
            InkWell(
              onTap: () => onGo(Place.account),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                child: Row(
                  children: [
                    Avatar(url: acct.avatarUrl, name: acct.name, size: 38),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(acct.name ?? (acct.signedIn ? 'Your account' : 'Sign in'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, color: Orbit.ink, fontWeight: FontWeight.w500)),
                          Text(acct.signedIn ? 'Free beta' : 'Not signed in', style: TextStyle(fontSize: 13, color: Orbit.inkFaint)),
                        ],
                      ),
                    ),
                    Icon(Ic.more, color: Orbit.inkSoft),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
