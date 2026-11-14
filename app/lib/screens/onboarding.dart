import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;
import 'package:url_launcher/url_launcher.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'pair_sheet.dart';

enum OnboardingStep { welcome, account, permissions, connect }

/// First run, start to finish: who you are, what Pasiphae may do, and which AI
/// drives it. Every step can be redone later from Home or Settings.
Future<void> showOnboarding(BuildContext context, CoreApi api, {OnboardingStep start = OnboardingStep.welcome}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 380),
      pageBuilder: (_, _, _) => Onboarding(api: api, start: start),
      transitionsBuilder: (_, anim, _, child) => FadeTransition(opacity: CurvedAnimation(parent: anim, curve: Curves.easeOutCubic), child: child),
    ),
  );
}

class Onboarding extends StatefulWidget {
  const Onboarding({super.key, required this.api, this.start = OnboardingStep.welcome});

  final CoreApi api;
  final OnboardingStep start;

  @override
  State<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends State<Onboarding> {
  late OnboardingStep _step = widget.start;
  CoreStatus? _status;
  Timer? _poll;
  StreamSubscription<void>? _accountSub;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
    _accountSub = Account.instance.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _accountSub?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final s = await widget.api.status();
      if (mounted) setState(() => _status = s);
    } catch (_) {}
  }

  void _go(OnboardingStep step) {
    HapticFeedback.selectionClick();
    setState(() => _step = step);
  }

  void _finish() {
    Account.instance.onboarded = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final page = switch (_step) {
      OnboardingStep.welcome => _Welcome(onNext: () => _go(OnboardingStep.account)),
      OnboardingStep.account => _AccountStep(api: widget.api, status: _status, onNext: () => _go(OnboardingStep.permissions)),
      OnboardingStep.permissions => _PermissionsStep(api: widget.api, status: _status, onNext: () => _go(OnboardingStep.connect)),
      OnboardingStep.connect => _ConnectStep(status: _status, onDone: _finish),
    };
    return Scaffold(
      body: OrbitBackground(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Row(
                  children: [
                    if (_step != OnboardingStep.welcome)
                      IconButton(
                        tooltip: 'Back',
                        onPressed: () => _go(OnboardingStep.values[_step.index - 1]),
                        icon: const Icon(Icons.arrow_back_rounded, color: Orbit.inkSoft),
                      )
                    else
                      const SizedBox(width: 48),
                    Expanded(child: _Dots(index: _step.index, count: OnboardingStep.values.length)),
                    TextButton(onPressed: _finish, child: const Text('Skip', style: TextStyle(color: Orbit.inkFaint))),
                  ],
                ),
              ),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 320),
                  switchInCurve: Curves.easeOutCubic,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: SlideTransition(position: Tween(begin: const Offset(0.04, 0), end: Offset.zero).animate(anim), child: child),
                  ),
                  child: KeyedSubtree(key: ValueKey(_step), child: page),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.index, required this.count});

  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == index ? 22 : 7,
            height: 7,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: i <= index ? Orbit.violet : Orbit.glassHigh,
            ),
          ),
      ],
    );
  }
}

/// Shared page frame: scrollable content, primary button pinned at the bottom.
class _Page extends StatelessWidget {
  const _Page({required this.children, this.button});

  final List<Widget> children;
  final Widget? button;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            children: children,
          ),
        ),
        if (button != null) Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 16), child: button),
      ],
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.onNext});

  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return _Page(
      button: FilledButton(onPressed: onNext, child: const Text('Get started')),
      children: [
        const SizedBox(height: 12),
        const Center(child: PresenceOrb(state: OrbState.ready, size: 230)),
        const SizedBox(height: 8),
        Text('Meet Pasiphae', style: t.displaySmall, textAlign: TextAlign.center),
        const SizedBox(height: 12),
        Text(
          'Ask, and your phone does it: reads your messages, replies, finds things, taps through apps. From here or from Claude, anywhere.',
          style: t.bodyLarge,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        const GlassCard(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(
            children: [
              OrbitRow(dense: true, icon: Icons.front_hand_rounded, iconColor: Orbit.amber, title: 'You approve anything that sends', subtitle: 'Messages, posts and sign-ins wait for your OK.'),
              OrbitRow(dense: true, icon: Icons.lock_rounded, iconColor: Orbit.mint, title: 'Your passwords stay yours', subtitle: 'Password fields, banking and authenticator apps are off limits.'),
              OrbitRow(dense: true, icon: Icons.pause_circle_rounded, title: 'Stop it in one tap', subtitle: 'Pause from the notification, or press volume-down three times.'),
            ],
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────── account ───────────────────────────────

class _AccountStep extends StatefulWidget {
  const _AccountStep({required this.api, required this.status, required this.onNext});

  final CoreApi api;
  final CoreStatus? status;
  final VoidCallback onNext;

  @override
  State<_AccountStep> createState() => _AccountStepState();
}

class _AccountStepState extends State<_AccountStep> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  bool _linking = false;

  /// Linked during this visit: later auth events (token refresh, the link
  /// arriving twice) must not re-pair, which would reset the phone's key.
  bool _linkDone = false;
  bool _reaching = false;
  String? _error;
  StreamSubscription<void>? _sub;

  Account get _acct => Account.instance;

  /// Done when the phone belongs to the signed-in account (hosted), or is paired (private relay).
  bool get _linked => _acct.hosted ? (_acct.signedIn && widget.status?.accountLinked == true) : widget.status?.paired == true;

  @override
  void initState() {
    super.initState();
    if (_acct.config == null) _retry();
    // Google sign-in finishes in the browser and comes back through a link.
    _sub = _acct.changes.listen((_) {
      if (_acct.signedIn && !_linking && !_linked) _link();
    });
    if (_acct.signedIn && !_linked) WidgetsBinding.instance.addPostFrameCallback((_) => _link());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _retry() async {
    setState(() => _reaching = true);
    await _acct.refresh();
    if (mounted) setState(() => _reaching = false);
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } on AuthException catch (e) {
      _error = _friendly(e.message);
    } catch (e) {
      _error = 'Couldn’t reach Pasiphae. Check your connection.';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Supabase's wording, in plain words for the step you're on.
  String _friendly(String m) {
    final l = m.toLowerCase();
    if (l.contains('rate') || l.contains('seconds') || l.contains('too many')) return 'Too many tries. Wait a minute, then try again.';
    if (!_codeSent) {
      if (l.contains('not authorized')) return 'Email sign-up is invite-only during the beta for now. Try again soon.';
      if (l.contains('email')) return 'That email address doesn’t look right. Check it and try again.';
      return m;
    }
    if (l.contains('expired') || l.contains('invalid') || l.contains('token')) return 'That code didn’t work. Check it, or send a new one.';
    return m;
  }

  Future<void> _sendCode() async {
    final email = _email.text.trim();
    if (!email.contains('@') || !email.contains('.')) {
      setState(() => _error = 'Enter your email address.');
      return;
    }
    await _run(() => _acct.sendCode(email));
    if (_error == null && mounted) setState(() => _codeSent = true);
  }

  /// Google: on success the account listener links the phone and moves on.
  Future<void> _google() async {
    var signedIn = false;
    await _run(() async => signedIn = await _acct.signInWithGoogle());
    if (signedIn && _error == null) await _link();
  }

  Future<void> _verify() async {
    if (_busy) return;
    await _run(() => _acct.verifyCode(_email.text, _code.text));
    if (_error == null) await _link();
  }

  Future<void> _link() async {
    if (_linking || _linkDone) return;
    setState(() {
      _linking = true;
      _error = null;
    });
    final err = await _acct.linkPhone(widget.api);
    if (!mounted) return;
    setState(() {
      _linking = false;
      _error = err;
    });
    if (err == null) {
      _linkDone = true;
      HapticFeedback.mediumImpact();
      widget.onNext();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cfg = _acct.config;
    final s = widget.status;

    // Already linked (came back to this step): show who, and move on.
    if (_linked && !_linking) {
      return _Page(
        button: FilledButton(onPressed: widget.onNext, child: const Text('Continue')),
        children: [
          const SizedBox(height: 40),
          const Center(child: Icon(Icons.verified_rounded, size: 64, color: Orbit.mint)),
          const SizedBox(height: 18),
          Text('This phone is linked', style: t.headlineMedium, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(_acct.email ?? s!.relayHost, style: t.bodyLarge, textAlign: TextAlign.center),
        ],
      );
    }

    if (cfg == null) {
      return _Page(
        children: [
          const SizedBox(height: 60),
          if (_reaching) ...[
            const Center(child: CircularProgressIndicator()),
            const SizedBox(height: 18),
            Text('Reaching Pasiphae…', style: t.bodyLarge, textAlign: TextAlign.center),
          ] else ...[
            const Center(child: Icon(Icons.cloud_off_rounded, size: 56, color: Orbit.inkFaint)),
            const SizedBox(height: 16),
            Text('Can’t reach Pasiphae', style: t.headlineSmall, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text('Check your internet connection.', style: t.bodyLarge, textAlign: TextAlign.center),
            const SizedBox(height: 22),
            FilledButton(onPressed: _retry, child: const Text('Try again')),
            const SizedBox(height: 8),
            _OwnRelayButton(api: widget.api, onPaired: widget.onNext),
          ],
        ],
      );
    }

    // The server has no accounts (a private relay): pair with its link instead.
    if (!_acct.hosted) {
      return _Page(
        children: [
          const SizedBox(height: 24),
          Text('Link your phone', style: t.headlineMedium),
          const SizedBox(height: 10),
          Text('This Pasiphae server is private. Pair with the link its owner gave you (npm run setup prints one).', style: t.bodyLarge),
          const SizedBox(height: 24),
          _OwnRelayButton(api: widget.api, onPaired: widget.onNext, primary: true),
        ],
      );
    }

    if (_linking) {
      return _Page(
        children: [
          const SizedBox(height: 80),
          const Center(child: PresenceOrb(state: OrbState.acting, size: 160)),
          const SizedBox(height: 12),
          Text('Linking this phone…', style: t.titleLarge, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(_acct.email ?? '', style: t.bodyMedium, textAlign: TextAlign.center),
        ],
      );
    }

    return _Page(
      children: [
        const SizedBox(height: 18),
        Text(_codeSent ? 'Check your email' : 'Create your account', style: t.headlineMedium),
        const SizedBox(height: 8),
        Text(
          _codeSent
              ? 'We emailed ${_email.text.trim()}. Open it on this phone and tap the link, or type the code if it shows one.'
              : 'Free while Pasiphae is in beta. No password: we email you a sign-in link.',
          style: t.bodyLarge,
        ),
        const SizedBox(height: 26),
        if (!_codeSent) ...[
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _sendCode(),
            style: const TextStyle(color: Orbit.ink, fontSize: 17),
            decoration: const InputDecoration(hintText: 'you@example.com', prefixIcon: Icon(Icons.alternate_email_rounded, color: Orbit.inkFaint)),
          ),
          const SizedBox(height: 14),
          FilledButton(onPressed: _busy ? null : _sendCode, child: _busy ? const _Spinner() : const Text('Email me a sign-in link')),
          if (_acct.google) ...[
            const SizedBox(height: 18),
            const _OrLine(),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: _busy ? null : _google,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(54),
                foregroundColor: Orbit.ink,
                side: const BorderSide(color: Orbit.hairline),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Orbit.radius)),
              ),
              icon: const Text('G', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: Orbit.ink)),
              label: const Text('Continue with Google', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          ],
        ] else ...[
          TextField(
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
            textAlign: TextAlign.center,
            onChanged: (v) {
              if (v.length == 6) _verify();
            },
            onSubmitted: (_) => _verify(),
            style: const TextStyle(color: Orbit.ink, fontSize: 30, letterSpacing: 12, fontFamily: Orbit.mono),
            decoration: const InputDecoration(hintText: '······'),
          ),
          const SizedBox(height: 14),
          FilledButton(onPressed: _busy ? null : _verify, child: _busy ? const _Spinner() : const Text('Sign in')),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: () => setState(() {
                  _codeSent = false;
                  _code.clear();
                  _error = null;
                }),
                child: const Text('Change email'),
              ),
              TextButton(onPressed: _busy ? null : _sendCode, child: const Text('Send a new code')),
            ],
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: t.bodyMedium?.copyWith(color: Orbit.rose)),
          if (_acct.signedIn) TextButton(onPressed: _link, child: const Text('Try linking again')),
        ],
        const SizedBox(height: 28),
        Center(child: _OwnRelayButton(api: widget.api, onPaired: widget.onNext)),
      ],
    );
  }
}

class _OwnRelayButton extends StatelessWidget {
  const _OwnRelayButton({required this.api, required this.onPaired, this.primary = false});

  final CoreApi api;
  final VoidCallback onPaired;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    Future<void> pair() async {
      await showPairSheet(context, api);
      final s = await api.status();
      if (s.paired) onPaired();
    }

    return primary
        ? FilledButton(onPressed: pair, child: const Text('Pair with a link'))
        : TextButton(onPressed: pair, child: const Text('I run my own relay', style: TextStyle(color: Orbit.inkFaint)));
  }
}

class _OrLine extends StatelessWidget {
  const _OrLine();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Expanded(child: Divider()),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text('or', style: Theme.of(context).textTheme.bodySmall)),
        const Expanded(child: Divider()),
      ],
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) =>
      const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Orbit.space));
}

// ───────────────────────────── permissions ─────────────────────────────

class _PermissionsStep extends StatelessWidget {
  const _PermissionsStep({required this.api, required this.status, required this.onNext});

  final CoreApi api;
  final CoreStatus? status;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = status;
    final eyes = s?.serviceOn == true;
    final rows = [
      (eyes, Icons.visibility_rounded, 'Let Pasiphae see and tap', 'Accessibility › Installed apps › Pasiphae › On', 'Open', api.openAccessibilitySettings, true),
      (
        s != null && s.notificationPermission && s.notificationsAllowed,
        Icons.notifications_rounded,
        'Notifications',
        'For approvals, the Pause button and replies',
        'Allow',
        s?.notificationPermission == true ? api.openAppSettings : api.requestNotificationPermission,
        false,
      ),
      (s?.batteryExempt == true, Icons.bolt_rounded, 'Stay reachable', 'Works with the screen off. On Samsung also set Battery › Unrestricted.', 'Allow', api.requestBatteryExemption, false),
      (s?.notificationAccess == true, Icons.mark_chat_read_rounded, 'Read your notifications', 'Reply to messages without opening apps: fastest', 'Open', api.openNotificationAccessSettings, false),
    ];
    final done = rows.where((r) => r.$1).length;
    return _Page(
      button: FilledButton(
        onPressed: eyes ? onNext : null,
        child: Text(eyes ? (done == rows.length ? 'Continue' : 'Continue ($done of ${rows.length})') : 'Turn on the first one to continue'),
      ),
      children: [
        const SizedBox(height: 18),
        Text('Give it hands', style: t.headlineMedium),
        const SizedBox(height: 8),
        Text('Android asks you to switch these on yourself. Each takes a tap; come back here after.', style: t.bodyLarge),
        const SizedBox(height: 22),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
          child: Column(
            children: [
              for (final (ok, icon, title, why, action, onTap, required) in rows)
                OrbitRow(
                  icon: ok ? Icons.check_rounded : icon,
                  iconColor: ok ? Orbit.mint : (required ? Orbit.violet : Orbit.inkSoft),
                  title: title,
                  subtitle: why,
                  trailing: ok
                      ? const Text('On', style: TextStyle(color: Orbit.mint, fontWeight: FontWeight.w600))
                      : TextButton(onPressed: onTap, child: Text(action)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text('Switch greyed out? Settings › Apps › Pasiphae › ⋮ › Allow restricted settings, then try again.', style: t.bodySmall),
      ],
    );
  }
}

// ─────────────────────────────── connect ───────────────────────────────

class _ConnectStep extends StatelessWidget {
  const _ConnectStep({required this.status, required this.onDone});

  final CoreStatus? status;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final acct = Account.instance;
    final cfg = acct.config;
    final mcp = cfg?.mcpUrl ?? '${status?.relayUrl ?? defaultRelay}/mcp';
    final assistant = acct.hosted && cfg?.assistant == true && acct.signedIn;
    return _Page(
      button: FilledButton(onPressed: onDone, child: const Text('Start using Pasiphae')),
      children: [
        const SizedBox(height: 18),
        Text('Choose its brain', style: t.headlineMedium),
        const SizedBox(height: 8),
        Text('Use the assistant built into this app, your own Claude, or both.', style: t.bodyLarge),
        const SizedBox(height: 22),
        GlassCard(
          tint: assistant ? Orbit.violet : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.auto_awesome_rounded, color: Orbit.violet),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Pasiphae Assistant', style: t.titleMedium)),
                  if (assistant) const _Chip('Ready', Orbit.mint),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                assistant
                    ? 'Open the Ask tab and say what you need. Free daily requests during the beta.'
                    : 'Needs a Pasiphae account on a server with the assistant switched on.',
                style: t.bodyMedium,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GlassCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.hub_rounded, color: Orbit.inkSoft),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Your own Claude', style: t.titleMedium)),
                  const _Chip('Optional', Orbit.inkFaint),
                ],
              ),
              const SizedBox(height: 8),
              Text('In Claude: Settings › Connectors › Add custom connector. Paste this, then approve on this phone when it asks.', style: t.bodyMedium),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                decoration: BoxDecoration(color: Orbit.glass, borderRadius: BorderRadius.circular(14), border: Border.all(color: Orbit.hairline)),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(mcp, style: const TextStyle(fontFamily: Orbit.mono, fontSize: 12.5, color: Orbit.ink), maxLines: 2, overflow: TextOverflow.ellipsis),
                    ),
                    IconButton(
                      tooltip: 'Copy',
                      icon: const Icon(Icons.copy_rounded, size: 20, color: Orbit.violet),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: mcp));
                        HapticFeedback.lightImpact();
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied. Paste it in Claude.')));
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => launchUrl(Uri.parse('https://claude.ai/settings/connectors'), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('Open Claude'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, this.color);

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
      child: Text(text, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600)),
    );
  }
}
