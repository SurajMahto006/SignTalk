import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../cloud/cloud_database.dart';
import 'webrtc_call_config.dart';

/// Normalized handle key matching `/handles/{handle}` rules (`[a-z0-9_.]`).
String callUserKey(String raw) {
  final clean = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_.]'), '');
  if (clean.length < 2) return 'user';
  return clean.length > 32 ? clean.substring(0, 32) : clean;
}

/// Cryptographically random room ID for outgoing calls (prevents predictable room guessing).
String newCallRoomId() {
  final rng = Random.secure();
  final hex = List<String>.generate(
    16,
    (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  return 'call-$hex';
}

/// Deterministic room helper kept for legacy compatibility.
String callRoomFor(String a, String b) {
  final parts = [
    callUserKey(a).replaceAll('.', '_'),
    callUserKey(b).replaceAll('.', '_'),
  ]..sort();
  final room = 'c-${parts[0]}-${parts[1]}';
  return room.length > 64 ? room.substring(0, 64) : room;
}

class LiveChatMessage {
  const LiveChatMessage({
    required this.fromUserId,
    required this.fromName,
    required this.body,
  });

  final String fromUserId;
  final String fromName;
  final String body;
}

class IncomingCall {
  const IncomingCall({
    required this.fromUserId,
    required this.fromName,
    required this.roomId,
    this.fromPhotoUrl = '',
    this.audioOnly = false,
  });

  final String fromUserId;
  final String fromName;
  final String roomId;
  final String fromPhotoUrl;
  final bool audioOnly;
}

class PresenceEvent {
  const PresenceEvent({
    required this.userId,
    required this.online,
    this.lastSeen,
  });

  final String userId;
  final bool online;
  final DateTime? lastSeen;
}

/// Stays connected to signaling for incoming calls, real-time presence, and call lifecycle events.
class CallPresence {
  CallPresence({Future<String?> Function()? tokenProvider})
      : _tokenProvider =
            tokenProvider ?? (() => CloudDatabase.instance.currentIdToken());

  final Future<String?> Function() _tokenProvider;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _retry;
  Timer? _pingTimer;
  String? _userId;
  bool _stopped = true;
  bool _forceTokenRefresh = false;
  int _generation = 0;
  List<String> _watchedUserIds = const [];
  Set<String> _blockedUserIds = const {};
  bool _shareOnline = true;
  bool _shareLastSeen = true;
  Completer<({bool delivered, String reason, String? existingRoomId})>? _inviteWait;
  Completer<({bool delivered, bool queued})>? _chatWait;
  final List<String> _recentIncomingRoomIds = <String>[];
  final List<String> _recentEndedRoomIds = <String>[];

  final _incoming = StreamController<IncomingCall>.broadcast();
  final _ringing = StreamController<({String roomId, String fromUserId})>.broadcast();
  final _responses =
      StreamController<({String roomId, bool accepted, String reason})>.broadcast();
  final _cancellations =
      StreamController<({String roomId, String fromUserId, String reason})>.broadcast();
  final _ended =
      StreamController<({String roomId, String reason, String initiator, DateTime endedAt})>.broadcast();
  final _chats = StreamController<LiveChatMessage>.broadcast();
  final _presence = StreamController<PresenceEvent>.broadcast();

  Stream<IncomingCall> get incoming => _incoming.stream;
  Stream<({String roomId, String fromUserId})> get ringing => _ringing.stream;
  Stream<({String roomId, bool accepted, String reason})> get responses =>
      _responses.stream;
  Stream<({String roomId, String fromUserId, String reason})> get cancellations =>
      _cancellations.stream;
  Stream<({String roomId, String reason, String initiator, DateTime endedAt})>
      get callEnded => _ended.stream;
  Stream<LiveChatMessage> get chats => _chats.stream;
  Stream<PresenceEvent> get presenceUpdates => _presence.stream;
  String? get userId => _userId;
  bool get isConnected => _channel != null && !_stopped;

  void start(String userId) {
    final id = callUserKey(userId);
    if (!_stopped && _userId == id && _channel != null) return;
    _stopped = false;
    _generation++;
    _userId = id;
    unawaited(_open());
  }

  void stop() {
    _stopped = true;
    _generation++;
    _retry?.cancel();
    _retry = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    if (_inviteWait != null && !_inviteWait!.isCompleted) {
      _inviteWait!.complete((delivered: false, reason: 'stopped', existingRoomId: null));
    }
    _inviteWait = null;
    if (_chatWait != null && !_chatWait!.isCompleted) {
      _chatWait!.complete((delivered: false, queued: false));
    }
    _chatWait = null;
    unawaited(_sub?.cancel());
    _sub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _userId = null;
  }

  void subscribePresence(List<String> userIds) {
    final cleaned = [
      for (final raw in userIds)
        if (callUserKey(raw).isNotEmpty) callUserKey(raw),
    ];
    _watchedUserIds = cleaned;
    if (_channel == null || _userId == null || cleaned.isEmpty) return;
    _send({'type': 'presence_subscribe', 'userIds': cleaned});
  }

  void syncBlockedUsers(Iterable<String> handles) {
    _blockedUserIds = {
      for (final raw in handles)
        if (callUserKey(raw).isNotEmpty) callUserKey(raw),
    };
    if (_channel == null || _userId == null) return;
    _send({'type': 'block_sync', 'blockedUserIds': _blockedUserIds.toList()});
  }

  void setPresencePrivacy({
    required bool shareOnline,
    required bool shareLastSeen,
  }) {
    _shareOnline = shareOnline;
    _shareLastSeen = shareLastSeen;
    if (_channel == null || _userId == null) return;
    _send({
      'type': 'privacy_sync',
      'shareOnline': _shareOnline,
      'shareLastSeen': _shareLastSeen,
    });
  }

  bool _isBlockedSender(String senderId) {
    final key = callUserKey(senderId);
    return key.isNotEmpty && _blockedUserIds.contains(key);
  }

  Future<({bool delivered, String reason, String? existingRoomId})> inviteWithReason({
    required String toUserId,
    required String fromName,
    required String roomId,
    String fromPhotoUrl = '',
    bool audioOnly = false,
  }) async {
    const failed = (delivered: false, reason: 'offline', existingRoomId: null);
    if (_channel == null || _userId == null) return failed;
    final wait =
        Completer<({bool delivered, String reason, String? existingRoomId})>();
    _inviteWait = wait;
    _send({
      'type': 'invite',
      'toUserId': callUserKey(toUserId),
      'fromUserId': _userId,
      'fromName': fromName,
      'fromPhotoUrl': fromPhotoUrl,
      'audioOnly': audioOnly,
      'roomId': roomId,
    });
    try {
      return await wait.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () =>
            (delivered: false, reason: 'timeout', existingRoomId: null),
      );
    } finally {
      if (identical(_inviteWait, wait)) _inviteWait = null;
    }
  }

  Future<bool> invite({
    required String toUserId,
    required String fromName,
    required String roomId,
    String fromPhotoUrl = '',
    bool audioOnly = false,
  }) async {
    final res = await inviteWithReason(
      toUserId: toUserId,
      fromName: fromName,
      roomId: roomId,
      fromPhotoUrl: fromPhotoUrl,
      audioOnly: audioOnly,
    );
    return res.delivered;
  }

  void acknowledgeRinging({
    required String toUserId,
    required String roomId,
  }) {
    if (_channel == null || _userId == null) return;
    _send({
      'type': 'ringing_ack',
      'toUserId': callUserKey(toUserId),
      'fromUserId': _userId,
      'roomId': roomId,
    });
  }

  void cancelCall({
    required String toUserId,
    required String roomId,
  }) {
    if (_channel == null || _userId == null) return;
    _send({
      'type': 'call_cancel',
      'toUserId': callUserKey(toUserId),
      'fromUserId': _userId,
      'roomId': roomId,
    });
  }

  void endCall({
    required String roomId,
    String? toUserId,
    String reason = 'HANGUP',
  }) {
    if (_channel == null || _userId == null || roomId.trim().isEmpty) return;
    _send({
      'type': 'call_end',
      'roomId': roomId,
      if (toUserId != null && toUserId.trim().isNotEmpty)
        'toUserId': callUserKey(toUserId),
      'reason': reason,
    });
  }

  Future<({bool delivered, bool queued})> sendChat({
    required String toUserId,
    required String fromName,
    required String body,
  }) async {
    final text = body.trim();
    const missed = (delivered: false, queued: false);
    if (_channel == null || _userId == null || text.isEmpty) return missed;
    final wait = Completer<({bool delivered, bool queued})>();
    _chatWait = wait;
    _send({
      'type': 'chat',
      'toUserId': callUserKey(toUserId),
      'fromUserId': _userId,
      'fromName': fromName,
      'body': text.length > 500 ? text.substring(0, 500) : text,
    });
    try {
      return await wait.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => missed,
      );
    } finally {
      if (identical(_chatWait, wait)) _chatWait = null;
    }
  }

  void respond({
    required String toUserId,
    required bool accepted,
    required String roomId,
  }) {
    _send({
      'type': 'call_response',
      'toUserId': callUserKey(toUserId),
      'fromUserId': _userId,
      'accepted': accepted,
      'roomId': roomId,
    });
  }

  Future<void> _open() async {
    if (_stopped || _userId == null) return;
    final session = _generation;
    final userId = _userId!;
    unawaited(_sub?.cancel());
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;

    String? token;
    if (_forceTokenRefresh && CloudDatabase.instance.ready) {
      _forceTokenRefresh = false;
      token = await CloudDatabase.instance.currentIdToken(forceRefresh: true);
    } else {
      token = await _tokenProvider();
    }
    if (_stopped || session != _generation || _userId != userId) return;
    if (token == null || token.trim().isEmpty) {
      if (kDebugMode) {
        debugPrint('[CallPresence] Skipping connection: missing Firebase ID token');
      }
      return;
    }
    try {
      final uri = Uri.parse(WebRtcCallConfig.signalingUrlForPage());
      _channel = WebSocketChannel.connect(uri);
      _sub = _channel!.stream.listen(
        _onMessage,
        onError: (_) => _scheduleRetry(),
        onDone: () {
          if (_channel?.closeCode == 4001) {
            _forceTokenRefresh = true;
          }
          _scheduleRetry();
        },
      );
      _send({'type': 'auth', 'token': token.trim()});
      _send({'type': 'register', 'userId': userId});
      if (_watchedUserIds.isNotEmpty) {
        _send({'type': 'presence_subscribe', 'userIds': _watchedUserIds});
      }
      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(
        const Duration(seconds: 25),
        (_) => _send({'type': 'ping'}),
      );
    } catch (error) {
      if (kDebugMode) debugPrint('[CallPresence] $error');
      _scheduleRetry();
    }
  }

  void _scheduleRetry() {
    if (_stopped) return;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 2), () => unawaited(_open()));
  }

  void _onMessage(dynamic raw) {
    try {
      final msg = jsonDecode(raw as String);
      if (msg is! Map) return;
      switch (msg['type']) {
        case 'registered':
          if (_blockedUserIds.isNotEmpty) {
            _send({'type': 'block_sync', 'blockedUserIds': _blockedUserIds.toList()});
          }
          _send({
            'type': 'privacy_sync',
            'shareOnline': _shareOnline,
            'shareLastSeen': _shareLastSeen,
          });
          if (_watchedUserIds.isNotEmpty) {
            _send({'type': 'presence_subscribe', 'userIds': _watchedUserIds});
          }
          break;
        case 'presence':
          final uid = msg['userId']?.toString() ?? '';
          if (uid.isEmpty) break;
          _presence.add(
            PresenceEvent(
              userId: uid,
              online: msg['online'] == true,
              lastSeen: DateTime.tryParse(msg['lastSeen']?.toString() ?? '')
                  ?.toLocal(),
            ),
          );
          break;
        case 'presence_snapshot':
          final users = msg['users'];
          if (users is Map) {
            for (final entry in users.entries) {
              final data = entry.value;
              if (data is! Map) continue;
              _presence.add(
                PresenceEvent(
                  userId: entry.key.toString(),
                  online: data['online'] == true,
                  lastSeen: DateTime.tryParse(
                    data['lastSeen']?.toString() ?? '',
                  )?.toLocal(),
                ),
              );
            }
          }
          break;
        case 'invite_result':
          final wait = _inviteWait;
          if (wait != null && !wait.isCompleted) {
            final delivered = msg['delivered'] == true;
            wait.complete((
              delivered: delivered,
              reason: msg['reason']?.toString() ??
                  (delivered ? 'ok' : 'offline'),
              existingRoomId: msg['existingRoomId']?.toString(),
            ));
          }
          break;
        case 'chat_result':
          final chatWait = _chatWait;
          if (chatWait != null && !chatWait.isCompleted) {
            chatWait.complete((
              delivered: msg['delivered'] == true,
              queued: msg['queued'] == true,
            ));
          }
          break;
        case 'chat':
          final fromUserId = msg['fromUserId']?.toString() ?? '';
          final body = msg['body']?.toString().trim() ?? '';
          if (fromUserId.isEmpty || body.isEmpty || _isBlockedSender(fromUserId)) {
            break;
          }
          _chats.add(
            LiveChatMessage(
              fromUserId: fromUserId,
              fromName: msg['fromName']?.toString() ?? fromUserId,
              body: body,
            ),
          );
          break;
        case 'incoming_call':
          final fromUserId = msg['fromUserId']?.toString() ?? '';
          final roomId = msg['roomId']?.toString() ?? '';
          if (fromUserId.isEmpty || roomId.isEmpty || _isBlockedSender(fromUserId)) {
            return;
          }
          if (_recentIncomingRoomIds.contains(roomId)) return;
          _recentIncomingRoomIds.add(roomId);
          if (_recentIncomingRoomIds.length > 32) {
            _recentIncomingRoomIds.removeAt(0);
          }
          _incoming.add(
            IncomingCall(
              fromUserId: fromUserId,
              fromName: msg['fromName']?.toString() ?? fromUserId,
              fromPhotoUrl: msg['fromPhotoUrl']?.toString() ?? '',
              audioOnly: msg['audioOnly'] == true,
              roomId: roomId,
            ),
          );
          break;
        case 'call_ringing':
          final roomId = msg['roomId']?.toString() ?? '';
          if (roomId.isEmpty) return;
          _ringing.add((
            roomId: roomId,
            fromUserId: msg['fromUserId']?.toString() ?? '',
          ));
          break;
        case 'call_response':
          final roomId = msg['roomId']?.toString() ?? '';
          if (roomId.isEmpty) return;
          _responses.add((
            roomId: roomId,
            accepted: msg['accepted'] == true,
            reason: msg['reason']?.toString() ??
                (msg['accepted'] == true ? 'accepted' : 'declined'),
          ));
          break;
        case 'call_cancelled':
          final roomId = msg['roomId']?.toString() ?? '';
          if (roomId.isEmpty) return;
          _cancellations.add((
            roomId: roomId,
            fromUserId: msg['fromUserId']?.toString() ?? '',
            reason: msg['reason']?.toString() ?? 'cancelled',
          ));
          break;
        case 'call_ended':
          final roomId = (msg['roomId'] ?? msg['callId'])?.toString() ?? '';
          if (roomId.isEmpty || _recentEndedRoomIds.contains(roomId)) return;
          _recentEndedRoomIds.add(roomId);
          if (_recentEndedRoomIds.length > 32) {
            _recentEndedRoomIds.removeAt(0);
          }
          _ended.add((
            roomId: roomId,
            reason: msg['reason']?.toString() ?? 'HANGUP',
            initiator: msg['initiator']?.toString() ?? '',
            endedAt:
                DateTime.tryParse(msg['endedAt']?.toString() ?? '')?.toLocal() ??
                DateTime.now(),
          ));
          break;
      }
    } catch (_) {}
  }

  void _send(Map<String, dynamic> message) {
    try {
      _channel?.sink.add(jsonEncode(message));
    } catch (_) {}
  }

  void dispose() {
    stop();
    unawaited(_incoming.close());
    unawaited(_ringing.close());
    unawaited(_responses.close());
    unawaited(_cancellations.close());
    unawaited(_ended.close());
    unawaited(_chats.close());
    unawaited(_presence.close());
  }
}
