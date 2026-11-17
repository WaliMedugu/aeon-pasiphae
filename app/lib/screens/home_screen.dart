import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'onboarding.dart';
import 'pair_sheet.dart';
import '../ui/icons.dart';

/// The moon, the state in plain words, one-tap Pause, what Claude just did,
/// and whatever setup is left. Everything you need at a glance.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.status,
    required this.recent,
    required this.onChanged,
    required this.onOpenActivity,
    this.onAsk,
    this.onProfile,
  });

  final CoreApi api;
  final CoreStatus? status;
  final List<AuditEntry> recent;
  final VoidCallback onChanged;
  final VoidCallback onOpenActivity;
  final VoidCallback? onAsk;
  final VoidCallback? onProfile;

  @override
  Widget build(BuildContext context) {
    final s = status;
    if (s == null) return const Center(child: CircularProgressIndicator());
    final view = _StateView.of(s);
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
      children: [
        _TopBar(status: s, onProfile: onProfile),
        const SizedBox(height: 4),
        Center(child: PresenceOrb(state: view.orb, size: 250)),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          child: Column(
            key: ValueKey(view.title),
            children: [
              Text(view.title, style: t.displaySmall, textAlign: TextAlign.center),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(view.body, style: t.bodyLarge, textAlign: TextAlign.center),
              ),
            ],
          ),
        ),
        const SizedBox(height: 26),
        if (s.serviceOn) _PauseButton(api: api, paused: s.paused, onChanged: onChanged),
        const SizedBox(height: 14),
        _QuickStart(onAsk: onAsk, onActivity: onOpenActivity),
        if (s.pendingApprovals > 0) ...[
          const SizedBox(height: 14),
          _ApprovalsBanner(api: api, count: s.pendingApprovals),
        ],
        _Checklist(api: api, status: s, onChanged: onChanged),
        if (recent.isNotEmpty) ...[
          SectionLabel('Now', trailing: GestureDetector(onTap: onOpenActivity, child: Text('All activity', style: t.bodySmall?.copyWith(color: Orbit.violet)))),
          _NowFeed(entries: recent),
        ],
        const SectionLabel('Stop Claude instantly'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(
            children: const [
              OrbitRow(dense: true, icon: Ic.pauseCircle, title: 'Pause here, or in the Pasiphae notification'),
              OrbitRow(dense: true, icon: Ic.volume, title: 'Volume-down three times quickly', subtitle: 'Works from any app on most phones. Try it once on yours.'),
              OrbitRow(dense: true, icon: Ic.frame, title: 'A violet glow around the screen means Claude is acting'),
            ],
          ),
        ),
      ],
    );
  }
}

class _StateView {
  const _StateView(this.orb, this.title, this.body);

  final OrbState orb;
  final String title;
  final String body;

  static _StateView of(CoreStatus s) {
    if (!s.serviceOn) return const _StateView(OrbState.off, 'Asleep', 'Turn on Pasiphae in Accessibility settings to wake it.');
    if (s.paused) return _StateView(OrbState.paused, 'Paused', 'Pasiphae can’t touch this $thisDevice until you resume.');
    if (s.acting) return const _StateView(OrbState.acting, 'Claude is acting', 'Watch the screen, or pause any time.');
    if (s.relayState == RelayState.online) {
      return _StateView(OrbState.ready, 'Ready', onPc ? 'Ask below, from your phone, or use Claude from anywhere.' : 'Ask below, hold the power button, or use Claude from anywhere.');
    }
    if (s.relayState == RelayState.connecting) return const _StateView(OrbState.offline, 'Connecting', 'Reaching Pasiphae…');
    if (s.paired) return _StateView(OrbState.offline, 'Out of range', s.relayError ?? 'Can’t reach your relay. Retrying by itself.');
    if (s.devLink) return const _StateView(OrbState.ready, 'USB only', 'Claude Code on your computer can use this phone. Pair a relay to use it from anywhere.');
    return _StateView(OrbState.offline, 'Not linked', onPc ? 'Link this computer to your Pasiphae account to use it.' : 'Sign in to use Pasiphae from anywhere: here, or from Claude.');
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.status, this.onProfile});

  final CoreStatus status;
  final VoidCallback? onProfile;

  @override
  Widget build(BuildContext context) {
    final online = status.relayState == RelayState.online && status.serviceOn;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          const LogoMark(size: 34),
          const SizedBox(width: 10),
          const Text('Pasiphae', style: TextStyle(color: Orbit.ink, fontSize: 21, fontWeight: FontWeight.w500, letterSpacing: -0.6)),
          const Spacer(),
          Pill(
            online ? 'Linked' : (status.paused ? 'Paused' : (status.paired ? 'Offline' : 'Local')),
            color: online ? Orbit.mint : (status.paused ? Orbit.amber : Orbit.inkSoft),
          ),
          const SizedBox(width: 10),
          IconCircle(icon: Ic.profile, size: 42, tooltip: 'Profile', onTap: onProfile),
        ],
      ),
    );
  }
}

/// Things you can start, lit from inside (like the reference's program cards).
class _QuickStart extends StatelessWidget {
  const _QuickStart({this.onAsk, required this.onActivity});

  final VoidCallback? onAsk;
  final VoidCallback onActivity;

  @override
  Widget build(BuildContext context) {
    Widget card(String title, String sub, IconData icon, Color color, VoidCallback? onTap, Alignment blob) => Expanded(
          child: GlowCard(
            height: 150,
            color: color,
            blobAlignment: blob,
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w500, color: Orbit.ink, letterSpacing: -0.3))),
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white24)),
                      child: Icon(icon, size: 15, color: Orbit.ink),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(sub, style: const TextStyle(fontSize: 12.5, color: Orbit.inkSoft)),
              ],
            ),
          ),
        );
    return Row(
      children: [
        card('Ask Pasiphae', 'Say or type it', Ic.ask, Orbit.violet, onAsk, const Alignment(0.1, 0.9)),
        const SizedBox(width: 12),
        card('What it did', 'Every tap, logged', Ic.activity, Orbit.mint, onActivity, const Alignment(-0.2, 1.0)),
      ],
    );
  }
}

class _PauseButton extends StatelessWidget {
  const _PauseButton({required this.api, required this.paused, required this.onChanged});

  final CoreApi api;
  final bool paused;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final color = paused ? Orbit.violet : Orbit.amber;
    return Semantics(
      button: true,
      label: paused ? 'Resume Pasiphae' : 'Pause Pasiphae',
      child: GestureDetector(
        onTap: () async {
          HapticFeedback.heavyImpact();
          await api.setPaused(!paused);
          onChanged();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          height: 64,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(32),
            color: color.withValues(alpha: paused ? 1 : 0.12),
            border: Border.all(color: color.withValues(alpha: 0.6)),
            boxShadow: [BoxShadow(color: color.withValues(alpha: paused ? 0.35 : 0.12), blurRadius: 28, spreadRadius: -6)],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(paused ? Ic.play : Ic.pause, color: paused ? Orbit.space : Orbit.amber, size: 26),
              const SizedBox(width: 10),
              Text(
                paused ? 'Resume Pasiphae' : 'Pause Pasiphae',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: paused ? Orbit.space : Orbit.amber),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ApprovalsBanner extends StatelessWidget {
  const _ApprovalsBanner({required this.api, required this.count});

  final CoreApi api;
  final int count;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      tint: Orbit.amber,
      onTap: () async {
        final list = await api.approvals();
        if (list.isNotEmpty) await api.openApproval(list.first.id);
      },
      child: OrbitRow(
        icon: Ic.hand,
        iconColor: Orbit.amber,
        title: count == 1 ? 'Claude is waiting for your OK' : '$count requests need your OK',
        subtitle: 'Tap to review',
        trailing: const Icon(Ic.chevron, color: Orbit.amber),
      ),
    );
  }
}

class _NowFeed extends StatelessWidget {
  const _NowFeed({required this.entries});

  final List<AuditEntry> entries;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(
        children: [
          for (final e in entries.take(5))
            OrbitRow(
              dense: true,
              icon: entryIcon(e),
              iconColor: e.ok ? Orbit.violet : Orbit.rose,
              title: describe(e),
              subtitle: detailLine(e),
              trailing: Text(ago(e.time), style: const TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
            ),
        ],
      ),
    );
  }
}

/// "Tapped “Send” in WhatsApp", "Went to the home screen": activity in plain words.
String describe(AuditEntry e) {
  final app = e.appName;
  final where = app.isEmpty || app == 'Pasiphae' ? '' : ' in $app';
  final what = e.targetWords;
  return switch (e.op) {
    'tap' => what != null ? 'Tapped “$what”$where' : 'Tapped$where',
    'long_press' => what != null ? 'Held “$what”$where' : 'Long-pressed$where',
    'type' => 'Typed$where',
    'open_app' => 'Opened ${e.target ?? what ?? 'an app'}',
    'open_url' => 'Opened a link',
    'scroll' => 'Scrolled$where',
    'read' => 'Read a list$where',
    'swipe' => 'Swiped$where',
    'key' => switch (what) {
        'home' => 'Went to the home screen',
        'back' => 'Went back$where',
        'enter' => 'Pressed Enter$where',
        'recents' => 'Opened recent apps',
        'notifications' => 'Opened notifications',
        _ => 'Pressed ${what ?? 'a key'}$where',
      },
    'wait_for' => 'Waited for “${what ?? '…'}”$where',
    'notification_reply' => 'Replied from a notification$where',
    'sign_in' => e.ok ? 'Allowed ${e.app} to connect' : 'Refused ${e.app}',
    _ => '${e.op}$where',
  };
}

/// Second line: what was typed, or why it failed, in friendly terms.
String? detailLine(AuditEntry e) {
  if (e.error != null) {
    return switch (e.error) {
      'NEEDS_APPROVAL' => 'Waited for your OK: not given',
      'PAUSED' => 'Stopped: you paused Pasiphae',
      'BLOCKED' => 'Stopped: app is blocked',
      'READ_ONLY' => 'Stopped: app is read-only',
      'DUPLICATE' => 'Stopped: same message already sent',
      'RATE_LIMITED' => 'Stopped: too many sends at once',
      'NOT_FOUND' => 'Couldn’t find it on screen',
      'EXPECT_FAILED' => 'Screen wasn’t what Claude expected; stopped safely',
      'NO_SUBMIT' => 'This field has no Enter key; Claude should tap Send',
      'NOT_TAPPABLE' => 'That was plain text, not a button; nothing tapped',
      'STALE_REF' => 'The screen changed; nothing tapped',
      'NO_FIELD' => 'No text box was open',
      'PASSWORD_FIELD' => 'Refused: password fields are yours alone',
      'TYPE_FAILED' => 'The box didn’t accept text',
      _ => e.error,
    };
  }
  if (e.op == 'type' && e.text != null) return '“${e.text}”';
  return null;
}

/// Icon for a whole entry: Home/Back get their own glyphs.
IconData entryIcon(AuditEntry e) => switch ((e.op, e.targetWords)) {
      ('key', 'home') => Ic.home,
      ('key', 'back') => Ic.back,
      _ => opIcon(e.op),
    };

IconData opIcon(String op) => switch (op) {
      'tap' || 'long_press' => Ic.tap,
      'type' => Ic.keyboard,
      'open_app' || 'open_url' => Ic.external,
      'scroll' || 'read' || 'swipe' => Ic.scroll,
      'notification_reply' => Ic.reply,
      'sign_in' => Ic.key,
      'key' => Ic.enter,
      _ => Ic.dot,
    };

class _Checklist extends StatelessWidget {
  const _Checklist({required this.api, required this.status, required this.onChanged});

  final CoreApi api;
  final CoreStatus status;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final hosted = Account.instance.config?.hosted == true;
    final items = <_Step>[
      _Step(s.serviceOn, Ic.eye, 'Wake Pasiphae', 'Accessibility › Installed apps › Pasiphae › On. This is how it sees and taps.', 'Open', api.openAccessibilitySettings),
      if (hosted)
        _Step(s.accountLinked && Account.instance.signedIn, Ic.user, 'Sign in', 'Links this phone to your Pasiphae account. Free, no password.', 'Sign in', () async {
          await showOnboarding(context, api, start: OnboardingStep.account);
          onChanged();
        })
      else
        _Step(s.paired, Ic.link, 'Pair with your relay', 'Your private bridge to Claude. `npm run setup` prints a link.', 'Pair', () async {
          await showPairSheet(context, api);
          onChanged();
        }),
      _Step(s.notificationPermission && s.notificationsAllowed, Ic.bell, 'Allow notifications', 'For the Pause button and approval requests.', 'Allow',
          s.notificationPermission ? api.openAppSettings : api.requestNotificationPermission),
      _Step(s.batteryExempt, Ic.bolt, 'Stay reachable', 'Keeps the link alive with the screen off. On Samsung also set Battery to Unrestricted.', 'Allow', api.requestBatteryExemption),
      _Step(s.notificationAccess, Ic.chat, 'Notification access', 'Read and reply to messages without opening apps. The fastest path.', 'Open', api.openNotificationAccessSettings),
    ];
    final done = items.where((i) => i.done).length;
    if (done == items.length) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel('Setup', trailing: Text('$done of ${items.length}', style: const TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkSoft))),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: done / items.length, minHeight: 4),
              ),
              const SizedBox(height: 6),
              for (final i in items.where((i) => !i.done))
                OrbitRow(
                  icon: i.icon,
                  title: i.title,
                  subtitle: i.why,
                  trailing: TextButton(onPressed: i.onTap, child: Text(i.action)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Text('Switch greyed out? App info › ⋮ › Allow restricted settings.', style: Theme.of(context).textTheme.bodySmall),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Step {
  const _Step(this.done, this.icon, this.title, this.why, this.action, this.onTap);

  final bool done;
  final IconData icon;
  final String title;
  final String why;
  final String action;
  final VoidCallback onTap;
}
