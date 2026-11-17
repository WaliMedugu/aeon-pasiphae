import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'theme.dart';

/// Catches every error the UI can throw, so no screen ever turns into a blank
/// white page:
///  - a widget that fails while drawing is replaced by a small dark card that
///    says so, and the rest of the screen keeps working;
///  - every error is printed to the log (release builds otherwise swallow it),
///    tagged "Pasiphae UI", so it can be found and fixed.
void installSafetyNet() {
  FlutterError.onError = (details) {
    debugPrint('Pasiphae UI error: ${details.exceptionAsString()}\n${details.stack}');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Pasiphae UI error (async): $error\n$stack');
    return true; // handled: don't crash the app over a stray async error
  };
  ErrorWidget.builder = (details) => _BrokenPiece(details.exceptionAsString());
}

class _BrokenPiece extends StatelessWidget {
  const _BrokenPiece(this.message);
  final String message;

  @override
  Widget build(BuildContext context) {
    // Plain widgets only: this must draw even when the theme or navigator is
    // the thing that broke.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        color: Orbit.space,
        padding: const EdgeInsets.all(16),
        alignment: Alignment.center,
        child: Text(
          kReleaseMode ? 'Something on this screen didn’t load. Go back and try again.' : message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 14, decoration: TextDecoration.none),
        ),
      ),
    );
  }
}
