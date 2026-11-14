import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'core_api.dart';
import 'screens/assistant_screen.dart';
import 'ui/composer.dart';
import 'ui/icons.dart';
import 'ui/orb.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// The power-button sheet: one glass bar over whatever you're doing.
///  - bar:   just the input; the mic starts by itself (stops after 5 s of silence).
///  - morph: what you said folds into a little Pasiphae, which floats up into the
///           island at the top (native, above any app) while it works.
///  - reply: tap the island and the bar comes back with the answer and room for
///           a follow-up. It only closes when you close it.
class AssistApp extends StatelessWidget {
  const AssistApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: Orbit.theme().copyWith(scaffoldBackgroundColor: Colors.transparent, canvasColor: Colors.transparent),
      home: const QuickAssist(),
    );
  }
}

enum _Mode { bar, morph, reply }

class QuickAssist extends StatefulWidget {
  const QuickAssist({super.key, this.api = const CoreApi()});

  final CoreApi api;

  @override
  State<QuickAssist> createState() => _QuickAssistState();
}

class _QuickAssistState extends State<QuickAssist> with WidgetsBindingObserver {
  static const _sheet = MethodChannel('pasiphae/sheet');
  static const _barDp = 84;

  final _input = TextEditingController();
  final _composer = GlobalKey<ComposerState>();
  AssistantSession get _s => AssistantSession.instance;

  _Mode _mode = _Mode.bar;
  bool _listening = false;
  bool _away = false;

  /// The island is up for the current run (so progress goes there).
  bool _island = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _s.api = widget.api;
    _s.notify = false;
    _s.surface = 'sheet';
    _s.onSpokenDone = _converse;
    _s.reload();
    _s.addListener(_changed);
    _input.addListener(_fitText);
    _sheet.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'stop':
          _s.stop();
        case 'open':
          _openReply();
      }
      return null;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _s.removeListener(_changed);
    _input.dispose();
    super.dispose();
  }

  /// Pressed the power button again: a fresh bar, listening.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) _away = true;
    if (state == AppLifecycleState.resumed && _away) {
      _away = false;
      if (_mode == _Mode.bar && !_s.running) {
        _input.clear();
        final c = _composer.currentState;
        if (c != null && !c.listening) c.listen();
      }
    }
  }

  /// Progress and the answer go to the island while it's up.
  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (!_island) return;
    if (_s.running) {
      _sheet.invokeMethod('island', {'text': _s.step ?? 'Working…', 'state': 'working'});
    } else {
      final last = _s.chat.isNotEmpty ? _s.chat.last : null;
      final error = last == null || last.role == 'error';
      _sheet.invokeMethod('island', {'text': _firstLine(last?.text ?? 'Done'), 'state': error ? 'error' : 'done'});
    }
  }

  static String _firstLine(String s) {
    final line = s.trim().split('\n').first;
    return line.length > 70 ? '${line.substring(0, 70)}…' : line;
  }

  Future<void> _send(String text, bool spoken) async {
    _s.send(text, spoken: spoken);
    setState(() => _mode = _Mode.morph);
    // Let the bar fold into the little Pasiphae, then hand over to the island.
    await Future<void>.delayed(const Duration(milliseconds: 420));
    final shown = await _sheet.invokeMethod<bool>('island', {'text': 'On it…', 'state': 'working'}) ?? false;
    if (shown) {
      _island = true;
      _lines = 1;
      await _sheet.invokeMethod('size', {'h': _barDp});
      await _sheet.invokeMethod('toBack');
      if (mounted) setState(() => _mode = _Mode.bar);
    } else {
      // Pasiphae's accessibility service is off: keep the progress here.
      if (mounted) setState(() => _mode = _Mode.reply);
      _resizeForReply();
    }
  }

  /// Pasiphae finished saying its answer: bring the bar back with the reply,
  /// listening for your response, like a conversation.
  Future<void> _converse() async {
    if (!mounted || _s.running) return;
    _island = false;
    await _sheet.invokeMethod('front');
    _openReply();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _composer.currentState;
      if (c != null && !c.listening) c.listen();
    });
  }

  void _openReply() {
    setState(() => _mode = _Mode.reply);
    _resizeForReply();
  }

  void _resizeForReply() {
    final text = _replyText;
    final lines = (text.length / 38).ceil().clamp(1, 7);
    _sheet.invokeMethod('size', {'h': _barDp + 46 + lines * 21});
  }

  String get _replyText {
    if (_s.running) return _s.step ?? 'Working…';
    final last = _s.chat.isNotEmpty ? _s.chat.last : null;
    return last == null || last.role == 'user' ? '' : last.text;
  }

  /// The logo opens the full Pasiphae app.
  void _openApp() {
    HapticFeedback.selectionClick();
    _sheet.invokeMethod('openApp');
  }

  /// In the bar, long requests wrap onto new lines and the glass grows with them.
  int _lines = 1;
  void _fitText() {
    if (_mode != _Mode.bar) return;
    final n = (_input.text.length / 30).ceil().clamp(1, 4);
    if (n == _lines) return;
    _lines = n;
    _sheet.invokeMethod('size', {'h': _barDp + (n - 1) * 22});
  }

  void _close() {
    HapticFeedback.selectionClick();
    _island = false;
    _sheet.invokeMethod('close');
  }

  @override
  Widget build(BuildContext context) {
    final acct = Account.instance;
    final ready = acct.hosted && acct.signedIn && acct.config?.assistant == true;

    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: _Glass(
        listening: _listening,
        child: !ready
            ? _notReady(acct)
            : AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOutCubic,
                transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: ScaleTransition(scale: Tween(begin: 0.96, end: 1.0).animate(anim), child: child)),
                child: switch (_mode) {
                  _Mode.morph => const _Morph(key: ValueKey('morph')),
                  _Mode.reply => _reply(),
                  _Mode.bar => _bar(),
                },
              ),
      ),
    );
  }

  Widget _composerWidget({required bool listenOnStart}) => Composer(
        key: _composer,
        controller: _input,
        running: _s.running,
        runningHint: _s.step,
        listenOnStart: listenOnStart,
        bare: true,
        maxLines: 4,
        leading: GestureDetector(onTap: _openApp, child: const LogoMark(size: 30)),
        onSend: _send,
        onStop: _s.stop,
        onListening: (on) => setState(() => _listening = on),
      );

  Widget _bar() => Padding(
        key: const ValueKey('bar'),
        padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
        child: Center(child: _composerWidget(listenOnStart: !_s.running)),
      );

  Widget _reply() {
    final text = _replyText;
    return Padding(
      key: const ValueKey('reply'),
      padding: const EdgeInsets.fromLTRB(18, 14, 10, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Text(
                    text.isEmpty ? 'Done.' : text,
                    style: TextStyle(fontSize: 15.5, height: 1.4, color: _s.chat.isNotEmpty && _s.chat.last.role == 'error' ? Orbit.rose : Orbit.ink),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconCircle(icon: Ic.close, size: 34, tooltip: 'Close', onTap: _close),
            ],
          ),
          ),
          Padding(padding: const EdgeInsets.only(bottom: 14), child: _composerWidget(listenOnStart: false)),
        ],
      ),
    );
  }

  Widget _notReady(Account acct) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
        child: Row(
          children: [
            const LogoMark(size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                acct.signedIn ? 'The assistant isn’t switched on yet.' : 'Open Pasiphae and sign in to ask from anywhere.',
                style: const TextStyle(color: Orbit.ink, fontSize: 14.5),
              ),
            ),
            IconCircle(icon: Ic.close, size: 34, tooltip: 'Close', onTap: _close),
          ],
        ),
      );
}

/// What you said folding into a little Pasiphae before it floats up.
class _Morph extends StatelessWidget {
  const _Morph({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 1, end: 0),
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeInOutCubic,
        builder: (context, t, _) => Container(
          // The bar pulls in toward the middle into a pill.
          width: 190 + t * 160,
          height: 50,
          decoration: BoxDecoration(
            color: const Color(0xF2121217),
            borderRadius: BorderRadius.circular(25),
            border: Border.all(color: const Color(0x33FFFFFF)),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(width: 32, height: 32, child: PresenceOrb(state: OrbState.acting, size: 32)),
              SizedBox(width: 10),
              Text('On it…', style: TextStyle(color: Orbit.ink, fontSize: 14.5, fontWeight: FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }
}

/// The light on the glass. Android blurs the real app behind the window; this
/// adds what real glass does with light: a bright specular rim where light
/// hits the top-left edge, a faint bounce on the bottom-right, a sheen across
/// the top, and a soft inner glow that brightens while you talk.
class _Glass extends StatelessWidget {
  const _Glass({required this.child, required this.listening});

  final Widget child;
  final bool listening;

  static const _r = 32.0;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: _GlassRim(),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_r),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x26FFFFFF), Color(0x08FFFFFF), Color(0x05FFFFFF)],
                  stops: [0.0, 0.55, 1.0],
                ),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(-0.85, -1.4),
                  radius: 0.9,
                  colors: [Color(0x2EFFFFFF), Color(0x00FFFFFF)],
                ),
              ),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.6, 1.6),
                  radius: 1.1,
                  colors: [Orbit.violet.withValues(alpha: listening ? 0.30 : 0.12), Colors.transparent],
                ),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

class _GlassRim extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(0.6);
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(_Glass._r));
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xB3FFFFFF), Color(0x26FFFFFF), Color(0x0DFFFFFF), Color(0x40FFFFFF)],
          stops: [0.0, 0.3, 0.7, 1.0],
        ).createShader(rect),
    );
    canvas.drawRRect(
      rr.deflate(1.4),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = const Color(0x14FFFFFF),
    );
  }

  @override
  bool shouldRepaint(_GlassRim oldDelegate) => false;
}
