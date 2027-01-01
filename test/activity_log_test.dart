import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/services/logs/activity_log_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('each account keeps its own history', () async {
    final first = ActivityLogService();
    await first.load();
    await first.addChat(
      ownerId: 'demo',
      contactName: 'Asha',
      preview: 'Hello',
    );
    await first.addCall(
      ownerId: 'suraj006',
      contactName: 'Asha',
      roomId: 'room-1',
    );

    final second = ActivityLogService();
    await second.load();

    expect(second.entriesFor('demo'), hasLength(1));
    expect(second.entriesFor('demo').single.preview, 'Hello');
    expect(second.entriesFor('suraj006').single.type, ActivityLogType.call);

    await second.clearOwner('demo');
    expect(second.entriesFor('demo'), isEmpty);
    expect(second.entriesFor('suraj006'), hasLength(1));
  });

  test('mergeCloudCalls deduplicates by callId and updates outcome & duration cleanly', () async {
    final service = ActivityLogService();
    await service.load();

    final initiated = DateTime(2027, 1, 1, 10, 0).toIso8601String();
    await service.mergeCloudCalls(
      ownerId: 'suraj006',
      docs: [
        {
          'callId': 'call-abc123456789',
          'callerUserId': 'suraj006',
          'callerName': 'Suraj',
          'recipientUserId': 'asha01',
          'recipientName': 'Asha',
          'mediaType': 'video',
          'outcome': 'ringing',
          'durationSeconds': 0,
          'clientInitiatedAt': initiated,
        },
      ],
    );
    expect(service.entriesFor('suraj006'), hasLength(1));
    expect(service.entriesFor('suraj006').single.statusKey, 'ringing');

    // Terminal update keeps 1 canonical record with duration formatting.
    await service.mergeCloudCalls(
      ownerId: 'suraj006',
      docs: [
        {
          'callId': 'call-abc123456789',
          'callerUserId': 'suraj006',
          'callerName': 'Suraj',
          'recipientUserId': 'asha01',
          'recipientName': 'Asha',
          'mediaType': 'video',
          'outcome': 'completed',
          'durationSeconds': 65,
          'clientInitiatedAt': initiated,
        },
      ],
    );
    expect(service.entriesFor('suraj006'), hasLength(1));
    final entry = service.entriesFor('suraj006').single;
    expect(entry.statusKey, 'completed');
    expect(entry.durationSec, 65);
    expect(entry.title, contains('01:05'));
    expect(entry.outgoing, isTrue);
    expect(entry.contactName, 'Asha');
    expect(service.entriesFor('demo'), isEmpty);
  });
}
