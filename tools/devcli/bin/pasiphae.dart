// Pasiphae dev CLI: talk to the phone over ADB, measure how fast it is.
//
//   dart run tools/devcli/bin/pasiphae.dart status
//   dart run tools/devcli/bin/pasiphae.dart observe [--shot out.jpg]
//   dart run tools/devcli/bin/pasiphae.dart act '[{"open_app":"Settings"},{"scroll":{"until":"About phone"}}]'
//   dart run tools/devcli/bin/pasiphae.dart act @tools/devcli/examples/settings_about.json
//   dart run tools/devcli/bin/pasiphae.dart bench observe 30
//   dart run tools/devcli/bin/pasiphae.dart bench act @file.json 5
//
// Needs: phone connected over USB or wireless ADB, Pasiphae debug build
// installed, and Pasiphae switched on in Settings > Accessibility.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _port = 7333;
const _socket = 'pasiphae';

Future<void> main(List<String> argv) async {
  if (argv.isEmpty || argv.first == 'help' || argv.first == '-h') {
    _usage();
    return;
  }
  await _forward();
  final link = await _Link.connect();
  try {
    final cmd = argv.first;
    final rest = argv.sublist(1);
    switch (cmd) {
      case 'status':
        _printJson(await link.call('status', {}));
      case 'observe':
        await _observe(link, rest);
      case 'act':
        await _act(link, rest);
      case 'bench':
        await _bench(link, rest);
      default:
        stderr.writeln('Unknown command "$cmd".');
        _usage();
        exitCode = 64;
    }
  } finally {
    await link.close();
  }
}

// ── commands ──────────────────────────────────────────────────────────────

Future<void> _observe(_Link link, List<String> rest) async {
  final shotAt = rest.indexOf('--shot');
  final shotPath = shotAt >= 0 && shotAt + 1 < rest.length ? rest[shotAt + 1] : null;
  final raw = rest.contains('--raw');
  final r = await link.call('observe', {if (shotPath != null) 'screenshot': true, if (raw) 'raw': true});
  if (!_ok(r)) return;
  final res = r.body['result'] as Map<String, dynamic>;
  print(res['screen']);
  if (raw) return;
  if (shotPath != null && res['screenshot_jpeg_base64'] != null) {
    final bytes = base64Decode(res['screenshot_jpeg_base64'] as String);
    File(shotPath).writeAsBytesSync(bytes);
    print('screenshot → $shotPath (${(bytes.length / 1024).toStringAsFixed(0)} KB)');
  }
  _timing(r, extra: 'read ${res['read_ms']} ms · ~${_tokens(res['screen'] as String)} tokens');
}

Future<void> _act(_Link link, List<String> rest) async {
  if (rest.isEmpty) {
    stderr.writeln('act needs steps: a JSON array/object, or @file.json');
    exitCode = 64;
    return;
  }
  final verbose = rest.contains('-v');
  final r = await link.call('act', _loadActArgs(rest.first));
  if (!_ok(r)) return;
  final res = r.body['result'] as Map<String, dynamic>;
  for (final s in (res['steps'] as List).cast<Map<String, dynamic>>()) {
    final mark = s['ok'] == true ? '✓' : '✗';
    final detail = s['detail'] != null ? ' · ${s['detail']}' : '';
    final settle = s['settle_ms'] != null
        ? ' · settled ${s['settle_ms']} ms${s['settle_timed_out'] == true ? ' (cap)' : ''}'
            '${verbose && s['settle_last_event'] != null ? ' ← ${s['settle_last_event']}' : ''}'
        : '';
    final err = s['error'] != null ? '\n      ${s['error']}: ${s['message']}' : '';
    print('  $mark ${s['step']}. ${s['op']} ${s['ms']} ms$detail$settle$err');
  }
  print('${res['ok'] == true ? 'ok' : 'stopped at step ${res['stopped_at']}'} '
      '${res['completed']}/${res['total']} in ${res['ms']} ms\n');
  if (res['screen'] != null) print(res['screen']);
  _timing(r);
}

Future<void> _bench(_Link link, List<String> rest) async {
  if (rest.isEmpty) {
    stderr.writeln('bench observe [n]  |  bench act @file.json [n]');
    exitCode = 64;
    return;
  }
  final what = rest.first;
  late final String tool;
  late final Map<String, dynamic> args;
  var n = 20;
  if (what == 'observe') {
    tool = 'observe';
    args = {};
    if (rest.length > 1) n = int.parse(rest[1]);
  } else if (what == 'act' && rest.length > 1) {
    tool = 'act';
    args = {..._loadActArgs(rest[1]), 'observe': 'none'};
    n = rest.length > 2 ? int.parse(rest[2]) : 5;
  } else {
    stderr.writeln('bench observe [n]  |  bench act @file.json [n]');
    exitCode = 64;
    return;
  }

  final phone = <int>[];
  final trip = <int>[];
  var tokens = 0;
  for (var i = 0; i < n; i++) {
    final r = await link.call(tool, args);
    if (!_ok(r)) return;
    phone.add(r.body['ms'] as int);
    trip.add(r.roundTripMs);
    if (tool == 'observe') tokens = _tokens((r.body['result'] as Map)['screen'] as String);
  }
  print('$tool × $n');
  print('  on phone   p50 ${_pct(phone, 50)} ms · p95 ${_pct(phone, 95)} ms · max ${phone.reduce((a, b) => a > b ? a : b)} ms');
  print('  round trip p50 ${_pct(trip, 50)} ms · p95 ${_pct(trip, 95)} ms');
  if (tool == 'observe') print('  screen ≈ $tokens tokens');
  if (tool == 'observe') {
    final pass = _pct(phone, 50) <= 50;
    print('  Phase 0 gate (observe p50 ≤ 50 ms): ${pass ? 'PASS' : 'FAIL'}');
  }
}

// ── link ──────────────────────────────────────────────────────────────────

class _Reply {
  _Reply(this.body, this.roundTripMs);
  final Map<String, dynamic> body;
  final int roundTripMs;
}

class _Link {
  _Link(this._socket, this._lines);
  final Socket _socket;
  final StreamIterator<String> _lines;
  var _next = 0;

  static Future<_Link> connect() async {
    try {
      final s = await Socket.connect('127.0.0.1', _port, timeout: const Duration(seconds: 3));
      s.setOption(SocketOption.tcpNoDelay, true);
      final lines = StreamIterator(s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()));
      return _Link(s, lines);
    } on SocketException catch (e) {
      stderr.writeln('Could not reach the phone on port $_port (${e.message}).\n'
          'Check: phone connected (adb devices), Pasiphae debug build installed, '
          'Pasiphae switched on in Settings › Accessibility.');
      exit(69);
    }
  }

  Future<_Reply> call(String tool, Map<String, dynamic> args) async {
    final id = '${++_next}';
    final sw = Stopwatch()..start();
    _socket.write('${jsonEncode({'id': id, 'tool': tool, 'args': args})}\n');
    await _socket.flush();
    if (!await _lines.moveNext().timeout(const Duration(seconds: 120))) {
      stderr.writeln('The phone closed the connection. Is Pasiphae still switched on?');
      exit(69);
    }
    final body = jsonDecode(_lines.current) as Map<String, dynamic>;
    return _Reply(body, sw.elapsedMilliseconds);
  }

  Future<void> close() async {
    await _lines.cancel();
    _socket.destroy();
  }
}

// ── helpers ───────────────────────────────────────────────────────────────

Future<void> _forward() async {
  final adb = _adbPath();
  try {
    final r = await Process.run(adb, ['forward', 'tcp:$_port', 'localabstract:$_socket']);
    if (r.exitCode != 0) {
      stderr.writeln('adb forward failed: ${(r.stderr as String).trim()}');
      exit(69);
    }
  } on ProcessException {
    stderr.writeln('adb not found. Add platform-tools to PATH or set ANDROID_HOME.');
    exit(69);
  }
}

String _adbPath() {
  final exe = Platform.isWindows ? 'adb.exe' : 'adb';
  final env = Platform.environment;
  final local = env['LOCALAPPDATA'];
  for (final root in [
    env['ANDROID_HOME'],
    env['ANDROID_SDK_ROOT'],
    if (local != null) '$local${Platform.pathSeparator}Android${Platform.pathSeparator}Sdk',
  ]) {
    if (root == null) continue;
    final p = '$root${Platform.pathSeparator}platform-tools${Platform.pathSeparator}$exe';
    if (File(p).existsSync()) return p;
  }
  return 'adb';
}

Map<String, dynamic> _loadActArgs(String spec) {
  final text = spec.startsWith('@') ? File(spec.substring(1)).readAsStringSync() : spec;
  final decoded = jsonDecode(text);
  if (decoded is List) return {'steps': decoded};
  if (decoded is Map<String, dynamic>) return decoded;
  throw const FormatException('act takes a JSON array of steps or {"steps": [...]}');
}

bool _ok(_Reply r) {
  if (r.body['ok'] == true) return true;
  final e = r.body['error'] as Map<String, dynamic>?;
  stderr.writeln('✗ ${e?['code']}: ${e?['message']}');
  exitCode = 1;
  return false;
}

void _timing(_Reply r, {String? extra}) {
  print('── phone ${r.body['ms']} ms · round trip ${r.roundTripMs} ms${extra != null ? ' · $extra' : ''}');
}

void _printJson(_Reply r) {
  if (_ok(r)) print(const JsonEncoder.withIndent('  ').convert(r.body['result']));
}

/// Rough token estimate (≈4 chars/token) to watch what each screen costs Claude.
int _tokens(String s) => (s.length / 4).round();

int _pct(List<int> xs, int p) {
  final s = [...xs]..sort();
  return s[((p / 100) * (s.length - 1)).round()];
}

void _usage() {
  print('''
Pasiphae dev CLI (Phase 0: phone over ADB, no cloud)

  status                         device, Android version, service state
  observe [--shot out.jpg]       what Claude would see right now
  act '<json>' | act @file.json  run a batch of steps
  bench observe [n]              screen-read speed (gate: p50 ≤ 50 ms)
  bench act @file.json [n]       batch speed (gate: 10 steps ≤ 5 s)

Steps: open_app, open_url, tap, long_press, type, key, scroll, swipe, wait_for, sleep
Every step may add "expect": {"has_text": "..."} and "on_fail": "continue".''');
}
