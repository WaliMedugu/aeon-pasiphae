import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/icons.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'onboarding.dart';
import 'pair_sheet.dart';

/// The Status page: the moon and its state in plain words, one-tap Pause, anything
/// waiting for you, what's left to set up, what Claude just did, and how to stop it.
/// It sits inside the shell, which already draws the title and the menu button.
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

  /// Kept for callers; the account now lives in the sidebar.
  final VoidCallback? onProfile;

  @override
  Widget build(BuildContext context) {
    final s = status;
    if (s == null) return const Center(child: CircularProgressIndicator());
    final view = StateView.of(s);
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 40 + MediaQuery.paddingOf(context).bottom),
      children: [
        Center(child: PresenceOrb(state: view.orb, size: 160)),
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: Column(
              key: ValueKey(view.title),
              children: [
                Semantics(header: true, child: Text(view.title, style: t.headlineMedium, textAlign: TextAlign.center)),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(view.body, style: t.bodyLarge, textAlign: TextAlign.center),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        if (s.serviceOn) PauseButton(api: api, paused: s.paused, onChanged: onChanged),
        if (s.pendingApprovals > 0) ...[
          const SizedBox(height: 12),
          _ApprovalsBanner(api: api, count: s.pendingApprovals),
        ],
        _Checklist(api: api, status: s, onChanged: onChanged),
        SectionLabel(
          'Now',
          trailing: recent.isEmpty
              ? null
              : TextButton(
                  onPressed: onOpenActivity,
                  style: TextButton.styleFrom(minimumSize: const Size(44, 44), padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: const Text('All activity'),
                ),
        ),
        if (recent.isNotEmpty)
          _NowFeed(entries: recent)
        else
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
            child: OrbitRow(
              icon: Ic.ask,
              title: 'Nothing yet',
              subtitle: 'Ask Pasiphae something and each step shows up here.',
              onTap: onAsk,
            ),
          ),
        const SectionLabel('Stop Claude instantly'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Column(
            children: const [
              OrbitRow(dense: true, icon: Ic.pauseCircle, title: 'Pause here, or in the Pasiphae notification'),
              OrbitRow(dense: true, icon: Ic.volume, title: 'Press volume down three times, quickly', subtitle: 'Works from any app on most phones. Try it once on yours.'),
              OrbitRow(dense: true, icon: Ic.frame, title: 'A blue line around the screen means Claude has the controls'),
            ],
          ),
        ),
      ],
    );
  }
}

class StateView {
  const StateView(this.orb, this.title, this.body);

  final OrbState orb;
  final String title;
  final String body;

  static StateView of(CoreStatus s) {
    if (!s.serviceOn) return const StateView(OrbState.off, 'Asleep', 'Turn on Pasiphae in Accessibility settings to wake it.');
    if (s.paused) return StateView(OrbState.paused, 'Paused', 'Nothing on this $thisDevice will be touched until you resume.');
    if (s.acting) return const StateView(OrbState.acting, 'Claude is acting', 'Watch the screen, or pause any time.');
    if (s.relayState == RelayState.online) {
      return StateView(OrbState.ready, 'Ready', onPc ? 'Ask in the chat, from your phone, or use Claude from anywhere.' : 'Ask in the chat, hold the power button, or use Claude from anywhere.');
    }
    if (s.relayState == RelayState.connecting) return const StateView(OrbState.offline, 'Connecting', 'Reaching Pasiphae…');
    if (s.paired) return StateView(OrbState.offline, 'Out of range', s.relayError ?? 'Can’t reach your relay. Retrying by itself.');
    if (s.devLink) return const StateView(OrbState.ready, 'USB only', 'Claude Code on your computer can use this phone. Pair a relay to use it from anywhere.');
    return StateView(OrbState.offline, 'Not linked', onPc ? 'Link this computer to your Pasiphae account to use it.' : 'Sign in to use Pasiphae from anywhere: here, or from Claude.');
  }
}

/// One move to stop everything. At rest: an ochre outline on a sheet, because it
/// is the thing that "needs you" if anything goes wrong. Paused: solid woad, to
/// hand the controls back to Pasiphae.
class PauseButton extends StatelessWidget {
  const PauseButton({super.key, required this.api, required this.paused, required this.onChanged});

  final CoreApi api;
  final bool paused;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final fg = paused ? Orbit.moon : Orbit.amber;
    final label = paused ? 'Resume Pasiphae' : 'Pause Pasiphae';
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: paused ? Orbit.violet : Orbit.amber.withValues(alpha: 0.7)),
    );
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        height: 52,
        decoration: ShapeDecoration(color: paused ? Orbit.violet : Orbit.spaceHigh, shape: shape),
        child: Material(
          type: MaterialType.transparency,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () async {
              HapticFeedback.heavyImpact();
              await api.setPaused(!paused);
              onChanged();
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(paused ? Ic.play : Ic.pause, color: fg, size: 22),
                const SizedBox(width: 10),
                Text(label, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, letterSpacing: -0.2, color: fg)),
              ],
            ),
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
    return Semantics(
      liveRegion: true,
      child: GlassCard(
        tint: Orbit.amber,
        padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
        onTap: () async {
          final list = await api.approvals();
          if (list.isNotEmpty) await api.openApproval(list.first.id);
        },
        child: OrbitRow(
          icon: Ic.hand,
          iconColor: Orbit.amber,
          title: count == 1 ? 'Claude is waiting for your OK' : '$count requests need your OK',
          subtitle: 'Tap to review',
          trailing: Icon(Ic.chevron, size: 18, color: Orbit.amber),
        ),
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
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(
        children: [
          for (final e in entries.take(5))
            MergeSemantics(
              child: OrbitRow(
                dense: true,
                icon: entryIcon(e),
                iconColor: entryTone(e) ?? Orbit.inkSoft,
                title: describe(e),
                subtitle: detailLine(e),
                trailing: Text(ago(e.time), style: TextStyle(fontFamily: Orbit.mono, fontSize: 12, color: Orbit.inkFaint)),
              ),
            ),
        ],
      ),
    );
  }
}

/// The signal colour for an entry, or null when it went fine: ochre when it
/// waited for your OK, brick when it failed or was stopped.
Color? entryTone(AuditEntry e) {
  if (e.error == 'NEEDS_APPROVAL') return Orbit.amber;
  if (!e.ok || e.error != null) return Orbit.rose;
  return null;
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

/// What's left to set up, as a grouped list: done steps keep a quiet check, the
/// rest carry their one action. Gone once everything is done.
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
      _Step(s.batteryExempt, Ic.bolt, 'Stay reachable', 'Keeps the link alive with the screen off. On Samsung, also set Battery to Unrestricted.', 'Allow', api.requestBatteryExemption),
      _Step(s.notificationAccess, Ic.chat, 'Notification access', 'Read and reply to messages without opening apps. The fastest path.', 'Open', api.openNotificationAccessSettings),
      _Step(s.filesAccess, Ic.waveform, 'Voice notes', 'Lets Pasiphae open WhatsApp voice notes and tell you what they say. Asks for All files access.', 'Allow', api.openFilesAccessSettings),
    ];
    final done = items.where((i) => i.done).length;
    if (done == items.length) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    // Steps left to do first, finished ones after, so the next thing is on top.
    final ordered = [...items.where((i) => !i.done), ...items.where((i) => i.done)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel('Setup', trailing: Text('$done of ${items.length} done', style: TextStyle(fontSize: 13, color: Orbit.inkFaint))),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final i in ordered)
                if (i.done)
                  Semantics(
                    label: '${i.title}: done',
                    excludeSemantics: true,
                    child: OrbitRow(dense: true, icon: Ic.check, iconColor: Orbit.mint, title: i.title, trailing: const SizedBox.shrink()),
                  )
                else
                  OrbitRow(
                    icon: i.icon,
                    title: i.title,
                    subtitle: i.why,
                    trailing: TextButton(
                      onPressed: i.onTap,
                      style: TextButton.styleFrom(minimumSize: const Size(48, 44)),
                      child: Text(i.action),
                    ),
                  ),
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 6, 8, 10),
                child: Text('Switch greyed out? App info › ⋮ › Allow restricted settings.', style: t.bodySmall),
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
