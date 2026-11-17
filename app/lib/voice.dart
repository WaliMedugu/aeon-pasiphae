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
import 'engine.dart';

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
  bool get cumulative => _active is _CloudVoice || _active is _EngineVoice;
  final _pc = _EngineVoice();

  bool get _useCloud => Account.instance.signedIn && Account.instance.config?.voice == true;

  /// Asks for the microphone the first time. False when the phone can't do it.
  Future<bool> init() async => Platform.isWindows ? true : (_useCloud ? _cloud.init() : _device.init());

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
    // On a PC the engine records (it hears any microphone) and streams to the same recogniser.
    if (Platform.isWindows) {
      _active = _pc;
      if (await _pc.listen(onText: onText, onLevel: onLevel, onDone: onDone)) return;
      onDone();
      return;
    }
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
  IOSink? _debug;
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
    // For tuning only: while %APPDATA%\Pasiphae\voice_debug exists, the audio sent
    // to the recogniser is also kept in voice_last.pcm (this computer only).
    if (Platform.isWindows) {
      final dir = '${Platform.environment['APPDATA']}\\Pasiphae';
      if (File('$dir\\voice_debug').existsSync()) _debug = File('$dir\\voice_last.pcm').openWrite();
    }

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
      final pc = Platform.isWindows ? _PcMic() : null;
      _mic = stream.listen((raw) {
        // A PC microphone is often quiet, far away, or not really 16 kHz: even it out first.
        final chunk = pc?.process(raw) ?? raw;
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
    _debug?.add(frame);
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
    _debug?.close();
    _debug = null;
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

/// Evens out a PC microphone before the recogniser hears it:
///  - if the audio isn't really 16 kHz (some Windows drivers ignore the request),
///    it's measured and converted;
///  - quiet speech is raised toward a steady level (a laptop mic across the desk
///    hears you 20 dB quieter than a phone at your mouth), never louder than 10x,
///    and the gain eases down fast when you get loud so nothing clips.
class _PcMic {
  final _clock = Stopwatch()..start();
  int _samples = 0;
  double? _rate; // the real sample rate, once measured
  double _peak = 0.02; // recent loudness, for the gain
  double _pos = 0; // resampling position

  Uint8List process(Uint8List raw) {
    final n = raw.length ~/ 2;
    final view = ByteData.sublistView(raw);
    var input = Float64List(n);
    for (var i = 0; i < n; i++) {
      input[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
    }
    // Measure what really arrives over the first 1.5 s.
    _samples += n;
    if (_rate == null && _clock.elapsedMilliseconds > 1500) {
      final measured = _samples / (_clock.elapsedMilliseconds / 1000);
      // Snap to the usual rates; anything near 16 kHz is taken as 16 kHz.
      const rates = [16000.0, 22050.0, 24000.0, 32000.0, 44100.0, 48000.0];
      _rate = rates.reduce((a, b) => (a - measured).abs() < (b - measured).abs() ? a : b);
    }
    final rate = _rate ?? 16000;
    if (rate != 16000) input = _resample(input, rate / 16000);

    // Gain: follow the loud parts closely, let go slowly.
    var sum = 0.0;
    for (final x in input) {
      sum += x * x;
    }
    final rms = input.isEmpty ? 0.0 : math.sqrt(sum / input.length);
    _peak = rms > _peak ? _peak * 0.5 + rms * 0.5 : _peak * 0.995 + rms * 0.005;
    final gain = (0.12 / math.max(_peak, 0.004)).clamp(1.0, 10.0);

    final out = ByteData(input.length * 2);
    for (var i = 0; i < input.length; i++) {
      out.setInt16(i * 2, (input[i] * gain * 32767).round().clamp(-32768, 32767), Endian.little);
    }
    return out.buffer.asUint8List();
  }

  /// Linear resampling by [step] input samples per output sample.
  Float64List _resample(Float64List x, double step) {
    final out = <double>[];
    while (_pos < x.length - 1) {
      final i = _pos.floor();
      final f = _pos - i;
      out.add(x[i] * (1 - f) + x[i + 1] * f);
      _pos += step;
    }
    _pos -= x.length;
    if (_pos < 0) _pos = 0;
    return Float64List.fromList(out);
  }
}

/// Windows: the Pasiphae engine records and streams to the recogniser; this
/// asks it every tenth of a second what it has heard.
class _EngineVoice implements _Engine {
  bool _listening = false;
  Timer? _poll;
  void Function()? _onDone;

  @override
  bool get listening => _listening;

  Future<bool> listen({
    required void Function(String words, bool done) onText,
    void Function(double level)? onLevel,
    void Function()? onDone,
  }) async {
    try {
      final r = await Engine.call('voiceStart');
      if (r is Map && r['error'] != null) return false;
    } catch (_) {
      return false;
    }
    _listening = true;
    _onDone = onDone;
    var busy = false;
    _poll = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (busy || !_listening) return;
      busy = true;
      try {
        final r = await Engine.call('voicePoll');
        if (r is! Map) return;
        onLevel?.call(((r['level'] as num?) ?? 0).toDouble());
        for (final e in (r['events'] as List? ?? const [])) {
          final text = '${(e as Map)['text'] ?? ''}';
          if (e['done'] == true) {
            onText(text, true);
            _finish();
            return;
          }
          if (text.isNotEmpty) onText(text, false);
        }
        if (r['active'] == false) _finish();
      } catch (_) {
      } finally {
        busy = false;
      }
    });
    return true;
  }

  void _finish() {
    if (!_listening) return;
    _listening = false;
    _poll?.cancel();
    final done = _onDone;
    _onDone = null;
    done?.call();
  }

  @override
  Future<void> stop() async {
    if (!_listening) return;
    try {
      await Engine.call('voiceEnd');
    } catch (_) {
      _finish();
    }
  }

  @override
  Future<void> cancel() async {
    _onDone = null;
    _listening = false;
    _poll?.cancel();
    try {
      await Engine.call('voiceCancel');
    } catch (_) {}
  }
}
