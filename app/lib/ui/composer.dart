import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../voice.dart';
import 'icons.dart';
import 'theme.dart';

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

    final field = TextField(
      focusNode: _focus,
      controller: widget.controller,
      minLines: 1,
      maxLines: widget.maxLines,
      enabled: !widget.running,
      textInputAction: TextInputAction.send,
      textCapitalization: TextCapitalization.sentences,
      onSubmitted: (_) => _send(),
      // Tapping in to edit stops the mic and keeps what you said.
      onTap: () {
        if (_listening) stopKeep();
      },
      style: TextStyle(color: Orbit.ink, fontSize: 16.5, height: 1.4),
      decoration: InputDecoration(
        hintText: widget.running ? (widget.runningHint ?? 'Working…') : (_listening ? 'Listening…' : 'Ask Pasiphae'),
        hintMaxLines: 1,
        hintStyle: TextStyle(color: Orbit.inkFaint),
        filled: false,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
      ),
    );

    // The mic: a bare tool at rest; woad, with a ring that swells with your voice, while it listens.
    final mic = Semantics(
      button: true,
      label: _listening ? 'Stop listening (keeps the words)' : 'Speak',
      child: GestureDetector(
        onTap: widget.running ? null : listen,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _listening ? Orbit.violet : Colors.transparent,
            border: _listening ? Border.all(color: Orbit.violet.withValues(alpha: 0.35), width: 2 + _level * 5) : null,
          ),
          child: Icon(_listening ? Ic.waveform : Ic.mic, size: 22, color: _listening ? Orbit.moon : Orbit.inkSoft),
        ),
      ),
    );

    // Send (woad, rounded square) when there's something to send; Stop while it works.
    final action = widget.running
        ? _Square(icon: Ic.stop, label: 'Stop', fill: Orbit.ink, fg: Orbit.space, onTap: widget.onStop)
        : _Square(icon: Ic.send, label: 'Send', fill: hasText ? Orbit.violet : Orbit.glassHigh, fg: hasText ? Orbit.moon : Orbit.inkFaint, onTap: hasText ? _send : null);

    if (widget.bare) {
      return Row(
        children: [
          if (widget.leading != null) ...[widget.leading!, const SizedBox(width: 10)],
          Expanded(child: field),
          const SizedBox(width: 4),
          if (!widget.running) mic,
          const SizedBox(width: 6),
          action,
        ],
      );
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 8),
      decoration: BoxDecoration(
        color: Orbit.spaceHigh,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _listening ? Orbit.violet.withValues(alpha: 0.5) : Orbit.hairline),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          field,
          const SizedBox(height: 4),
          Row(
            children: [
              if (widget.leading != null) widget.leading!,
              if (!widget.running) Transform.translate(offset: const Offset(-8, 0), child: mic),
              const Spacer(),
              action,
            ],
          ),
        ],
      ),
    );
  }
}

class _Square extends StatelessWidget {
  const _Square({required this.icon, required this.label, required this.fill, required this.fg, this.onTap});

  final IconData icon;
  final String label;
  final Color fill;
  final Color fg;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 38,
          height: 38,
          decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(11)),
          child: Icon(icon, size: 19, color: fg),
        ),
      ),
    );
  }
}
