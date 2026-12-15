import 'package:flutter/material.dart';

import '../core_api.dart';
import '../ui/icons.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'home_screen.dart' show describe, detailLine, entryIcon, entryTone;

/// Everything Claude did on this phone, as a timeline grouped by day. Stored only
/// on the phone. The shell draws the page title; this starts with the content.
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
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text('Clear', style: TextStyle(color: Orbit.rose))),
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
    final t = Theme.of(context).textTheme;
    return RefreshIndicator(
      onRefresh: _load,
      color: Orbit.ink,
      backgroundColor: Orbit.spaceHigh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(20, 4, 20, 40 + MediaQuery.paddingOf(context).bottom),
        children: [
          // The page's one action sits quietly beside its one line of context.
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text('Every step Claude took here. Kept only on this phone.', style: t.bodyMedium),
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: entries == null || entries.isEmpty ? null : _clear,
                style: TextButton.styleFrom(
                  foregroundColor: Orbit.inkSoft,
                  disabledForegroundColor: Orbit.inkFaint.withValues(alpha: 0.6),
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Ic.broom, size: 18),
                label: const Text('Clear'),
              ),
            ],
          ),
          if (entries == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else if (entries.isEmpty)
            const EmptyNote(title: 'Nothing yet', body: 'When Claude uses your phone, every step appears here.')
          else
            for (final (day, items) in _byDay(entries)) ...[
              SectionLabel(_dayLabel(day)),
              GlassCard(
                padding: const EdgeInsets.fromLTRB(16, 4, 14, 4),
                child: Column(children: [for (final e in items) _EntryRow(e)]),
              ),
            ],
        ],
      ),
    );
  }
}

/// Consecutive entries grouped by calendar day, keeping the log's order.
List<(DateTime, List<AuditEntry>)> _byDay(List<AuditEntry> entries) {
  final groups = <(DateTime, List<AuditEntry>)>[];
  for (final e in entries) {
    final d = DateTime(e.time.year, e.time.month, e.time.day);
    if (groups.isNotEmpty && groups.last.$1 == d) {
      groups.last.$2.add(e);
    } else {
      groups.add((d, [e]));
    }
  }
  return groups;
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// "Today", "Yesterday", "Monday 8 December" (the year only when it isn't this one).
String _dayLabel(DateTime day) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  final base = '${_weekdays[day.weekday - 1]} ${day.day} ${_months[day.month - 1]}';
  return day.year == now.year ? base : '$base ${day.year}';
}

/// One step: a bare icon, what happened, why (if it matters), and the time.
/// Ochre when it waited for your OK, brick when it failed or was stopped.
class _EntryRow extends StatelessWidget {
  const _EntryRow(this.e);

  final AuditEntry e;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final tone = entryTone(e);
    final time = e.time;
    String two(int n) => n.toString().padLeft(2, '0');
    final clock = '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
    final detail = detailLine(e);
    final source = e.source == null ? null : (e.source == 'relay' ? 'remote' : e.source!);
    return MergeSemantics(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(entryIcon(e), size: 20, color: tone ?? Orbit.inkSoft),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(describe(e), style: t.titleMedium?.copyWith(fontSize: 15, fontWeight: FontWeight.w400)),
                    if (detail != null && detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(fontSize: 13.5, color: tone ?? Orbit.inkSoft)),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(clock, style: TextStyle(fontFamily: Orbit.mono, fontSize: 12, color: Orbit.inkFaint)),
                    if (source != null) ...[
                      const SizedBox(height: 2),
                      Text(source, style: TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
