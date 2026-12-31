import 'package:flutter_test/flutter_test.dart';
import 'package:signtalk/services/isl/browser_isl_recognition_adapter.dart';
import 'package:signtalk/services/isl/isl_recognition_adapter.dart';
import 'package:signtalk/services/isl/isl_recognition_factory.dart';

void main() {
  test('stub browser adapter falls back to disconnected on VM', () {
    final adapter = createBrowserIslRecognitionAdapter();
    expect(adapter, isA<IslRecognitionAdapter>());
    expect(adapter.availability, IslRecognitionAvailability.notConnected);
  });

  test('factory creates an adapter without throwing', () {
    final adapter = createIslRecognitionAdapter();
    expect(adapter, isNotNull);
  });
}

