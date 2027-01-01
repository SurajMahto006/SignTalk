import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ActivityLogType { chat, call }

class ActivityLogEntry {
  const ActivityLogEntry({
    required this.type,
    required this.contactName,
    required this.title,
    required this.preview,
    required this.createdAt,
    this.ownerId = 'demo',
    this.callId,
    this.outgoing = true,
    this.audioOnly = false,
    this.durationSec = 0,
    this.statusKey = '',
  });

  final ActivityLogType type;
  final String ownerId;
  final String contactName;
  final String title;
  final String preview;
  final DateTime createdAt;
  final String? callId;
  final bool outgoing;
  final bool audioOnly;
  final int durationSec;
  final String statusKey;

  Map<String, Object> toJson() => {
    'type': type.name,
    'ownerId': ownerId,
    'contactName': contactName,
    'title': title,
    'preview': preview,
    'createdAt': createdAt.toIso8601String(),
    'callId': ?callId,
    'outgoing': outgoing,
    'audioOnly': audioOnly,
    'durationSec': durationSec,
    if (statusKey.isNotEmpty) 'statusKey': statusKey,
  };

  factory ActivityLogEntry.fromJson(Map<String, dynamic> json) {
    return ActivityLogEntry(
      type: ActivityLogType.values.firstWhere(
        (value) => value.name == json['type'],
        orElse: () => ActivityLogType.chat,
      ),
      ownerId: (json['ownerId'] as String?)?.toLowerCase() ?? 'demo',
      contactName: json['contactName'] as String? ?? 'Unknown contact',
      title: json['title'] as String? ?? 'Conversation',
      preview: json['preview'] as String? ?? '',
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      callId: json['callId'] as String?,
      outgoing: json['outgoing'] as bool? ?? true,
      audioOnly: json['audioOnly'] as bool? ?? false,
      durationSec: (json['durationSec'] as num?)?.toInt() ?? 0,
      statusKey: json['statusKey'] as String? ?? '',
    );
  }
}

class ActivityLogService extends ChangeNotifier {
  static const _storageKey = 'st_activity_logs';

  final List<ActivityLogEntry> _entries = [];
  SharedPreferences? _prefs;

  List<ActivityLogEntry> get entries => List.unmodifiable(_entries);

  List<ActivityLogEntry> entriesFor(String ownerId) {
    final owner = ownerId.trim().toLowerCase();
    return List.unmodifiable(
      _entries.where((entry) => entry.ownerId == owner),
    );
  }

  Future<void> load() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      final raw = _prefs!.getStringList(_storageKey) ?? [];
      _entries
        ..clear()
        ..addAll(
          raw.map(
            (item) => ActivityLogEntry.fromJson(
              jsonDecode(item) as Map<String, dynamic>,
            ),
          ),
        );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[ActivityLogService] Error loading logs: $error');
      }
    }
    notifyListeners();
  }

  Future<void> addChat({
    required String ownerId,
    required String contactName,
    required String preview,
  }) {
    return _add(
      ActivityLogEntry(
        type: ActivityLogType.chat,
        ownerId: ownerId.trim().toLowerCase(),
        contactName: contactName,
        title: 'Chat conversation',
        preview: preview,
        createdAt: DateTime.now(),
      ),
    );
  }

  Future<void> addCall({
    required String ownerId,
    required String contactName,
    required String roomId,
    String outcome = 'Call ended',
    bool audioOnly = false,
    bool outgoing = true,
    int durationSec = 0,
    String statusKey = 'completed',
    DateTime? createdAt,
  }) {
    final kindLabel = audioOnly ? 'Audio call' : 'Video call';
    return _add(
      ActivityLogEntry(
        type: ActivityLogType.call,
        ownerId: ownerId.trim().toLowerCase(),
        contactName: contactName,
        title: '$kindLabel • $outcome',
        preview: outgoing ? 'Outgoing • $outcome' : 'Incoming • $outcome',
        createdAt: createdAt ?? DateTime.now(),
        callId: roomId,
        outgoing: outgoing,
        audioOnly: audioOnly,
        durationSec: durationSec,
        statusKey: statusKey,
      ),
    );
  }

  /// Merges canonical `/calls/{callId}` Firestore records into owner's log without duplicates.
  Future<void> mergeCloudCalls({
    required String ownerId,
    required List<Map<String, dynamic>> docs,
  }) async {
    final owner = ownerId.trim().toLowerCase();
    if (owner.isEmpty || docs.isEmpty) return;
    var changed = false;
    for (final raw in docs) {
      final callId = (raw['callId'] as String? ?? '').trim();
      if (callId.isEmpty) continue;
      final callerUserId = (raw['callerUserId'] as String? ?? '').trim().toLowerCase();
      final callerName = (raw['callerName'] as String? ?? callerUserId).trim();
      final recipientUserId = (raw['recipientUserId'] as String? ?? '').trim().toLowerCase();
      final recipientName = (raw['recipientName'] as String? ?? recipientUserId).trim();
      final isOutgoing = callerUserId == owner;
      final peerLabel = isOutgoing
          ? (recipientName.isNotEmpty ? recipientName : recipientUserId)
          : (callerName.isNotEmpty ? callerName : callerUserId);
      if (peerLabel.isEmpty) continue;

      final mediaType = (raw['mediaType'] as String? ?? 'video').toLowerCase();
      final audioOnly = mediaType == 'audio';
      final durationSec =
          (raw['durationSeconds'] as num?)?.toInt() ??
          (raw['connectedDurationSec'] as num?)?.toInt() ??
          0;
      final statusKey = (raw['outcome'] as String? ?? 'completed').toLowerCase();
      final outcomeText = _labelForOutcome(statusKey, durationSec);
      final initiatedAt =
          _parseCloudDate(raw['clientInitiatedAt'])?.toLocal() ??
          _parseCloudDate(raw['initiatedAt'])?.toLocal() ??
          DateTime.now();

      final entry = ActivityLogEntry(
        type: ActivityLogType.call,
        ownerId: owner,
        contactName: peerLabel,
        title: '${audioOnly ? 'Audio call' : 'Video call'} • $outcomeText',
        preview: '${isOutgoing ? 'Outgoing' : 'Incoming'} • $outcomeText',
        createdAt: initiatedAt,
        callId: callId,
        outgoing: isOutgoing,
        audioOnly: audioOnly,
        durationSec: durationSec,
        statusKey: statusKey,
      );

      final existingIdx = _entries.indexWhere(
        (e) =>
            e.ownerId == owner &&
            e.type == ActivityLogType.call &&
            e.callId == callId,
      );
      if (existingIdx >= 0) {
        final prev = _entries[existingIdx];
        if (prev.statusKey != entry.statusKey ||
            prev.durationSec != entry.durationSec ||
            prev.title != entry.title) {
          _entries[existingIdx] = entry;
          changed = true;
        }
      } else {
        _entries.add(entry);
        changed = true;
      }
    }
    if (!changed) return;
    _entries.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await _persist();
    notifyListeners();
  }

  static DateTime? _parseCloudDate(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    try {
      final dt = (value as dynamic).toDate();
      if (dt is DateTime) return dt;
    } catch (_) {}
    return null;
  }

  static String _labelForOutcome(String outcome, int durationSec) {
    if (outcome == 'completed' && durationSec > 0) {
      final mins = (durationSec ~/ 60).toString().padLeft(2, '0');
      final secs = (durationSec % 60).toString().padLeft(2, '0');
      return 'Call ended ($mins:$secs)';
    }
    return switch (outcome) {
      'completed' || 'ended' => 'Call ended',
      'declined' => 'Call declined',
      'missed' => 'Missed call',
      'cancelled' => 'Call cancelled',
      'unavailable' => 'Unavailable',
      'busy' => 'Busy',
      'failed' => 'Connection failed',
      _ => 'Call ended',
    };
  }

  Future<void> renameContact({
    required String ownerId,
    required String fromName,
    required String toName,
  }) async {
    final owner = ownerId.trim().toLowerCase();
    final from = fromName.trim().toLowerCase();
    var changed = false;
    for (var i = 0; i < _entries.length; i++) {
      final entry = _entries[i];
      if (entry.ownerId == owner &&
          entry.contactName.toLowerCase() == from) {
        _entries[i] = ActivityLogEntry(
          type: entry.type,
          ownerId: entry.ownerId,
          contactName: toName.trim(),
          title: entry.title,
          preview: entry.preview,
          createdAt: entry.createdAt,
          callId: entry.callId,
          outgoing: entry.outgoing,
          audioOnly: entry.audioOnly,
          durationSec: entry.durationSec,
          statusKey: entry.statusKey,
        );
        changed = true;
      }
    }
    if (!changed) return;
    await _persist();
    notifyListeners();
  }

  Future<void> clearOwner(String ownerId) async {
    final owner = ownerId.trim().toLowerCase();
    _entries.removeWhere((entry) => entry.ownerId == owner);
    await _persist();
    notifyListeners();
  }

  Future<void> clear() async {
    _entries.clear();
    await _persist();
    notifyListeners();
  }

  Future<void> _add(ActivityLogEntry entry) async {
    if (entry.type == ActivityLogType.call &&
        entry.callId != null &&
        entry.callId!.isNotEmpty) {
      final idx = _entries.indexWhere(
        (e) =>
            e.ownerId == entry.ownerId &&
            e.type == ActivityLogType.call &&
            e.callId == entry.callId,
      );
      if (idx >= 0) {
        _entries[idx] = entry;
        await _persist();
        notifyListeners();
        return;
      }
    }
    _entries.insert(0, entry);
    await _persist();
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs!.setStringList(
        _storageKey,
        _entries.map((entry) => jsonEncode(entry.toJson())).toList(),
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[ActivityLogService] Error saving logs: $error');
      }
    }
  }
}
