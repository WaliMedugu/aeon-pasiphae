import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core_api.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Per-app trust: what makes remote use both fast and safe. Everyday apps you
/// mark Trusted send without asking; everything else asks first.
class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key, required this.api, required this.status, required this.onChanged});

  final CoreApi api;
  final CoreStatus? status;
  final VoidCallback onChanged;

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

Color trustColor(TrustLevel l) => switch (l) {
      TrustLevel.trusted => Orbit.mint,
      TrustLevel.ask => Orbit.violet,
      TrustLevel.readOnly => Orbit.inkSoft,
      TrustLevel.blocked => Orbit.rose,
    };

IconData trustIcon(TrustLevel l) => switch (l) {
      TrustLevel.trusted => Icons.verified_rounded,
      TrustLevel.ask => Icons.front_hand_rounded,
      TrustLevel.readOnly => Icons.visibility_rounded,
      TrustLevel.blocked => Icons.block_rounded,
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
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
        children: [
          const ScreenTitle('Apps', subtitle: 'What Claude may do in each app. Your phone enforces this, whatever Claude asks.'),
          const SectionLabel('Levels'),
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Column(
              children: [
                for (final l in TrustLevel.values)
                  OrbitRow(dense: true, icon: trustIcon(l), iconColor: trustColor(l), title: l.label, subtitle: l.blurb),
              ],
            ),
          ),
          const SectionLabel('Every other app'),
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
            child: OrbitRow(
              icon: Icons.apps_rounded,
              title: 'Default',
              subtitle: 'For apps you haven’t set',
              trailing: _LevelChip(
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
          const SizedBox(height: 18),
          TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded, color: Orbit.inkFaint), hintText: 'Search apps'),
            style: const TextStyle(color: Orbit.ink),
            onChanged: (v) => setState(() => _query = v),
          ),
          const SizedBox(height: 14),
          if (shown == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else
            GlassCard(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
              child: Column(
                children: [
                  for (final (i, a) in shown.indexed) ...[
                    if (i > 0) const Divider(),
                    OrbitRow(
                      title: a.label,
                      subtitle: a.locked ? 'Always blocked: keeps passwords and codes private' : null,
                      trailing: a.locked
                          ? const Icon(Icons.lock_rounded, color: Orbit.rose, size: 20)
                          : _LevelChip(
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
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LevelChip extends StatelessWidget {
  const _LevelChip({required this.value, required this.onSelected, this.fallback, this.allowDefault = true});

  final TrustLevel? value;
  final TrustLevel? fallback;
  final bool allowDefault;
  final ValueChanged<TrustLevel?> onSelected;

  @override
  Widget build(BuildContext context) {
    final shown = value ?? fallback ?? TrustLevel.ask;
    final inherited = value == null && allowDefault;
    final color = trustColor(shown);
    return PopupMenuButton<Object>(
      tooltip: 'Change',
      onSelected: (v) => onSelected(v is TrustLevel ? v : null),
      itemBuilder: (_) => [
        if (allowDefault) const PopupMenuItem(value: 'default', child: Text('Use default')),
        for (final l in TrustLevel.values)
          PopupMenuItem(
            value: l,
            child: Row(children: [Icon(trustIcon(l), size: 18, color: trustColor(l)), const SizedBox(width: 10), Text(l.label)]),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: inherited ? 0.04 : 0.14),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: inherited ? 0.25 : 0.55)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(trustIcon(shown), size: 14, color: color),
            const SizedBox(width: 6),
            Text(inherited ? '${shown.label} (default)' : shown.label, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}
