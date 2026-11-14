import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'core_api.dart';
import 'screens/assistant_screen.dart';
import 'ui/composer.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// The power-button sheet: one glass bar over whatever you're doing. No
/// history, just the input; the mic starts by itself and stops after 5 s of
/// silence. Say it (sends when you stop) or type and send; then it steps aside
/// so Pasiphae can work on the app you were in.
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

class QuickAssist extends StatefulWidget {
  const QuickAssist({super.key, this.api = const CoreApi()});

  final CoreApi api;

  @override
  State<QuickAssist> createState() => _QuickAssistState();
}

class _QuickAssistState extends State<QuickAssist> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _composer = GlobalKey<ComposerState>();
  AssistantSession get _s => AssistantSession.instance;
  bool _away = false;
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _s.api = widget.api;
    _s.reload();
    _s.addListener(_changed);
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
      if (!_s.running) {
        _input.clear();
        final c = _composer.currentState;
        if (c != null && !c.listening) c.listen();
      }
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _send(String text) async {
    _s.send(text);
    // A beat to show it was heard, then step aside so Pasiphae can see your app.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await widget.api.moveToBack();
  }

  @override
  Widget build(BuildContext context) {
    final acct = Account.instance;
    final ready = acct.hosted && acct.signedIn && acct.config?.assistant == true;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _Glass(
        listening: _listening,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
          child: Center(
            child: ready
                ? Composer(
                    key: _composer,
                    controller: _input,
                    running: _s.running,
                    runningHint: _s.step,
                    listenOnStart: !_s.running,
                    bare: true,
                    maxLines: 1,
                    leading: const LogoMark(size: 30),
                    onSend: _send,
                    onStop: _s.stop,
                    onListening: (on) => setState(() => _listening = on),
                  )
                : Row(
                    children: [
                      const LogoMark(size: 30),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          acct.signedIn ? 'The assistant isn’t switched on yet.' : 'Open Pasiphae and sign in to ask from anywhere.',
                          style: const TextStyle(color: Orbit.ink, fontSize: 14.5),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          widget.api.close();
                        },
                        child: const Text('Close', style: TextStyle(color: Orbit.ink)),
                      ),
                    ],
                  ),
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
            // Sheen: light falling across the top of the pane.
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
            // Specular hotspot near the top-left corner.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(-0.85, -1.4),
                  radius: 0.9,
                  colors: [Color(0x2EFFFFFF), Color(0x00FFFFFF)],
                ),
              ),
            ),
            // Inner glow from below: the moon's color, stronger while listening.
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
    // Bright where the light catches the edge, nearly gone at the sides, a bounce at the bottom-right.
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
    // A thin inner line a pixel in: the glass's thickness.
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
