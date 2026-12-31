import 'isl_browser_recognizer.dart';

IslBrowserRecognizer createIslBrowserRecognizerImpl() => _UnsupportedIslBrowser();

class _UnsupportedIslBrowser implements IslBrowserRecognizer {
  @override
  bool get isSupported => false;

  @override
  Future<bool> init() async => false;

  @override
  bool start(String videoElementId) => false;

  @override
  void stop() {}

  @override
  IslBrowserHit? consume() => null;

  @override
  int get vocabSize => 0;

  @override
  bool startRemote(String videoElementId) => false;

  @override
  void stopRemote() {}

  @override
  IslBrowserHit? consumeRemote() => null;

  @override
  void setConfidenceThreshold(double threshold) {}
}
