import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'onboarding.dart';
import 'pair_sheet.dart';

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
  });

  final CoreApi api;
  final CoreStatus? status;
  final List<AuditEntry> recent;
  final VoidCallback onChanged;
  final VoidCallback onOpenActivity;

  @override
  Widget build(BuildContext context) {
    final s = status;
    if (s == null) return const Center(child: CircularProgressIndicator());
    final view = _StateView.of(s);
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
      children: [
        _TopBar(status: s),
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
              OrbitRow(dense: true, icon: Icons.pause_circle_outline_rounded, title: 'Pause here, or in the Pasiphae notification'),
              OrbitRow(dense: true, icon: Icons.volume_down_rounded, title: 'Volume-down three times quickly', subtitle: 'Works from any app on most phones. Try it once on yours.'),
              OrbitRow(dense: true, icon: Icons.crop_free_rounded, title: 'A violet glow around the screen means Claude is acting'),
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
    if (s.paused) return const _StateView(OrbState.paused, 'Paused', 'Claude can’t touch your phone until you resume.');
    if (s.acting) return const _StateView(OrbState.acting, 'Claude is acting', 'Watch the screen, or pause any time.');
    if (s.relayState == RelayState.online) {
      return _StateView(OrbState.ready, 'Ready', 'Claude can use your phone from anywhere, through ${s.relayHost}.');
    }
    if (s.relayState == RelayState.connecting) return _StateView(OrbState.offline, 'Connecting', 'Reaching ${s.relayHost}…');
    if (s.paired) return _StateView(OrbState.offline, 'Out of range', s.relayError ?? 'Can’t reach your relay. Retrying by itself.');
    if (s.devLink) return const _StateView(OrbState.ready, 'USB only', 'Claude Code on your computer can use this phone. Pair a relay to use it from anywhere.');
    return const _StateView(OrbState.offline, 'Not linked', 'Sign in to use Pasiphae from anywhere: here, or from Claude.');
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.status});

  final CoreStatus status;

  @override
  Widget build(BuildContext context) {
    final online = status.relayState == RelayState.online && status.serviceOn;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          const Text('PASIPHAE', style: TextStyle(color: Orbit.ink, fontSize: 13, letterSpacing: 5, fontWeight: FontWeight.w700)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Orbit.glass,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Orbit.hairline),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: online ? Orbit.mint : (status.paused ? Orbit.amber : Orbit.inkFaint),
                    boxShadow: online ? [BoxShadow(color: Orbit.mint.withValues(alpha: 0.6), blurRadius: 8)] : null,
                  ),
                ),
                const SizedBox(width: 7),
                Text(
                  online ? 'LINKED' : (status.paired ? 'OFFLINE' : 'LOCAL'),
                  style: const TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkSoft, letterSpacing: 1.2),
                ),
              ],
            ),
          ),
        ],
      ),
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
              Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: paused ? Orbit.space : Orbit.amber, size: 26),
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
        icon: Icons.front_hand_rounded,
        iconColor: Orbit.amber,
        title: count == 1 ? 'Claude is waiting for your OK' : '$count requests need your OK',
        subtitle: 'Tap to review',
        trailing: const Icon(Icons.chevron_right_rounded, color: Orbit.amber),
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
      ('key', 'home') => Icons.home_rounded,
      ('key', 'back') => Icons.arrow_back_rounded,
      _ => opIcon(e.op),
    };

IconData opIcon(String op) => switch (op) {
      'tap' || 'long_press' => Icons.touch_app_rounded,
      'type' => Icons.keyboard_rounded,
      'open_app' || 'open_url' => Icons.open_in_new_rounded,
      'scroll' || 'read' || 'swipe' => Icons.swap_vert_rounded,
      'notification_reply' => Icons.reply_rounded,
      'sign_in' => Icons.key_rounded,
      'key' => Icons.keyboard_return_rounded,
      _ => Icons.circle_outlined,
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
      _Step(s.serviceOn, Icons.visibility_rounded, 'Wake Pasiphae', 'Accessibility › Installed apps › Pasiphae › On. This is how it sees and taps.', 'Open', api.openAccessibilitySettings),
      if (hosted)
        _Step(s.accountLinked && Account.instance.signedIn, Icons.person_rounded, 'Sign in', 'Links this phone to your Pasiphae account. Free, no password.', 'Sign in', () async {
          await showOnboarding(context, api, start: OnboardingStep.account);
          onChanged();
        })
      else
        _Step(s.paired, Icons.link_rounded, 'Pair with your relay', 'Your private bridge to Claude. `npm run setup` prints a link.', 'Pair', () async {
          await showPairSheet(context, api);
          onChanged();
        }),
      _Step(s.notificationPermission && s.notificationsAllowed, Icons.notifications_rounded, 'Allow notifications', 'For the Pause button and approval requests.', 'Allow',
          s.notificationPermission ? api.openAppSettings : api.requestNotificationPermission),
      _Step(s.batteryExempt, Icons.bolt_rounded, 'Stay reachable', 'Keeps the link alive with the screen off. On Samsung also set Battery to Unrestricted.', 'Allow', api.requestBatteryExemption),
      _Step(s.notificationAccess, Icons.mark_chat_read_rounded, 'Notification access', 'Read and reply to messages without opening apps. The fastest path.', 'Open', api.openNotificationAccessSettings),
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
