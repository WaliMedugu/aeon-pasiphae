import 'package:flutter/material.dart';

import '../core_api.dart';
import '../ui/icons.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Pair with a relay. Pre-filled from a pasiphae://pair link, but always
/// confirmed by you: it shows exactly which relay will get control.
Future<void> showPairSheet(BuildContext context, CoreApi api, {PairLink? initial}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => Padding(
      // Keyboard, and the system navigation bar in edge-to-edge mode.
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheetContext).bottom + MediaQuery.viewPaddingOf(sheetContext).bottom,
      ),
      child: SingleChildScrollView(child: _PairSheet(api: api, initial: initial)),
    ),
  );
}

class _PairSheet extends StatefulWidget {
  const _PairSheet({required this.api, this.initial});

  final CoreApi api;
  final PairLink? initial;

  @override
  State<_PairSheet> createState() => _PairSheetState();
}

class _PairSheetState extends State<_PairSheet> {
  late final _url = TextEditingController(text: widget.initial?.url ?? '');
  late final _token = TextEditingController(text: widget.initial?.token ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.api.pair(_url.text, _token.text);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Paired. Connecting to your relay…')));
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final fromLink = widget.initial != null;
    final host = Uri.tryParse(_url.text)?.host ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(header: true, child: Text('Pair with your relay', style: t.headlineSmall)),
          const SizedBox(height: 12),
          if (fromLink)
            GlassCard(
              tint: Orbit.amber,
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Ic.warning, color: Orbit.amber),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'A link wants to pair this phone with $host. Only continue if you set up that relay yourself: '
                      'whoever runs it can ask to control your phone.',
                      style: t.bodyMedium?.copyWith(color: Orbit.ink),
                    ),
                  ),
                ],
              ),
            )
          else
            Text.rich(
              TextSpan(children: [
                const TextSpan(text: 'Paste the relay address and pairing token that '),
                TextSpan(text: 'npm run setup', style: TextStyle(fontFamily: Orbit.mono, fontSize: 13.5, color: Orbit.ink)),
                const TextSpan(text: ' printed.'),
              ]),
              style: t.bodyMedium,
            ),
          const SizedBox(height: 20),
          TextField(
            controller: _url,
            style: TextStyle(color: Orbit.ink),
            decoration: const InputDecoration(labelText: 'Relay address', hintText: 'https://pasiphae-relay.you.workers.dev'),
            keyboardType: TextInputType.url,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _token,
            style: TextStyle(color: Orbit.ink),
            decoration: const InputDecoration(labelText: 'Pairing token'),
            autocorrect: false,
            obscureText: fromLink,
            onChanged: (_) => setState(() {}),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text(_error!, style: t.bodyMedium?.copyWith(color: Orbit.rose))),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy || _url.text.trim().isEmpty || _token.text.trim().isEmpty ? null : _pair,
            child: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(fromLink ? 'Pair with $host' : 'Pair'),
          ),
        ],
      ),
    );
  }
}
