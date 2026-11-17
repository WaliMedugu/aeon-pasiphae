import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'core_api.dart';
import 'engine.dart';
import 'ui/composer.dart';
import 'ui/orb.dart';
import 'ui/theme.dart';

/// The PC's answer to holding the phone's side button: press Ctrl+Shift+Space
/// anywhere and your screen falls softly out of focus, Pasiphae rises in the
/// middle, and you say or type what you want. The moment you send, this gets
/// out of the way (Pasiphae may need the very windows it was covering) and the
/// island at the top of the screen carries on: steps while it works, then the
/// answer.
///
/// It's a small second copy of the app ("pasiphae.exe --summon") that the engine
/// keeps loaded but hidden, so it appears at once. Hidden, it does nothing.
class SummonApp extends StatelessWidget {
  const SummonApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pasiphae',
      debugShowCheckedModeBanner: false,
      theme: Orbit.theme(),
      home: const _Summon(),
    );
  }
}

class _Summon extends StatefulWidget {
  const _Summon();

  @override
  State<_Summon> createState() => _SummonState();
}

class _SummonState extends State<_Summon> with TickerProviderStateMixin {
  final _text = TextEditingController();
  final _voice = AudioPlayer();
  // The light around the screen's edge: always turning while it's up.
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(seconds: 9));
  late final AnimationController _in = AnimationController(vsync: this, duration: const Duration(milliseconds: 380));
  bool _up = false; // on screen right now
  bool _listening = false;
  bool _thinking = false; // waiting for the answer
  bool _speaking = false;
  String? _reply; // the last answer, shown under the reactor
  StreamSubscription<AssistantEvent>? _run;
  int _round = 0; // a fresh bar (and a fresh microphone) each time it's summoned
  Uint8List? _sharp, _soft;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  @override
  void dispose() {
    _voice.dispose();
    _spin.dispose();
    _in.dispose();
    _text.dispose();
    super.dispose();
  }

  /// Sits here, hidden, until the engine says the hotkey was pressed.
  Future<void> _wait() async {
    while (mounted) {
      Object? wanted;
      try {
        wanted = await Engine.call('awaitSummon');
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 3)); // engine restarting
        continue;
      }
      if (wanted is! Map) continue; // nothing yet: ask again
      await _rise('${wanted['backdrop'] ?? ''}');
    }
  }

  Future<void> _rise(String backdrop) async {
    Uint8List? sharp, soft;
    if (backdrop.isNotEmpty) {
      try {
        sharp = await File('$backdrop\\sharp.jpg').readAsBytes();
        soft = await File('$backdrop\\soft.jpg').readAsBytes();
      } catch (_) {}
    }
    try {
      Account.instance.adoptPc(await const CoreApi().status());
    } catch (_) {}
    if (!mounted) return;
    _text.clear();
    _in.value = 0;
    setState(() {
      _reply = null;
      _thinking = false;
      _speaking = false;
      _sharp = sharp;
      _soft = soft;
      _listening = false;
      _round++;
      _up = true;
    });
    // Have the first picture decoded before the window is shown, so it appears
    // already looking like your desktop (no flash).
    if (sharp != null && mounted) await precacheImage(MemoryImage(sharp), context);
    try {
      await Engine.call('summonShow');
    } catch (_) {}
    _voice.stop().ignore(); // a new question cuts off the last answer
    _spin.repeat();
    _in.forward();
  }

  /// Fade out and hide (a click outside, Esc, or Pasiphae starting work).
  /// A conversation stays up; it only goes when you're done with it.
  Future<void> _sink() async {
    if (!_up) return;
    _voice.stop().ignore();
    await _in.reverse();
    _hideWindow();
    _spin.stop();
    if (mounted) setState(() => _up = false); // also lets go of the microphone
  }

  Future<void> _send(String text, bool spoken) async {
    final q = text.trim();
    if (q.isEmpty || !_up) return;
    _voice.stop().ignore();
    setState(() {
      _thinking = true;
      _reply = null;
    });
    String? reply, speech;
    String? problem;
    var working = false; // it started using the PC or phone
    await _run?.cancel();
    // Asked out loud: answered out loud (as on the phone).
    _run = Account.instance.ask([ChatTurn('user', q)], surface: 'pc', speak: spoken).listen(
      (e) async {
        switch (e) {
          case AssistantStep(:final text):
            // It's going to act: get out of its way, the island takes over.
            if (!working) {
              working = true;
              await _sink();
            }
            _island(text, 'working');
          case AssistantThought(:final text) when working:
            _island(text, 'working');
          case AssistantReply(:final text, speech: final s):
            reply = text;
            speech = s;
          case AssistantError(:final message):
            problem = message;
          default:
        }
      },
      onDone: () async {
        if (working) {
          _island(problem ?? reply ?? 'Done.', problem == null ? 'done' : 'error');
          if (spoken && reply != null && problem == null) _say(reply!, speech);
          return;
        }
        // Just talking: answer here, and keep the conversation open.
        if (!mounted || !_up) return;
        setState(() {
          _thinking = false;
          _reply = problem ?? reply ?? '';
        });
        if (spoken && reply != null && problem == null) {
          await _say(reply!, speech);
          // Your turn again: the microphone reopens, like on the phone.
          if (mounted && _up) setState(() => _round++);
        }
      },
      onError: (_) {
        if (mounted && _up) {
          setState(() {
            _thinking = false;
            _reply = 'Something went wrong. Try again.';
          });
        }
      },
    );
  }

  /// Pasiphae's voice: streamed as the server makes it, at your chosen speed.
  Future<void> _say(String text, String? speech) async {
    try {
      // Windows stutters when it plays a voice that's still arriving: fetch it whole, then play.
      Uint8List? audio;
      if (speech != null) {
        final client = HttpClient();
        try {
          final res = await (await client.getUrl(Uri.parse('${Account.instance.relay}$speech'))).close().timeout(const Duration(seconds: 20));
          if (res.statusCode == 200) {
            final b = BytesBuilder(copy: false);
            await for (final chunk in res) {
              b.add(chunk);
            }
            audio = b.takeBytes();
          }
        } finally {
          client.close();
        }
      }
      audio ??= await Account.instance.speak(text);
      if (audio == null || audio.isEmpty) return;
      if (mounted) setState(() => _speaking = true);
      await _voice.play(BytesSource(audio, mimeType: 'audio/mpeg'));
      await _voice.onPlayerComplete.first.timeout(const Duration(seconds: 90));
    } catch (_) {
      // No sound device, or the voice couldn't be fetched: the words are still shown.
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  /// Shows a line on the island at the top of the screen (the engine draws it).
  Future<void> _island(String text, String state) async {
    try {
      await Engine.call('island', {'text': text, 'state': state});
    } catch (_) {
      // No engine, no island: the task itself still runs.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_up) return const ColoredBox(color: Orbit.space);
    final fade = CurvedAnimation(parent: _in, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    final sharp = _sharp, soft = _soft;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _sink},
      child: Focus(
        autofocus: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _sink, // click anywhere outside to put it away
          child: AnimatedBuilder(
            animation: fade,
            builder: (context, child) => Stack(
              fit: StackFit.expand,
              children: [
                // Your screen as it was, melting into a soft, dusky version of itself.
                if (sharp != null) Image.memory(sharp, fit: BoxFit.fill, gaplessPlayback: true) else const ColoredBox(color: Orbit.space),
                if (soft != null) Opacity(opacity: fade.value, child: Image.memory(soft, fit: BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.medium)),
                ColoredBox(color: Color.lerp(Colors.transparent, const Color(0x9909090B), fade.value)!),
                // The same living light the phone wears while Pasiphae is with you.
                IgnorePointer(
                  child: Opacity(
                    opacity: fade.value,
                    child: AnimatedBuilder(
                      animation: _spin,
                      builder: (context, _) => CustomPaint(painter: _EdgeLight(_spin.value, _listening || _thinking || _speaking ? 1 : 0.55)),
                    ),
                  ),
                ),
                Opacity(
                  opacity: fade.value,
                  child: Transform.translate(offset: Offset(0, 16 * (1 - fade.value)), child: child),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Center(
                child: GestureDetector(
                  onTap: () {}, // taps on Pasiphae itself don't dismiss
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PresenceOrb(state: _listening || _thinking ? OrbState.acting : OrbState.ready, size: 230),
                        // The answer, when it's just a conversation.
                        AnimatedSize(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          child: _reply == null || _reply!.isEmpty
                              ? const SizedBox(height: 14)
                              : Padding(
                                  padding: const EdgeInsets.fromLTRB(24, 6, 24, 22),
                                  child: Text(
                                    _reply!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: Orbit.ink, fontSize: 20, height: 1.4, fontWeight: FontWeight.w400),
                                  ),
                                ),
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xE6131316),
                            borderRadius: BorderRadius.circular(30),
                            border: Border.all(color: Orbit.hairline),
                            boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 40, offset: Offset(0, 18))],
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(22, 8, 10, 8),
                            child: Composer(
                              key: ValueKey(_round),
                              controller: _text,
                              running: false,
                              onSend: _send,
                              onStop: () {},
                              listenOnStart: true,
                              bare: true,
                              maxLines: 3,
                              runningHint: _thinking ? 'Thinking…' : null,
                              onListening: (on) {
                                if (mounted) setState(() => _listening = on);
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text('Enter to send  ·  Esc to close', style: TextStyle(color: Color(0x99FFFFFF), fontSize: 13)),
                        const SizedBox(height: 90),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The phone's aura, around the whole screen: a slowly turning
/// violet → mint → gold → rose light, with a soft glow from stacked strokes.
/// [energy] lifts it while you're talking.
class _EdgeLight extends CustomPainter {
  _EdgeLight(this.turn, this.energy);
  final double turn;
  final double energy;

  static const _colors = [Color(0xFF9B8CFF), Color(0xFF5EF2C0), Color(0xFFFFD58A), Color(0xFFFF9BD5), Color(0xFF9B8CFF)];

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shader = SweepGradient(colors: _colors, transform: GradientRotation(turn * 2 * math.pi)).createShader(rect);
    // Widths in screen pixels, kept thin like the PC halo.
    const widths = [9.0, 5.0, 2.5, 1.2];
    const alphas = [0.10, 0.18, 0.32, 0.9];
    for (var i = 0; i < widths.length; i++) {
      final a = alphas[i] * (0.6 + 0.4 * energy);
      // The colours come from the turning gradient; each layer is laid on at its own strength.
      canvas.saveLayer(rect, Paint()..color = Color.fromRGBO(255, 255, 255, a.clamp(0.0, 1.0)));
      canvas.drawRect(
        rect.deflate(widths[i] / 2),
        Paint()
          ..shader = shader
          ..style = PaintingStyle.stroke
          ..strokeWidth = widths[i] * (0.8 + 0.4 * energy),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_EdgeLight old) => old.turn != turn || old.energy != energy;
}

// ── hiding our own window (no plugin needed: two Windows calls) ──

typedef _FindC = IntPtr Function(Pointer<Utf16>, Pointer<Utf16>);
typedef _FindD = int Function(Pointer<Utf16>, Pointer<Utf16>);
typedef _ShowC = Int32 Function(IntPtr, Int32);
typedef _ShowD = int Function(int, int);

void _hideWindow() {
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final find = user32.lookupFunction<_FindC, _FindD>('FindWindowW');
    final show = user32.lookupFunction<_ShowC, _ShowD>('ShowWindow');
    final title = 'Pasiphae Summon'.toNativeUtf16();
    final hwnd = find(nullptr, title);
    calloc.free(title);
    if (hwnd != 0) show(hwnd, 0);
  } catch (_) {
    // Worst case it stays up and Esc or the hotkey puts it away.
  }
}
