import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Talking to Pasiphae. Android's speech recognizer streams the words as you
/// say them (the live preview), then a final transcript when you stop.
class Voice {
  Voice._();
  static final instance = Voice._();

  final _stt = SpeechToText();
  bool _ready = false;
  void Function()? _onDone;

  bool get listening => _stt.isListening;

  /// Asks for the microphone the first time. False when the phone can't do it.
  Future<bool> init() async {
    if (_ready) return true;
    _ready = await _stt.initialize(
      onStatus: (s) {
        if (s == SpeechToText.doneStatus || s == SpeechToText.notListeningStatus) {
          final done = _onDone;
          _onDone = null;
          done?.call();
        }
      },
      onError: (_) {
        final done = _onDone;
        _onDone = null;
        done?.call();
      },
    );
    return _ready;
  }

  /// [onText] gets the words so far (`done` on the last call); [onLevel] the
  /// loudness for the ring; [onDone] fires once when listening ends for any reason.
  Future<void> listen({
    required void Function(String words, bool done) onText,
    void Function(double level)? onLevel,
    void Function()? onDone,
  }) async {
    _onDone = onDone;
    await _stt.listen(
      onResult: (SpeechRecognitionResult r) => onText(r.recognizedWords, r.finalResult),
      onSoundLevelChange: onLevel,
      // Requests to an assistant, not dictation: "search" mode ends when you
      // pause instead of listening on, and is tuned for short commands.
      listenOptions: SpeechListenOptions(
        partialResults: true,
        listenMode: ListenMode.search,
        cancelOnError: true,
        autoPunctuation: true,
        pauseFor: const Duration(milliseconds: 2200),
        listenFor: const Duration(seconds: 60),
      ),
    );
  }

  /// Stop and keep what was heard (a final result follows).
  Future<void> stop() => _stt.stop();

  /// Stop and throw it away.
  Future<void> cancel() async {
    _onDone = null;
    await _stt.cancel();
  }
}
