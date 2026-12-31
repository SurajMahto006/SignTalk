import 'dart:async';

import 'isl_browser_recognizer.dart';
import 'isl_recognition_adapter.dart';

class BrowserIslRecognitionAdapter implements IslRecognitionAdapter {
  BrowserIslRecognitionAdapter({IslBrowserRecognizer? recognizer})
      : _recognizer = recognizer ?? createIslBrowserRecognizer();

  final IslBrowserRecognizer _recognizer;
  bool _initialized = false;

  @override
  String get displayName =>
      'On-device Browser BiLSTM (${_recognizer.vocabSize} classes)';

  @override
  IslRecognitionAvailability get availability => _recognizer.isSupported
      ? IslRecognitionAvailability.ready
      : IslRecognitionAvailability.unsupportedPlatform;

  @override
  Future<IslRecognitionResult> recognizeClip({
    required List<List<int>> jpegFrames,
  }) async {
    if (!_recognizer.isSupported) {
      return const IslRecognitionResult(
        availability: IslRecognitionAvailability.unsupportedPlatform,
        message: 'Browser recognizer requires Chrome.',
      );
    }
    if (!_initialized) {
      final ready = await _recognizer.init();
      _initialized = ready;
      if (!ready) {
        return const IslRecognitionResult(
          availability: IslRecognitionAvailability.error,
          message: 'Failed to initialize the 262-word ISL model in browser.',
        );
      }
    }
    final hit = _recognizer.consume();
    if (hit == null || !hit.isRecognized) {
      return IslRecognitionResult(
        availability: IslRecognitionAvailability.ready,
        label: hit?.word,
        confidence: hit?.score,
        uncertain: hit?.uncertain ?? true,
        message: hit?.message ?? 'Hold sign steady.',
      );
    }
    return IslRecognitionResult(
      availability: IslRecognitionAvailability.ready,
      label: hit.word,
      confidence: hit.score,
      uncertain: false,
    );
  }

  @override
  void dispose() {
    _recognizer.stop();
  }
}

IslRecognitionAdapter createBrowserIslRecognitionAdapterImpl() =>
    BrowserIslRecognitionAdapter();

