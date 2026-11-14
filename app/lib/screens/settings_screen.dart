import 'package:flutter/material.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'pair_sheet.dart';
import '../ui/icons.dart';

/// Relay, connected Claude apps, what Claude knows about you, USB control.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.api, required this.status, required this.onChanged});

  final CoreApi api;
  final CoreStatus? status;
  final VoidCallback onChanged;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Future<List<Grant>>? _grants;
  Map<String, List<String>>? _memory;

  @override
  void initState() {
    super.initState();
    _loadMemory();
    if (widget.status?.relayState == RelayState.online) _grants = widget.api.grants();
  }

  Future<void> _loadMemory() async {
    final m = await widget.api.memory();
    if (mounted) setState(() => _memory = m);
  }

  void _loadGrants() => setState(() => _grants = widget.api.grants());

  Future<void> _addNote(String scope) async {
    final controller = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(scope == 'me' ? 'Something about you' : 'A note about $scope'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          style: const TextStyle(color: Orbit.ink),
          decoration: InputDecoration(
            hintText: scope == 'me' ? 'e.g. I write short, lowercase, no full stops. I sign off with "W".' : 'e.g. Search is the magnifier at top right.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, controller.text), child: const Text('Save')),
        ],
      ),
    );
    if (note != null && note.trim().isNotEmpty) {
      await widget.api.memoryAdd(scope, note.trim());
      _loadMemory();
    }
  }

  Future<void> _unpair() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Unpair from relay?'),
        content: const Text('Claude won’t reach this phone through the relay until you pair again. This phone’s key is deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Unpair', style: TextStyle(color: Orbit.rose))),
        ],
      ),
    );
    if (ok == true) {
      await widget.api.unpair();
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.status;
    final me = _memory?['me'] ?? const <String>[];
    final appNotes = (_memory?.entries.where((e) => e.key != 'me').toList() ?? [])..sort((a, b) => a.key.compareTo(b.key));
    final online = s?.relayState == RelayState.online;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
      children: [
        ScreenTitle(
          'Settings',
          leading: Navigator.of(context).canPop() ? IconCircle(icon: Ic.back, tooltip: 'Back', onTap: () => Navigator.of(context).pop()) : null,
        ),

        // ── relay ──
        SectionLabel(Account.instance.hosted ? 'Connection' : 'Relay'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
          child: Column(
            children: [
              OrbitRow(
                icon: online ? Ic.online : Ic.offline,
                iconColor: online ? Orbit.mint : Orbit.inkFaint,
                title: s?.paired == true ? s!.relayHost : 'Not paired',
                subtitle: switch (s?.relayState) {
                  RelayState.online => 'Connected',
                  RelayState.connecting => 'Connecting…',
                  RelayState.offline => s?.relayError ?? 'Reconnecting…',
                  _ => 'Pair to use Pasiphae from Claude anywhere',
                },
              ),
              const Divider(),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (s?.paired == true) TextButton(onPressed: _unpair, child: const Text('Unpair', style: TextStyle(color: Orbit.rose))),
                  TextButton(
                    onPressed: () async {
                      await showPairSheet(context, widget.api);
                      widget.onChanged();
                    },
                    child: Text(s?.paired == true ? 'Pair again' : 'Pair'),
                  ),
                ],
              ),
            ],
          ),
        ),

        // ── connected Claude apps ──
        SectionLabel('Connected Claude apps', trailing: GestureDetector(onTap: online ? _loadGrants : null, child: Icon(Ic.refresh, size: 18, color: online ? Orbit.violet : Orbit.inkFaint))),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
          child: !online
              ? const OrbitRow(icon: Ic.blocked, iconColor: Orbit.inkFaint, title: 'Connect to your relay to see them')
              : FutureBuilder<List<Grant>>(
                  future: _grants,
                  builder: (context, snap) {
                    if (_grants == null || snap.connectionState != ConnectionState.done) {
                      return const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator());
                    }
                    if (snap.hasError) return OrbitRow(icon: Ic.warning, iconColor: Orbit.rose, title: 'Couldn’t load', subtitle: '${snap.error}');
                    final list = snap.data ?? const [];
                    if (list.isEmpty) {
                      return const OrbitRow(icon: Ic.key, title: 'None yet', subtitle: 'Add Pasiphae as a connector in Claude; you’ll approve it here.');
                    }
                    return Column(
                      children: [
                        for (final (i, g) in list.indexed) ...[
                          if (i > 0) const Divider(),
                          OrbitRow(
                            icon: Ic.key,
                            iconColor: Orbit.mint,
                            title: g.client,
                            subtitle: g.createdAt == null ? null : 'Since ${g.createdAt!.toLocal().toString().substring(0, 16)}',
                            trailing: TextButton(
                              onPressed: () async {
                                await widget.api.revokeGrant(g.id);
                                _loadGrants();
                              },
                              child: const Text('Revoke', style: TextStyle(color: Orbit.rose)),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
        ),

        // ── memory ──
        SectionLabel('About you', trailing: GestureDetector(onTap: () => _addNote('me'), child: const Icon(Ic.add, size: 20, color: Orbit.violet))),
        _Notes(
          scope: 'me',
          notes: me,
          empty: 'Claude reads these before writing as you: how you write, names, sign-offs.',
          api: widget.api,
          onChanged: _loadMemory,
        ),
        if (appNotes.isNotEmpty) ...[
          const SectionLabel('What Claude learned about your apps'),
          for (final e in appNotes) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(e.key, style: const TextStyle(fontFamily: Orbit.mono, fontSize: 12, color: Orbit.inkSoft)),
            ),
            _Notes(scope: e.key, notes: e.value, empty: '', api: widget.api, onChanged: _loadMemory),
            const SizedBox(height: 12),
          ],
        ],

        // ── advanced ──
        const SectionLabel('Advanced'),
        GlassCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          child: OrbitRow(
            icon: Ic.usb,
            title: 'USB control',
            subtitle: 'Lets Claude Code on a computer with USB debugging access use this phone. Applies next time Pasiphae starts.',
            trailing: Switch(
              value: s?.devLinkEnabled ?? true,
              onChanged: (v) async {
                await widget.api.setDevLink(v);
                widget.onChanged();
              },
            ),
          ),
        ),
        const SizedBox(height: 24),
        if (s != null)
          Center(
            child: Text('${s.device} · Android ${s.android}', style: const TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
          ),
      ],
    );
  }
}

class _Notes extends StatelessWidget {
  const _Notes({required this.scope, required this.notes, required this.empty, required this.api, required this.onChanged});

  final String scope;
  final List<String> notes;
  final String empty;
  final CoreApi api;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: notes.isEmpty
          ? OrbitRow(icon: Ic.note, title: 'Nothing yet', subtitle: empty)
          : Column(
              children: [
                for (final (i, n) in notes.indexed) ...[
                  if (i > 0) const Divider(),
                  OrbitRow(
                    dense: true,
                    title: n,
                    trailing: IconButton(
                      icon: const Icon(Ic.close, size: 18, color: Orbit.inkFaint),
                      tooltip: 'Remove',
                      onPressed: () async {
                        await api.memoryRemove(scope, i);
                        onChanged();
                      },
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}
