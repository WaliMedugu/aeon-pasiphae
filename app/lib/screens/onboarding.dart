import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;
import 'package:url_launcher/url_launcher.dart';

import '../account.dart';
import '../core_api.dart';
import 'pc_link.dart';
import '../ui/mark.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'pair_sheet.dart';
import '../ui/icons.dart';

enum OnboardingStep { welcome, account, permissions, connect }

/// First run, start to finish: who you are, what Pasiphae may do, and which AI
/// drives it. Every step can be redone later from Home or Settings.
Future<void> showOnboarding(BuildContext context, CoreApi api, {OnboardingStep start = OnboardingStep.welcome}) {
  // A computer has one step: link it by approving a number on your phone.
  if (onPc) return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PcLinkScreen(api: api)));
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
      backgroundColor: Orbit.space,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: SizedBox(
                height: 56,
                child: Row(
                  children: [
                    SizedBox(
                      width: 88,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _step == OnboardingStep.welcome
                            ? null
                            : IconCircle(icon: Ic.back, tooltip: 'Back', onTap: () => _go(OnboardingStep.values[_step.index - 1])),
                      ),
                    ),
                    Expanded(child: _Steps(index: _step.index, count: OnboardingStep.values.length)),
                    SizedBox(
                      width: 88,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _finish,
                          style: TextButton.styleFrom(minimumSize: const Size(44, 44), foregroundColor: Orbit.inkSoft),
                          child: const Text('Skip'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: child),
                child: KeyedSubtree(key: ValueKey(_step), child: page),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where you are in the flow: short ink strokes, quiet, with the count read aloud.
class _Steps extends StatelessWidget {
  const _Steps({required this.index, required this.count});

  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Step ${index + 1} of $count',
      excludeSemantics: true,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: 18,
              height: 3,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(2),
                color: i <= index ? Orbit.ink : Orbit.hairline,
              ),
            ),
        ],
      ),
    );
  }
}

/// Shared page frame: the content scrolls; the actions sit below it, never over it.
class _Page extends StatelessWidget {
  const _Page({required this.children, this.button, this.secondary, this.center = false});

  final List<Widget> children;
  final Widget? button;
  final Widget? secondary;

  /// Centre short content in the space above the actions (waiting states).
  final bool center;

  @override
  Widget build(BuildContext context) {
    final hasActions = button != null || secondary != null;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: center && box.maxHeight > 36 ? box.maxHeight - 36 : 0),
                child: Column(
                  mainAxisAlignment: center ? MainAxisAlignment.center : MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
        if (hasActions)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ?button,
                if (secondary != null) ...[const SizedBox(height: 6), secondary!],
              ],
            ),
          ),
      ],
    );
  }
}

/// A step's heading, in Pasiphae's serif, with a short line under it.
class _Heading extends StatelessWidget {
  const _Heading(this.title, this.body, {this.large = false});

  final String title;
  final String body;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(title, style: large ? t.displaySmall : t.headlineMedium)),
        const SizedBox(height: 12),
        Text(body, style: t.bodyLarge),
      ],
    );
  }
}

/// One promise on the welcome page: a bare icon, a line, a sentence.
class _Point extends StatelessWidget {
  const _Point(this.icon, this.title, this.body, {this.color});

  final IconData icon;
  final String title;
  final String body;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 24, color: color ?? Orbit.ink)),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.titleMedium),
                  const SizedBox(height: 3),
                  Text(body, style: t.bodyMedium),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.onNext});

  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    return _Page(
      button: FilledButton(onPressed: onNext, child: const Text('Get started')),
      children: [
        const SizedBox(height: 28),
        const Align(alignment: Alignment.centerLeft, child: Crescent(size: 56)),
        const SizedBox(height: 28),
        const _Heading(
          'Meet Pasiphae',
          'Ask, and your phone does it. It reads your messages, replies, finds things and taps through apps, from here or from Claude.',
          large: true,
        ),
        const SizedBox(height: 32),
        _Point(Ic.hand, 'You approve anything that sends', 'Messages, posts and sign-ins wait for your OK.', color: Orbit.amber),
        const _Point(Ic.lock, 'Your passwords stay yours', 'Password fields, banking and authenticator apps are off limits.'),
        const _Point(Ic.pauseCircle, 'Stop it in one tap', 'Pause from the notification, or press volume down three times.'),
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
  bool _busy = false;
  bool _linking = false;

  /// Linked during this visit: later auth events (token refresh) must not
  /// re-pair, which would reset the phone's key.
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
    _sub = _acct.changes.listen((_) {
      if (_acct.signedIn && !_linking && !_linked) _link();
    });
    if (_acct.signedIn && !_linked) WidgetsBinding.instance.addPostFrameCallback((_) => _link());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _retry() async {
    setState(() => _reaching = true);
    await _acct.refresh();
    if (mounted) setState(() => _reaching = false);
  }

  /// Google's account sheet, then link this phone to the account.
  Future<void> _google() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    var signedIn = false;
    try {
      signedIn = await _acct.signInWithGoogle();
    } on AuthException catch (e) {
      _error = e.message;
    } catch (e) {
      _error = 'Couldn’t reach Google. Check your connection and try again.';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (signedIn && _error == null) await _link();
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
          const SizedBox(height: 28),
          Align(alignment: Alignment.centerLeft, child: Icon(Ic.verified, size: 48, color: Orbit.mint)),
          const SizedBox(height: 24),
          _Heading('This phone is linked', _acct.email ?? s?.relayHost ?? ''),
        ],
      );
    }

    if (cfg == null) {
      if (_reaching) {
        return _Page(
          center: true,
          children: [
            const Center(child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.4))),
            const SizedBox(height: 18),
            Text('Reaching Pasiphae…', style: t.bodyLarge, textAlign: TextAlign.center),
          ],
        );
      }
      return _Page(
        button: FilledButton(onPressed: _retry, child: const Text('Try again')),
        secondary: _OwnRelayButton(api: widget.api, onPaired: widget.onNext),
        children: [
          const SizedBox(height: 28),
          Align(alignment: Alignment.centerLeft, child: Icon(Ic.offline, size: 48, color: Orbit.inkFaint)),
          const SizedBox(height: 24),
          const _Heading('Can’t reach Pasiphae', 'Check your internet connection, then try again.'),
        ],
      );
    }

    // The server has no accounts (a private relay): pair with its link instead.
    if (!_acct.hosted) {
      return _Page(
        button: _OwnRelayButton(api: widget.api, onPaired: widget.onNext, primary: true),
        children: const [
          SizedBox(height: 28),
          _Heading('Link your phone', 'This Pasiphae server is private. Pair with the link its owner gave you (npm run setup prints one).'),
        ],
      );
    }

    if (_linking) {
      return _Page(
        center: true,
        children: [
          const Center(child: PresenceOrb(state: OrbState.acting, size: 140)),
          const SizedBox(height: 16),
          Semantics(liveRegion: true, child: Text('Linking this phone…', style: t.headlineSmall, textAlign: TextAlign.center)),
          const SizedBox(height: 6),
          Text(_acct.email ?? '', style: t.bodyMedium, textAlign: TextAlign.center),
        ],
      );
    }

    return _Page(
      button: _GoogleButton(busy: _busy, onPressed: _acct.google ? _google : null),
      secondary: _OwnRelayButton(api: widget.api, onPaired: widget.onNext),
      children: [
        const SizedBox(height: 28),
        const Align(alignment: Alignment.centerLeft, child: LogoTile(size: 56)),
        const SizedBox(height: 28),
        _Heading(
          'Sign in',
          _acct.google ? 'One tap with your Google account. Free while Pasiphae is in beta.' : 'Sign-in isn’t available on this server right now. Try again soon.',
        ),
        if (_error != null) ...[
          const SizedBox(height: 20),
          Semantics(liveRegion: true, child: Text(_error!, style: t.bodyMedium?.copyWith(color: Orbit.rose))),
          if (_acct.signedIn)
            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: _link, child: const Text('Try linking again'))),
        ],
      ],
    );
  }
}

/// "Continue with Google": white, like Google's own button, so people trust it.
class _GoogleButton extends StatelessWidget {
  const _GoogleButton({required this.busy, required this.onPressed});

  final bool busy;
  final VoidCallback? onPressed;

  // Google's sign-in rules: white fill, dark label, a thin edge, Google's own G.
  static const _white = Colors.white;
  static const _label = Color(0xFF1F1F1F);

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: busy ? null : onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: _white,
        foregroundColor: _label,
        disabledBackgroundColor: _white,
        disabledForegroundColor: _label.withValues(alpha: 0.38),
        side: BorderSide(color: Orbit.hairline),
      ),
      icon: busy
          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: _label))
          : Opacity(opacity: onPressed == null ? 0.38 : 1, child: const GoogleMark()),
      label: const Text('Continue with Google'),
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
        : TextButton(onPressed: pair, style: TextButton.styleFrom(foregroundColor: Orbit.inkSoft, minimumSize: const Size.fromHeight(44)), child: const Text('I run my own relay'));
  }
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
      (eyes, Ic.eye, 'Let Pasiphae see and tap', 'Accessibility › Installed apps › Pasiphae › On', 'Open', api.openAccessibilitySettings, true),
      (
        s != null && s.notificationPermission && s.notificationsAllowed,
        Ic.bell,
        'Notifications',
        'For approvals, the Pause button and replies',
        'Allow',
        s?.notificationPermission == true ? api.openAppSettings : api.requestNotificationPermission,
        false,
      ),
      (s?.batteryExempt == true, Ic.bolt, 'Stay reachable', 'Works with the screen off. On Samsung also set Battery › Unrestricted.', 'Allow', api.requestBatteryExemption, false),
      (s?.notificationAccess == true, Ic.chat, 'Read your notifications', 'Reply to messages without opening apps: fastest', 'Open', api.openNotificationAccessSettings, false),
    ];
    final done = rows.where((r) => r.$1).length;
    return _Page(
      button: FilledButton(
        onPressed: eyes ? onNext : null,
        child: Text(eyes ? (done == rows.length ? 'Continue' : 'Continue ($done of ${rows.length})') : 'Turn on the first one to continue'),
      ),
      children: [
        const SizedBox(height: 28),
        const _Heading('Give it hands', 'Android asks you to switch these on yourself. Each takes a tap. Come back here after.'),
        const SizedBox(height: 28),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Column(
            children: [
              for (final (ok, icon, title, why, action, onTap, required) in rows)
                OrbitRow(
                  icon: ok ? Ic.check : icon,
                  iconColor: ok ? Orbit.mint : (required ? Orbit.violet : Orbit.inkSoft),
                  title: title,
                  subtitle: why,
                  trailing: ok
                      ? Text('On', style: TextStyle(color: Orbit.mint, fontWeight: FontWeight.w600))
                      : TextButton(onPressed: onTap, child: Text(action)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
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
        const SizedBox(height: 28),
        const _Heading('Choose its brain', 'Use the assistant built into this app, your own Claude, or both.'),
        const SizedBox(height: 28),
        GlassCard(
          tint: assistant ? Orbit.violet : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Ic.ask, color: Orbit.violet),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Pasiphae Assistant', style: t.titleMedium)),
                  if (assistant) Pill('Ready', color: Orbit.mint),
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
                  Icon(Ic.graph, color: Orbit.inkSoft),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Your own Claude', style: t.titleMedium)),
                  const Pill('Optional'),
                ],
              ),
              const SizedBox(height: 8),
              Text('In Claude: Settings › Connectors › Add custom connector. Paste this, then approve on this phone when it asks.', style: t.bodyMedium),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                decoration: BoxDecoration(color: Orbit.space, borderRadius: BorderRadius.circular(Orbit.radiusSmall + 2), border: Border.all(color: Orbit.hairline)),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(mcp, style: TextStyle(fontFamily: Orbit.mono, fontSize: 12.5, color: Orbit.ink), maxLines: 2, overflow: TextOverflow.ellipsis),
                    ),
                    IconButton(
                      tooltip: 'Copy',
                      icon: Icon(Ic.copy, size: 20, color: Orbit.ink),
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
                  icon: const Icon(Ic.external, size: 18),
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
