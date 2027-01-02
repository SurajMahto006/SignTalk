import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../diagnostics/sign_talk_logger.dart';
import 'text_to_speech_web_stub.dart'
    if (dart.library.js_interop) 'text_to_speech_web.dart';

enum SpeakOutcome { success, empty, unavailable, failed, cancelled }

class TextToSpeechService extends ChangeNotifier {
  TextToSpeechService({FlutterTts? tts}) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;
  bool _initialized = false;
  bool _speaking = false;
  DateTime? _speakingStartedAt;
  int _speakToken = 0;
  String _languageLocale = 'en-US';
  bool _webSpeechPrimed = false;

  bool get isWebSpeechPrimed => _webSpeechPrimed;

  /// Safety watchdog: resets stuck `_speaking` flag if a browser drops `onend`.
  bool get isSpeaking {
    if (_speaking &&
        _speakingStartedAt != null &&
        DateTime.now().difference(_speakingStartedAt!) >
            const Duration(seconds: 6)) {
      SignTalkLogger.warn('TTS', 'Watchdog reset stuck _speaking state after 6s');
      _speaking = false;
      _speakingStartedAt = null;
    }
    return _speaking;
  }

  /// Must run synchronously inside a button tap (Android Chrome autoplay policy).
  void primeWebSpeechFromUserGesture() {
    if (!kIsWeb) return;
    primeSpeechSynthesisSync(_languageLocale);
    _webSpeechPrimed = true;
  }

  Future<bool> initialize() async {
    if (_initialized) return true;
    try {
      await _tts.setSpeechRate(0.45);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
      _tts.setStartHandler(_onStarted);
      _tts.setCompletionHandler(_onStopped);
      _tts.setCancelHandler(_onStopped);
      _tts.setErrorHandler((msg) {
        SignTalkLogger.error('TTS', 'Speech playback failed', error: msg);
        _onStopped();
      });
      _initialized = true;
      SignTalkLogger.info('TTS', 'Initialized TTS engine (locale=$_languageLocale)');
      return true;
    } catch (e) {
      SignTalkLogger.error('TTS', 'TTS initialization failed', error: e);
      return false;
    }
  }

  void _onStarted() {
    _speaking = true;
    _speakingStartedAt = DateTime.now();
    notifyListeners();
  }

  void _onStopped() {
    _speaking = false;
    _speakingStartedAt = null;
    notifyListeners();
  }

  Future<void> setLanguage(String locale) async {
    _languageLocale = locale.replaceAll('_', '-');
    await initialize();
    try {
      await _tts.setLanguage(locale);
      SignTalkLogger.debug('TTS', 'Language set to $_languageLocale');
    } catch (e) {
      SignTalkLogger.warn('TTS', 'Failed to set TTS language $_languageLocale', error: e);
    }
  }

  Future<SpeakOutcome> speak(String text, {bool enabled = true}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return SpeakOutcome.empty;
    if (!enabled) return SpeakOutcome.unavailable;

    if (kIsWeb) {
      if (!isAndroidMobileBrowser()) {
        await stopBrowserSpeech();
      }
      final token = ++_speakToken;
      var endedEarly = false;
      final started = await speakViaBrowserWithRetries(
        trimmed,
        _languageLocale,
        onStart: () {
          if (token == _speakToken && !endedEarly) _onStarted();
        },
        onEnd: () {
          endedEarly = true;
          if (token == _speakToken) _onStopped();
        },
        onError: (err) {
          endedEarly = true;
          SignTalkLogger.error('TTS', 'Speech playback failed', error: err);
          if (token == _speakToken) _onStopped();
        },
      );
      if (started) {
        _webSpeechPrimed = true;
        if (token == _speakToken && !endedEarly) {
          _speaking = true;
          _speakingStartedAt = DateTime.now();
          notifyListeners();
        }
        return SpeakOutcome.success;
      }
    }

    final ok = await initialize();
    if (!ok && !kIsWeb) return SpeakOutcome.unavailable;

    try {
      await stop();
      final result = await _tts.speak(trimmed);
      if (result == 1 || (kIsWeb && result == 0)) {
        _onStarted();
        return SpeakOutcome.success;
      }
      if (kIsWeb &&
          speakViaBrowser(
            trimmed,
            _languageLocale,
            onStart: _onStarted,
            onEnd: _onStopped,
            onError: (_) => _onStopped(),
          )) {
        _onStarted();
        return SpeakOutcome.success;
      }
      SignTalkLogger.error('TTS', 'Speech playback failed (engine returned $result)');
      return SpeakOutcome.failed;
    } catch (e) {
      SignTalkLogger.error('TTS', 'Speech playback failed', error: e);
      if (kIsWeb &&
          speakViaBrowser(
            trimmed,
            _languageLocale,
            onStart: _onStarted,
            onEnd: _onStopped,
            onError: (_) => _onStopped(),
          )) {
        _onStarted();
        return SpeakOutcome.success;
      }
      _onStopped();
      return SpeakOutcome.failed;
    }
  }

  Future<void> stopBrowserSpeech() async {
    if (!kIsWeb) return;
    cancelBrowserSpeech();
  }

  Future<void> stop() async {
    await stopBrowserSpeech();
    try {
      await _tts.stop();
    } catch (e) {
      SignTalkLogger.warn('TTS', 'Failed to stop TTS engine', error: e);
    }
    _onStopped();
  }
}
