import 'package:flutter/material.dart';

import '../core_api.dart';
import '../ui/icons.dart';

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
    final fromLink = widget.initial != null;
    final host = Uri.tryParse(_url.text)?.host ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Pair with your relay', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          if (fromLink)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0x1FFFB547),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0x66FFB547)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Ic.moon, color: Color(0xFFFFB547)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'A link wants to pair this phone with $host. Only continue if you set up that relay yourself: '
                      'whoever runs it can ask to control your phone.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            )
          else
            Text('Paste the relay address and pairing token printed by `npm run setup`.', style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 16),
          TextField(
            controller: _url,
            style: const TextStyle(color: Color(0xFFF3F0FF)),
            decoration: const InputDecoration(labelText: 'Relay address', hintText: 'https://pasiphae-relay.you.workers.dev'),
            keyboardType: TextInputType.url,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _token,
            style: const TextStyle(color: Color(0xFFF3F0FF)),
            decoration: const InputDecoration(labelText: 'Pairing token'),
            autocorrect: false,
            obscureText: fromLink,
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 20),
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
