import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core_api.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import '../ui/icons.dart';

/// Per-app trust: what makes remote use both fast and safe. Everyday apps you
/// mark Trusted send without asking; everything else asks first.
/// Shown inside the shell, which already draws the "Apps" title.
class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key, required this.api, required this.status, required this.onChanged});

  final CoreApi api;
  final CoreStatus? status;
  final VoidCallback onChanged;

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

/// What each level means in colour: moss = free, ochre = needs you, brick = stopped.
Color trustColor(TrustLevel l) => switch (l) {
      TrustLevel.trusted => Orbit.mint,
      TrustLevel.ask => Orbit.amber,
      TrustLevel.readOnly => Orbit.inkSoft,
      TrustLevel.blocked => Orbit.rose,
    };

IconData trustIcon(TrustLevel l) => switch (l) {
      TrustLevel.trusted => Ic.verified,
      TrustLevel.ask => Ic.hand,
      TrustLevel.readOnly => Ic.eye,
      TrustLevel.blocked => Ic.blocked,
    };

class _AppsScreenState extends State<AppsScreen> {
  List<AppTrust>? _apps;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final apps = await widget.api.apps();
    if (mounted) setState(() => _apps = apps);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final apps = _apps;
    final def = widget.status?.defaultTrust ?? TrustLevel.ask;
    final q = _query.toLowerCase();
    final shown = apps?.where((a) => q.isEmpty || a.label.toLowerCase().contains(q) || a.pkg.contains(q)).toList();
    // Apps you've decided about first, then the rest.
    shown?.sort((a, b) {
      int rank(AppTrust x) => x.locked ? 2 : (x.level != null ? 0 : 1);
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(20, 4, 20, 40 + MediaQuery.paddingOf(context).bottom),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text('What Claude may do in each app. Your phone enforces this, whatever Claude asks.', style: t.bodyMedium),
          ),

          // ── the four levels ──
          const SectionLabel('Levels'),
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Column(
              children: [
                for (final l in TrustLevel.values)
                  OrbitRow(dense: true, icon: trustIcon(l), iconColor: trustColor(l), title: l.label, subtitle: l.blurb),
              ],
            ),
          ),

          // ── the default ──
          const SectionLabel('Every other app'),
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
            child: OrbitRow(
              icon: Ic.apps,
              title: 'Default',
              subtitle: 'For apps you haven’t set',
              trailing: _LevelMenu(
                app: 'Default',
                value: def,
                allowDefault: false,
                onSelected: (l) async {
                  if (l == null) return;
                  await widget.api.setDefaultTrust(l);
                  widget.onChanged();
                },
              ),
            ),
          ),

          // ── every app ──
          const SectionLabel('Your apps'),
          TextField(
            decoration: InputDecoration(prefixIcon: Icon(Ic.search, color: Orbit.inkFaint, size: 20), hintText: 'Search apps'),
            style: TextStyle(color: Orbit.ink),
            onChanged: (v) => setState(() => _query = v),
          ),
          const SizedBox(height: 12),
          if (shown == null)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
            )
          else if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
              child: Text(q.isEmpty ? 'No apps found on this phone.' : 'No apps match “$_query”.', style: t.bodyMedium),
            )
          else
            GlassCard(
              padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
              child: Column(
                children: [
                  for (final a in shown)
                    OrbitRow(
                      title: a.label,
                      subtitle: a.locked ? 'Always blocked: keeps passwords and codes private' : null,
                      trailing: a.locked
                          ? Semantics(
                              label: 'Locked',
                              child: SizedBox(width: 44, height: 44, child: Icon(Ic.lock, color: Orbit.rose, size: 20)),
                            )
                          : _LevelMenu(
                              app: a.label,
                              value: a.level,
                              fallback: def,
                              onSelected: (l) async {
                                HapticFeedback.selectionClick();
                                await widget.api.setTrust(a.pkg, l);
                                _load();
                              },
                            ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The level an app is on, as a quiet trailing label; tap for the menu.
/// An app on the default shows the default's name, softer, with "(default)".
class _LevelMenu extends StatelessWidget {
  const _LevelMenu({required this.app, required this.value, required this.onSelected, this.fallback, this.allowDefault = true});

  final String app;
  final TrustLevel? value;
  final TrustLevel? fallback;
  final bool allowDefault;
  final ValueChanged<TrustLevel?> onSelected;

  @override
  Widget build(BuildContext context) {
    final shown = value ?? fallback ?? TrustLevel.ask;
    final inherited = value == null && allowDefault;
    final label = inherited ? '${shown.label} (default)' : shown.label;
    return Semantics(
      button: true,
      label: '$app: $label. Change',
      excludeSemantics: true,
      child: PopupMenuButton<Object>(
        tooltip: 'Change',
        onSelected: (v) => onSelected(v is TrustLevel ? v : null),
        itemBuilder: (_) => [
          if (allowDefault) const PopupMenuItem(value: 'default', child: Text('Use default')),
          for (final l in TrustLevel.values)
            PopupMenuItem(
              value: l,
              child: Row(
                children: [
                  Icon(trustIcon(l), size: 18, color: trustColor(l)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l.label, style: TextStyle(color: Orbit.ink))),
                  if (l == value) Icon(Ic.check, size: 16, color: Orbit.ink),
                ],
              ),
            ),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(trustIcon(shown), size: 16, color: inherited ? Orbit.inkFaint : trustColor(shown)),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(fontSize: 14, color: inherited ? Orbit.inkFaint : Orbit.ink)),
                const SizedBox(width: 4),
                Icon(Ic.caretDown, size: 14, color: Orbit.inkFaint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
