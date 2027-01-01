import 'package:flutter_test/flutter_test.dart';
import 'package:signtalk/services/speech/speech_recognition_service.dart';

void main() {
  test('SpeechRecognitionService disables unpaid Gemini by default', () {
    final speech = SpeechRecognitionService(tokenProvider: () async => null);
    addTearDown(speech.dispose);
    expect(speech.useGemini, isFalse);
  });

  test('SpeechRecognitionService falls back cleanly from Gemini when no Firebase token exists', () async {
    final statuses = <String>[];
    final speech = SpeechRecognitionService(tokenProvider: () async => null)
      ..useGemini = true;
    final sub = speech.statusStream.listen(statuses.add);
    addTearDown(() async {
      await sub.cancel();
      speech.dispose();
    });

    await speech.startListening();

    expect(speech.useGemini, isFalse);
    expect(
      statuses.any((s) => s.contains('browser recognition') || s.contains('unavailable')),
      isTrue,
    );
  });

  test('SpeechRecognitionService stores regional locales cleanly', () {
    final speech = SpeechRecognitionService(tokenProvider: () async => null);
    addTearDown(speech.dispose);
    for (final locale in ['en_US', 'en_IN', 'hi_IN', 'mr_IN']) {
      speech.setLocale(locale);
      expect(speech.localeId, locale);
    }
  });
}
