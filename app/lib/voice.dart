import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'account.dart';
import 'core_api.dart';

/// Talking to Pasiphae.
///
/// Signed in, it streams your voice to Deepgram Flux through Pasiphae's server:
/// words appear as you say them, and it knows when you've finished a thought
/// (not just when you paused). Otherwise it falls back to Android's recognizer.
class Voice {
  Voice._() {
    // A call coming in (or another app taking the audio) ends the take at once.
    const MethodChannel('pasiphae/core').setMethodCallHandler((call) async {
      // Only a real call ends the take: other apps (and the recorder itself)
      // nudge audio focus all the time.
      if (call.method == 'audioFocusLost' && _onInterrupted != null) {
        var inCall = false;
        try {
          inCall = (await _core.audioState()).inCall;
        } catch (_) {}
        if (inCall) {
          final i = _onInterrupted;
          _onInterrupted = null;
          i?.call();
        }
      }
      return null;
    });
  }
  static final instance = Voice._();

  final _core = const CoreApi();
  void Function()? _onInterrupted;

  /// Why the mic shouldn't open right now, or null.
  Future<String?> blocked() async {
    try {
      if ((await _core.audioState()).inCall) return 'You’re on a call. Type instead, or try after.';
    } catch (_) {}
    return null;
  }

  final _cloud = _CloudVoice();
  final _device = _DeviceVoice();
  _Engine? _active;

  bool get listening => _active?.listening ?? false;

  /// Each update is the whole sentence so far (Flux), not just the latest piece.
  bool get cumulative => _active is _CloudVoice;

  bool get _useCloud => Account.instance.signedIn && Account.instance.config?.voice == true;

  /// Asks for the microphone the first time. False when the phone can't do it.
  Future<bool> init() => _useCloud ? _cloud.init() : _device.init();

  /// [onText] gets the words so far (`done` on the last call); [onLevel] the
  /// loudness (0..1) for the glow; [onDone] fires once when listening ends.
  Future<void> listen({
    required void Function(String words, bool done) onText,
    void Function(double level)? onLevel,
    void Function()? onDone,
    void Function()? onInterrupted,
  }) async {
    // Music and videos pause while you talk, and pick up again after.
    _onInterrupted = onInterrupted;
    try {
      await _core.audioFocus('listen');
    } catch (_) {}
    final userDone = onDone;
    onDone = () {
      _onInterrupted = null;
      _core.audioRelease().ignore();
      userDone?.call();
    };
    if (_useCloud) {
      _active = _cloud;
      final ok = await _cloud.listen(onText: onText, onLevel: onLevel, onDone: onDone);
      if (ok) return;
      // Server unreachable: don't lose the request, use the phone's recognizer.
      if (!await _device.init()) {
        onDone();
        return;
      }
    }
    _active = _device;
    await _device.listen(onText: onText, onLevel: onLevel, onDone: onDone);
  }

  /// Stop and keep what was heard (the final words follow).
  Future<void> stop() async => _active?.stop();

  /// Stop and throw it away.
  Future<void> cancel() async => _active?.cancel();
}

abstract class _Engine {
  bool get listening;
  Future<void> stop();
  Future<void> cancel();
}

/// Deepgram Flux via Pasiphae's `/voice` socket: 16 kHz 16-bit mono PCM in,
/// `TurnInfo` events out (`Update` while you talk, `EndOfTurn` when you're done).
class _CloudVoice implements _Engine {
  static const _frame = 2560; // 80 ms at 16 kHz, 16-bit: what Flux wants

  final _rec = AudioRecorder();
  WebSocket? _ws;
  StreamSubscription<Uint8List>? _mic;
  StreamSubscription<dynamic>? _in;
  bool _listening = false;
  void Function()? _onDone;
  Timer? _forceEnd;

  @override
  bool get listening => _listening;

  Future<bool> init() => _rec.hasPermission();

  Future<bool> listen({
    required void Function(String words, bool done) onText,
    void Function(double level)? onLevel,
    void Function()? onDone,
  }) async {
    final token = await Account.instance.accessToken();
    if (token == null) return false;
    final url = '${Account.instance.relay.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://')}/voice';
    try {
      _ws = await WebSocket.connect(url, headers: {'Authorization': 'Bearer $token'}).timeout(const Duration(seconds: 6));
    } catch (_) {
      return false;
    }
    _onDone = onDone;
    _listening = true;

    _in = _ws!.listen(
      (msg) {
        if (msg is! String) return;
        final Map<String, dynamic> j;
        try {
          j = jsonDecode(msg) as Map<String, dynamic>;
        } catch (_) {
          return;
        }
        if (j['type'] != 'TurnInfo') return;
        final text = '${j['transcript'] ?? ''}'.trim();
        if (j['event'] == 'EndOfTurn') {
          onText(text, true);
          _end();
        } else if (text.isNotEmpty) {
          onText(text, false);
        }
      },
      onDone: _end,
      onError: (_) => _end(),
      cancelOnError: true,
    );

    try {
      final stream = await _rec.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        // Raw audio: speech models hear better without the phone's gain and
        // noise filters smearing consonants. Echo cancel stays (Pasiphae may speak).
        echoCancel: true,
        // Pasiphae holds audio focus itself; the recorder grabbing it too made
        // the two fight and cut the mic off the moment it opened.
        audioInterruption: AudioInterruptionMode.none,
      ));
      final pending = BytesBuilder(copy: false);
      _mic = stream.listen((chunk) {
        onLevel?.call(_level(chunk));
        pending.add(chunk);
        if (pending.length < _frame) return;
        final all = pending.takeBytes();
        var i = 0;
        for (; i + _frame <= all.length; i += _frame) {
          _send(Uint8List.sublistView(all, i, i + _frame));
        }
        if (i < all.length) pending.add(Uint8List.sublistView(all, i));
      });
    } catch (_) {
      _end();
      return true; // we did start; _end reported done
    }
    return true;
  }

  void _send(Uint8List frame) {
    try {
      _ws?.add(frame);
    } catch (_) {}
  }

  /// You tapped "done": Flux ends the turn now and sends the final words.
  @override
  Future<void> stop() async {
    if (!_listening) return;
    await _mic?.cancel();
    _mic = null;
    try {
      _ws?.add(jsonEncode({'type': 'ForceEndTurn'}));
    } catch (_) {}
    _forceEnd = Timer(const Duration(milliseconds: 1500), _end);
  }

  @override
  Future<void> cancel() async {
    _onDone = null;
    _end();
  }

  void _end() {
    if (!_listening) return;
    _listening = false;
    _forceEnd?.cancel();
    _mic?.cancel();
    _mic = null;
    _rec.stop().ignore();
    _in?.cancel();
    try {
      _ws?.add(jsonEncode({'type': 'CloseStream'}));
      _ws?.close();
    } catch (_) {}
    _ws = null;
    final done = _onDone;
    _onDone = null;
    done?.call();
  }

  /// Loudness of a chunk of 16-bit PCM, 0..1.
  static double _level(Uint8List bytes) {
    final n = bytes.length ~/ 2;
    if (n == 0) return 0;
    final data = ByteData.sublistView(bytes);
    var sum = 0.0;
    for (var i = 0; i < n; i += 4) {
      final s = data.getInt16(i * 2, Endian.little).toDouble();
      sum += s * s;
    }
    final rms = math.sqrt(sum / (n / 4));
    return (rms / 4000).clamp(0.0, 1.0);
  }
}

/// Android's own recognizer, when Pasiphae's server isn't available.
class _DeviceVoice implements _Engine {
  final _stt = SpeechToText();
  bool _ready = false;
  void Function()? _onDone;

  @override
  bool get listening => _stt.isListening;

  Future<bool> init() async {
    if (_ready) return true;
    _ready = await _stt.initialize(
      onStatus: (s) {
        if (s == SpeechToText.doneStatus || s == SpeechToText.notListeningStatus) _fire();
      },
      onError: (_) => _fire(),
    );
    return _ready;
  }

  void _fire() {
    final done = _onDone;
    _onDone = null;
    done?.call();
  }

  Future<void> listen({
    required void Function(String words, bool done) onText,
    void Function(double level)? onLevel,
    void Function()? onDone,
  }) async {
    _onDone = onDone;
    await _stt.listen(
      onResult: (SpeechRecognitionResult r) => onText(r.recognizedWords, r.finalResult),
      onSoundLevelChange: onLevel == null ? null : (l) => onLevel(((l + 2) / 12).clamp(0.0, 1.0)),
      listenOptions: SpeechListenOptions(
        partialResults: true,
        listenMode: ListenMode.dictation,
        cancelOnError: true,
        autoPunctuation: true,
        // Generous: the composer's own 5 s "nothing heard" timer covers silence.
        pauseFor: const Duration(seconds: 4),
        listenFor: const Duration(seconds: 60),
      ),
    );
  }

  @override
  Future<void> stop() => _stt.stop();

  @override
  Future<void> cancel() async {
    _onDone = null;
    await _stt.cancel();
  }
}
