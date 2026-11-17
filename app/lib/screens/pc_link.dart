import 'dart:async';

import 'package:flutter/material.dart';

import '../account.dart';
import '../core_api.dart';
import '../ui/orb.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Linking a computer: there's no password and no sign-in here. You name your
/// account by email, this screen shows a number, and your phone asks you to
/// approve the same number. The phone is the key.
class PcLinkScreen extends StatefulWidget {
  const PcLinkScreen({super.key, required this.api});
  final CoreApi api;

  @override
  State<PcLinkScreen> createState() => _PcLinkScreenState();
}

class _PcLinkScreenState extends State<PcLinkScreen> {
  final _email = TextEditingController(text: Account.instance.email ?? '');
  String? _code;
  String? _note;
  bool _busy = false, _phoneOnline = true, _done = false;
  Timer? _poll;

  @override
  void dispose() {
    _poll?.cancel();
    _email.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final email = _email.text.trim();
    if (!email.contains('@')) {
      setState(() => _note = 'Type the email you use in the Pasiphae app on your phone.');
      return;
    }
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final r = await widget.api.linkStart(email);
      if (!mounted) return;
      setState(() {
        _code = r.code;
        _phoneOnline = r.phoneOnline;
        _busy = false;
      });
      _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _check());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = e is StateError ? e.message : 'Couldn’t reach Pasiphae. Check your internet and try again.';
      });
    }
  }

  bool _checking = false;

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    try {
      final state = await widget.api.linkPoll();
      if (!mounted || state == 'pending') return;
      _poll?.cancel();
      if (state == 'linked') {
        Account.instance.onboarded = true;
        setState(() => _done = true);
        await Future<void>.delayed(const Duration(milliseconds: 1400));
        if (mounted) Navigator.of(context).maybePop();
      } else {
        setState(() {
          _code = null;
          _note = state == 'denied' ? 'That was declined on your phone.' : 'That took too long. Try again.';
        });
      }
    } catch (_) {
      // A blip: the next tick retries.
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final code = _code;
    return Scaffold(
      body: OrbitBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
                children: [
                  Center(child: PresenceOrb(state: _done ? OrbState.ready : (code != null ? OrbState.acting : OrbState.ready), size: 150)),
                  const SizedBox(height: 8),
                  Text(_done ? 'This computer is linked' : 'Link this computer', style: t.headlineMedium, textAlign: TextAlign.center),
                  const SizedBox(height: 10),
                  if (_done)
                    Text('Pasiphae can now use this PC and your phone together.', style: t.bodyLarge, textAlign: TextAlign.center)
                  else if (code != null) ...[
                    Text(
                      _phoneOnline ? 'Approve this number on your phone.' : 'Open Pasiphae on your phone, then approve this number there.',
                      style: t.bodyLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 18),
                    GlowCard(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Center(
                          child: Text(code, style: const TextStyle(fontSize: 64, fontWeight: FontWeight.w500, color: Orbit.ink, letterSpacing: 6)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text('Only approve if the number on your phone matches.', style: t.bodyMedium, textAlign: TextAlign.center),
                  ] else ...[
                    Text(
                      'Enter the email you use in the Pasiphae app on your phone. Your phone will ask you to approve. No password, ever.',
                      style: t.bodyLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 22),
                    TextField(
                      controller: _email,
                      autofocus: true,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.go,
                      onSubmitted: (_) => _busy ? null : _start(),
                      decoration: const InputDecoration(hintText: 'you@example.com'),
                    ),
                    const SizedBox(height: 14),
                    FilledButton(
                      onPressed: _busy ? null : _start,
                      child: Text(_busy ? 'Asking your phone…' : 'Link this computer'),
                    ),
                  ],
                  if (_note != null) ...[
                    const SizedBox(height: 16),
                    Text(_note!, style: t.bodyMedium?.copyWith(color: Orbit.rose), textAlign: TextAlign.center),
                  ],
                  if (!_done) ...[
                    const SizedBox(height: 18),
                    Center(child: TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Not now', style: TextStyle(color: Orbit.inkSoft)))),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
