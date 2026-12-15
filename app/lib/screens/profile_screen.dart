import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/icons.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'assistant_screen.dart';
import 'learned_screen.dart';
import 'onboarding.dart';
import 'settings_screen.dart';

/// Account: who's signed in, what Pasiphae did for you today, what it's connected
/// to. Shown inside the shell, which already draws the "Account" title.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.api, required this.status, required this.onChanged});

  final CoreApi api;
  final CoreStatus? status;
  final VoidCallback onChanged;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  int? _actionsToday;
  int? _trusted;
  StreamSubscription<void>? _sub;

  Account get _acct => Account.instance;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _acct.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final audit = await widget.api.audit(limit: 300);
      final apps = await widget.api.apps();
      final today = DateTime.now();
      if (!mounted) return;
      setState(() {
        _actionsToday = audit.where((e) => e.ok && e.time.year == today.year && e.time.month == today.month && e.time.day == today.day).length;
        _trusted = apps.where((a) => a.level == TrustLevel.trusted).length;
      });
    } catch (_) {}
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(api: widget.api, onChanged: widget.onChanged),
      ),
    );
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(onPc ? 'Unlink this computer?' : 'Sign out?'),
        content: Text(
          onPc
              ? 'Pasiphae won’t be able to use this PC until you link it again. Your phone stays signed in.'
              : 'This phone is unlinked from your account. Claude and the assistant can’t use it until you sign in again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text('Cancel', style: TextStyle(color: Orbit.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(onPc ? 'Unlink' : 'Sign out', style: TextStyle(color: Orbit.rose)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.api.unpair();
      await _acct.signOut();
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = widget.status;
    final signedIn = _acct.signedIn;
    final online = s?.relayState == RelayState.online;
    final left = AssistantSession.instance.left;
    final mcp = _acct.config?.mcpUrl;
    final chevron = Icon(Ic.chevron, size: 18, color: Orbit.inkFaint);

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 40 + MediaQuery.paddingOf(context).bottom),
      children: [
        // ── who ──
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: Row(
            children: [
              Avatar(url: _acct.avatarUrl, name: _acct.name ?? _acct.email, size: 72),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      signedIn ? (_acct.name ?? (onPc ? (s?.device ?? 'This PC') : 'Welcome')) : (onPc ? 'Not linked' : 'Not signed in'),
                      style: t.headlineSmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(signedIn ? (_acct.email ?? '') : (onPc ? 'Link this computer to use Pasiphae here.' : 'Sign in to use Pasiphae from anywhere.'), style: t.bodyMedium),
                    const SizedBox(height: 10),
                    const Pill('Free beta'),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!signedIn && _acct.hosted) ...[
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: () async {
              await showOnboarding(context, widget.api, start: OnboardingStep.account);
              widget.onChanged();
            },
            icon: onPc ? const Icon(Ic.phone, size: 18) : const GoogleMark(),
            label: Text(onPc ? 'Link this computer' : 'Continue with Google'),
          ),
        ],

        // ── usage ──
        const SectionLabel('Today'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Row(
            children: [
              Expanded(child: Stat('${_actionsToday ?? '–'}', 'Done today')),
              Expanded(child: Stat('${_trusted ?? '–'}', 'Trusted apps')),
              Expanded(child: Stat(left == null ? '–' : '$left', 'Asks left')),
            ],
          ),
        ),

        // ── connections ──
        const SectionLabel('Connections'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
          child: Column(
            children: [
              OrbitRow(
                icon: online ? Ic.online : Ic.offline,
                iconColor: online ? Orbit.mint : null,
                title: (s != null && s.device.isNotEmpty) ? s.device : (onPc ? 'This PC' : 'This phone'),
                subtitle: [online ? 'Online' : (s?.paired == true ? 'Offline' : 'Not linked'), if (s != null && s.android.isNotEmpty) 'Android ${s.android}'].join(' · '),
              ),
              OrbitRow(
                icon: Ic.bolt,
                iconColor: s?.assistantRole == true ? Orbit.mint : null,
                title: 'Hold the power button',
                subtitle: s?.assistantRole == true
                    ? 'Pasiphae is your phone’s assistant.'
                    : 'Default apps › Digital assistant app › Pasiphae. On Samsung, also Side button › Press and hold › Digital assistant.',
                trailing: s?.assistantRole == true
                    ? Semantics(
                        label: 'Set up',
                        child: Icon(Ic.check, size: 18, color: Orbit.mint),
                      )
                    : TextButton(onPressed: widget.api.openAssistantSettings, child: const Text('Set up')),
              ),
              if (mcp != null)
                OrbitRow(
                  icon: Ic.graph,
                  title: 'Your own Claude',
                  subtitle: 'Add Pasiphae as a custom connector in Claude.',
                  trailing: IconCircle(
                    icon: Ic.copy,
                    color: Orbit.inkSoft,
                    tooltip: 'Copy connector URL',
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: mcp));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied. Paste it in Claude › Settings › Connectors.')));
                    },
                  ),
                ),
            ],
          ),
        ),

        // ── Pasiphae ──
        const SectionLabel('Pasiphae'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
          child: Column(
            children: [
              OrbitRow(
                icon: Ic.ask,
                title: 'Pasiphae Assistant',
                subtitle: _acct.config?.assistant == true ? 'Built in. Ask from the chat, or hold the power button.' : 'Not switched on for this server yet.',
              ),
              OrbitRow(icon: Ic.settings, title: 'Settings', subtitle: 'Connection, memory, safety', trailing: chevron, onTap: _openSettings),
              if (signedIn)
                OrbitRow(
                  icon: Ic.route,
                  title: 'Learned routes',
                  subtitle: 'Skills and memories. Change or remove any of them.',
                  trailing: chevron,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const LearnedScreen())),
                ),
            ],
          ),
        ),

        // ── help ──
        const SectionLabel('Help'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
          child: OrbitRow(
            icon: Ic.shield,
            title: 'Privacy',
            subtitle: 'What Pasiphae stores and sends',
            trailing: Icon(Ic.external, size: 18, color: Orbit.inkFaint),
            onTap: () => launchUrl(Uri.parse('${_acct.relay}/privacy'), mode: LaunchMode.externalApplication),
          ),
        ),

        // ── leave ──
        if (signedIn) ...[
          const SizedBox(height: 26),
          GlassCard(
            padding: EdgeInsets.zero,
            onTap: _signOut,
            child: Semantics(
              button: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
                child: Row(
                  children: [
                    Icon(Ic.signOut, size: 22, color: Orbit.rose),
                    const SizedBox(width: 14),
                    Text(onPc ? 'Unlink this computer' : 'Sign out', style: TextStyle(fontSize: 16, color: Orbit.rose)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Your Google photo in a circle with a hairline edge, or your initial set in the
/// serif on a solid woad circle.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.url, required this.name, this.size = 56});

  final String? url;
  final String? name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final n = (name ?? '').trim();
    final initial = n.isEmpty ? '?' : n[0].toUpperCase();
    final fallback = ColoredBox(
      color: Orbit.violet,
      child: Center(
        child: Text(
          initial,
          style: TextStyle(fontFamily: Orbit.serif, fontSize: size * 0.46, height: 1, color: Orbit.moon),
        ),
      ),
    );
    return Semantics(
      image: true,
      label: n.isEmpty ? 'Account' : n,
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        foregroundDecoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Orbit.hairline),
        ),
        child: ClipOval(
          child: url == null ? fallback : Image.network(url!, fit: BoxFit.cover, width: size, height: size, errorBuilder: (_, _, _) => fallback),
        ),
      ),
    );
  }
}

/// Settings as its own page, with a live status. [SettingsScreen] draws the page itself.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.api, required this.onChanged});

  final CoreApi api;
  final VoidCallback onChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  CoreStatus? _status;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final s = await widget.api.status();
      if (mounted) setState(() => _status = s);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScreen(
      api: widget.api,
      status: _status,
      onChanged: () {
        _refresh();
        widget.onChanged();
      },
    );
  }
}
