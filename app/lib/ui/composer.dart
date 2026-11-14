import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../voice.dart';
import 'icons.dart';
import 'theme.dart';
import 'widgets.dart';

/// Type or talk. While you talk, your words appear as you say them; when you
/// stop, they're sent (voice), or you press send (typing). Used in Ask and in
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
    this.autofocus = false,
  });

  final TextEditingController controller;

  /// Pasiphae is working: the button becomes Stop.
  final bool running;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  /// Start listening as soon as it appears (the power-button sheet).
  final bool listenOnStart;

  /// Send what you said when you stop talking.
  final bool autoSendVoice;
  final bool autofocus;

  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> {
  bool _listening = false;
  double _level = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    if (widget.listenOnStart) WidgetsBinding.instance.addPostFrameCallback((_) => listen());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    if (_listening) Voice.instance.cancel();
    super.dispose();
  }

  void _onText() => setState(() {});

  void _send() {
    final text = widget.controller.text.trim();
    if (text.isEmpty || widget.running) return;
    HapticFeedback.lightImpact();
    widget.controller.clear();
    widget.onSend(text);
  }

  /// Start (or finish) listening.
  Future<void> listen() async {
    if (_listening) {
      await Voice.instance.stop(); // the final words arrive and are sent
      return;
    }
    if (!await Voice.instance.init()) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Voice input needs the microphone and Google speech on this phone.')));
      }
      return;
    }
    HapticFeedback.selectionClick();
    final before = widget.controller.text.trim();
    setState(() => _listening = true);
    await Voice.instance.listen(
      onText: (words, done) {
        if (!mounted) return;
        final text = before.isEmpty ? words : '$before $words';
        widget.controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
        if (done) {
          setState(() => _listening = false);
          if (widget.autoSendVoice && words.trim().isNotEmpty) _send();
        }
      },
      onLevel: (l) {
        if (mounted) setState(() => _level = ((l + 2) / 12).clamp(0.0, 1.0));
      },
      onDone: () {
        if (mounted) setState(() => _listening = false);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasText = widget.controller.text.trim().isNotEmpty;
    final (IconData icon, String label, VoidCallback onTap, Color bg, Color fg) = widget.running
        ? (Ic.stop, 'Stop', widget.onStop, Orbit.amber.withValues(alpha: 0.18), Orbit.amber)
        : _listening
            ? (Ic.waveform, 'Finish speaking', listen, Orbit.ink, Orbit.space)
            : hasText
                ? (Ic.send, 'Send', _send, Orbit.ink, Orbit.space)
                : (Ic.mic, 'Speak', listen, Orbit.glassHigh, Orbit.ink);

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
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: widget.controller,
                autofocus: widget.autofocus,
                minLines: 1,
                maxLines: 5,
                enabled: !widget.running,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                style: const TextStyle(color: Orbit.ink, fontSize: 16, height: 1.35),
                decoration: InputDecoration(
                  hintText: _listening ? 'Listening…' : 'Ask Pasiphae to do something',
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
                  duration: const Duration(milliseconds: 200),
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: bg,
                    border: widget.running ? Border.all(color: Orbit.amber.withValues(alpha: 0.6)) : null,
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    child: Icon(icon, key: ValueKey(icon), size: 21, color: fg),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
