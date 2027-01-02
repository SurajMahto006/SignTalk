import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud/cloud_database.dart';

class MessageReplyRef {
  const MessageReplyRef({
    required this.messageId,
    required this.senderLabel,
    required this.snippet,
    this.kind = 'typed',
  });

  final String messageId;
  final String senderLabel;
  final String snippet;
  final String kind;

  Map<String, Object> toJson() => {
    'messageId': messageId,
    'senderLabel': senderLabel,
    'snippet': snippet,
    'kind': kind,
  };

  /// Serialized shape accepted by Firestore `isValidReplyToMap`.
  Map<String, Object> toCloudJson() => {
    'messageId': messageId.length > 128 ? messageId.substring(0, 128) : messageId,
    'senderName': senderLabel.length > 100 ? senderLabel.substring(0, 100) : senderLabel,
    'preview': snippet.length > 500 ? snippet.substring(0, 500) : snippet,
    'kind': kind,
  };

  factory MessageReplyRef.fromJson(Map<String, dynamic> json) {
    return MessageReplyRef(
      messageId: json['messageId']?.toString() ?? '',
      senderLabel:
          (json['senderLabel'] ?? json['senderName'] ?? '').toString(),
      snippet:
          (json['snippet'] ?? json['preview'] ?? json['body'] ?? '').toString(),
      kind: json['kind']?.toString() ?? 'typed',
    );
  }
}

class StoredChatMessage {
  const StoredChatMessage({
    required this.id,
    required this.kind,
    required this.body,
    required this.createdAt,
    this.fromMe = true,
    this.cloudId,
    this.editedAt,
    this.deletedForEveryone = false,
    this.deletedForMe = false,
    this.forwarded = false,
    this.replyTo,
    this.reactions = const {},
    this.starred = false,
    this.callMeta,
    this.sendFailed = false,
  });

  final String id;
  final String kind;
  final String body;
  final DateTime createdAt;
  final bool fromMe;
  final String? cloudId;
  final DateTime? editedAt;
  final bool deletedForEveryone;
  final bool deletedForMe;
  final bool forwarded;
  final MessageReplyRef? replyTo;
  final Map<String, String> reactions;
  final bool starred;
  final Map<String, dynamic>? callMeta;
  final bool sendFailed;

  StoredChatMessage copyWith({
    String? id,
    String? kind,
    String? body,
    DateTime? createdAt,
    bool? fromMe,
    String? cloudId,
    DateTime? editedAt,
    bool? deletedForEveryone,
    bool? deletedForMe,
    bool? forwarded,
    MessageReplyRef? replyTo,
    Map<String, String>? reactions,
    bool? starred,
    Map<String, dynamic>? callMeta,
    bool? sendFailed,
  }) {
    return StoredChatMessage(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      body: body ?? this.body,
      createdAt: createdAt ?? this.createdAt,
      fromMe: fromMe ?? this.fromMe,
      cloudId: cloudId ?? this.cloudId,
      editedAt: editedAt ?? this.editedAt,
      deletedForEveryone: deletedForEveryone ?? this.deletedForEveryone,
      deletedForMe: deletedForMe ?? this.deletedForMe,
      forwarded: forwarded ?? this.forwarded,
      replyTo: replyTo ?? this.replyTo,
      reactions: reactions ?? this.reactions,
      starred: starred ?? this.starred,
      callMeta: callMeta ?? this.callMeta,
      sendFailed: sendFailed ?? this.sendFailed,
    );
  }

  Map<String, Object> toJson() => {
    'id': id,
    'kind': kind,
    'body': body,
    'createdAt': createdAt.toIso8601String(),
    'fromMe': fromMe,
    'cloudId': ?cloudId,
    if (editedAt != null) 'editedAt': editedAt!.toIso8601String(),
    if (deletedForEveryone) 'deletedForEveryone': true,
    if (deletedForMe) 'deletedForMe': true,
    if (forwarded) 'forwarded': true,
    if (replyTo != null) 'replyTo': replyTo!.toJson(),
    if (reactions.isNotEmpty) 'reactions': reactions,
    if (starred) 'starred': true,
    'callMeta': ?callMeta,
    if (sendFailed) 'sendFailed': true,
  };

  factory StoredChatMessage.fromJson(Map<String, dynamic> json) {
    final created =
        DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now();
    final rawReactions = json['reactions'];
    final reactions = <String, String>{};
    if (rawReactions is Map) {
      for (final e in rawReactions.entries) {
        final v = e.value?.toString() ?? '';
        if (v.isNotEmpty) reactions[e.key.toString()] = v;
      }
    }
    return StoredChatMessage(
      id: (json['id'] as String?)?.isNotEmpty == true
          ? json['id'] as String
          : (json['cloudId'] as String?) ??
                'm-${created.microsecondsSinceEpoch}',
      kind: json['kind'] as String? ?? 'typed',
      body: json['body'] as String? ?? '',
      createdAt: created,
      fromMe: json['fromMe'] as bool? ?? true,
      cloudId: json['cloudId'] as String?,
      editedAt: json['editedAt'] != null
          ? DateTime.tryParse(json['editedAt'].toString())
          : null,
      deletedForEveryone: json['deletedForEveryone'] == true,
      deletedForMe: json['deletedForMe'] == true,
      forwarded: json['forwarded'] == true,
      replyTo: json['replyTo'] is Map
          ? MessageReplyRef.fromJson(
              Map<String, dynamic>.from(json['replyTo'] as Map),
            )
          : null,
      reactions: reactions,
      starred: json['starred'] == true,
      callMeta: json['callMeta'] is Map
          ? Map<String, dynamic>.from(json['callMeta'] as Map)
          : null,
      sendFailed: json['sendFailed'] == true,
    );
  }
}

/// Saves each contact's chat on this device and synchronizes with Firestore.
class ConversationStore extends ChangeNotifier {
  static const _storageKey = 'st_conversation_messages_v1';
  static const _readKey = 'st_conversation_last_viewed_v1';
  static const _maxPerContact = 250;
  static final _rand = Random.secure();

  final Map<String, List<StoredChatMessage>> _byContact = {};
  final Map<String, DateTime> _lastViewedByThread = {};
  SharedPreferences? _prefs;
  bool isLoaded = false;
  Future<void>? _initialLoad;
  final _cloudWrites = <String, Future<void>>{};

  static String generateMessageId() {
    final r = _rand.nextInt(1 << 24).toRadixString(16).padLeft(6, '0');
    return 'msg-${DateTime.now().millisecondsSinceEpoch}-$r';
  }

  Future<void> _syncThread(String key, Future<void> Function() write) {
    final previous = _cloudWrites[key] ?? Future<void>.value();
    final next = previous.then((_) => write(), onError: (Object _) => write());
    _cloudWrites[key] = next;
    return next.whenComplete(() {
      if (identical(_cloudWrites[key], next)) _cloudWrites.remove(key);
    });
  }

  static String threadKey(String ownerId, String contactName) {
    return '${ownerId.trim().toLowerCase()}::$contactName';
  }

  List<String> contactNamesFor(String ownerId) {
    final prefix = '${ownerId.trim().toLowerCase()}::';
    return [
      for (final key in _byContact.keys)
        if (key.startsWith(prefix)) key.substring(prefix.length),
    ];
  }

  List<StoredChatMessage> messagesFor({
    required String ownerId,
    required String contactName,
  }) {
    final raw = _byContact[threadKey(ownerId, contactName)] ?? const [];
    return List.unmodifiable(raw.where((m) => !m.deletedForMe));
  }

  int unreadCountFor({
    required String ownerId,
    required String contactName,
  }) {
    final key = threadKey(ownerId, contactName);
    final seenAt = _lastViewedByThread[key];
    final items = _byContact[key] ?? const [];
    var count = 0;
    for (final m in items) {
      if (m.fromMe || m.deletedForMe) continue;
      if (seenAt == null || m.createdAt.isAfter(seenAt)) count++;
    }
    return count;
  }

  Future<void> markConversationRead({
    required String ownerId,
    required String contactName,
  }) async {
    final key = threadKey(ownerId, contactName);
    final now = DateTime.now();
    _lastViewedByThread[key] = now;
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final encoded = {
        for (final entry in _lastViewedByThread.entries)
          entry.key: entry.value.toIso8601String(),
      };
      await _prefs!.setString(_readKey, jsonEncode(encoded));
    } catch (_) {}
    notifyListeners();
  }

  /// Resolves reply preview snippet safely so deleted target messages never leak.
  static String resolveReplySnippet(
    List<StoredChatMessage> thread,
    MessageReplyRef reply,
  ) {
    for (final m in thread) {
      if (m.id == reply.messageId || m.cloudId == reply.messageId) {
        if (m.deletedForEveryone || m.deletedForMe) {
          return 'Original message was deleted';
        }
        return m.body;
      }
    }
    return reply.snippet;
  }

  Future<void> load() => _initialLoad ??= _load();

  Future<void> _load() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final raw = _prefs!.getString(_storageKey);
      _byContact.clear();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final items = entry.value;
            if (items is! List) continue;
            final rawKey = entry.key.toString();
            final key = rawKey.contains('::') ? rawKey : 'demo::$rawKey';
            _byContact[key] = [
              for (final item in items)
                if (item is Map)
                  StoredChatMessage.fromJson(Map<String, dynamic>.from(item)),
            ];
          }
        }
      }
      final rawRead = _prefs!.getString(_readKey);
      _lastViewedByThread.clear();
      if (rawRead != null && rawRead.isNotEmpty) {
        final decodedRead = jsonDecode(rawRead);
        if (decodedRead is Map) {
          for (final entry in decodedRead.entries) {
            final dt = DateTime.tryParse(entry.value?.toString() ?? '');
            if (dt != null) _lastViewedByThread[entry.key.toString()] = dt;
          }
        }
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[ConversationStore] Error loading messages: $error');
      }
    }
    isLoaded = true;
    notifyListeners();
  }

  Future<void> append({
    required String ownerId,
    required String contactName,
    required String kind,
    required String body,
    required DateTime createdAt,
    bool fromMe = true,
    MessageReplyRef? replyTo,
    bool forwarded = false,
  }) async {
    if (!isLoaded) await load();
    final owner = ownerId.trim().toLowerCase();
    final key = threadKey(owner, contactName);
    final list = _byContact.putIfAbsent(key, () => []);
    final id = generateMessageId();
    final message = StoredChatMessage(
      id: id,
      kind: kind,
      body: body,
      createdAt: createdAt,
      fromMe: fromMe,
      replyTo: replyTo,
      forwarded: forwarded,
    );
    list.add(message);
    if (list.length > _maxPerContact) {
      list.removeRange(0, list.length - _maxPerContact);
    }
    notifyListeners();
    final sync = _syncThread(key, () async {
      final cloudId = await CloudDatabase.instance.saveMessage(
        userId: owner,
        contactName: contactName,
        kind: kind,
        body: body,
        createdAt: createdAt,
        fromMe: fromMe,
      );
      final index = list.indexWhere((m) => m.id == id);
      if (cloudId == null || index < 0 || _byContact[key] != list) return;
      list[index] = list[index].copyWith(cloudId: cloudId);
      await _persist();
    });
    await _persist();
    await sync;
  }

  /// Sends and persists a real two-way message in shared Firestore `/conversations/{pairId}`.
  Future<bool> sendSharedMessage({
    required String ownerId,
    required String peerUserId,
    required String peerAuthUid,
    required String kind,
    required String body,
    required DateTime createdAt,
    MessageReplyRef? replyTo,
    bool forwarded = false,
  }) async {
    if (!isLoaded) await load();
    final owner = ownerId.trim().toLowerCase();
    final peer = peerUserId.trim().toLowerCase().replaceAll('@', '');
    final key = threadKey(owner, peer);
    final list = _byContact.putIfAbsent(key, () => []);
    final clientId = generateMessageId();
    final message = StoredChatMessage(
      id: clientId,
      kind: kind,
      body: body,
      createdAt: createdAt,
      fromMe: true,
      replyTo: replyTo,
      forwarded: forwarded,
    );
    list.add(message);
    if (list.length > _maxPerContact) {
      list.removeRange(0, list.length - _maxPerContact);
    }
    notifyListeners();

    String? cloudId;
    await _syncThread(key, () async {
      cloudId = await CloudDatabase.instance.sendSharedMessage(
        senderUserId: owner,
        recipientUserId: peer,
        recipientAuthUid: peerAuthUid,
        kind: kind,
        body: body,
        createdAt: createdAt,
        clientMessageId: clientId,
        replyTo: replyTo?.toCloudJson(),
        forwarded: forwarded,
      );
      final index = list.indexWhere((m) => m.id == clientId);
      if (index >= 0 && _byContact[key] == list) {
        list[index] = list[index].copyWith(
          cloudId: cloudId,
          sendFailed: cloudId == null,
        );
      }
    });
    await _persist();
    notifyListeners();
    return cloudId != null;
  }

  Future<bool> editMessage({
    required String ownerId,
    required String contactName,
    required String messageId,
    required String newBody,
  }) async {
    final trimmed = newBody.trim();
    if (trimmed.isEmpty) return false;
    final key = threadKey(ownerId, contactName);
    final list = _byContact[key];
    if (list == null) return false;
    final idx = list.indexWhere((m) => m.id == messageId || m.cloudId == messageId);
    if (idx < 0) return false;
    final target = list[idx];
    if (!target.fromMe || target.deletedForEveryone || target.kind == 'call') {
      return false;
    }
    list[idx] = target.copyWith(body: trimmed, editedAt: DateTime.now());
    await _persist();
    notifyListeners();

    final cid = target.cloudId ?? target.id;
    if (CloudDatabase.instance.ready && cid.isNotEmpty) {
      await CloudDatabase.instance.editSharedMessage(
        userA: ownerId,
        userB: contactName,
        messageId: cid,
        newBody: trimmed,
      );
    }
    return true;
  }

  Future<void> deleteForMe({
    required String ownerId,
    required String contactName,
    required String messageId,
  }) async {
    final key = threadKey(ownerId, contactName);
    final list = _byContact[key];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == messageId || m.cloudId == messageId);
    if (idx < 0) return;
    final target = list[idx];
    list[idx] = target.copyWith(deletedForMe: true);
    await _persist();
    notifyListeners();

    final cid = target.cloudId ?? target.id;
    if (CloudDatabase.instance.ready && cid.isNotEmpty) {
      unawaited(
        CloudDatabase.instance.deleteSharedMessageForMe(
          userA: ownerId,
          userB: contactName,
          messageId: cid,
        ),
      );
    }
  }

  Future<bool> deleteForEveryone({
    required String ownerId,
    required String contactName,
    required String messageId,
  }) async {
    final key = threadKey(ownerId, contactName);
    final list = _byContact[key];
    if (list == null) return false;
    final idx = list.indexWhere((m) => m.id == messageId || m.cloudId == messageId);
    if (idx < 0) return false;
    final target = list[idx];
    if (!target.fromMe || target.kind == 'call') return false;
    list[idx] = target.copyWith(
      deletedForEveryone: true,
      body: 'This message was deleted',
    );
    await _persist();
    notifyListeners();

    final cid = target.cloudId ?? target.id;
    if (CloudDatabase.instance.ready && cid.isNotEmpty) {
      await CloudDatabase.instance.deleteSharedMessageForEveryone(
        userA: ownerId,
        userB: contactName,
        messageId: cid,
      );
    }
    return true;
  }

  Future<void> toggleReaction({
    required String ownerId,
    required String contactName,
    required String actorKey,
    required String messageId,
    required String emoji,
  }) async {
    final key = threadKey(ownerId, contactName);
    final list = _byContact[key];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == messageId || m.cloudId == messageId);
    if (idx < 0) return;
    final target = list[idx];
    if (target.deletedForEveryone) return;

    final nextReactions = Map<String, String>.from(target.reactions);
    final current = nextReactions[actorKey];
    final nextValue = current == emoji ? null : emoji;
    if (nextValue == null) {
      nextReactions.remove(actorKey);
    } else {
      nextReactions[actorKey] = nextValue;
    }
    list[idx] = target.copyWith(reactions: nextReactions);
    await _persist();
    notifyListeners();

    final cid = target.cloudId ?? target.id;
    if (CloudDatabase.instance.ready && cid.isNotEmpty) {
      unawaited(
        CloudDatabase.instance.toggleSharedMessageReaction(
          userA: ownerId,
          userB: contactName,
          messageId: cid,
          emoji: nextValue,
        ),
      );
    }
  }

  Future<void> toggleStar({
    required String ownerId,
    required String contactName,
    required String messageId,
  }) async {
    final key = threadKey(ownerId, contactName);
    final list = _byContact[key];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == messageId || m.cloudId == messageId);
    if (idx < 0) return;
    final target = list[idx];
    final next = !target.starred;
    list[idx] = target.copyWith(starred: next);
    await _persist();
    notifyListeners();

    final cid = target.cloudId ?? target.id;
    if (CloudDatabase.instance.ready && cid.isNotEmpty) {
      unawaited(
        CloudDatabase.instance.toggleSharedMessageStar(
          userA: ownerId,
          userB: contactName,
          messageId: cid,
          starred: next,
        ),
      );
    }
  }

  /// Merges live Firestore messages from `/conversations/{pairId}/messages` without duplicates.
  Future<void> applySharedSnapshot({
    required String ownerId,
    required String peerUserId,
    required List<Map<String, dynamic>> docs,
  }) async {
    if (!isLoaded) await load();
    final owner = ownerId.trim().toLowerCase();
    final peer = peerUserId.trim().toLowerCase().replaceAll('@', '');
    final key = threadKey(owner, peer);
    final list = _byContact.putIfAbsent(key, () => []);
    final myUid = CloudDatabase.instance.currentAuthUid ?? '';

    final byId = <String, int>{};
    for (var i = 0; i < list.length; i++) {
      byId[list[i].id] = i;
      if (list[i].cloudId != null && list[i].cloudId!.isNotEmpty) {
        byId[list[i].cloudId!] = i;
      }
    }
    var changed = false;

    for (final raw in docs) {
      final cloudId = (raw['cloudId'] as String? ?? '').trim();
      final body = (raw['body'] as String? ?? '').trim();
      if (body.isEmpty && raw['deletedForEveryone'] != true) continue;

      final senderUser =
          (raw['senderUserId'] as String? ?? '').trim().toLowerCase();
      final fromMe = senderUser == owner;
      final kind = (raw['kind'] as String? ?? 'typed').trim();
      final createdAtStr = raw['clientCreatedAt'] as String?;
      final createdAt =
          DateTime.tryParse(createdAtStr ?? '') ?? DateTime.now();
      final deletedForEveryone = raw['deletedForEveryone'] == true;
      final forwarded = raw['forwarded'] == true;
      final editedAt = _parseDateTime(raw['clientEditedAt'] ?? raw['editedAt']);
      final deletedForMap = raw['deletedFor'];
      final deletedForMe =
          myUid.isNotEmpty &&
          deletedForMap is Map &&
          deletedForMap[myUid] == true;
      final starredMap = raw['starredBy'];
      final starred =
          myUid.isNotEmpty &&
          starredMap is Map &&
          starredMap[myUid] == true;
      final reactionsMap = <String, String>{};
      if (raw['reactions'] is Map) {
        for (final entry in (raw['reactions'] as Map).entries) {
          final v = entry.value?.toString() ?? '';
          if (v.isNotEmpty) reactionsMap[entry.key.toString()] = v;
        }
      }
      final replyTo = raw['replyTo'] is Map
          ? MessageReplyRef.fromJson(
              Map<String, dynamic>.from(raw['replyTo'] as Map),
            )
          : null;
      final callMeta = raw['callMeta'] is Map
          ? Map<String, dynamic>.from(raw['callMeta'] as Map)
          : null;

      final existingIdx = cloudId.isNotEmpty ? byId[cloudId] : null;
      if (existingIdx != null) {
        final prev = list[existingIdx];
        final updated = prev.copyWith(
          body: deletedForEveryone ? 'This message was deleted' : body,
          editedAt: editedAt,
          deletedForEveryone: deletedForEveryone,
          deletedForMe: prev.deletedForMe || deletedForMe,
          reactions: reactionsMap,
          starred: starred,
          callMeta: callMeta,
        );
        if (prev.body != updated.body ||
            prev.deletedForEveryone != updated.deletedForEveryone ||
            prev.deletedForMe != updated.deletedForMe ||
            prev.editedAt != updated.editedAt ||
            prev.starred != updated.starred ||
            !mapEquals(prev.reactions, updated.reactions)) {
          list[existingIdx] = updated;
          changed = true;
        }
        continue;
      }

      // Match optimistic local copy if sent right before Firestore snapshot arrived.
      final optimisticIdx = list.indexWhere(
        (m) =>
            m.cloudId == null &&
            m.fromMe == fromMe &&
            m.body == body &&
            m.createdAt.difference(createdAt).inSeconds.abs() < 30,
      );
      if (optimisticIdx >= 0) {
        list[optimisticIdx] = list[optimisticIdx].copyWith(
          cloudId: cloudId.isEmpty ? null : cloudId,
          deletedForEveryone: deletedForEveryone,
          deletedForMe: list[optimisticIdx].deletedForMe || deletedForMe,
          reactions: reactionsMap,
          starred: starred,
        );
        if (cloudId.isNotEmpty) byId[cloudId] = optimisticIdx;
        changed = true;
        continue;
      }

      final inserted = StoredChatMessage(
        id: cloudId.isNotEmpty ? cloudId : generateMessageId(),
        kind: kind,
        body: deletedForEveryone ? 'This message was deleted' : body,
        createdAt: createdAt,
        fromMe: fromMe,
        cloudId: cloudId.isEmpty ? null : cloudId,
        editedAt: editedAt,
        deletedForEveryone: deletedForEveryone,
        deletedForMe: deletedForMe,
        forwarded: forwarded,
        replyTo: replyTo,
        reactions: reactionsMap,
        starred: starred,
        callMeta: callMeta,
      );
      list.add(inserted);
      if (cloudId.isNotEmpty) byId[cloudId] = list.length - 1;
      changed = true;
    }

    if (!changed) return;
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (list.length > _maxPerContact) {
      list.removeRange(0, list.length - _maxPerContact);
    }
    await _persist();
    notifyListeners();
  }

  Future<void> clearMessages({
    required String ownerId,
    required String contactName,
  }) async {
    if (!isLoaded) await load();
    final owner = ownerId.trim().toLowerCase();
    final key = threadKey(owner, contactName);
    _byContact.remove(key);
    notifyListeners();
    final sync = _syncThread(key, () async {
      await CloudDatabase.instance.clearMessages(
        userId: owner,
        contactName: contactName,
      );
      await CloudDatabase.instance.clearSharedConversation(
        userA: owner,
        userB: contactName,
      );
    });
    await _persist();
    await sync;
  }

  Future<void> renameContact({
    required String ownerId,
    required String fromName,
    required String toName,
  }) async {
    final fromKey = threadKey(ownerId, fromName);
    final toKey = threadKey(ownerId, toName);
    if (fromKey == toKey) return;
    unawaited(
      CloudDatabase.instance.renameContact(
        userId: ownerId,
        fromName: fromName,
        toName: toName,
      ),
    );
    final moving = _byContact.remove(fromKey);
    if (moving == null) return;
    final existing = _byContact[toKey];
    if (existing == null) {
      _byContact[toKey] = moving;
    } else {
      existing.addAll(moving);
    }
    await _persist();
    notifyListeners();
  }

  Future<void> removeMessage({
    required String ownerId,
    required String contactName,
    required int index,
  }) async {
    final list = _byContact[threadKey(ownerId, contactName)];
    if (list == null || index < 0 || index >= list.length) return;
    final cloudId = list[index].cloudId;
    list.removeAt(index);
    if (cloudId != null) {
      unawaited(
        CloudDatabase.instance.deleteMessage(
          userId: ownerId,
          contactName: contactName,
          cloudId: cloudId,
        ),
      );
    }
    await _persist();
    notifyListeners();
  }

  Future<void> clearContact({
    required String ownerId,
    required String contactName,
  }) async {
    _byContact.remove(threadKey(ownerId, contactName));
    unawaited(
      CloudDatabase.instance.deleteContact(
        userId: ownerId,
        name: contactName,
      ),
    );
    await _persist();
    notifyListeners();
  }

  Future<void> syncFromCloud({
    required String ownerId,
    required List<String> contacts,
  }) async {
    final owner = ownerId.trim().toLowerCase();
    if (owner.isEmpty || owner == 'demo' || owner == 'demo_user') return;
    var changed = false;
    for (final contactName in contacts) {
      final remote = await CloudDatabase.instance.loadMessages(
        userId: owner,
        contactName: contactName,
      );
      if (remote.isEmpty) continue;
      final list = _byContact.putIfAbsent(
        threadKey(owner, contactName),
        () => [],
      );
      final existingCloudIds = {
        for (final m in list)
          if (m.cloudId != null && m.cloudId!.isNotEmpty) m.cloudId!,
      };
      for (final raw in remote) {
        final cid = raw['cloudId']?.toString();
        if (cid != null && existingCloudIds.contains(cid)) continue;
        final item = StoredChatMessage.fromJson(raw);
        final duplicate = list.any(
          (m) => m.body == item.body && m.createdAt.isAtSameMomentAs(item.createdAt),
        );
        if (!duplicate) {
          list.add(item);
          changed = true;
        }
      }
      if (list.length > _maxPerContact) {
        list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        list.removeRange(0, list.length - _maxPerContact);
      }
    }
    if (changed) {
      await _persist();
      notifyListeners();
    }
  }

  Future<void> clearOwnerLocal(String ownerId) async {
    final prefix = '${ownerId.trim().toLowerCase()}::';
    final keys = _byContact.keys.where((k) => k.startsWith(prefix)).toList();
    if (keys.isEmpty) return;
    for (final k in keys) {
      _byContact.remove(k);
    }
    await _persist();
    notifyListeners();
  }

  static DateTime? _parseDateTime(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    try {
      final dt = (value as dynamic).toDate();
      if (dt is DateTime) return dt;
    } catch (_) {}
    return null;
  }

  Future<void> _persist() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final encoded = {
        for (final entry in _byContact.entries)
          entry.key: entry.value.map((message) => message.toJson()).toList(),
      };
      await _prefs!.setString(_storageKey, jsonEncode(encoded));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[ConversationStore] Error saving messages: $error');
      }
    }
  }
}
