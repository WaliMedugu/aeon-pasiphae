import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import 'core_api.dart';
import 'screens/assistant_screen.dart';

/// A task started inside the Pasiphae app gets the same island as one started
/// from the power button: while Pasiphae works in another app, the island at the
/// top shows what it's doing and can stop it; when it finishes, it shows how it
/// went. Back in the app, the chat shows all that itself, so the island steps away.
class IslandMirror with WidgetsBindingObserver {
  IslandMirror._();
  static final instance = IslandMirror._();

  static const _core = MethodChannel('pasiphae/core');
  AssistantSession get _s => AssistantSession.instance;

  bool _started = false;
  bool _up = false;
  bool _wasRunning = false;

  void start() {
    if (_started || onPc) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _s.addListener(_sync);
    CoreEvents.on('islandStop', (_) async {
      if (_s.running) _s.stop();
      return null;
    });
    CoreEvents.on('islandClose', (_) async {
      _s.hush();
      return null;
    });
    CoreEvents.on('islandContinue', (_) async {
      if (!_s.running) _s.send('continue');
      return null;
    });
    CoreEvents.on('islandChoice', (text) async {
      if (!_s.running && text is String) _s.send(text);
      return null;
    });
  }

  bool get _away => WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _hide();
    } else {
      _sync();
    }
  }

  void _sync() {
    final finished = _wasRunning && !_s.running;
    _wasRunning = _s.running;
    if (!_away) return _hide();
    if (_s.running) {
      final log = [for (final l in _s.log.length > 4 ? _s.log.sublist(_s.log.length - 4) : _s.log) '~${l.text}'];
      _show({'text': _s.step ?? 'On it…', 'state': 'working', 'log': log, 'plan': _s.plan});
    } else if (_up || finished) {
      final last = _s.chat.isNotEmpty ? _s.chat.last : null;
      final error = last == null || last.role == 'error';
      _show({
        'text': _firstLine(last?.text ?? 'Done'),
        'state': error ? 'error' : 'done',
        'log': [if (last != null && last.role != 'user') last.text],
        'plan': _s.plan,
        'canContinue': last != null && (error || last.text.contains('step limit')),
        'choices': _s.choices,
      });
    }
  }

  Future<void> _show(Map<String, Object?> args) async {
    try {
      _up = await _core.invokeMethod<bool>('island', args) ?? false;
    } catch (_) {}
  }

  void _hide() {
    if (!_up) return;
    _up = false;
    _core.invokeMethod('islandHide').ignore();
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
}
