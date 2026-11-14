// Connection to a Pasiphae phone over ADB (Phase 0 dev link).
//
// The phone listens on an abstract socket; `adb forward` exposes it on
// localhost:7333. One JSON request per line, one JSON response per line.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const devLinkPort = 7333;
const devLinkSocket = 'pasiphae';

class PhoneLinkException implements Exception {
  PhoneLinkException(this.message);
  final String message;
  @override
  String toString() => message;
}

class Reply {
  Reply(this.body, this.roundTripMs);
  final Map<String, dynamic> body;
  final int roundTripMs;

  bool get ok => body['ok'] == true;
  Map<String, dynamic> get result => (body['result'] as Map<String, dynamic>?) ?? const {};
  String get errorCode => '${(body['error'] as Map?)?['code'] ?? 'UNKNOWN'}';
  String get errorMessage => '${(body['error'] as Map?)?['message'] ?? ''}';
  int get phoneMs => (body['ms'] as num?)?.toInt() ?? 0;
}

class PhoneLink {
  PhoneLink._(this._socket, this._lines);
  final Socket _socket;
  final StreamIterator<String> _lines;
  var _next = 0;
  Future<void> _queue = Future.value();

  /// Forwards the port with adb and connects. Throws [PhoneLinkException] with a fix-it message.
  static Future<PhoneLink> connect() async {
    await forward();
    try {
      final s = await Socket.connect('127.0.0.1', devLinkPort, timeout: const Duration(seconds: 3));
      s.setOption(SocketOption.tcpNoDelay, true);
      final lines = StreamIterator(s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()));
      return PhoneLink._(s, lines);
    } on SocketException catch (e) {
      throw PhoneLinkException('Could not reach the phone on port $devLinkPort (${e.message}). '
          'Check: phone connected (adb devices), Pasiphae debug build installed, '
          'Pasiphae switched on in Settings › Accessibility.');
    }
  }

  /// One request at a time: the phone has one pair of hands.
  Future<Reply> call(String tool, Map<String, dynamic> args, {Duration timeout = const Duration(seconds: 120)}) {
    final done = Completer<Reply>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await _send(tool, args, timeout));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<Reply> _send(String tool, Map<String, dynamic> args, Duration timeout) async {
    final id = '${++_next}';
    final sw = Stopwatch()..start();
    _socket.write('${jsonEncode({'id': id, 'tool': tool, 'args': args})}\n');
    await _socket.flush();
    final hasLine = await _lines.moveNext().timeout(timeout, onTimeout: () => false);
    if (!hasLine) {
      throw PhoneLinkException('The phone stopped answering. Is Pasiphae still switched on?');
    }
    return Reply(jsonDecode(_lines.current) as Map<String, dynamic>, sw.elapsedMilliseconds);
  }

  Future<void> close() async {
    await _lines.cancel();
    _socket.destroy();
  }

  static Future<void> forward() async {
    try {
      final r = await Process.run(adbPath(), ['forward', 'tcp:$devLinkPort', 'localabstract:$devLinkSocket']);
      if (r.exitCode != 0) {
        throw PhoneLinkException('adb forward failed: ${(r.stderr as String).trim()} (is the phone connected?)');
      }
    } on ProcessException {
      throw PhoneLinkException('adb not found. Add platform-tools to PATH or set ANDROID_HOME.');
    }
  }

  static String adbPath() {
    final exe = Platform.isWindows ? 'adb.exe' : 'adb';
    final sep = Platform.pathSeparator;
    final env = Platform.environment;
    final local = env['LOCALAPPDATA'];
    for (final root in [env['ANDROID_HOME'], env['ANDROID_SDK_ROOT'], if (local != null) '$local${sep}Android${sep}Sdk']) {
      if (root == null) continue;
      final p = '$root${sep}platform-tools$sep$exe';
      if (File(p).existsSync()) return p;
    }
    return 'adb';
  }
}

/// Compact, Claude-friendly rendering of an act result.
String formatAct(Map<String, dynamic> res) {
  final b = StringBuffer();
  final ok = res['ok'] == true;
  b.writeln('${ok ? 'ok' : 'stopped at step ${res['stopped_at']}'} · '
      '${res['completed']}/${res['total']} steps · ${res['ms']} ms');
  for (final s in (res['steps'] as List).cast<Map<String, dynamic>>()) {
    final mark = s['ok'] == true ? '✓' : '✗';
    final detail = s['detail'] != null ? ' · ${s['detail']}' : '';
    final settle = s['settle_ms'] != null ? ' · settled ${s['settle_ms']} ms' : '';
    final err = s['error'] != null ? '\n    ${s['error']}: ${s['message']}' : '';
    b.writeln('  $mark ${s['step']}. ${s['op']} ${s['ms']} ms$detail$settle$err');
  }
  if (res['screen'] != null) {
    b.writeln();
    b.write(res['screen']);
  }
  return b.toString().trimRight();
}
