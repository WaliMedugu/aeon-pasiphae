import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'engine.dart';

/// Calls the native side makes into Dart on "pasiphae/core" (a channel has one
/// handler, so everyone who listens registers here).
abstract final class CoreEvents {
  static final _handlers = <String, Future<Object?> Function(Object? args)>{};
  static bool _installed = false;

  static void on(String method, Future<Object?> Function(Object? args) handler) {
    _handlers[method] = handler;
    if (_installed) return;
    _installed = true;
    const MethodChannel('pasiphae/core').setMethodCallHandler((call) async => _handlers[call.method]?.call(call.arguments));
  }
}

/// True in the Windows app (the core is the Pasiphae engine, not Kotlin).
final bool onPc = Platform.isWindows;

/// "phone" or "PC": for sentences that name this device.
final String thisDevice = onPc ? 'PC' : 'phone';

/// The three calls the app makes on its core, wherever the core lives.
abstract class _Bridge {
  const _Bridge();
  Future<T?> invokeMethod<T>(String method, [Object? args]);
  Future<Map<K, V>?> invokeMapMethod<K, V>(String method, [Object? args]);
  Future<List<T>?> invokeListMethod<T>(String method, [Object? args]);
}

class _ChannelBridge extends _Bridge {
  const _ChannelBridge(this.channel);
  final MethodChannel channel;
  @override
  Future<T?> invokeMethod<T>(String method, [Object? args]) => channel.invokeMethod<T>(method, args);
  @override
  Future<Map<K, V>?> invokeMapMethod<K, V>(String method, [Object? args]) => channel.invokeMapMethod<K, V>(method, args);
  @override
  Future<List<T>?> invokeListMethod<T>(String method, [Object? args]) => channel.invokeListMethod<T>(method, args);
}

class _EngineBridge extends _Bridge {
  const _EngineBridge();
  @override
  Future<T?> invokeMethod<T>(String method, [Object? args]) async => await Engine.call(method, args) as T?;
  @override
  Future<Map<K, V>?> invokeMapMethod<K, V>(String method, [Object? args]) async => (await Engine.call(method, args) as Map?)?.cast<K, V>();
  @override
  Future<List<T>?> invokeListMethod<T>(String method, [Object? args]) async => (await Engine.call(method, args) as List?)?.cast<T>();
}

/// Typed wrapper over the native core (Kotlin). The UI never decides anything
/// safety-related itself: it shows the core's state and changes its settings.
class CoreApi {
  const CoreApi([this._channel = const MethodChannel('pasiphae/core')]);
  final MethodChannel _channel;
  _Bridge get _b => onPc ? const _EngineBridge() : _ChannelBridge(_channel);

  // ── Windows only: linking this computer, and its pass for the assistant ──

  /// Starts linking: your phone shows the returned number. Throws with the reason if it can't.
  Future<({String code, bool phoneOnline})> linkStart(String email) async {
    final m = await _b.invokeMapMethod<String, Object?>('linkStart', {'email': email}) ?? const {};
    if (m['error'] != null) throw StateError('${m['error']}');
    return (code: '${m['code']}', phoneOnline: m['online'] == true);
  }

  /// 'pending', 'linked', 'denied' or 'expired'.
  Future<String> linkPoll() async => await _b.invokeMethod<String>('linkPoll') ?? 'expired';

  /// A two-minute pass proving this linked computer to the server.
  Future<String?> deviceToken() => _b.invokeMethod<String>('deviceToken');

  /// What Pasiphae never touches on this computer, in plain words.
  Future<List<String>> offLimits() async => await _b.invokeListMethod<String>('offLimits') ?? const [];

  Future<CoreStatus> status() async =>
      CoreStatus.fromMap(await _b.invokeMapMethod<String, Object?>('status') ?? const {});

  Future<void> openAccessibilitySettings() => _b.invokeMethod('openAccessibilitySettings');
  Future<void> openNotificationAccessSettings() => _b.invokeMethod('openNotificationAccessSettings');
  Future<void> requestBatteryExemption() => _b.invokeMethod('requestBatteryExemption');
  Future<void> openFilesAccessSettings() => _b.invokeMethod('openFilesAccessSettings');
  Future<void> requestNotificationPermission() => _b.invokeMethod('requestNotificationPermission');
  Future<void> openAppSettings() => _b.invokeMethod('openAppSettings');

  /// A pasiphae://pair link the app was opened with, if any (consumed on read).
  Future<PairLink?> pendingPairLink() async {
    final m = await _b.invokeMapMethod<String, Object?>('pendingPairLink');
    return m == null ? null : PairLink('${m['url']}', '${m['token']}');
  }

  /// Returns null on success, or what went wrong.
  Future<String?> pair(String url, String token) =>
      _b.invokeMethod<String>('pair', {'url': url, 'token': token});
  Future<void> unpair() => _b.invokeMethod('unpair');

  /// Hosted mode: link this phone to the signed-in account. Null on success.
  Future<String?> pairAccount(String url, String token) =>
      _b.invokeMethod<String>('pairAccount', {'url': url, 'token': token});
  /// Heads-up notification with the assistant's answer (when the app is in the background).
  /// Power-button sheet: step behind the app you were in (Pasiphae keeps working).
  Future<void> moveToBack() => _b.invokeMethod('moveToBack');
  Future<void> close() => _b.invokeMethod('close');
  Future<void> setWakeWord(bool enabled) => _b.invokeMethod('setWakeWord', {'enabled': enabled});
  Future<void> openAssistantSettings() => _b.invokeMethod('openAssistantSettings');

  /// Calls, silent mode, headphones: so the mic and the voice behave.
  Future<AudioState> audioState() async {
    final m = await _b.invokeMapMethod<String, Object?>('audioState') ?? const {};
    return AudioState(inCall: m['inCall'] == true, silent: m['silent'] == true, headphones: m['headphones'] == true);
  }

  /// 'listen' pauses music and video while you talk; release lets them resume.
  Future<bool> audioFocus(String kind) async => await _b.invokeMethod<bool>('audioFocus', {'kind': kind}) ?? false;
  Future<void> audioRelease() => _b.invokeMethod('audioRelease');

  Future<void> notifyReply(String text) => _b.invokeMethod('notifyReply', {'text': text});
  Future<void> setPaused(bool paused) => _b.invokeMethod('setPaused', {'paused': paused});

  /// Stop: whatever the phone is doing for Pasiphae is cut off where it stands.
  Future<void> halt() async {
    if (onPc) return;
    try {
      await _b.invokeMethod('halt');
    } catch (_) {}
  }

  /// A new request: the phone takes calls again after a Stop.
  Future<void> clearHalt() async {
    if (onPc) return;
    try {
      await _b.invokeMethod('clearHalt');
    } catch (_) {}
  }
  Future<void> setDevLink(bool enabled) => _b.invokeMethod('setDevLink', {'enabled': enabled});

  Future<List<AppTrust>> apps() async {
    final list = await _b.invokeListMethod<Object?>('apps') ?? const [];
    return [for (final m in list.cast<Map<Object?, Object?>>()) AppTrust.fromMap(m)];
  }

  Future<void> setTrust(String pkg, TrustLevel? level) =>
      _b.invokeMethod('setTrust', {'pkg': pkg, 'level': level?.id});
  Future<void> setDefaultTrust(TrustLevel level) => _b.invokeMethod('setDefaultTrust', {'level': level.id});

  Future<List<AuditEntry>> audit({int limit = 300}) async {
    final lines = await _b.invokeListMethod<String>('audit', {'limit': limit}) ?? const [];
    return [for (final l in lines) ?AuditEntry.tryParse(l)];
  }

  Future<void> clearAudit() => _b.invokeMethod('clearAudit');

  Future<Map<String, List<String>>> memory() async {
    final m = await _b.invokeMapMethod<String, Object?>('memory') ?? const {};
    return {for (final e in m.entries) e.key: [for (final n in (e.value as List? ?? const [])) '$n']};
  }

  Future<void> memoryAdd(String scope, String note) =>
      _b.invokeMethod('memoryAdd', {'scope': scope, 'note': note});
  Future<void> memoryRemove(String scope, int index) =>
      _b.invokeMethod('memoryRemove', {'scope': scope, 'index': index});

  Future<List<Grant>> grants() async {
    final list = await _b.invokeListMethod<Object?>('grants') ?? const [];
    return [for (final m in list.cast<Map<Object?, Object?>>()) Grant.fromMap(m)];
  }

  Future<void> revokeGrant(String id) => _b.invokeMethod('revokeGrant', {'id': id});

  Future<List<PendingApproval>> approvals() async {
    final list = await _b.invokeListMethod<Object?>('approvals') ?? const [];
    return [
      for (final m in list.cast<Map<Object?, Object?>>()) PendingApproval('${m['id']}', '${m['title']}', '${m['detail']}'),
    ];
  }

  Future<void> openApproval(String id) => _b.invokeMethod('openApproval', {'id': id});
}

enum RelayState { unpaired, connecting, online, offline }

class CoreStatus {
  const CoreStatus({
    required this.serviceOn,
    this.acting = false,
    required this.paused,
    required this.relayUrl,
    this.userId,
    this.email,
    required this.relayState,
    required this.relayError,
    required this.devLink,
    required this.devLinkEnabled,
    required this.notificationAccess,
    required this.batteryExempt,
    this.filesAccess = false,
    required this.notificationsAllowed,
    required this.notificationPermission,
    required this.defaultTrust,
    required this.pendingApprovals,
    this.assistantRole = false,
    this.wakeWord = false,
    required this.device,
    required this.android,
  });

  factory CoreStatus.fromMap(Map<String, Object?> m) => CoreStatus(
        serviceOn: m['serviceOn'] == true,
        acting: m['acting'] == true,
        paused: m['paused'] == true,
        relayUrl: m['relayUrl'] as String?,
        userId: m['userId'] as String?,
        email: m['email'] as String?,
        relayState: switch ('${m['relayState']}') {
          'ONLINE' => RelayState.online,
          'CONNECTING' => RelayState.connecting,
          'OFFLINE' => RelayState.offline,
          _ => RelayState.unpaired,
        },
        relayError: m['relayError'] as String?,
        devLink: m['devLink'] == true,
        devLinkEnabled: m['devLinkEnabled'] != false,
        notificationAccess: m['notificationAccess'] == true,
        batteryExempt: m['batteryExempt'] == true,
        filesAccess: m['filesAccess'] == true,
        notificationsAllowed: m['notificationsAllowed'] != false,
        notificationPermission: m['notificationPermission'] != false,
        defaultTrust: TrustLevel.of('${m['defaultTrust']}') ?? TrustLevel.ask,
        pendingApprovals: (m['pendingApprovals'] as num?)?.toInt() ?? 0,
        assistantRole: m['assistantRole'] == true,
        wakeWord: m['wakeWord'] == true,
        device: '${m['device'] ?? ''}',
        android: '${m['android'] ?? ''}',
      );

  final bool serviceOn;

  /// Claude is running a batch on the phone right now.
  final bool acting;
  final bool paused;
  final String? relayUrl;

  /// The account this phone belongs to ("owner" on a self-hosted relay).
  final String? userId;

  /// Windows: the account this computer is linked to.
  final String? email;
  final RelayState relayState;
  final String? relayError;
  final bool devLink;
  final bool devLinkEnabled;
  final bool notificationAccess;
  final bool batteryExempt;

  /// "All files access": lets Pasiphae open saved voice notes to transcribe them.
  final bool filesAccess;
  final bool notificationsAllowed;
  final bool notificationPermission;
  final TrustLevel defaultTrust;
  final int pendingApprovals;

  /// Pasiphae is the phone's digital assistant (long-press power opens it).
  final bool assistantRole;

  /// "Hey Pasiphae" is switched on.
  final bool wakeWord;
  final String device;
  final String android;

  bool get paired => relayUrl != null;

  /// Linked to a Pasiphae account (hosted mode), not just paired with a private relay.
  bool get accountLinked => paired && userId != null && userId != 'owner';

  /// Everything needed for Claude to reach the phone from anywhere.
  bool get ready => serviceOn && paired && relayState == RelayState.online && !paused;

  String get relayHost => relayUrl == null ? '' : (Uri.tryParse(relayUrl!)?.host ?? relayUrl!);
}

enum TrustLevel {
  trusted('trusted', 'Trusted', 'Act and send freely'),
  ask('ask', 'Ask me', 'Act freely; sends need your OK'),
  readOnly('read_only', 'Read only', 'Look and scroll only'),
  blocked('blocked', 'Blocked', 'Invisible to Claude');

  const TrustLevel(this.id, this.label, this.blurb);
  final String id;
  final String label;
  final String blurb;

  static TrustLevel? of(String? id) => values.where((t) => t.id == id).firstOrNull;
}

class AppTrust {
  const AppTrust({required this.label, required this.pkg, required this.level, required this.locked});

  factory AppTrust.fromMap(Map<Object?, Object?> m) => AppTrust(
        label: '${m['label']}',
        pkg: '${m['pkg']}',
        level: TrustLevel.of(m['level'] as String?),
        locked: m['locked'] == true,
      );

  final String label;
  final String pkg;

  /// Null = follows the default level.
  final TrustLevel? level;

  /// Always blocked (password managers, authenticators, Claude itself).
  final bool locked;
}

class AuditEntry {
  const AuditEntry({
    required this.time,
    required this.op,
    required this.app,
    required this.ok,
    this.source,
    this.detail,
    this.error,
    this.label,
    this.target,
    this.arg,
    this.text,
  });

  static AuditEntry? tryParse(String line) {
    try {
      final m = jsonDecode(line) as Map<String, dynamic>;
      final what = [m['text'], m['arg'], m['detail'], m['how']].whereType<String>().where((s) => s.isNotEmpty).firstOrNull;
      return AuditEntry(
        time: DateTime.fromMillisecondsSinceEpoch((m['t'] as num?)?.toInt() ?? 0),
        op: '${m['op'] ?? '?'}',
        app: '${m['app'] ?? ''}',
        ok: m['ok'] == true,
        source: m['src'] as String?,
        detail: what,
        error: m['error'] as String?,
        label: m['label'] as String?,
        target: m['target'] as String?,
        arg: m['arg'] as String?,
        text: m['text'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  final DateTime time;
  final String op;
  final String app;
  final bool ok;
  final String? source;
  final String? detail;
  final String? error;

  /// The app's display name ("WhatsApp"), when the phone recorded it.
  final String? label;

  /// For open_app: the opened app's display name.
  final String? target;

  /// The step's raw argument (JSON), e.g. "\"Send\"" or {"text":"Ada"}.
  final String? arg;

  /// For type: what was typed.
  final String? text;

  /// Best human name for the app this happened in.
  String get appName {
    if (label != null && label!.isNotEmpty) return label!;
    if (app.isEmpty) return '';
    final last = app.split('.').last;
    return last.isEmpty ? app : '${last[0].toUpperCase()}${last.substring(1)}';
  }

  /// The tapped/targeted thing in plain words: "Send", "Ada", "[12]".
  String? get targetWords {
    final a = arg;
    if (a == null || a.isEmpty) return null;
    try {
      final v = jsonDecode(a);
      if (v is String) return v;
      if (v is num) return 'item ${v.toInt()}';
      if (v is Map) {
        final w = v['text'] ?? v['desc'] ?? v['id'] ?? v['app'] ?? v['until'] ?? v['dir'];
        if (w != null) return '$w';
        if (v['ref'] != null) return 'item ${v['ref']}';
      }
    } catch (_) {
      return a;
    }
    return null;
  }
}

class Grant {
  const Grant(this.id, this.client, this.createdAt);

  factory Grant.fromMap(Map<Object?, Object?> m) => Grant(
        '${m['id']}',
        '${m['client'] ?? 'Unknown app'}',
        m['createdAt'] == null ? null : DateTime.fromMillisecondsSinceEpoch((m['createdAt'] as num).toInt() * _scale((m['createdAt'] as num).toInt())),
      );

  /// The relay reports seconds; tolerate milliseconds too.
  static int _scale(int v) => v < 100000000000 ? 1000 : 1;

  final String id;
  final String client;
  final DateTime? createdAt;
}

class PairLink {
  const PairLink(this.url, this.token);
  final String url;
  final String token;
}

class PendingApproval {
  const PendingApproval(this.id, this.title, this.detail);
  final String id;
  final String title;
  final String detail;
}

class AudioState {
  const AudioState({required this.inCall, required this.silent, required this.headphones});

  /// A phone call, a ringing phone, or a voice/video call in another app.
  final bool inCall;

  /// Ringer on silent or vibrate.
  final bool silent;
  final bool headphones;
}
