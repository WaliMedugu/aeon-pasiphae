import 'package:flutter/material.dart';

import '../core_api.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'home_screen.dart' show describe, detailLine, entryIcon;

/// Everything Claude did on this phone, as a timeline. Stored only on the phone.
class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key, required this.api});

  final CoreApi api;

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  List<AuditEntry>? _entries;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final e = await widget.api.audit();
    if (mounted) setState(() => _entries = e);
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear activity?'),
        content: const Text('This permanently deletes the activity log on this phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clear', style: TextStyle(color: Orbit.rose))),
        ],
      ),
    );
    if (ok == true) {
      await widget.api.clearAudit();
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
        children: [
          ScreenTitle(
            'Activity',
            subtitle: 'Every step Claude took here. Kept only on this phone.',
            trailing: IconButton(
              onPressed: entries == null || entries.isEmpty ? null : _clear,
              icon: const Icon(Icons.delete_sweep_rounded, color: Orbit.inkFaint),
              tooltip: 'Clear',
            ),
          ),
          const SizedBox(height: 18),
          if (entries == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else if (entries.isEmpty)
            const _Empty()
          else
            GlassCard(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Column(
                children: [
                  for (final (i, e) in entries.indexed) _TimelineRow(e, first: i == 0, last: i == entries.length - 1),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow(this.e, {required this.first, required this.last});

  final AuditEntry e;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final color = e.ok ? Orbit.violet : Orbit.rose;
    final t = e.time;
    final clock = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
    final detail = detailLine(e) ?? '';
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 30,
            child: Column(
              children: [
                Expanded(child: Container(width: 1.4, color: first ? Colors.transparent : Orbit.hairline)),
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: color.withValues(alpha: 0.14), border: Border.all(color: color.withValues(alpha: 0.5))),
                  child: Icon(entryIcon(e), size: 14, color: color),
                ),
                Expanded(child: Container(width: 1.4, color: last ? Colors.transparent : Orbit.hairline)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(describe(e), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: 14)),
                  if (detail.isNotEmpty)
                    Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Orbit.inkSoft)),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(clock, style: const TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
                if (e.source != null)
                  Text(e.source == 'relay' ? 'remote' : e.source!, style: const TextStyle(fontFamily: Orbit.mono, fontSize: 10, color: Orbit.inkFaint)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.all(28),
      child: Column(
        children: [
          const Icon(Icons.nights_stay_rounded, size: 40, color: Orbit.inkFaint),
          const SizedBox(height: 12),
          Text('Quiet sky', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 6),
          Text('When Claude uses your phone, every step appears here.', textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }
}
