import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud/cloud_database.dart';

class StoredChatMessage {
  const StoredChatMessage({
    required this.kind,
    required this.body,
    required this.createdAt,
    this.fromMe = true,
    this.cloudId,
  });

  final String kind;
  final String body;
  final DateTime createdAt;
  final bool fromMe;
  final String? cloudId;

  Map<String, Object> toJson() => {
    'kind': kind,
    'body': body,
    'createdAt': createdAt.toIso8601String(),
    'fromMe': fromMe,
    // ignore: use_null_aware_elements
    if (cloudId != null) 'cloudId': cloudId!,
  };

  factory StoredChatMessage.fromJson(Map<String, dynamic> json) {
    return StoredChatMessage(
      kind: json['kind'] as String? ?? 'typed',
      body: json['body'] as String? ?? '',
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      fromMe: json['fromMe'] as bool? ?? true,
      cloudId: json['cloudId'] as String?,
    );
  }
}

/// Saves each contact's chat on this device. Messages stay after leaving the screen.
class ConversationStore extends ChangeNotifier {
  static const _storageKey = 'st_conversation_messages_v1';
  static const _maxPerContact = 200;

  final Map<String, List<StoredChatMessage>> _byContact = {};
  SharedPreferences? _prefs;
  bool isLoaded = false;
  Future<void>? _initialLoad;
  final _cloudWrites = <String, Future<void>>{};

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

  List<StoredChatMessage> messagesFor({
    required String ownerId,
    required String contactName,
  }) {
    return List.unmodifiable(
      _byContact[threadKey(ownerId, contactName)] ?? const [],
    );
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
  }) async {
    if (!isLoaded) await load();
    final owner = ownerId.trim().toLowerCase();
    final key = threadKey(owner, contactName);
    final list = _byContact.putIfAbsent(key, () => []);
    final message = StoredChatMessage(
      kind: kind,
      body: body,
      createdAt: createdAt,
      fromMe: fromMe,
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
      final index = list.indexOf(message);
      if (cloudId == null || index < 0 || _byContact[key] != list) return;
      list[index] = StoredChatMessage(
        kind: kind,
        body: body,
        createdAt: createdAt,
        fromMe: fromMe,
        cloudId: cloudId,
      );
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
  }) async {
    if (!isLoaded) await load();
    final owner = ownerId.trim().toLowerCase();
    final peer = peerUserId.trim().toLowerCase().replaceAll('@', '');
    final key = threadKey(owner, peer);
    final list = _byContact.putIfAbsent(key, () => []);
    final message = StoredChatMessage(
      kind: kind,
      body: body,
      createdAt: createdAt,
      fromMe: true,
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
      );
      final index = list.indexOf(message);
      if (cloudId != null && index >= 0 && _byContact[key] == list) {
        list[index] = StoredChatMessage(
          kind: kind,
          body: body,
          createdAt: createdAt,
          fromMe: true,
          cloudId: cloudId,
        );
      }
    });
    await _persist();
    notifyListeners();
    return cloudId != null;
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

    final existingByCloudId = <String>{
      for (final m in list)
        if (m.cloudId != null && m.cloudId!.isNotEmpty) m.cloudId!,
    };
    var changed = false;

    for (final raw in docs) {
      final cloudId = (raw['cloudId'] as String? ?? '').trim();
      final body = (raw['body'] as String? ?? '').trim();
      if (body.isEmpty) continue;
      if (cloudId.isNotEmpty && existingByCloudId.contains(cloudId)) continue;

      final senderUser =
          (raw['senderUserId'] as String? ?? '').trim().toLowerCase();
      final fromMe = senderUser == owner;
      final kind = (raw['kind'] as String? ?? 'typed').trim();
      final createdAtStr = raw['clientCreatedAt'] as String?;
      DateTime createdAt =
          DateTime.tryParse(createdAtStr ?? '') ?? DateTime.now();

      // Match optimistic local copy if sent right before Firestore snapshot arrived.
      final optimisticIdx = list.indexWhere(
        (m) =>
            m.cloudId == null &&
            m.fromMe == fromMe &&
            m.body == body &&
            m.createdAt.difference(createdAt).inSeconds.abs() < 30,
      );
      if (optimisticIdx >= 0) {
        if (cloudId.isNotEmpty) {
          list[optimisticIdx] = StoredChatMessage(
            kind: kind,
            body: body,
            createdAt: createdAt,
            fromMe: fromMe,
            cloudId: cloudId,
          );
          existingByCloudId.add(cloudId);
          changed = true;
        }
        continue;
      }

      list.add(
        StoredChatMessage(
          kind: kind,
          body: body,
          createdAt: createdAt,
          fromMe: fromMe,
          cloudId: cloudId.isEmpty ? null : cloudId,
        ),
      );
      if (cloudId.isNotEmpty) existingByCloudId.add(cloudId);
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
