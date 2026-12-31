import 'package:flutter_test/flutter_test.dart';
import 'package:signtalk/services/cloud/cloud_database.dart';
import 'package:signtalk/services/cloud/firebase_config.dart';

void main() {
  test('ships with Firebase keys and stays offline until the app starts', () {
    expect(FirebaseConfig.isConfigured, isTrue);
    expect(CloudDatabase.instance.ready, isFalse);
    expect(CloudDatabase.instance.statusLabel, 'Not connected');
  });

  test('adds India country code to a 10-digit phone number', () {
    expect(CloudDatabase.normalizePhone('98765 43210'), '+919876543210');
    expect(CloudDatabase.normalizePhone('+1 202 555 0142'), '+12025550142');
  });

  test('builds the account email from the user id', () {
    expect(FirebaseConfig.emailForUserId('Suraj006'), 'suraj006@signtalk.app');
    expect(FirebaseConfig.documentId('Asha / K'), 'Asha - K');
  });
}
