import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:audioplayers/audioplayers.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/composer.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'onboarding.dart';
import '../ui/icons.dart';

/// Ask Pasiphae: the built-in assistant. You type; it uses the phone the same
/// way Claude does over MCP, and you watch each step go by.
class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key, required this.api, required this.status, required this.bottomSpace});

  final CoreApi api;
  final CoreStatus? status;

  /// Room to leave under the composer for the floating nav.
  final double bottomSpace;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

/// The conversation and the run in progress. Lives outside the screen so a run
/// keeps going when you switch tabs or leave the app to watch it work.
/// One line of a run's story: an action, or the model's own note.
class RunLine {
  const RunLine(this.text, {required this.thought});
  final String text;
  final bool thought;
}

class AssistantSession extends ChangeNotifier {
  AssistantSession._();
  static final instance = AssistantSession._();

  CoreApi api = const CoreApi();
  late final List<ChatTurn> chat = Account.instance.loadChat();
  StreamSubscription<AssistantEvent>? _run;
  String? step;
  int steps = 0;

  /// This run so far, newest last: what it did and what it said it was thinking.
  final List<RunLine> log = [];

  /// Its own plan for a long job (empty for short tasks).
  List<String> plan = const [];

  /// It asked you something: options to tap (cleared when you answer).
  List<String> choices = const [];
  String? quota;

  /// Free requests left today (known after the first one).
  int? left;

  bool get running => _run != null || _remoteId != null;

  /// A task the server is still running that this app didn't start (it was
  /// restarted or updated mid-task). Followed by polling, stoppable like any run.
  String? _remoteId;
  Timer? _remotePoll;

  /// Is a task still running from before? Then follow it (true) instead of starting fresh.
  Future<bool> adoptRemoteRun() async {
    if (running) return true;
    final r = await Account.instance.activeRun();
    if (r == null || running) return false;
    _remoteId = '${r['id']}';
    _runId = _remoteId;
    step = '${r['step'] ?? 'Working…'}';
    log.clear();
    plan = const [];
    choices = const [];
    notifyListeners();
    _remotePoll?.cancel();
    _remotePoll = Timer.periodic(const Duration(seconds: 3), (_) async {
      final now = await Account.instance.activeRun();
      if (_remoteId == null) return;
      if (now == null || '${now['id']}' != _remoteId) {
        // It finished (its answer arrives as a notification); pick up the chat.
        _remotePoll?.cancel();
        _remoteId = null;
        await reload();
        _ended();
        return;
      }
      final s = '${now['step'] ?? ''}';
      if (s.isNotEmpty && s != step) {
        step = s;
        notifyListeners();
      }
    });
    return true;
  }
  /// Off in the power-button sheet: its island shows the answer instead.
  bool notify = true;

  bool get _away => notify && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  /// Where requests come from ('app' or 'sheet': the sheet asks for shorter answers).
  String surface = 'app';
  bool _speakReply = false;
  String? _runId;

  /// Called when a spoken answer finishes playing (the sheet listens again).
  VoidCallback? onSpokenDone;
  final _player = AudioPlayer();

  /// The last request was said out loud (so a spoken answer turns into a conversation).
  bool askedAloud = false;

  /// [spoken]: you said it out loud, so Pasiphae answers out loud too.
  /// [speakReply]: answer out loud anyway (the power-button bar always does).
  void send(String text, {bool spoken = false, bool? speakReply}) {
    askedAloud = spoken;
    _speakReply = speakReply ?? spoken;
    final msg = text.trim();
    if (msg.isEmpty || running) return;
    chat.add(ChatTurn('user', msg));
    step = 'Thinking…';
    steps = 0;
    log.clear();
    plan = const [];
    choices = const [];
    notifyListeners();
    _run = Account.instance.ask(List.of(chat), surface: surface, speak: _speakReply).listen(
          _onEvent,
          onDone: _ended,
          onError: (Object _) => _fail('Something went wrong. Try again.'),
          cancelOnError: true,
        );
  }

  void _onEvent(AssistantEvent e) {
    switch (e) {
      case AssistantRun(:final id):
        _runId = id;
        return;
      case AssistantStep(:final text):
        // Once it has said what it's doing, that stays the headline (not clicks).
        if (log.isEmpty) step = text;
        steps++;
      case AssistantPlan(steps: final p):
        plan = p;
      case AssistantChoices(:final options):
        choices = options;
      case AssistantThought(:final text):
        if (text.isNotEmpty) {
          step = text;
          log.add(RunLine(text, thought: true));
        }
      case AssistantReply(:final text, :final speech):
        // Out loud when you asked out loud, or when it's working in another app
        // and you'd otherwise never know it finished.
        if (_speakReply || _away) _say(text, speech);
        chat.add(ChatTurn('assistant', text));
        Account.instance.saveChat(chat);
        if (_away) api.notifyReply(text);
      case AssistantError(:final message):
        _fail(message);
        return;
      case AssistantDone(:final used, :final limit):
        if (limit > 0) {
          left = (limit - used).clamp(0, limit);
          quota = '$left of $limit left today';
        }
    }
    notifyListeners();
  }

  Future<void> _say(String text, [String? speech]) async {
    // Never talk over a call; on silent, only speak into headphones.
    try {
      final a = await api.audioState();
      if (a.inCall || (a.silent && !a.headphones)) {
        onSpokenDone?.call();
        return;
      }
    } catch (_) {}
    // Streamed: the server started the voice with the answer; play as it arrives.
    final Source source;
    if (speech != null) {
      source = UrlSource('${Account.instance.relay}$speech', mimeType: 'audio/mpeg');
    } else {
      final audio = await Account.instance.speak(text);
      if (audio == null) return;
      source = BytesSource(audio, mimeType: 'audio/mpeg');
    }
    // Music dips under Pasiphae's voice instead of stopping.
    await _player.setAudioContext(AudioContext(
      android: const AudioContextAndroid(
        contentType: AndroidContentType.speech,
        usageType: AndroidUsageType.assistant,
        audioFocus: AndroidAudioFocus.gainTransientMayDuck,
      ),
    ));
    try {
      await _player.play(source);
      await _player.onPlayerComplete.first.timeout(const Duration(seconds: 60));
      onSpokenDone?.call();
    } catch (_) {}
  }

  void _fail(String message) {
    chat.add(ChatTurn('error', message));
    if (_away) api.notifyReply(message);
    _ended();
  }

  void _ended() {
    _run = null;
    step = null;
    notifyListeners();
  }

  /// Closing the connection stops the run on the server too.
  void stop() {
    final id = _runId;
    if (id != null) Account.instance.stopRun(id);
    _run?.cancel();
    _remotePoll?.cancel();
    _remoteId = null;
    chat.add(const ChatTurn('error', 'Stopped.'));
    _ended();
  }

  /// Pick up what was said in the power-button sheet (it saves the same chat).
  Future<void> reload() async {
    if (running) return;
    await Account.instance.refreshPrefs();
    if (running) return;
    chat
      ..clear()
      ..addAll(Account.instance.loadChat());
    notifyListeners();
  }

  void clear() {
    Account.instance.forgetChat();
    chat.clear();
    Account.instance.saveChat(chat);
    notifyListeners();
  }
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  AssistantSession get _s => AssistantSession.instance;

  static const _suggestions = [
    'What’s on my screen?',
    'Summarize my unread notifications',
    'Open YouTube and search for lo-fi music',
    'Turn on Do Not Disturb',
  ];

  @override
  void initState() {
    super.initState();
    _s.api = widget.api;
    _s.reload();
    _s.addListener(_changed);
    _toBottom(jump: true);
  }

  @override
  void dispose() {
    _s.removeListener(_changed);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _toBottom();
  }

  void _send([String? text, bool spoken = false]) {
    final msg = text ?? _input.text;
    if (msg.trim().isEmpty || _s.running) return;
    HapticFeedback.lightImpact();
    _input.clear();
    _s.send(msg, spoken: spoken);
  }

  void _toBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      jump ? _scroll.jumpTo(end) : _scroll.animateTo(end, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    });
  }

  @override
  Widget build(BuildContext context) {
    final acct = Account.instance;
    final blocker = _blocker(acct);
    final chat = _s.chat;
    final running = _s.running;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 12, 0),
          child: ScreenTitle(
            'Ask',
            subtitle: _s.quota ?? 'Pasiphae uses your phone for you',
            trailing: chat.isEmpty || running
                ? null
                : IconButton(tooltip: 'Clear chat', onPressed: _s.clear, icon: const Icon(Ic.broom, color: Orbit.inkFaint)),
          ),
        ),
        Expanded(
          child: blocker ??
              (chat.isEmpty && !running
                  ? _Empty(onPick: _send, suggestions: _suggestions)
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                      children: [
                        for (final m in chat) _Bubble(turn: m),
                        if (running) _Working(step: _s.step ?? 'Thinking…', steps: _s.steps),
                      ],
                    )),
        ),
        if (blocker == null)
          Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, widget.bottomSpace + 8),
            child: Composer(
              controller: _input,
              running: running,
              onSend: (t, spoken) => _send(t, spoken),
              onStop: () {
                HapticFeedback.mediumImpact();
                _s.stop();
              },
            ),
          ),
      ],
    );
  }

  /// What stands between you and asking, if anything.
  Widget? _blocker(Account acct) {
    if (!acct.hosted) {
      return _Notice(
        icon: Ic.graph,
        title: 'Use your Claude app',
        body: 'This phone is linked to a private Pasiphae server without the built-in assistant. Ask Claude (with the Pasiphae connector) instead.',
      );
    }
    if (!acct.signedIn) {
      return _Notice(
        icon: Ic.user,
        title: 'Sign in to ask',
        body: 'The assistant runs on your Pasiphae account. It takes a minute and no password.',
        action: 'Sign in',
        onAction: () => showOnboarding(context, widget.api, start: OnboardingStep.account),
      );
    }
    if (acct.config?.assistant != true) {
      return const _Notice(
        icon: Ic.hourglass,
        title: 'Not switched on yet',
        body: 'The assistant isn’t enabled on this server yet. Your own Claude works in the meantime.',
      );
    }
    if (widget.status != null && !widget.status!.serviceOn) {
      return _Notice(
        icon: Ic.eyeOff,
        title: 'Pasiphae is asleep',
        body: 'Turn it on in Accessibility settings so it can see and tap.',
        action: 'Open settings',
        onAction: widget.api.openAccessibilitySettings,
      );
    }
    return null;
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onPick, required this.suggestions});

  final ValueChanged<String> onPick;
  final List<String> suggestions;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
      children: [
        const Center(child: PresenceOrb(state: OrbState.ready, size: 150)),
        const SizedBox(height: 4),
        Text('What should I do?', style: t.titleLarge, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text('I can read, tap, type and scroll in your apps. Anything that sends waits for your OK.', style: t.bodyMedium, textAlign: TextAlign.center),
        const SizedBox(height: 22),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            for (final s in suggestions)
              ActionChip(
                label: Text(s),
                onPressed: () => onPick(s),
                backgroundColor: Orbit.glass,
                side: const BorderSide(color: Orbit.hairline),
                labelStyle: const TextStyle(color: Orbit.ink, fontSize: 13),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              ),
          ],
        ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.turn});

  final ChatTurn turn;

  @override
  Widget build(BuildContext context) {
    final mine = turn.role == 'user';
    final error = turn.role == 'error';
    final color = mine ? Orbit.violet : (error ? Orbit.rose : Colors.white);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.8),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: mine ? 0.22 : (error ? 0.10 : 0.06)),
            border: Border.all(color: color.withValues(alpha: mine ? 0.35 : 0.14)),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(20),
              topRight: const Radius.circular(20),
              bottomLeft: Radius.circular(mine ? 20 : 6),
              bottomRight: Radius.circular(mine ? 6 : 20),
            ),
          ),
          child: SelectableText(
            turn.text,
            style: TextStyle(color: error ? Orbit.rose : Orbit.ink, fontSize: 15, height: 1.4),
          ),
        ),
      ),
    );
  }
}

/// The live line while it works: the current step, and how many so far.
class _Working extends StatelessWidget {
  const _Working({required this.step, required this.steps});

  final String step;
  final int steps;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 10),
      child: Row(
        children: [
          const SizedBox(width: 26, height: 26, child: PresenceOrb(state: OrbState.acting, size: 26)),
          const SizedBox(width: 10),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Text(step, key: ValueKey(step), style: const TextStyle(color: Orbit.inkSoft, fontSize: 14)),
            ),
          ),
          if (steps > 1) Text('$steps steps', style: const TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.title, required this.body, this.action, this.onAction});

  final IconData icon;
  final String title;
  final String body;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 60, 28, 120),
      children: [
        Icon(icon, size: 54, color: Orbit.violet),
        const SizedBox(height: 16),
        Text(title, style: t.headlineSmall, textAlign: TextAlign.center),
        const SizedBox(height: 10),
        Text(body, style: t.bodyLarge, textAlign: TextAlign.center),
        if (action != null) ...[
          const SizedBox(height: 24),
          FilledButton(onPressed: onAction, child: Text(action!)),
        ],
      ],
    );
  }
}
