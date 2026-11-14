import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'core_api.dart';
import 'screens/assistant_screen.dart';
import 'ui/composer.dart';
import 'ui/icons.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// The power-button sheet: a small glass panel over whatever you're doing.
/// It listens right away; say it (auto-sends when you stop) or type and send.
/// Then it steps aside so Pasiphae can work on the app you were in.
class AssistApp extends StatelessWidget {
  const AssistApp({super.key});

  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(statusBarColor: Colors.transparent, systemNavigationBarColor: Colors.transparent));
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: Orbit.theme().copyWith(scaffoldBackgroundColor: Colors.transparent),
      home: const QuickAssist(),
    );
  }
}

class QuickAssist extends StatefulWidget {
  const QuickAssist({super.key, this.api = const CoreApi()});

  final CoreApi api;

  @override
  State<QuickAssist> createState() => _QuickAssistState();
}

class _QuickAssistState extends State<QuickAssist> with WidgetsBindingObserver {
  final _input = TextEditingController();
  AssistantSession get _s => AssistantSession.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _s.api = widget.api;
    _s.reload();
    _s.addListener(_changed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _s.removeListener(_changed);
    _input.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _send(String text) async {
    _s.send(text);
    // A beat to show it was heard, then step aside so Pasiphae can see your app.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    await widget.api.moveToBack();
  }

  Future<void> _dismiss() async {
    if (!_s.running) await widget.api.close();
  }

  @override
  Widget build(BuildContext context) {
    final acct = Account.instance;
    final ready = acct.hosted && acct.signedIn && acct.config?.assistant == true;
    final last = _s.chat.isNotEmpty ? _s.chat.last : null;
    final t = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          // Tap above the sheet to close it.
          Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _dismiss)),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(34),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                      decoration: BoxDecoration(
                        color: const Color(0xE6101013),
                        borderRadius: BorderRadius.circular(34),
                        border: Border.all(color: Orbit.hairline),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const LogoMark(size: 28),
                              const SizedBox(width: 10),
                              const Expanded(child: Text('Pasiphae', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: Orbit.ink, letterSpacing: -0.3))),
                              IconCircle(icon: Ic.close, size: 36, tooltip: 'Close', onTap: _dismiss),
                            ],
                          ),
                          const SizedBox(height: 12),
                          if (_s.running)
                            _line(_s.step ?? 'Working…', Orbit.inkSoft)
                          else if (last != null && last.role != 'user')
                            _line(last.text, last.role == 'error' ? Orbit.rose : Orbit.ink),
                          if (!ready)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(
                                acct.signedIn ? 'The assistant isn’t switched on yet.' : 'Open Pasiphae and sign in to ask from anywhere.',
                                style: t.bodyMedium,
                              ),
                            ),
                          if (ready)
                            Composer(
                              controller: _input,
                              running: _s.running,
                              listenOnStart: !_s.running,
                              onSend: _send,
                              onStop: _s.stop,
                            )
                          else
                            FilledButton(
                              onPressed: () async {
                                await widget.api.close();
                              },
                              child: const Text('Close'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _line(String text, Color color) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
        child: Text(text, maxLines: 6, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, height: 1.4, color: color)),
      );
}
