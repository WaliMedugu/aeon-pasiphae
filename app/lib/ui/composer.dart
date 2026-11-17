import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../voice.dart';
import 'icons.dart';
import 'theme.dart';
import 'widgets.dart';

/// Type or talk. While you talk, your words appear as you say them; when you
/// stop, they're sent. Typing waits for you to press send. Used in Ask and in
/// the power-button sheet.
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.controller,
    required this.running,
    required this.onSend,
    required this.onStop,
    this.listenOnStart = false,
    this.autoSendVoice = true,
    this.bare = false,
    this.leading,
    this.maxLines = 5,
    this.runningHint,
    this.onListening,
    this.onLevel,
  });

  final TextEditingController controller;

  /// Pasiphae is working: the button becomes Stop.
  final bool running;
  /// [spoken]: it came from your voice (so the answer can be spoken back).
  final void Function(String text, bool spoken) onSend;
  final VoidCallback onStop;

  /// Start listening as soon as it appears (the power-button sheet).
  final bool listenOnStart;

  /// Send what you said when you stop talking.
  final bool autoSendVoice;

  /// No card of its own: the power-button sheet draws the glass around it.
  final bool bare;
  final Widget? leading;
  final int maxLines;

  /// Shown in the box while Pasiphae works ("Opening WhatsApp…").
  final String? runningHint;

  /// Told when the mic opens and closes (the sheet's glow follows it).
  final ValueChanged<bool>? onListening;

  /// Your voice's loudness while listening, 0..1 (for anything that reacts to it).
  final ValueChanged<double>? onLevel;

  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> {
  static const _silence = Duration(seconds: 4);

  bool _listening = false;
  double _level = 0;
  bool _sentThisTake = false;

  /// You stopped the take yourself: keep the words to edit, don't send.
  bool _keep = false;
  Timer? _silenceTimer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    if (widget.listenOnStart) WidgetsBinding.instance.addPostFrameCallback((_) => listen());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    _silenceTimer?.cancel();
    if (_listening) Voice.instance.cancel();
    _focus.dispose();
    super.dispose();
  }

  bool get listening => _listening;

  final _focus = FocusNode();

  /// Put the cursor in the box (keyboard up) to type.
  void focus() {
    if (_listening) Voice.instance.cancel();
    setState(() => _listening = false);
    _focus.requestFocus();
  }

  void _onText() => setState(() {});

  void _send({bool spoken = false}) {
    final text = widget.controller.text.trim();
    if (text.isEmpty || widget.running) return;
    HapticFeedback.lightImpact();
    widget.controller.clear();
    widget.onSend(text, spoken);
  }

  /// Start listening, or finish (and send) if already listening.
  Future<void> listen() async {
    if (_listening) {
      await stopKeep();
      return;
    }
    if (widget.running) return;
    final why = await Voice.instance.blocked();
    if (why != null) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(why)));
      return;
    }
    if (!await Voice.instance.init()) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Voice input needs the microphone and Google speech on this phone.')));
      }
      return;
    }
    HapticFeedback.selectionClick();

    // Android restarts its transcript after a pause; keep what came before.
    final before = widget.controller.text.trim();
    var kept = '';
    var segment = '';
    _sentThisTake = false;
    _keep = false;
    setState(() => _listening = true);
    widget.onListening?.call(true);

    // Nothing heard at all in 4 s: stop, so the mic never just hangs open.
    _silenceTimer?.cancel();
    _silenceTimer = Timer(_silence, () {
      if (_listening && segment.isEmpty && kept.isEmpty) {
        Voice.instance.cancel();
        _finish(send: false);
      }
    });

    await Voice.instance.listen(
      onText: (words, done) {
        if (!mounted) return;
        final w = words.trim();
        if (w.isNotEmpty) _silenceTimer?.cancel();
        // Android restarts its transcript after a pause: bank the last segment.
        // (Flux sends the whole turn every time, so nothing to stitch there.)
        if (!Voice.instance.cumulative && segment.isNotEmpty && w.isNotEmpty && !_continues(segment, w)) {
          kept = [kept, segment].where((x) => x.isNotEmpty).join(' ');
        }
        segment = w;
        final text = [before, kept, segment].where((x) => x.isNotEmpty).join(' ');
        widget.controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
        if (done) _finish(send: !_keep);
      },
      onLevel: (l) {
        if (mounted && _listening) setState(() => _level = l);
        widget.onLevel?.call(l);
      },
      onDone: () => _finish(send: !_keep),
      onInterrupted: () => stopKeep(),
    );
  }

  /// The recognizer's partial results grow; a reset starts over with different words.
  static bool _continues(String previous, String next) {
    final a = previous.toLowerCase();
    final b = next.toLowerCase();
    final n = a.length < 6 ? a.length : 6;
    return b.startsWith(a.substring(0, n)) || b.length >= a.length;
  }

  /// Stop listening and leave what was heard in the box, unsent.
  Future<void> stopKeep() async {
    if (!_listening) return;
    _keep = true;
    HapticFeedback.selectionClick();
    await Voice.instance.stop();
  }

  void _finish({required bool send}) {
    _silenceTimer?.cancel();
    if (!mounted) return;
    final wasListening = _listening;
    setState(() {
      _listening = false;
      _level = 0;
    });
    if (wasListening) widget.onListening?.call(false);
    if (send && wasListening && widget.autoSendVoice && !_sentThisTake && widget.controller.text.trim().isNotEmpty) {
      _sentThisTake = true;
      _send(spoken: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasText = widget.controller.text.trim().isNotEmpty;
    final (IconData icon, String label, VoidCallback onTap, Color bg, Color fg) = widget.running
        ? (Ic.stop, 'Stop', widget.onStop, Orbit.amber.withValues(alpha: 0.18), Orbit.amber)
        : _listening
            ? (Ic.stop, 'Stop listening (keeps the words)', listen, Orbit.ink, Orbit.space)
            : hasText
                ? (Ic.send, 'Send', _send, Orbit.ink, Orbit.space)
                : (Ic.mic, 'Speak', listen, widget.bare ? const Color(0x24FFFFFF) : Orbit.glassHigh, Orbit.ink);

    final field = Row(
      children: [
        if (widget.leading != null) ...[widget.leading!, const SizedBox(width: 12)],
        Expanded(
          child: TextField(
            focusNode: _focus,
            controller: widget.controller,
            minLines: 1,
            maxLines: widget.maxLines,
            enabled: !widget.running,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            // Tapping in to edit stops the mic and keeps what you said.
            onTap: () {
              if (_listening) stopKeep();
            },
            style: const TextStyle(color: Orbit.ink, fontSize: 16, height: 1.35),
            decoration: InputDecoration(
              hintText: widget.running ? (widget.runningHint ?? 'Working…') : (_listening ? 'Listening…' : 'Ask Pasiphae anything'),
              // A hint never wraps (it would crowd the pill): one line, cut if needed.
              hintMaxLines: 1,
              hintStyle: TextStyle(color: widget.bare ? const Color(0xB3FFFFFF) : Orbit.inkFaint),
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Semantics(
          button: true,
          label: label,
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: bg,
                border: widget.running ? Border.all(color: Orbit.amber.withValues(alpha: 0.6)) : null,
                // While you talk the button breathes with your voice.
                boxShadow: _listening ? [BoxShadow(color: Orbit.violet.withValues(alpha: 0.35 + _level * 0.5), blurRadius: 10 + _level * 18, spreadRadius: _level * 5)] : null,
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                child: Icon(icon, key: ValueKey(icon), size: 21, color: fg),
              ),
            ),
          ),
        ),
      ],
    );

    if (widget.bare) return field;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        boxShadow: _listening ? [BoxShadow(color: Orbit.violet.withValues(alpha: 0.25 + _level * 0.45), blurRadius: 18 + _level * 26, spreadRadius: -2 + _level * 4)] : null,
      ),
      child: GlassCard(
        radius: 30,
        tint: _listening ? Orbit.violet : null,
        padding: const EdgeInsets.fromLTRB(20, 4, 6, 4),
        child: field,
      ),
    );
  }
}
