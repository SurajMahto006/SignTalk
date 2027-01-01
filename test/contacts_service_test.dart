import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/services/contacts/contact_item.dart';
import 'package:signtalk/services/contacts/contacts_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ContactsService & Real Presence Tests', () {
    late ContactsService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      service = ContactsService();
      await service.load();
    });

    test('Initial state has zero fake hardcoded contacts or requests', () {
      expect(service.savedContacts, isEmpty);
      expect(service.incomingRequests, isEmpty);
      expect(service.outgoingRequests, isEmpty);
    });

    test('Sending request tracks outgoing pending, blocks duplicates, and cannot self-accept', () async {
      final targetUser = ContactItem(
        id: 'user_bob',
        username: 'bob_isl',
        name: 'Bob Singh',
        role: 'Signer',
        addedAt: DateTime.now(),
      );

      final firstErr = await service.sendRequest(targetUser);
      expect(firstErr, isNull);
      expect(service.isRequestPending('bob_isl'), isTrue);
      expect(service.outgoingRequests.length, 1);

      final dupErr = await service.sendRequest(targetUser);
      expect(dupErr, isNotNull);
      expect(service.outgoingRequests.length, 1);

      // Sender cannot accept an outgoing request.
      final outReq = service.outgoingRequests.first;
      final acceptErr = await service.acceptRequest(outReq.id);
      expect(acceptErr, contains('Only the recipient'));
      expect(service.isContact('bob_isl'), isFalse);

      await service.cancelOutgoingRequest(outReq.id);
      expect(service.outgoingRequests, isEmpty);
    });

    test('Live WebSocket presence overrides and last-seen formatting work accurately', () {
      final now = DateTime(2026, 5, 1, 14, 0, 0);
      final freshContact = ContactItem(
        id: 'u1',
        username: 'alice_isl',
        name: 'Alice',
        role: 'Signer',
        isOnline: true,
        heartbeatAt: now.subtract(const Duration(seconds: 15)),
        lastSeen: now.subtract(const Duration(seconds: 15)),
        addedAt: now,
      );
      expect(freshContact.isPresenceOnline(now: now), isTrue);
      expect(freshContact.presenceLabel(now: now), 'Active now');

      // Stale >65s heartbeat expires online status automatically.
      final staleContact = freshContact.copyWith(
        heartbeatAt: now.subtract(const Duration(minutes: 5)),
        lastSeen: now.subtract(const Duration(minutes: 5)),
      );
      expect(staleContact.isPresenceOnline(now: now), isFalse);
      expect(staleContact.presenceLabel(now: now), 'Last seen 5 minutes ago');

      final offlineHours = freshContact.copyWith(
        isOnline: false,
        heartbeatAt: now.subtract(const Duration(hours: 2)),
        lastSeen: now.subtract(const Duration(hours: 2)),
      );
      expect(offlineHours.isPresenceOnline(now: now), isFalse);
      expect(offlineHours.presenceLabel(now: now), 'Last seen 2 hours ago');

      final offlineJustNow = freshContact.copyWith(
        isOnline: false,
        heartbeatAt: now.subtract(const Duration(seconds: 20)),
        lastSeen: now.subtract(const Duration(seconds: 20)),
      );
      expect(offlineJustNow.presenceLabel(now: now), 'Last seen just now');
    });
  });
}
