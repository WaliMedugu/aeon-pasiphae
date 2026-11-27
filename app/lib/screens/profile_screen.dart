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

/// You: who's signed in, what Pasiphae did for you today, which AI drives it.
/// Settings live behind the gear, like every app people already know.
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
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SettingsPage(api: widget.api, onChanged: widget.onChanged)));
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(onPc ? 'Unlink this computer?' : 'Sign out?'),
        content: Text(onPc
            ? 'Pasiphae won’t be able to use this PC until you link it again. Your phone stays signed in.'
            : 'This phone is unlinked from your account. Claude and the assistant can’t use it until you sign in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel', style: TextStyle(color: Orbit.inkSoft))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(onPc ? 'Unlink' : 'Sign out', style: const TextStyle(color: Orbit.rose))),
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

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 130),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 0, 18),
          child: Row(
            children: [
              Expanded(child: Text('Profile', style: t.titleLarge)),
              IconCircle(icon: Ic.settings, tooltip: 'Settings', onTap: _openSettings),
            ],
          ),
        ),

        // ── who ──
        GlassCard(
          radius: 34,
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _Avatar(url: _acct.avatarUrl, name: _acct.name ?? _acct.email, size: 64),
                  const Spacer(),
                  Pill(online ? 'Online' : (s?.paired == true ? 'Offline' : 'Not linked'), color: online ? Orbit.mint : Orbit.inkSoft, icon: online ? Ic.online : Ic.offline),
                ],
              ),
              const SizedBox(height: 22),
              Text(
                signedIn ? (_acct.name ?? (onPc ? (s?.device ?? 'This PC') : 'Welcome')) : (onPc ? 'Not linked' : 'Not signed in'),
                style: const TextStyle(fontSize: 42, fontWeight: FontWeight.w400, letterSpacing: -1.6, height: 1.02, color: Orbit.ink),
              ),
              const SizedBox(height: 6),
              Text(signedIn ? (_acct.email ?? '') : (onPc ? 'Link this computer to use Pasiphae here.' : 'Sign in to use Pasiphae from anywhere.'), style: t.bodyMedium),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(child: Stat('${_actionsToday ?? '–'}', 'Done today')),
                  Expanded(child: Stat('${_trusted ?? '–'}', 'Trusted')),
                  Expanded(child: Stat(left == null ? '–' : '$left', 'Asks left')),
                ],
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (s != null && s.device.isNotEmpty) Pill(s.device, icon: Ic.phone),
                  if (s != null && s.android.isNotEmpty) Pill('Android ${s.android}'),
                  const Pill('Free beta', color: Orbit.violet),
                ],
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
            ],
          ),
        ),

        // ── the brain ──
        const SectionLabel('Your AI'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
          child: Column(
            children: [
              OrbitRow(
                icon: Ic.ask,
                iconColor: Orbit.violet,
                title: 'Pasiphae Assistant',
                subtitle: _acct.config?.assistant == true ? 'Built in. Ask from the middle tab, or hold the power button.' : 'Not switched on for this server yet.',
              ),
              const Divider(),
              OrbitRow(
                icon: Ic.bolt,
                iconColor: s?.assistantRole == true ? Orbit.mint : null,
                title: 'Hold the power button',
                subtitle: s?.assistantRole == true
                    ? 'Pasiphae is your phone’s assistant.'
                    : 'Default apps › Digital assistant app › Pasiphae. On Samsung, also Side button › Press and hold › Digital assistant.',
                trailing: s?.assistantRole == true
                    ? const Icon(Ic.check, size: 18, color: Orbit.mint)
                    : TextButton(onPressed: widget.api.openAssistantSettings, child: const Text('Set up')),
              ),
              if (signedIn) ...[
                const Divider(),
                OrbitRow(
                  icon: Ic.note,
                  title: 'What I learned',
                  subtitle: 'Skills and memories. Change or remove any of them.',
                  trailing: const Icon(Ic.chevron, size: 18, color: Orbit.inkFaint),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const LearnedScreen())),
                ),
              ],
              if (mcp != null) ...[
                const Divider(),
                OrbitRow(
                  icon: Ic.graph,
                  title: 'Your own Claude',
                  subtitle: 'Add Pasiphae as a custom connector in Claude.',
                  trailing: IconCircle(
                    icon: Ic.copy,
                    size: 38,
                    tooltip: 'Copy connector URL',
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: mcp));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied. Paste it in Claude › Settings › Connectors.')));
                    },
                  ),
                ),
              ],
            ],
          ),
        ),

        // ── account ──
        const SectionLabel('Account'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
          child: Column(
            children: [
              OrbitRow(icon: Ic.settings, title: 'Settings', subtitle: 'Connection, memory, safety', trailing: const Icon(Ic.chevron, size: 18, color: Orbit.inkFaint), onTap: _openSettings),
              const Divider(),
              OrbitRow(
                icon: Ic.shield,
                title: 'Privacy',
                subtitle: 'What Pasiphae stores and sends',
                trailing: const Icon(Ic.external, size: 18, color: Orbit.inkFaint),
                onTap: () => launchUrl(Uri.parse('${_acct.relay}/privacy'), mode: LaunchMode.externalApplication),
              ),
              if (signedIn) ...[
                const Divider(),
                OrbitRow(icon: Ic.signOut, iconColor: Orbit.rose, title: onPc ? 'Unlink this computer' : 'Sign out', onTap: _signOut),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Google photo, or your initial on the moon's glow.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.url, required this.name, this.size = 56});

  final String? url;
  final String? name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final n = (name ?? '').trim();
    final initial = n.isEmpty ? '?' : n[0].toUpperCase();
    final fallback = Container(
      decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Orbit.glow),
      alignment: Alignment.center,
      child: Text(initial, style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w500, color: Orbit.space)),
    );
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: Orbit.hairline),
        boxShadow: [BoxShadow(color: Orbit.violet.withValues(alpha: 0.25), blurRadius: 24, spreadRadius: -6)],
      ),
      child: ClipOval(
        child: url == null ? fallback : Image.network(url!, fit: BoxFit.cover, errorBuilder: (_, _, _) => fallback),
      ),
    );
  }
}

/// Settings as its own page (opened from Profile), with a live status.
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
    return Scaffold(
      body: OrbitBackground(
        child: SafeArea(
          child: SettingsScreen(
            api: widget.api,
            status: _status,
            onChanged: () {
              _refresh();
              widget.onChanged();
            },
          ),
        ),
      ),
    );
  }
}
