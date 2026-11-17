import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// On Windows the core isn't Kotlin behind a method channel: it's the Pasiphae
/// engine (the icon by the clock), a separate small program. This talks to it
/// over a connection that never leaves this computer (127.0.0.1), using the
/// port and key the engine writes to engine.json in your AppData folder.
class Engine {
  Engine._();

  static int? _port;
  static String? _key;
  static Future<void>? _starting;

  static File get _info => File('${Platform.environment['APPDATA']}\\Pasiphae\\engine.json');

  static Future<bool> _load() async {
    try {
      final j = jsonDecode(await _info.readAsString()) as Map<String, dynamic>;
      _port = (j['port'] as num).toInt();
      _key = '${j['key']}';
      return true;
    } catch (_) {
      _port = null;
      return false;
    }
  }

  /// Starts the engine if it isn't running (it sits beside this app).
  static Future<void> _start() => _starting ??= () async {
        try {
          final exe = '${File(Platform.resolvedExecutable).parent.path}\\PasiphaeEngine.exe';
          if (await File(exe).exists()) {
            await Process.start(exe, const [], mode: ProcessStartMode.detached);
            for (var i = 0; i < 40; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 200));
              if (await _load() && await _alive()) break;
            }
          }
        } finally {
          _starting = null;
        }
      }();

  static Future<bool> _alive() async {
    try {
      await _post('status', null);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<Object?> _post(String method, Object? args) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:$_port/'));
      req.headers
        ..set('X-Pasiphae-Key', _key ?? '')
        ..contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({'method': method, 'args': args ?? const <String, Object?>{}})));
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decodeStream(res);
      if (res.statusCode != 200) throw const SocketException('engine refused');
      return (jsonDecode(body) as Map<String, dynamic>)['result'];
    } finally {
      client.close(force: true);
    }
  }

  /// Asks the engine something. Throws if it can't be reached even after starting it.
  static Future<Object?> call(String method, [Object? args]) async {
    if (_port == null) await _load();
    try {
      if (_port == null) throw const SocketException('engine not running');
      return await _post(method, args);
    } on Exception {
      // Not running, or restarted on a new port: start/re-read once and retry.
      if (!(await _load() && await _alive())) await _start();
      if (_port == null) rethrow;
      return _post(method, args);
    }
  }
}
