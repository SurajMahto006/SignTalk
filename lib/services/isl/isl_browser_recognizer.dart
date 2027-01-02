import 'isl_browser_stub.dart' if (dart.library.js_interop) 'isl_browser_web.dart';

class IslBrowserHit {
  const IslBrowserHit({
    required this.status,
    this.word,
    this.text,
    this.rawLabel,
    this.score = 0,
    this.margin = 0,
    this.message,
    this.uncertain = false,
    this.isFinal = false,
    this.seq,
    this.timestamp,
    this.handsDetected,
    this.source = 'signsense',
  });

  final String status;
  final String? word;
  final String? text;
  final String? rawLabel;
  final double score;
  final double margin;
  final String? message;
  final bool uncertain;
  final bool isFinal;
  final int? seq;
  final int? timestamp;
  final int? handsDetected;
  final String source;

  String? get displayText {
    if (text != null && text!.trim().isNotEmpty) return text!.trim();
    if (word != null && word!.trim().isNotEmpty) return word!.trim();
    return null;
  }

  bool get isRecognized =>
      status == 'recognized' && isFinal && displayText != null && !uncertain;

  bool get isPartial =>
      status == 'partial' && !isFinal && displayText != null && !uncertain;

  bool get isUncertain =>
      (status == 'uncertain' || uncertain) && displayText != null;
}

class IslEngineStatus {
  const IslEngineStatus({
    required this.status,
    required this.message,
    this.engine = 'signsense',
    this.mode = '',
    this.vocabSize = 0,
    this.initialized = false,
    this.error,
  });

  final String status;
  final String message;
  final String engine;
  final String mode;
  final int vocabSize;
  final bool initialized;
  final String? error;
}

abstract class IslBrowserRecognizer {
  bool get isSupported;

  int get vocabSize;

  String get engine;

  void setEngine(String engineName);

  IslEngineStatus getStatus();

  Future<bool> init();

  bool start(String videoElementId);

  void stop();

  IslBrowserHit? consume();

  bool startRemote(String videoElementId);

  void stopRemote();

  IslBrowserHit? consumeRemote();

  void setConfidenceThreshold(double threshold);

  void dispose();
}

IslBrowserRecognizer createIslBrowserRecognizer() => createIslBrowserRecognizerImpl();
