import 'isl_browser_stub.dart' if (dart.library.js_interop) 'isl_browser_web.dart';

class IslBrowserHit {
  const IslBrowserHit({
    required this.status,
    this.word,
    this.rawLabel,
    this.score = 0,
    this.margin = 0,
    this.message,
    this.uncertain = false,
  });

  final String status;
  final String? word;
  final String? rawLabel;
  final double score;
  final double margin;
  final String? message;
  final bool uncertain;

  bool get isRecognized =>
      status == 'recognized' && word != null && word!.isNotEmpty && !uncertain;

  bool get isUncertain =>
      (status == 'uncertain' || uncertain) && word != null && word!.isNotEmpty;
}

abstract class IslBrowserRecognizer {
  bool get isSupported;

  int get vocabSize;

  Future<bool> init();

  bool start(String videoElementId);

  void stop();

  IslBrowserHit? consume();

  bool startRemote(String videoElementId);

  void stopRemote();

  IslBrowserHit? consumeRemote();

  void setConfidenceThreshold(double threshold);
}

IslBrowserRecognizer createIslBrowserRecognizer() => createIslBrowserRecognizerImpl();
