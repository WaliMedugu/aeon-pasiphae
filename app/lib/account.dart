import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core_api.dart';

/// The Pasiphae server everyone signs up on. Self-hosters pair with their own
/// relay instead (pair link), and the app then runs without accounts.
const defaultRelay = 'https://pasiphae-relay.pasiphae-relay.workers.dev';

/// Public settings the server hands out at `/config`.
class ServerConfig {
  const ServerConfig({required this.relay, required this.hosted, this.supabaseUrl, this.supabaseKey, this.googleClientId, required this.mcpUrl, required this.assistant, this.voice = false});

  factory ServerConfig.fromJson(String relay, Map<String, dynamic> j) => ServerConfig(
        relay: relay,
        hosted: j['hosted'] == true,
        supabaseUrl: j['supabase_url'] as String?,
        supabaseKey: j['supabase_key'] as String?,
        googleClientId: j['google_client_id'] as String?,
        mcpUrl: '${j['mcp_url'] ?? '$relay/mcp'}',
        assistant: j['assistant'] == true,
        voice: j['voice'] == true,
      );

  final String relay;

  /// Accounts are on: sign in, and the phone joins your account.
  final bool hosted;
  final String? supabaseUrl;
  final String? supabaseKey;

  /// Google sign-in is on: the web client ID native sign-in requests tokens for.
  final String? googleClientId;

  /// What you paste into Claude as a custom connector.
  final String mcpUrl;

  /// The built-in assistant is available.
  final bool assistant;

  /// Server-side voice input (Deepgram Flux) is available.
  final bool voice;

  Map<String, dynamic> toJson() => {
        'hosted': hosted,
        'supabase_url': supabaseUrl,
        'supabase_key': supabaseKey,
        'google_client_id': googleClientId,
        'mcp_url': mcpUrl,
        'assistant': assistant,
        'voice': voice,
      };
}

/// One chat line for the assistant.
class ChatTurn {
  const ChatTurn(this.role, this.text);
  final String role; // 'user' | 'assistant'
  final String text;

  Map<String, String> toJson() => {'role': role, 'text': text};
  static ChatTurn? fromJson(Object? o) {
    if (o is! Map) return null;
    final role = o['role'], text = o['text'];
    return role is String && text is String ? ChatTurn(role, text) : null;
  }
}

/// What the assistant stream says while it works.
sealed class AssistantEvent {
  const AssistantEvent();
}

/// The server's id for this run (so Stop can name it).
class AssistantRun extends AssistantEvent {
  const AssistantRun(this.id);
  final String id;
}

class AssistantStep extends AssistantEvent {
  const AssistantStep(this.text);
  final String text;
}

class AssistantReply extends AssistantEvent {
  const AssistantReply(this.text, [this.speech]);
  final String text;

  /// Where the spoken answer streams from (relative to the server), when asked for.
  final String? speech;
}

class AssistantError extends AssistantEvent {
  const AssistantError(this.message);
  final String message;
}

class AssistantDone extends AssistantEvent {
  const AssistantDone(this.used, this.limit);
  final int used;
  final int limit;
}

/// Sign-in, the server's settings, and the built-in assistant.
class Account {
  Account._();
  static final instance = Account._();

  SharedPreferences? _prefs;
  ServerConfig? config;
  bool _supabaseReady = false;
  final _changes = StreamController<void>.broadcast();

  /// Fires when sign-in state or server settings change.
  Stream<void> get changes => _changes.stream;

  String get relay => config?.relay ?? _prefs?.getString('relay') ?? defaultRelay;

  /// Accounts are usable right now (server has them, and the client is set up).
  bool get hosted => config?.hosted == true && _supabaseReady;

  GoTrueClient? get _auth => _supabaseReady ? Supabase.instance.client.auth : null;
  Session? get session => _auth?.currentSession;
  bool get signedIn => session != null;
  String? get email => session?.user.email;

  /// From Google: display name and profile photo.
  String? get name {
    final m = session?.user.userMetadata;
    final n = m?['full_name'] ?? m?['name'];
    return n is String && n.trim().isNotEmpty ? n.trim() : null;
  }

  String? get avatarUrl {
    final m = session?.user.userMetadata;
    final u = m?['avatar_url'] ?? m?['picture'];
    return u is String && u.startsWith('https://') ? u : null;
  }

  bool get onboarded => _prefs?.getBool('onboarded') ?? false;
  set onboarded(bool v) => _prefs?.setBool('onboarded', v);

  /// Starts from the cached settings (works offline), then refreshes them.
  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    final cached = _prefs!.getString('server_config');
    if (cached != null) {
      try {
        config = ServerConfig.fromJson(relay, jsonDecode(cached) as Map<String, dynamic>);
        await _startSupabase();
      } catch (_) {
        // Corrupt cache: the refresh below replaces it.
      }
    }
    unawaited(refresh());
  }

  /// Fetches `/config`. Returns null when the server can't be reached.
  Future<ServerConfig?> refresh() async {
    final base = relay;
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await client.getUrl(Uri.parse('$base/config'));
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await utf8.decodeStream(res);
      client.close();
      if (res.statusCode != 200) return null;
      final fresh = ServerConfig.fromJson(base, jsonDecode(body) as Map<String, dynamic>);
      config = fresh;
      await _prefs?.setString('server_config', jsonEncode(fresh.toJson()));
      await _startSupabase();
      _changes.add(null);
      return fresh;
    } catch (_) {
      return null;
    }
  }

  Future<void> _startSupabase() async {
    final c = config;
    if (_supabaseReady || c == null || !c.hosted || c.supabaseUrl == null || c.supabaseKey == null) return;
    await Supabase.initialize(url: c.supabaseUrl!, publishableKey: c.supabaseKey!);
    _supabaseReady = true;
    Supabase.instance.client.auth.onAuthStateChange.listen((_) => _changes.add(null));
  }

  /// Google sign-in is offered when the server has a Google client set up.
  bool get google => hosted && config?.googleClientId != null;

  bool _googleReady = false;

  /// One-tap Google sign-in: the phone's own account sheet, no browser. Google
  /// hands back an ID token for our web client; Supabase checks it and signs in.
  /// Returns false when you closed the sheet.
  Future<bool> signInWithGoogle() async {
    final clientId = config?.googleClientId;
    if (clientId == null) throw const AuthException('Google sign-in isn’t set up on this server.');
    final google = GoogleSignIn.instance;
    if (!_googleReady) {
      await google.initialize(serverClientId: clientId);
      _googleReady = true;
    }
    final GoogleSignInAccount account;
    try {
      account = await google.authenticate();
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return false;
      throw AuthException('Google sign-in didn’t finish: ${e.description ?? e.code.name}');
    }
    final idToken = account.authentication.idToken;
    if (idToken == null) throw const AuthException('Google didn’t return a sign-in token.');
    await _auth!.signInWithIdToken(provider: OAuthProvider.google, idToken: idToken);
    return true;
  }

  Future<void> signOut() async {
    await _auth?.signOut();
    _changes.add(null);
  }

  /// A token that's good for at least a minute.
  Future<String?> accessToken() => _token();

  Future<String?> _token() async {
    final s = session;
    if (s == null) return null;
    final exp = s.expiresAt;
    if (exp != null && DateTime.fromMillisecondsSinceEpoch(exp * 1000).isBefore(DateTime.now().add(const Duration(minutes: 1)))) {
      final r = await _auth!.refreshSession();
      return r.session?.accessToken;
    }
    return s.accessToken;
  }

  /// Links this phone to the signed-in account. Null on success.
  Future<String?> linkPhone(CoreApi api) async {
    final token = await _token();
    if (token == null) return 'Sign in first.';
    return api.pairAccount(relay, token);
  }

  /// Asks the built-in assistant. Streams its progress, then a reply or an error.
  /// Cancelling the subscription closes the connection, which stops the run.
  Stream<AssistantEvent> ask(List<ChatTurn> history, {String surface = 'app', bool speak = false}) async* {
    final token = await _token();
    if (token == null) {
      yield const AssistantError('Sign in to use the assistant.');
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.postUrl(Uri.parse('$relay/assistant'));
      req.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
        ..contentType = ContentType.json;
      // The server keeps the conversation (shared with the power-button bar);
      // send only what's new.
      final last = history.lastWhere((t) => t.role == 'user', orElse: () => const ChatTurn('user', ''));
      req.add(utf8.encode(jsonEncode({'message': last.text, 'surface': surface, if (speak) 'speak': true, if (speak) 'voice': voiceName})));
      final res = await req.close();
      if (res.statusCode != 200) {
        final body = await utf8.decodeStream(res);
        String message;
        try {
          message = '${(jsonDecode(body) as Map)['error']}';
        } catch (_) {
          message = 'The assistant isn’t available right now (${res.statusCode}).';
        }
        yield AssistantError(message);
        return;
      }
      // Server-sent events: "event: x" + "data: {...}", blank line ends one.
      String? event;
      final data = StringBuffer();
      await for (final line in res.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.isEmpty) {
          final e = parseEvent(event, data.toString());
          if (e != null) yield e;
          event = null;
          data.clear();
        } else if (line.startsWith('event:')) {
          event = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          data.write(line.substring(5).trim());
        } // ":" lines are keep-alive pings
      }
    } on SocketException {
      yield const AssistantError('No connection. Check your internet and try again.');
    } on HttpException {
      yield const AssistantError('The connection dropped. Try again.');
    } finally {
      client.close(force: true);
    }
  }

  /// Only real turns go to the model (not "Stopped." or error notes), with
  /// back-to-back messages from you joined, so roles always alternate.
  static List<Map<String, String>> cleanHistory(List<ChatTurn> history) {
    final out = <ChatTurn>[];
    for (final t in history) {
      if (t.role != 'user' && t.role != 'assistant') continue;
      if (out.isNotEmpty && out.last.role == t.role) {
        out[out.length - 1] = ChatTurn(t.role, '${out.last.text}\n\n${t.text}');
      } else {
        out.add(t);
      }
    }
    while (out.isNotEmpty && out.first.role != 'user') {
      out.removeAt(0);
    }
    return [for (final t in out) t.toJson()];
  }

  static AssistantEvent? parseEvent(String? event, String data) {
    if (event == null || data.isEmpty) return null;
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
    return switch (event) {
      'run' => AssistantRun('${j['id'] ?? ''}'),
      'step' => AssistantStep('${j['text'] ?? ''}'),
      'reply' => AssistantReply('${j['text'] ?? ''}', j['speech'] as String?),
      'error' => AssistantError('${j['message'] ?? 'Something went wrong.'}'),
      'done' => AssistantDone((j['used'] as num?)?.toInt() ?? 0, (j['limit'] as num?)?.toInt() ?? 0),
      _ => null,
    };
  }

  /// Clear chat: the server forgets the conversation too.
  Future<void> forgetChat() async {
    final token = await _token();
    if (token == null) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.postUrl(Uri.parse('$relay/assistant/forget'));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      await (await req.close()).drain<void>();
    } catch (_) {
    } finally {
      client.close();
    }
  }

  /// The app and the power-button bar are separate engines: re-read what the other saved.
  Future<void> refreshPrefs() async => _prefs?.reload();

  /// Stop a run on the server (it otherwise finishes even if the app closes).
  Future<void> stopRun(String id) async {
    final token = await _token();
    if (token == null) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.postUrl(Uri.parse('$relay/assistant/stop'));
      req.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
        ..contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({'run': id})));
      await (await req.close()).drain<void>();
    } catch (_) {
    } finally {
      client.close();
    }
  }

  /// Pasiphae's voice (Deepgram Aura-2 "luna"): MP3 of [text], or null.
  /// How fast Pasiphae talks (pitch stays the same).
  double get speechRate => _prefs?.getDouble('speech_rate') ?? 1.15;
  set speechRate(double v) => _prefs?.setDouble('speech_rate', v);

  /// Which Aura-2 voice Pasiphae speaks with.
  String get voiceName => _prefs?.getString('voice') ?? 'luna';
  set voiceName(String v) => _prefs?.setString('voice', v);

  Future<Uint8List?> speak(String text, {String? voice}) async {
    final token = await _token();
    if (token == null) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.postUrl(Uri.parse('$relay/speak'));
      req.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
        ..contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({'text': text, 'speaker': voice ?? voiceName})));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final b = BytesBuilder(copy: false);
      await for (final chunk in res) {
        b.add(chunk);
      }
      return b.takeBytes();
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// The conversation survives restarts (kept on this phone only).
  List<ChatTurn> loadChat() {
    final raw = _prefs?.getString('chat');
    if (raw == null) return [];
    try {
      return [for (final o in jsonDecode(raw) as List) ?ChatTurn.fromJson(o)];
    } catch (_) {
      return [];
    }
  }

  void saveChat(List<ChatTurn> chat) {
    final keep = chat.length > 40 ? chat.sublist(chat.length - 40) : chat;
    _prefs?.setString('chat', jsonEncode([for (final t in keep) t.toJson()]));
  }
}
