import 'package:flutter/material.dart';

import '../account.dart';
import '../ui/icons.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// What I learned: everything Pasiphae keeps about how your apps work and who
/// you are, in one place. Tap a note to edit it; the cross removes it.
class LearnedScreen extends StatefulWidget {
  const LearnedScreen({super.key});

  @override
  State<LearnedScreen> createState() => _LearnedScreenState();
}

class _LearnedScreenState extends State<LearnedScreen> {
  Learned? _data;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await Account.instance.learned();
    if (!mounted) return;
    setState(() {
      _failed = d == null;
      if (d != null) _data = d;
    });
  }

  Future<void> _change({required String kind, required String op, int? index, String? app, String? note}) async {
    final ok = await Account.instance.changeLearned(kind: kind, op: op, index: index, app: app, note: note);
    if (!mounted) return;
    if (!ok) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn’t save that. Check your connection.')));
    await _load();
  }

  /// One dialog for adding and editing. [askApp] adds the app's name field (a new skill).
  Future<({String app, String note})?> _edit({required String title, String note = '', String hint = '', bool askApp = false}) {
    final noteBox = TextEditingController(text: note);
    final appBox = TextEditingController();
    return showDialog<({String app, String note})>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (askApp)
              TextField(
                controller: appBox,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                style: const TextStyle(color: Orbit.ink),
                decoration: const InputDecoration(hintText: 'App, e.g. WhatsApp'),
              ),
            TextField(
              controller: noteBox,
              autofocus: !askApp,
              maxLines: 4,
              minLines: 2,
              style: const TextStyle(color: Orbit.ink),
              decoration: InputDecoration(hintText: hint),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, (app: appBox.text.trim(), note: noteBox.text.trim())), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<void> _addSkill() async {
    final r = await _edit(title: 'Teach Pasiphae a route', hint: 'e.g. To message someone: search → name → message box', askApp: true);
    if (r == null || r.app.isEmpty || r.note.isEmpty) return;
    await _change(kind: 'skill', op: 'add', app: r.app, note: r.note);
  }

  Future<void> _editSkill(int index, Skill s) async {
    final r = await _edit(title: s.app, note: s.note);
    if (r == null || r.note.isEmpty || r.note == s.note) return;
    await _change(kind: 'skill', op: 'edit', index: index, note: r.note);
  }

  Future<void> _addProfile() async {
    final r = await _edit(title: 'Something about you', hint: 'e.g. Milo is my brother. I sell video editing to food brands.');
    if (r == null || r.note.isEmpty) return;
    await _change(kind: 'profile', op: 'add', note: r.note);
  }

  Future<void> _editProfile(int index, String old) async {
    final r = await _edit(title: 'About you', note: old);
    if (r == null || r.note.isEmpty || r.note == old) return;
    await _change(kind: 'profile', op: 'edit', index: index, note: r.note);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final d = _data;
    // Skills grouped by app, each keeping its place in the server's list (edits go by index).
    final byApp = <String, List<(int, Skill)>>{};
    for (final (i, s) in (d?.skills ?? const <Skill>[]).indexed) {
      final key = byApp.keys.firstWhere((k) => k.toLowerCase() == s.app.toLowerCase(), orElse: () => s.app);
      byApp.putIfAbsent(key, () => []).add((i, s));
    }
    final apps = byApp.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    return Scaffold(
      body: OrbitBackground(
        child: SafeArea(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 60),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 10, 0, 6),
                  child: Row(
                    children: [
                      IconCircle(icon: Ic.back, tooltip: 'Back', onTap: () => Navigator.of(context).pop()),
                      const SizedBox(width: 14),
                      Expanded(child: Text('What I learned', style: t.titleLarge)),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                  child: Text('Pasiphae writes these as it works, so it’s quicker next time. They’re yours: tap one to change it, or remove it.', style: t.bodyMedium),
                ),
                if (d == null)
                  Padding(
                    padding: const EdgeInsets.only(top: 60),
                    child: Center(
                      child: _failed
                          ? TextButton(onPressed: _load, child: const Text('Couldn’t load. Try again'))
                          : const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  )
                else ...[
                  // ── skills ──
                  SectionLabel('How your apps work', trailing: GestureDetector(onTap: _addSkill, child: const Icon(Ic.add, size: 20, color: Orbit.violet))),
                  if (apps.isEmpty)
                    const GlassCard(
                      padding: EdgeInsets.fromLTRB(16, 6, 8, 6),
                      child: OrbitRow(icon: Ic.bolt, title: 'Nothing yet', subtitle: 'After a job that takes a few tries, the way that worked is saved here.'),
                    ),
                  for (final app in apps) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                      child: Text(app, style: const TextStyle(fontFamily: Orbit.mono, fontSize: 12, color: Orbit.inkSoft)),
                    ),
                    GlassCard(
                      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                      child: Column(
                        children: [
                          for (final (n, (i, s)) in byApp[app]!.indexed) ...[
                            if (n > 0) const Divider(),
                            OrbitRow(
                              dense: true,
                              title: s.note,
                              subtitle: s.lesson ? 'From a job that went wrong' : null,
                              onTap: () => _editSkill(i, s),
                              trailing: IconButton(
                                icon: const Icon(Ic.close, size: 18, color: Orbit.inkFaint),
                                tooltip: 'Remove',
                                onPressed: () => _change(kind: 'skill', op: 'remove', index: i),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  // ── profile ──
                  SectionLabel('About you', trailing: GestureDetector(onTap: _addProfile, child: const Icon(Ic.add, size: 20, color: Orbit.violet))),
                  GlassCard(
                    padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                    child: d.profile.isEmpty
                        ? const OrbitRow(icon: Ic.user, title: 'Nothing yet', subtitle: 'People, projects and preferences you mention are kept here.')
                        : Column(
                            children: [
                              for (final (i, n) in d.profile.indexed) ...[
                                if (i > 0) const Divider(),
                                OrbitRow(
                                  dense: true,
                                  title: n,
                                  onTap: () => _editProfile(i, n),
                                  trailing: IconButton(
                                    icon: const Icon(Ic.close, size: 18, color: Orbit.inkFaint),
                                    tooltip: 'Remove',
                                    onPressed: () => _change(kind: 'profile', op: 'remove', index: i),
                                  ),
                                ),
                              ],
                            ],
                          ),
                  ),

                  // ── the conversation so far ──
                  if (d.summary.isNotEmpty) ...[
                    const SectionLabel('Earlier in this chat'),
                    GlassCard(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(d.summary, style: t.bodyMedium),
                          const SizedBox(height: 10),
                          const Text('Clear chat (on the Ask tab) forgets this.', style: TextStyle(fontSize: 12, color: Orbit.inkFaint)),
                        ],
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
