import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:audioplayers/audioplayers.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/composer.dart';
import '../ui/mark.dart';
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
    api.clearHalt().ignore(); // a Stop before this no longer applies
    _runId = null;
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

  /// Closed the island: the answer stops being said (and isn't started if it
  /// was still on its way). The voice belongs to the island while it's up.
  bool _hushed = false;

  void hush() {
    _hushed = true;
    _player.stop().ignore();
  }

  Future<void> _say(String text, [String? speech]) async {
    _hushed = false;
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
    if (_hushed) return;
    try {
      // The voice is made at up to 1.2× (faster than that sounds rushed when made);
      // past it, playback speeds up the rest of the way.
      final rate = Account.instance.speechRate;
      await _player.setPlaybackRate(rate > 1.2 ? rate / 1.2 : 1.0);
      await _player.play(source);
      if (_hushed) {
        await _player.stop();
        return;
      }
      await _player.onPlayerComplete.first.timeout(const Duration(seconds: 60));
      if (!_hushed) onSpokenDone?.call();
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

  /// Stop, from the chat or the island: everything halts at once. The phone
  /// first (in-flight taps and typing are cancelled), then the voice, then the
  /// run on the server (by id, or whatever is running if the id hasn't arrived).
  void stop() {
    api.halt().ignore();
    hush();
    Account.instance.stopRun(_runId).ignore();
    _runId = null;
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
    (Ic.eye, 'What’s on my screen?'),
    (Ic.bell, 'Summarize my notifications'),
    (Ic.chat, 'Reply to my last message'),
    (Ic.moon, 'Turn on Do Not Disturb'),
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
    final empty = chat.isEmpty && !running;
    return Column(
      children: [
        Expanded(
          child: blocker ??
              (empty
                  ? _Greeting(name: acct.name, quota: _s.quota)
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      children: [
                        for (final (i, m) in chat.indexed) _Bubble(turn: m, last: i == chat.length - 1 && !running),
                        if (running) _Working(step: _s.step ?? 'Thinking…', steps: _s.steps),
                      ],
                    )),
        ),
        if (blocker == null) ...[
          if (empty) _Suggestions(items: _suggestions, onPick: _send),
          Padding(
            padding: EdgeInsets.fromLTRB(12, 6, 12, 10 + MediaQuery.paddingOf(context).bottom),
            child: Composer(
              controller: _input,
              running: running,
              runningHint: _s.step,
              onSend: (t, spoken) => _send(t, spoken),
              onStop: () {
                HapticFeedback.mediumImpact();
                _s.stop();
              },
            ),
          ),
          if (_s.quota != null && !empty)
            Padding(
              padding: EdgeInsets.only(bottom: 6 + MediaQuery.paddingOf(context).bottom),
              child: Text(_s.quota!, style: TextStyle(fontSize: 12, color: Orbit.inkFaint)),
            ),
        ],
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

/// The empty chat: the mark, and Pasiphae greeting you in its own voice.
class _Greeting extends StatelessWidget {
  const _Greeting({this.name, this.quota});

  final String? name;
  final String? quota;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Crescent(size: 44),
                const SizedBox(height: 18),
                Text(greeting(DateTime.now(), name), style: t.displaySmall?.copyWith(fontSize: 34, height: 1.12), textAlign: TextAlign.center),
                const SizedBox(height: 12),
                Text('Tell me what to do on your phone. Anything that sends waits for your OK.', style: t.bodyLarge, textAlign: TextAlign.center),
                if (quota != null) ...[
                  const SizedBox(height: 14),
                  Text(quota!, style: TextStyle(fontSize: 13, color: Orbit.inkFaint)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How Pasiphae greets you on an empty chat. [name] is your Google display name, if any.
String greeting(DateTime now, String? name) {
  // TODO(human): Pasiphae's greeting, in its voice (see docs/BRAND.md › Voice).
  final first = (name ?? '').trim().split(' ').first;
  return first.isEmpty ? 'What can I do for you?' : 'What can I do for you, $first?';
}

/// Starting points above the composer on an empty chat: one row, scrolls sideways.
class _Suggestions extends StatelessWidget {
  const _Suggestions({required this.items, required this.onPick});

  final List<(IconData, String)> items;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final (icon, text) = items[i];
          return Material(
            color: Orbit.spaceHigh,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Orbit.hairline)),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onPick(text),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Icon(icon, size: 18, color: Orbit.inkSoft),
                    const SizedBox(width: 8),
                    Text(text, style: TextStyle(fontSize: 14, color: Orbit.ink)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Two voices: you speak in a linen bubble set in sans; Pasiphae answers on the
/// page itself, in its serif, with no bubble. Its latest answer gets a quiet
/// action row (copy), the way an answer you might reuse should.
class _Bubble extends StatelessWidget {
  const _Bubble({required this.turn, this.last = false});

  final ChatTurn turn;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final mine = turn.role == 'user';
    final error = turn.role == 'error';
    final width = MediaQuery.sizeOf(context).width;
    if (mine) {
      return Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width * 0.8),
          child: Container(
            margin: const EdgeInsets.only(bottom: 18, top: 6),
            padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
            decoration: BoxDecoration(color: Orbit.nebula, borderRadius: BorderRadius.circular(20)),
            child: SelectableText(turn.text, style: TextStyle(color: Orbit.ink, fontSize: 16, height: 1.45)),
          ),
        ),
      );
    }
    if (error) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 2), child: Icon(Ic.warning, size: 18, color: Orbit.rose)),
            const SizedBox(width: 8),
            Expanded(child: SelectableText(turn.text, style: TextStyle(color: Orbit.rose, fontSize: 15, height: 1.45))),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18, left: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(turn.text, style: Orbit.voice),
          if (last)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Crescent(size: 18),
                  const SizedBox(width: 4),
                  IconCircle(
                    icon: Ic.copy,
                    size: 36,
                    color: Orbit.inkSoft,
                    tooltip: 'Copy',
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: turn.text));
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Copied')));
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// While it works: the crescent boils, and the current step reads in the serif.
class _Working extends StatelessWidget {
  const _Working({required this.step, required this.steps});

  final String step;
  final int steps;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(width: 30, height: 30, child: PresenceOrb(state: OrbState.acting, size: 30)),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: Text(step, key: ValueKey(step), style: Orbit.voice.copyWith(fontSize: 16, color: Orbit.inkSoft, fontStyle: FontStyle.italic)),
                ),
              ),
            ),
            if (steps > 1)
              Padding(
                padding: const EdgeInsets.only(top: 7, left: 8),
                child: Text('$steps steps', style: TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
              ),
          ],
        ),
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
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 40, 16, 40),
      children: [EmptyNote(title: title, body: body, action: action, onAction: onAction)],
    );
  }
}
