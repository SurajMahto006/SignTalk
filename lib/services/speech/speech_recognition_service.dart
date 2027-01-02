import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';
import '../cloud/cloud_database.dart';
import '../webrtc/webrtc_call_config.dart';
import 'gemini_speech_stub.dart' if (dart.library.js_interop) 'gemini_speech_web.dart';

/// Uses Gemini first, with browser recognition after a connection failure.
///
/// See [../speech/BROWSER_SPEECH_LIMITATIONS.md] for browser constraints.
class SpeechRecognitionService {
  SpeechRecognitionService({
    SpeechToText? speechToText,
    Future<String?> Function()? tokenProvider,
  })  : _speech = speechToText ?? SpeechToText(),
        _tokenProvider =
            tokenProvider ?? (() => CloudDatabase.instance.currentIdToken());

  // speech_to_text retains its first status/error callbacks on its singleton.
  static final _engineOwners = Expando<SpeechRecognitionService>();
  final SpeechToText _speech;
  final Future<String?> Function() _tokenProvider;
  final GeminiSpeech _gemini = GeminiSpeech();
  bool useGemini = WebRtcCallConfig.allowUnpaidGeminiDemoCaptions;

  bool _initialized = false;
  bool _listening = false;
  bool _userPaused = false;
  int _generation = 0;
  bool _fallbackActive = false;
  bool _acceptBrowserResults = false;
  String _localeId = 'en_US';

  final _statusController = StreamController<String>.broadcast();
  final _partialController = StreamController<String>.broadcast();
  final _finalController = StreamController<String>.broadcast();
  final _errorController = StreamController<String>.broadcast();
  final _listeningController = StreamController<bool>.broadcast();

  Stream<String> get statusStream => _statusController.stream;
  Stream<String> get partialTranscriptStream => _partialController.stream;
  Stream<String> get finalTranscriptStream => _finalController.stream;
  Stream<String> get errorStream => _errorController.stream;
  Stream<bool> get listeningStream => _listeningController.stream;

  bool get isListening => _listening;
  bool get isPaused => _userPaused;
  bool get isAvailable => useGemini ? kIsWeb : _initialized && _speech.isAvailable;
  bool? _lastPermissionGranted;

  bool? get lastPermissionGranted => _lastPermissionGranted;

  String get localeId => _localeId;

  Future<bool> initialize() async {
    if (useGemini) return kIsWeb;
    final engine = _speech;
    _engineOwners[engine] = this;
    if (_initialized) return engine.isAvailable;
    try {
      _initialized = await _speech.initialize(
        onError: (error) => _engineOwners[engine]?._onEngineError(error),
        onStatus: (status) => _engineOwners[engine]?._onEngineStatus(status),
        debugLogging: kDebugMode,
      );
      if (!_initialized) {
        _emitStatus('Speech recognition is not available on this browser.');
      } else {
        _emitStatus('Ready');
      }
      return _speech.isAvailable;
    } catch (e) {
      _initialized = false;
      _emitError('Could not initialize speech recognition: $e');
      return false;
    }
  }

  Future<bool> ensurePermissions() async {
    await initialize();
    if (!_speech.isAvailable) return false;
    try {
      final granted = await _speech.hasPermission;
      _lastPermissionGranted = granted;
      if (!granted) {
        // Triggers browser permission prompt when starting listen on web.
        _emitStatus('Microphone permission required.');
      }
      return granted;
    } catch (e) {
      _lastPermissionGranted = false;
      _emitError('Microphone permission check failed: $e');
      return false;
    }
  }

  void setLocale(String localeId) {
    _localeId = localeId;
  }

  /// Starts listening unless paused or already listening.
  Future<void> startListening() async {
    if (_userPaused) {
      _emitStatus('Paused — tap Resume to listen again.');
      return;
    }
    if (useGemini) {
      if (_listening) return;
      final generation = ++_generation;
      final token = await _tokenProvider();
      if (generation != _generation || _userPaused) return;
      if (token == null || token.trim().isEmpty) {
        useGemini = false;
        _fallbackActive = true;
        _emitStatus('Sign in for Gemini captions; using browser recognition…');
        await startListening();
        return;
      }
      _listening = true;
      _listeningController.add(true);
      _emitStatus('Connecting to Gemini…');
      await _gemini.start(
        WebRtcCallConfig.signalingUrlForPage(),
        token.trim(),
        (type, value) {
        if (!_listening || generation != _generation) return;
        if (type == 'ready') { _lastPermissionGranted = true; _emitStatus('Listening with Gemini…'); }
        if (type == 'partial') _partialController.add(value);
        if (type == 'final') { _finalController.add(value); _partialController.add(''); }
        if (type == 'network') {
          _gemini.stop();
          useGemini = false;
          _fallbackActive = true;
          _listening = false;
          _partialController.add('');
          _emitStatus('Gemini connection lost. Switching to browser recognition…');
          unawaited(startListening());
        }
        if (type == 'error') {
          _emitError(value);
          _listening = false;
          _listeningController.add(false);
        }
      });
      return;
    }
    final generation = ++_generation;
    await initialize();
    if (generation != _generation || _userPaused) return;
    if (!_speech.isAvailable) {
      _listening = false;
      _listeningController.add(false);
      _emitError(
        kIsWeb
            ? 'Speech recognition is unavailable. Try Chrome or Edge on localhost/https.'
            : 'Speech recognition is unavailable on this platform.',
      );
      return;
    }

    if (_listening) return;

    try {
      final hasPermission = await _speech.hasPermission;
      _lastPermissionGranted = hasPermission;
    } catch (_) {
      // On Flutter web, speech_to_text may throw type 'Null' is not a 'bool' on hasPermission.
      // _speech.listen() prompts for microphone permission directly if needed.
    }

    if (generation != _generation || _userPaused) return;

    try {
      _listening = true;
      _acceptBrowserResults = true;
      await _speech.listen(
        onResult: _onResult,
        listenOptions: SpeechListenOptions(
          localeId: _localeId,
          listenMode: ListenMode.dictation,
          cancelOnError: false,
          partialResults: true,
        ),
      );
      if (generation != _generation || _userPaused) {
        await _speech.stop();
        return;
      }
      _listening = true;
      _listeningController.add(true);
      _emitStatus(_fallbackActive ? 'Listening with browser recognition' : 'Listening…');
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('already started') || msg.contains('InvalidStateError')) {
        // Recognition is already active in the browser; keep listening flag true.
        _listening = true;
        _listeningController.add(true);
        _emitStatus('Listening…');
        return;
      }
      _listening = false;
      _listeningController.add(false);
      _lastPermissionGranted = false;
      _emitError('Failed to start speech recognition: $e');
    }
  }

  Future<void> stopListening() async {
    _generation++;
    _acceptBrowserResults = false;
    if (!_listening) return;
    _listening = false;
    _listeningController.add(false);
    if (useGemini) { _gemini.stop(); _emitStatus('Stopped'); return; }
    try {
      await _speech.stop();
    } catch (_) {}
    _emitStatus('Stopped');
  }

  Future<void> toggleListening() async {
    if (_listening) {
      await stopListening();
    } else {
      await startListening();
    }
  }

  void pauseUser() {
    _userPaused = true;
    unawaited(stopListening());
    _emitStatus('Paused');
  }

  void resumeUser() {
    _userPaused = false;
    _emitStatus('Ready to listen');
  }

  void clearSession() {
    _partialController.add('');
    _emitStatus(_userPaused ? 'Paused' : 'Ready to listen');
  }

  Future<void> preferGemini({bool explicitUserConsent = false}) async {
    await stopListening();
    useGemini =
        WebRtcCallConfig.allowUnpaidGeminiDemoCaptions && explicitUserConsent;
    _fallbackActive = false;
    resumeUser();
  }

  void _onResult(SpeechRecognitionResult result) {
    if (useGemini || _userPaused || !_acceptBrowserResults) return;
    final words = result.recognizedWords;
    if (words.isEmpty) return;
    if (result.finalResult) {
      _finalController.add(words);
      _partialController.add('');
    } else {
      _partialController.add(words);
    }
  }

  void _onEngineError(SpeechRecognitionError error) {
    if (useGemini) return;
    _generation++;
    _acceptBrowserResults = false;
    _listening = false;
    _listeningController.add(false);
    final message = switch (error.errorMsg) {
      'not-allowed' || 'denied' => 'Microphone permission was denied.',
      'no-speech' => 'No speech detected.',
      'audio-capture' => 'No microphone found or capture failed.',
      'network' => 'Speech recognition needs network access in this browser.',
      _ => error.errorMsg,
    };
    _emitError(message);
  }

  void _onEngineStatus(String status) {
    if (useGemini) return;
    if (status == 'done' || status == 'notListening') {
      _listening = false;
      _listeningController.add(false);
      if (!_userPaused) {
        _emitStatus('Ready to listen');
      }
    } else if (status == 'listening') {
      _emitStatus(_fallbackActive ? 'Listening with browser recognition' : 'Listening…');
    }
  }

  void _emitStatus(String message) {
    if (!_statusController.isClosed) _statusController.add(message);
  }
  void _emitError(String message) {
    if (!_errorController.isClosed) _errorController.add(message);
  }

  void dispose() {
    _generation++;
    _acceptBrowserResults = false;
    _listening = false;
    _gemini.stop();
    if (_engineOwners[_speech] == this) {
      _engineOwners[_speech] = null;
      unawaited(_speech.stop());
    }
    _statusController.close();
    _partialController.close();
    _finalController.close();
    _errorController.close();
    _listeningController.close();
  }
}
