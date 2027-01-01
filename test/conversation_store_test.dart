import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/services/communication/conversation_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('messages stay after a new store loads the same device data', () async {
    final first = ConversationStore();
    await first.load();
    final sentAt = DateTime(2026, 10, 20, 21, 5);
    await first.append(
      ownerId: 'demo',
      contactName: 'Demo contact',
      kind: 'typed',
      body: 'Hello from SignTalk',
      createdAt: sentAt,
    );

    final second = ConversationStore();
    await second.load();
    final saved = second.messagesFor(
      ownerId: 'demo',
      contactName: 'Demo contact',
    );

    expect(saved, hasLength(1));
    expect(saved.single.body, 'Hello from SignTalk');
    expect(saved.single.kind, 'typed');
    expect(saved.single.createdAt, sentAt);
  });

  test('clearing one contact leaves another contact', () async {
    final store = ConversationStore();
    await store.load();
    await store.append(
      ownerId: 'demo',
      contactName: 'Demo contact',
      kind: 'spoken',
      body: 'One',
      createdAt: DateTime(2026, 10, 20),
    );
    await store.append(
      ownerId: 'demo',
      contactName: 'Other',
      kind: 'typed',
      body: 'Two',
      createdAt: DateTime(2026, 10, 20),
    );

    await store.clearMessages(ownerId: 'demo', contactName: 'Demo contact');
    final reopened = ConversationStore();
    await reopened.load();
    expect(reopened.messagesFor(ownerId: 'demo', contactName: 'Demo contact'), isEmpty);
    expect(reopened.messagesFor(ownerId: 'demo', contactName: 'Other').single.body, 'Two');

    expect(
      store.messagesFor(ownerId: 'demo', contactName: 'Demo contact'),
      isEmpty,
    );
    expect(
      store.messagesFor(ownerId: 'demo', contactName: 'Other').single.body,
      'Two',
    );
  });

  test('rapid sends survive reload in order with their original message types', () async {
    final store = ConversationStore();
    await Future.wait([
      for (final kind in ['spoken', 'recognizedSign'])
        store.append(
          ownerId: 'demo',
          contactName: 'Team',
          kind: kind,
          body: 'A $kind message',
          createdAt: DateTime(2026, 12, 30),
        ),
    ]);
    final reopened = ConversationStore();
    await reopened.load();
    final messages = reopened.messagesFor(ownerId: 'demo', contactName: 'Team');
    expect(messages.map((message) => message.kind), ['spoken', 'recognizedSign']);
    expect(messages.map((message) => message.body), ['A spoken message', 'A recognizedSign message']);
  });

  test('fromMe flag survives reload for incoming vs outgoing messages', () async {
    final store = ConversationStore();
    await store.append(
      ownerId: 'suraj006',
      contactName: 'priya',
      kind: 'typed',
      body: 'Incoming hi',
      createdAt: DateTime(2026, 12, 31, 9, 0),
      fromMe: false,
    );
    await store.append(
      ownerId: 'suraj006',
      contactName: 'priya',
      kind: 'typed',
      body: 'Outgoing hello',
      createdAt: DateTime(2026, 12, 31, 9, 1),
      fromMe: true,
    );
    final reopened = ConversationStore();
    await reopened.load();
    final msgs = reopened.messagesFor(ownerId: 'suraj006', contactName: 'priya');
    expect(msgs.length, 2);
    expect(msgs[0].fromMe, isFalse);
    expect(msgs[1].fromMe, isTrue);
  });

  test('two accounts keep separate chats with the same contact', () async {
    final store = ConversationStore();
    await store.load();
    await store.append(
      ownerId: 'demo',
      contactName: 'Demo contact',
      kind: 'typed',
      body: 'From guest',
      createdAt: DateTime(2026, 10, 20),
    );
    await store.append(
      ownerId: 'suraj006',
      contactName: 'Demo contact',
      kind: 'typed',
      body: 'From Suraj',
      createdAt: DateTime(2026, 10, 20),
    );

    expect(
      store.messagesFor(ownerId: 'demo', contactName: 'Demo contact').single.body,
      'From guest',
    );
    expect(
      store
          .messagesFor(ownerId: 'suraj006', contactName: 'Demo contact')
          .single
          .body,
      'From Suraj',
    );
  });

  test('supports sender-only edit, delete for me vs everyone, reply resolution, reactions, stars & unread count', () async {
    final store = ConversationStore();
    await store.load();

    final base = DateTime(2027, 1, 1, 12, 0);
    await store.append(
      ownerId: 'suraj006',
      contactName: 'asha01',
      kind: 'typed',
      body: 'Original text',
      createdAt: base,
      fromMe: true,
    );
    await store.append(
      ownerId: 'suraj006',
      contactName: 'asha01',
      kind: 'typed',
      body: 'Incoming hello',
      createdAt: base.add(const Duration(seconds: 10)),
      fromMe: false,
    );

    final msgs = store.messagesFor(ownerId: 'suraj006', contactName: 'asha01');
    expect(msgs, hasLength(2));
    expect(store.unreadCountFor(ownerId: 'suraj006', contactName: 'asha01'), 1);

    await store.markConversationRead(ownerId: 'suraj006', contactName: 'asha01');
    expect(store.unreadCountFor(ownerId: 'suraj006', contactName: 'asha01'), 0);

    // Edit own message succeeds, editing peer message is rejected.
    expect(
      await store.editMessage(
        ownerId: 'suraj006',
        contactName: 'asha01',
        messageId: msgs[0].id,
        newBody: 'Edited text',
      ),
      isTrue,
    );
    expect(
      await store.editMessage(
        ownerId: 'suraj006',
        contactName: 'asha01',
        messageId: msgs[1].id,
        newBody: 'Tampered',
      ),
      isFalse,
    );

    final afterEdit = store.messagesFor(ownerId: 'suraj006', contactName: 'asha01');
    expect(afterEdit[0].body, 'Edited text');
    expect(afterEdit[0].editedAt, isNotNull);
    expect(afterEdit[1].body, 'Incoming hello');

    // Reactions & Star toggle
    await store.toggleReaction(
      ownerId: 'suraj006',
      contactName: 'asha01',
      actorKey: 'suraj006',
      messageId: msgs[1].id,
      emoji: '👍',
    );
    await store.toggleStar(
      ownerId: 'suraj006',
      contactName: 'asha01',
      messageId: msgs[1].id,
    );
    final reacted = store.messagesFor(ownerId: 'suraj006', contactName: 'asha01')[1];
    expect(reacted.reactions['suraj006'], '👍');
    expect(reacted.starred, isTrue);

    // Reply snippet dynamically masks deleted targets & serializes Cloud keys cleanly
    final replyRef = MessageReplyRef(
      messageId: msgs[0].id,
      senderLabel: 'You',
      snippet: 'Edited text',
    );
    expect(
      replyRef.toCloudJson(),
      containsPair('senderName', 'You'),
    );
    expect(
      ConversationStore.resolveReplySnippet(afterEdit, replyRef),
      'Edited text',
    );

    // Delete for everyone is sender-only and redacts reply snippet
    expect(
      await store.deleteForEveryone(
        ownerId: 'suraj006',
        contactName: 'asha01',
        messageId: msgs[1].id,
      ),
      isFalse,
    );
    expect(
      await store.deleteForEveryone(
        ownerId: 'suraj006',
        contactName: 'asha01',
        messageId: msgs[0].id,
      ),
      isTrue,
    );
    final afterDelEveryone = store.messagesFor(ownerId: 'suraj006', contactName: 'asha01');
    expect(afterDelEveryone[0].deletedForEveryone, isTrue);
    expect(afterDelEveryone[0].body, 'This message was deleted');
    expect(
      ConversationStore.resolveReplySnippet(afterDelEveryone, replyRef),
      'Original message was deleted',
    );

    // Delete for me hides message locally for that owner
    await store.deleteForMe(
      ownerId: 'suraj006',
      contactName: 'asha01',
      messageId: msgs[1].id,
    );
    expect(
      store.messagesFor(ownerId: 'suraj006', contactName: 'asha01'),
      hasLength(1),
    );
  });
}
