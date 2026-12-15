import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../account.dart';
import '../core_api.dart';
import '../voice.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'pair_sheet.dart';
import '../ui/icons.dart';

/// Shows the "Hey Pasiphae" row; keep in step with WakeWordService.ENABLED.
const _wakeWordReady = true;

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
          style: TextStyle(color: Orbit.ink),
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
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text('Unpair', style: TextStyle(color: Orbit.rose))),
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
    const rowPad = EdgeInsets.fromLTRB(16, 4, 10, 4);
    return SubPage(
      title: 'Settings',
      children: [
        // ── appearance ──
        const SectionLabel('Appearance'),
        Segmented<Appearance>(
          value: Looks.instance.mode,
          options: const [
            (Appearance.system, 'System', Ic.phone),
            (Appearance.light, 'Light', Ic.sun),
            (Appearance.dark, 'Dark', Ic.moon),
          ],
          onChanged: Looks.instance.set,
        ),

        // ── voice ──
        if (Account.instance.hosted && Account.instance.config?.voice == true) ...[
          const SectionLabel('Voice'),
          GlassCard(
            padding: rowPad,
            child: Column(
              children: [
                OrbitRow(
                  icon: Ic.volume,
                  title: 'Pasiphae’s voice',
                  subtitle: '${_cap(Account.instance.voiceName)}. Used when you speak to it.',
                  onTap: () async {
                    await showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => const VoicePicker());
                    if (mounted) setState(() {});
                  },
                ),
                if (_wakeWordReady)
                  OrbitRow(
                    icon: Ic.mic,
                    title: '“Hey Pasiphae”',
                    subtitle: 'Say it to open the assistant bar. Listens on this phone only: while you’re using it, and all the time on the charger. Rests with the screen off on battery.',
                    trailing: Switch(
                      value: s?.wakeWord == true,
                      onChanged: (on) async {
                        if (on && !await Voice.instance.init()) return; // needs the microphone
                        await widget.api.setWakeWord(on);
                        widget.onChanged();
                      },
                    ),
                  ),
                _SpeedRow(onChanged: () => setState(() {})),
                _StepsRow(onChanged: () => setState(() {})),
              ],
            ),
          ),
        ],

        // ── connection ──
        SectionLabel(Account.instance.hosted ? 'Connection' : 'Relay'),
        GlassCard(
          padding: rowPad,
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
              OrbitRow(
                icon: Ic.link,
                title: s?.paired == true ? 'Pair again' : 'Pair',
                onTap: () async {
                  await showPairSheet(context, widget.api);
                  widget.onChanged();
                },
              ),
              if (s?.paired == true)
                OrbitRow(
                  icon: Ic.blocked,
                  iconColor: Orbit.rose,
                  title: 'Unpair',
                  trailing: const SizedBox.shrink(),
                  onTap: _unpair,
                ),
            ],
          ),
        ),

        // ── connected Claude apps ──
        SectionLabel(
          'Connected Claude apps',
          trailing: IconCircle(icon: Ic.refresh, size: 40, tooltip: 'Refresh', color: online ? Orbit.ink : Orbit.inkFaint, onTap: online ? _loadGrants : null),
        ),
        GlassCard(
          padding: rowPad,
          child: !online
              ? OrbitRow(icon: Ic.blocked, iconColor: Orbit.inkFaint, title: 'Connect to your relay to see them')
              : FutureBuilder<List<Grant>>(
                  future: _grants,
                  builder: (context, snap) {
                    if (_grants == null || snap.connectionState != ConnectionState.done) {
                      return const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator());
                    }
                    if (snap.hasError) return OrbitRow(icon: Ic.warning, iconColor: Orbit.rose, title: 'Couldn’t load', subtitle: '${snap.error}');
                    final list = snap.data ?? const [];
                    if (list.isEmpty) {
                      return const OrbitRow(icon: Ic.key, title: 'None yet', subtitle: 'Add Pasiphae as a connector in Claude. You’ll approve it here.');
                    }
                    return Column(
                      children: [
                        for (final g in list)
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
                              child: Text('Revoke', style: TextStyle(color: Orbit.rose)),
                            ),
                          ),
                      ],
                    );
                  },
                ),
        ),

        // ── memory ──
        SectionLabel('About you', trailing: IconCircle(icon: Ic.add, size: 40, tooltip: 'Add a note about you', onTap: () => _addNote('me'))),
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
              child: Text(e.key, style: TextStyle(fontFamily: Orbit.mono, fontSize: 12, color: Orbit.inkSoft)),
            ),
            _Notes(scope: e.key, notes: e.value, empty: '', api: widget.api, onChanged: _loadMemory),
            const SizedBox(height: 12),
          ],
        ],

        // ── advanced ──
        const SectionLabel('Advanced'),
        GlassCard(
          padding: rowPad,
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
        const SizedBox(height: 28),
        if (s != null)
          Center(
            child: Text('${s.device} · Android ${s.android}', style: TextStyle(fontFamily: Orbit.mono, fontSize: 11, color: Orbit.inkFaint)),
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
      padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
      child: notes.isEmpty
          ? OrbitRow(icon: Ic.note, title: 'Nothing yet', subtitle: empty)
          : Column(
              children: [
                for (final (i, n) in notes.indexed)
                  OrbitRow(
                    dense: true,
                    title: n,
                    trailing: IconButton(
                      icon: Icon(Ic.close, size: 18, color: Orbit.inkFaint),
                      tooltip: 'Remove',
                      onPressed: () async {
                        await api.memoryRemove(scope, i);
                        onChanged();
                      },
                    ),
                  ),
              ],
            ),
    );
  }
}

String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Every Aura-2 voice, each with a play button to hear it first.
class VoicePicker extends StatefulWidget {
  const VoicePicker({super.key});

  @override
  State<VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends State<VoicePicker> {
  static const _voices = [
    'luna', 'thalia', 'andromeda', 'helena', 'asteria', 'athena', 'aurora', 'iris', 'juno', 'hera', 'minerva', 'ophelia',
    'phoebe', 'vesta', 'callista', 'cora', 'cordelia', 'delia', 'electra', 'harmonia', 'amalthea', 'pandora', 'theia',
    'apollo', 'arcas', 'aries', 'atlas', 'draco', 'hermes', 'hyperion', 'janus', 'jupiter', 'mars', 'neptune', 'odysseus',
    'orion', 'orpheus', 'pluto', 'saturn', 'zeus',
  ];
  final _player = AudioPlayer();
  String? _loading;

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _preview(String v) async {
    setState(() => _loading = v);
    final audio = await Account.instance.speak('Hi, I’m Pasiphae. Tell me what you need.', voice: v);
    if (!mounted) return;
    setState(() => _loading = null);
    if (audio != null) {
      await _player.play(BytesSource(audio, mimeType: 'audio/mpeg'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = Account.instance.voiceName;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Semantics(header: true, child: Text('Choose a voice', style: Theme.of(context).textTheme.headlineSmall)),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                for (final v in _voices)
                  OrbitRow(
                    dense: true,
                    icon: v == current ? Ic.check : Ic.volume,
                    iconColor: v == current ? Orbit.mint : null,
                    title: _cap(v),
                    onTap: () {
                      Account.instance.voiceName = v;
                      setState(() {});
                    },
                    trailing: _loading == v
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : IconCircle(icon: Ic.play, size: 36, tooltip: 'Hear ${_cap(v)}', onTap: () => _preview(v)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Speaking speed for Pasiphae's voice: three steps, side by side.
class _SpeedRow extends StatelessWidget {
  const _SpeedRow({required this.onChanged});
  final VoidCallback onChanged;

  static const _rates = [1.0, 1.1, 1.2, 1.35];

  @override
  Widget build(BuildContext context) {
    final now = Account.instance.speechRate;
    final selected = _rates.firstWhere((r) => (now - r).abs() < 0.01, orElse: () => -1);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Ic.waveform, size: 22, color: Orbit.inkSoft),
              const SizedBox(width: 14),
              Text('Speaking speed', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w400)),
            ],
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(left: 36),
            child: Segmented<double>(
              value: selected,
              options: [for (final r in _rates) (r, r == 1.0 ? '1×' : '$r×', null)],
              onChanged: (r) {
                Account.instance.speechRate = r;
                onChanged();
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// How many rounds of actions the assistant may take for one request before it
/// checks back ("Say continue to carry on"). Higher = longer jobs, more usage.
class _StepsRow extends StatelessWidget {
  const _StepsRow({required this.onChanged});
  final VoidCallback onChanged;

  static const _stops = [10, 25, 50, 100, 200, 500];

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final now = Account.instance.maxSteps;
    var i = _stops.indexWhere((s) => s >= now);
    if (i < 0) i = _stops.length - 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Ic.route, size: 22, color: Orbit.inkSoft),
              const SizedBox(width: 14),
              Expanded(child: Text('Steps per task', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w400))),
              Text('${_stops[i]}${_stops[i] == Account.defaultMaxSteps ? ' (default)' : ''}', style: TextStyle(fontFamily: Orbit.mono, color: Orbit.inkSoft, fontSize: 13.5)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 36, top: 3),
            child: Text('How far she goes on one request before checking back. Big jobs like finding clients need more.', style: t.bodySmall?.copyWith(color: Orbit.inkSoft, fontSize: 13.5)),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 20),
            child: Slider(
              value: i.toDouble(),
              min: 0,
              max: (_stops.length - 1).toDouble(),
              divisions: _stops.length - 1,
              label: '${_stops[i]}',
              activeColor: Orbit.ink,
              inactiveColor: Orbit.glassHigh,
              onChanged: (v) {
                Account.instance.maxSteps = _stops[v.round()];
                onChanged();
              },
            ),
          ),
        ],
      ),
    );
  }
}
