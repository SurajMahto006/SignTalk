import 'isl_browser_recognizer.dart';

IslBrowserRecognizer createIslBrowserRecognizerImpl() => _UnsupportedIslBrowser();

class _UnsupportedIslBrowser implements IslBrowserRecognizer {
  String _engine = 'signsense';

  @override
  bool get isSupported => false;

  @override
  int get vocabSize => 0;

  @override
  String get engine => _engine;

  @override
  void setEngine(String engineName) {
    _engine = engineName == 'include_lstm' ? 'include_lstm' : 'signsense';
  }

  @override
  IslEngineStatus getStatus() => IslEngineStatus(
        status: 'stopped',
        message: 'Unsupported platform',
        engine: _engine,
      );

  @override
  Future<bool> init() async => false;

  @override
  bool start(String videoElementId) => false;

  @override
  void stop() {}

  @override
  IslBrowserHit? consume() => null;

  @override
  bool startRemote(String videoElementId) => false;

  @override
  void stopRemote() {}

  @override
  IslBrowserHit? consumeRemote() => null;

  @override
  void setConfidenceThreshold(double threshold) {}

  @override
  void dispose() {}
}
