import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'isl_browser_recognizer.dart';

IslBrowserRecognizer createIslBrowserRecognizerImpl() => _IslBrowserWeb();

@JS('SignTalkIsl')
external _SignTalkIslJs? get _signTalkIsl;

extension type _SignTalkIslJs._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> init();
  external JSObject start(String videoElementId);
  external void stop();
  external JSObject consume();
  external JSObject startRemote(String videoElementId);
  external void stopRemote();
  external JSObject consumeRemote();
  external JSNumber setConfidenceThreshold(JSNumber threshold);
  external JSNumber getVocabSize();
  external JSString getEngine();
  external JSString setEngine(String engineName);
  external JSObject getStatus();
  external void dispose();
}

class _IslBrowserWeb implements IslBrowserRecognizer {
  _IslBrowserWeb() {
    // Signal to the optional JS fallback overlay that native Flutter UI is active.
    try {
      globalContext['__signTalkNativeSignSenseUi'] = true.toJS;
    } catch (_) {}
  }

  _SignTalkIslJs? get _api {
    try {
      return _signTalkIsl;
    } catch (_) {
      return null;
    }
  }

  @override
  bool get isSupported => true;

  @override
  String get engine {
    try {
      return _api?.getEngine().toDart ?? 'signsense';
    } catch (_) {
      return 'signsense';
    }
  }

  @override
  void setEngine(String engineName) {
    try {
      _api?.setEngine(engineName);
    } catch (_) {}
  }

  @override
  IslEngineStatus getStatus() {
    final api = _api;
    if (api == null) {
      return const IslEngineStatus(
        status: 'error',
        message: 'Recognizer script not loaded',
      );
    }
    try {
      final map = _jsObjectToMap(api.getStatus());
      return IslEngineStatus(
        status: map['status']?.toString() ?? 'stopped',
        message: map['message']?.toString() ?? '',
        engine: map['engine']?.toString() ?? 'signsense',
        mode: map['mode']?.toString() ?? '',
        vocabSize: (map['vocabSize'] as num?)?.toInt() ?? 0,
        initialized: map['initialized'] == true,
        error: map['error']?.toString(),
      );
    } catch (_) {
      return const IslEngineStatus(status: 'error', message: 'Status unavailable');
    }
  }

  @override
  Future<bool> init() async {
    final api = _api;
    if (api == null) return false;
    try {
      final map = _jsObjectToMap(await api.init().toDart);
      return map['ready'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  bool start(String videoElementId) {
    final api = _api;
    if (api == null) return false;
    try {
      final map = _jsObjectToMap(api.start(videoElementId));
      return map['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  void stop() {
    _api?.stop();
  }

  IslBrowserHit? _parseHit(JSObject obj) {
    final map = _jsObjectToMap(obj);
    final status = map['status']?.toString() ?? 'idle';
    if (status == 'idle') return null;
    final word = map['word']?.toString();
    final text = map['text']?.toString();
    final isFinal = map['isFinal'] == true ||
        (status == 'recognized' && map['uncertain'] != true);
    return IslBrowserHit(
      status: status,
      word: word == null || word.isEmpty ? null : word,
      text: text == null || text.isEmpty ? null : text,
      rawLabel: map['rawLabel']?.toString(),
      score: (map['score'] as num?)?.toDouble() ??
          (map['confidence'] as num?)?.toDouble() ??
          0,
      margin: (map['margin'] as num?)?.toDouble() ?? 0,
      message: map['message']?.toString(),
      uncertain: map['uncertain'] == true,
      isFinal: isFinal,
      seq: (map['seq'] as num?)?.toInt(),
      timestamp: (map['timestamp'] as num?)?.toInt(),
      handsDetected: (map['handsDetected'] as num?)?.toInt(),
      source: map['source']?.toString() ?? 'signsense',
    );
  }

  @override
  IslBrowserHit? consume() {
    final api = _api;
    if (api == null) return null;
    try {
      return _parseHit(api.consume());
    } catch (_) {
      return null;
    }
  }

  @override
  int get vocabSize {
    try {
      final v = _api?.getVocabSize().toDartInt;
      if (v != null && v > 0) return v;
    } catch (_) {}
    return engine == 'include_lstm' ? 262 : 45;
  }

  @override
  bool startRemote(String videoElementId) {
    final api = _api;
    if (api == null) return false;
    try {
      final map = _jsObjectToMap(api.startRemote(videoElementId));
      return map['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  void stopRemote() {
    _api?.stopRemote();
  }

  @override
  IslBrowserHit? consumeRemote() {
    final api = _api;
    if (api == null) return null;
    try {
      return _parseHit(api.consumeRemote());
    } catch (_) {
      return null;
    }
  }

  @override
  void setConfidenceThreshold(double threshold) {
    try {
      _api?.setConfidenceThreshold(threshold.toJS);
    } catch (_) {}
  }

  @override
  void dispose() {
    try {
      _api?.dispose();
    } catch (_) {}
  }
}

Map<String, dynamic> _jsObjectToMap(JSAny? value) {
  if (value == null) return {};
  try {
    final jsonObj = globalContext['JSON'] as JSObject?;
    if (jsonObj == null) return {};
    final jsonStr = (jsonObj.callMethod('stringify'.toJS, value) as JSString).toDart;
    final decoded = jsonDecode(jsonStr);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return {};
}
