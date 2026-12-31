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
  });

  final String fromUserId;
  final String fromName;
  final String roomId;
}

/// Stays connected so this phone can ring, and so it can ring someone else.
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
  int _generation = 0;
  Completer<bool>? _inviteWait;
  Completer<({bool delivered, bool queued})>? _chatWait;

  final _incoming = StreamController<IncomingCall>.broadcast();
  final _responses = StreamController<({String roomId, bool accepted})>.broadcast();
  final _chats = StreamController<LiveChatMessage>.broadcast();

  Stream<IncomingCall> get incoming => _incoming.stream;
  Stream<({String roomId, bool accepted})> get responses => _responses.stream;
  Stream<LiveChatMessage> get chats => _chats.stream;
  String? get userId => _userId;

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
      _inviteWait!.complete(false);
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

  Future<bool> invite({
    required String toUserId,
    required String fromName,
    required String roomId,
  }) async {
    if (_channel == null || _userId == null) return false;
    final wait = Completer<bool>();
    _inviteWait = wait;
    _send({
      'type': 'invite',
      'toUserId': callUserKey(toUserId),
      'fromUserId': _userId,
      'fromName': fromName,
      'roomId': roomId,
    });
    try {
      return await wait.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => false,
      );
    } finally {
      if (identical(_inviteWait, wait)) _inviteWait = null;
    }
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

    final token = await _tokenProvider();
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
        onDone: _scheduleRetry,
      );
      _send({'type': 'auth', 'token': token.trim()});
      _send({'type': 'register', 'userId': userId});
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
        case 'invite_result':
          final wait = _inviteWait;
          if (wait != null && !wait.isCompleted) {
            wait.complete(msg['delivered'] == true);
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
          if (fromUserId.isEmpty || body.isEmpty) break;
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
          if (fromUserId.isEmpty || roomId.isEmpty) return;
          _incoming.add(
            IncomingCall(
              fromUserId: fromUserId,
              fromName: msg['fromName']?.toString() ?? fromUserId,
              roomId: roomId,
            ),
          );
          break;
        case 'call_response':
          final roomId = msg['roomId']?.toString() ?? '';
          if (roomId.isEmpty) return;
          _responses.add((roomId: roomId, accepted: msg['accepted'] == true));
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
    unawaited(_responses.close());
    unawaited(_chats.close());
  }
}
