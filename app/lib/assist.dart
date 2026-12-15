import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'core_api.dart';
import 'screens/assistant_screen.dart';
import 'ui/composer.dart';
import 'ui/icons.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// The power-button sheet: one paper bar over whatever you're doing.
///  - bar:   just the input; the mic starts by itself (stops after 5 s of silence).
///  - morph: what you said folds into a little Pasiphae, which floats up into the
///           island at the top (native, above any app) while it works.
///  - reply: tap the island and the bar comes back with the answer and room for
///           a follow-up. It only closes when you close it.
class AssistApp extends StatelessWidget {
  const AssistApp({super.key});

  @override
  Widget build(BuildContext context) {
    return LooksScope(
      builder: (_) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Orbit.theme().copyWith(scaffoldBackgroundColor: Colors.transparent, canvasColor: Colors.transparent),
        home: const QuickAssist(),
      ),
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
  /// The bar is the island's size (it opens where the island lives).
  static const _barDp = 64;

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
    // First open: listen or type, by how it was opened.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_mode == _Mode.bar && !_s.running) _arrive();
    });
    _s.addListener(_changed);
    _input.addListener(_fitText);
    // Started before its window existed (kept warm for a fast power button):
    // the window appearing is the arrival.
    _away = WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
    _sheet.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'stop':
          _s.stop();
        // Closed the island: stop talking.
        case 'hush':
          _s.hush();
        case 'open':
          // Chat from the island: the bar is in charge now, so progress shows
          // here instead of re-raising the island over it.
          _island = false;
          _openReply();
        case 'outside':
          _outside();
        case 'continue':
          if (!_s.running) _send('continue', false);
        // The phone is locked: the bar closed; make sure the mic is off.
        case 'locked':
          final c = _composer.currentState;
          if (c != null && c.listening) c.focus();
        // Tapped one of its options on the island.
        case 'choice':
          if (!_s.running && call.arguments is String) _send(call.arguments as String, false);
        // "Other": the bar opens with the keyboard for your own answer.
        case 'other':
          _island = false;
          _openReply();
          // The bar's window needs a beat to take focus before a keyboard can show.
          Future<void>.delayed(const Duration(milliseconds: 300), () {
            if (!mounted) return;
            _composer.currentState?.focus();
            SystemChannels.textInput.invokeMethod<void>('TextInput.show');
          });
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
      if (_mode == _Mode.bar && !_s.running) _arrive();
    }
  }

  /// The bar just opened: listen (power button), or put the keyboard up when it
  /// was opened for typing (no microphone at all). The keyboard waits a beat:
  /// asking before the window has focus shows no keyboard.
  DateTime _arrivedAt = DateTime(0);

  Future<void> _arrive() async {
    // A fresh start signals "opened" twice (first frame + resumed): act once,
    // or the second, finding no typing request left, would turn the mic on.
    final now = DateTime.now();
    if (now.difference(_arrivedAt) < const Duration(milliseconds: 1500)) return;
    _arrivedAt = now;
    // No bar on screen (the engine is warming up in the background): never open the mic.
    try {
      if (await _sheet.invokeMethod<bool>('hasBar') != true) {
        _arrivedAt = DateTime(0);
        return;
      }
    } catch (_) {}
    String mode = 'voice';
    try {
      mode = await _sheet.invokeMethod<String>('openMode') ?? 'voice';
    } catch (_) {}
    if (!mounted) return;
    // A task already running here: show it on the island instead of a fresh bar.
    if (_s.running) {
      _island = true;
      if (await _toIsland()) {
        await _sheet.invokeMethod('toBack');
        return;
      }
    }
    if (!mounted) return;
    final c = _composer.currentState;
    if (c == null) return;
    // A task from before (the app restarted mid-task) may still be running on the
    // server. Asking takes a network round trip, so it runs alongside listening
    // instead of in front of it: the mic never waits for it.
    _s.adoptRemoteRun().then((adopted) async {
      if (!adopted || !mounted) return;
      final cc = _composer.currentState;
      if (cc != null && cc.listening) await cc.stopKeep();
      _input.clear();
      _island = true;
      if (await _toIsland()) await _sheet.invokeMethod('toBack');
    }).ignore();
    // Voice starts clean; typing picks up the draft you left (tapping away keeps it).
    if (mode != 'type') _input.clear();
    if (mode == 'type') {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!mounted) return;
      _composer.currentState?.focus();
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    } else if (!c.listening) {
      c.listen();
    }
  }

  /// Progress and the answer go to the island while it's up.
  void _changed() {
    if (!mounted) return;
    setState(() {});
    // The reply (and any options) changed size: fit the bar to it.
    if (_mode == _Mode.reply) _resizeForReply();
    if (_island) _toIsland();
  }

  /// The island's state: what it's doing now, the story so far, what's next.
  Future<bool> _toIsland() async {
    // Its thinking (the last few notes); the plan goes separately.
    final log = [for (final l in _s.log.length > 4 ? _s.log.sublist(_s.log.length - 4) : _s.log) '~${l.text}'];
    if (_s.running) {
      return await _sheet.invokeMethod<bool>('island', {'text': _s.step ?? 'On it…', 'state': 'working', 'log': log, 'plan': _s.plan}) ?? false;
    }
    final last = _s.chat.isNotEmpty ? _s.chat.last : null;
    final error = last == null || last.role == 'error';
    final cut = last != null && (error || last.text.contains('step limit'));
    return await _sheet.invokeMethod<bool>('island', {
          'text': _firstLine(last?.text ?? 'Done'),
          'state': error ? 'error' : 'done',
          'log': [if (last != null && last.role != 'user') last.text],
          'plan': _s.plan,
          'canContinue': cut,
          'choices': _s.choices,
        }) ??
        false;
  }

  /// Touched outside the bar (or back): while it works, fold back into the
  /// island and keep going; only close when nothing is running.
  Future<void> _outside() async {
    if (_s.running) {
      _island = true;
      final shown = await _toIsland();
      if (shown) {
        await _sheet.invokeMethod('size', {'h': _barDp});
        await _sheet.invokeMethod('toBack');
        if (mounted) setState(() => _mode = _Mode.bar);
        return;
      }
    }
    if (!_s.running) _close();
  }

  /// What fits on the folded island: the first sentence, cut at a word if still long.
  static String _firstLine(String s) {
    var line = s.trim().split('\n').first;
    final end = RegExp(r'[.!?](\s|$)').firstMatch(line);
    if (end != null) line = line.substring(0, end.start + 1);
    if (line.length <= 46) return line;
    final cut = line.substring(0, 46);
    final space = cut.lastIndexOf(' ');
    return '${space > 20 ? cut.substring(0, space) : cut}…';
  }

  /// Hands-free follow-ups since you last touched the bar.
  int _autoListens = 0;

  Future<void> _send(String text, bool spoken) async {
    if (!spoken) _autoListens = 0;
    // The bar always says how it went: you're usually looking at another app by then.
    _s.send(text, spoken: spoken, speakReply: true);
    // The bar is already where the island lives: it becomes the island in place.
    final shown = await _sheet.invokeMethod<bool>('island', {'text': 'On it…', 'state': 'working'}) ?? false;
    if (shown) {
      _island = true;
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
    // Typed: stay out of the way so the screen it opened (your tasks, the chat)
    // stays in view; the island keeps the answer.
    if (!mounted || _s.running || !_s.askedAloud) return;
    // Only listen again when she actually asked you something. Otherwise the
    // answer stays on the island and the mic stays off (in a room full of
    // people, listening after every answer would pick up anyone and loop).
    final last = _s.chat.isNotEmpty ? _s.chat.last : null;
    final asking = _s.choices.isNotEmpty || (last != null && last.role == 'assistant' && last.text.trim().endsWith('?'));
    if (!asking) return;
    // At most two hands-free follow-ups in a row; then it waits for a touch.
    if (_autoListens >= 2) return;
    _autoListens++;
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

  /// The bar's height follows what's on it (measured, see [_fit]); nothing to guess.
  void _resizeForReply() => _lastFit = -1;

  /// Height the window was last asked for (dp).
  double _lastFit = -1;

  /// Screen height in dp (the window itself is only as tall as the bar).
  double get _screenDp {
    // The bar's own view knows only the bar; ask the displays (some report 0 here).
    for (final d in WidgetsBinding.instance.platformDispatcher.displays) {
      if (d.size.height > 0 && d.devicePixelRatio > 0) return d.size.height / d.devicePixelRatio;
    }
    return 800;
  }

  /// The content laid out at its natural height: make the glass exactly that tall
  /// (at least the pill, at most ~70% of the screen; past that the answer scrolls).
  void _fit(Size natural) {
    if (!mounted) return;
    final max = (_screenDp * 0.7).clamp(_barDp.toDouble(), double.infinity);
    final h = natural.height.clamp(_barDp.toDouble(), max);
    if ((h - _lastFit).abs() < 2) return;
    _lastFit = h;
    _sheet.invokeMethod('size', {'h': h.round()});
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

  /// Long requests wrap onto new lines; the measured height grows the glass.
  void _fitText() {}

  void _close() {
    HapticFeedback.selectionClick();
    _island = false;
    // The engine lives on after the window closes: start fresh next time.
    setState(() => _mode = _Mode.bar);
    _sheet.invokeMethod('close');
  }

  @override
  Widget build(BuildContext context) {
    final acct = Account.instance;
    final ready = acct.hosted && acct.signedIn && acct.config?.assistant == true;

    // Back never ends a run: same as touching outside.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _outside();
      },
      child: _scaffold(acct, ready),
    );
  }

  Widget _scaffold(Account acct, bool ready) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: _Glass(
        listening: _listening,
        // Laid out at its natural height (not squeezed into the window), measured,
        // and the window follows: the glass is always exactly as tall as its content.
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: 0,
          maxHeight: double.infinity,
          child: _SizeReporter(
            onSize: _fit,
            child: !ready
                ? _notReady(acct)
                : AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    alignment: Alignment.topCenter,
                    child: switch (_mode) {
                      _Mode.morph => const SizedBox(key: ValueKey('morph'), height: 64),
                      _Mode.reply => _reply(),
                      _Mode.bar => _bar(),
                    },
                  ),
          ),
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
        maxLines: 8,
        leading: GestureDetector(onTap: _openApp, child: const LogoMark(size: 30)),
        onSend: _send,
        onStop: _s.stop,
        onListening: (on) => setState(() => _listening = on),
      );

  Widget _bar() => Container(
        key: const ValueKey('bar'),
        constraints: BoxConstraints(minHeight: _barDp.toDouble()),
        padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
        alignment: Alignment.center,
        // Listening (or typing) starts from _arrive, which knows how the bar was opened.
        child: _composerWidget(listenOnStart: false),
      );

  Widget _reply() {
    final text = _replyText;
    return Padding(
      key: const ValueKey('reply'),
      padding: const EdgeInsets.fromLTRB(18, 14, 10, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                // A long answer scrolls inside the glass instead of pushing the rest off.
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: _screenDp * 0.42),
                  child: SingleChildScrollView(
                    child: Text(
                      text.isEmpty ? 'Done.' : text,
                      style: _s.chat.isNotEmpty && _s.chat.last.role == 'error'
                          ? TextStyle(fontSize: 15, height: 1.45, color: Orbit.rose)
                          : Orbit.voice.copyWith(fontSize: 16.5),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconCircle(icon: Ic.close, size: 34, tooltip: 'Close', onTap: _close),
            ],
          ),
          // It asked you something: tap an answer, say it, or type your own.
          if (_s.choices.isNotEmpty && !_s.running)
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in _s.choices) _Choice(label: c, onTap: () => _send(c, false)),
                  _Choice(label: 'Other…', quiet: true, onTap: () => _composer.currentState?.focus()),
                ],
              ),
            ),
          Padding(padding: const EdgeInsets.only(bottom: 10), child: _composerWidget(listenOnStart: false)),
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
                style: TextStyle(color: Orbit.ink, fontSize: 14.5),
              ),
            ),
            IconCircle(icon: Ic.close, size: 34, tooltip: 'Close', onTap: _close),
          ],
        ),
      );
}

/// Reports its child's laid-out size after every layout (the bar's window follows it).
class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSizeReporter(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderSizeReporter renderObject) => renderObject.onSize = onSize;
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onSize);

  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size == _last) return;
    _last = size;
    final s = size;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
  }
}

/// One of its options, as a button on the glass.
class _Choice extends StatelessWidget {
  const _Choice({required this.label, required this.onTap, this.quiet = false});

  final String label;
  final VoidCallback onTap;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: quiet ? Orbit.spaceHigh : Orbit.glass,
          borderRadius: BorderRadius.circular(Orbit.radiusSmall),
          border: Border.all(color: Orbit.hairline),
        ),
        child: Text(label, style: TextStyle(color: quiet ? Orbit.inkSoft : Orbit.ink, fontSize: 14, fontWeight: FontWeight.w500)),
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
    // The glass itself (the bent, frosted app behind, the rim light) is drawn
    // natively under this view, the same as the island. Here: only the glow
    // that brightens while you talk.
    return ClipRRect(
        borderRadius: BorderRadius.circular(_r),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Vellum: the paper itself is drawn natively; while you talk it takes a woad wash.
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              color: listening ? Orbit.violet.withValues(alpha: 0.06) : Colors.transparent,
            ),
            child,
          ],
        ),
    );
  }
}

// ignore: unused_element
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
