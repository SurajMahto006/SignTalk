import 'package:flutter_test/flutter_test.dart';
import 'package:signtalk/services/webrtc/call_presence.dart';
import 'package:signtalk/services/webrtc/webrtc_call_config.dart';
import 'package:signtalk/services/webrtc/webrtc_call_service.dart';

void main() {
  test('callUserKey preserves handles with dots and underscores', () {
    expect(callUserKey('Suraj.006_dev'), 'suraj.006_dev');
    expect(callUserKey('A'), 'user');
    expect(callUserKey('alice@example!'), 'aliceexample');
  });

  test('newCallRoomId produces unique unguessable room ids', () {
    final a = newCallRoomId();
    final b = newCallRoomId();
    expect(a, matches(RegExp(r'^call-[0-9a-f]{32}$')));
    expect(b, matches(RegExp(r'^call-[0-9a-f]{32}$')));
    expect(a, isNot(b));
  });

  test('CallPresence skips WebSocket connection without Firebase token and stops cleanly', () async {
    var tokenCalls = 0;
    final presence = CallPresence(
      tokenProvider: () async {
        tokenCalls++;
        return null;
      },
    );
    presence.start('suraj_006');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(tokenCalls, 1);
    expect(
      await presence.invite(
        toUserId: 'bob',
        fromName: 'Suraj',
        roomId: newCallRoomId(),
      ),
      isFalse,
    );
    final chatRes = await presence.sendChat(
      toUserId: 'bob',
      fromName: 'Suraj',
      body: 'Hello',
    );
    expect(chatRes.delivered, isFalse);
    expect(chatRes.queued, isFalse);
    presence.dispose();
  });

  test('WebRtcCallService rejects unauthenticated calls and supports audio-only setup checks', () async {
    final call = WebRtcCallService(tokenProvider: () async => null);
    await call.connectToRoom(
      signalingUrl: 'ws://127.0.0.1:8080',
      roomId: newCallRoomId(),
      asHost: true,
      videoEnabled: false,
    );
    expect(call.connectionState, CallConnectionState.failed);
    expect(call.cameraEnabled, isFalse);
    expect(call.errorMessage, contains('Sign in'));
    await call.hangUp();
    expect(call.connectionState, CallConnectionState.ended);
    call.dispose();
  });

  test('WebRtcCallService starts idle, gates unpaid Gemini, and requires ICE before captions', () async {
    final call = WebRtcCallService(tokenProvider: () async => 'fake-token');
    expect(WebRtcCallConfig.allowUnpaidGeminiDemoCaptions, isFalse);
    expect(call.connectionState, CallConnectionState.idle);
    expect(call.isIceConnected, isFalse);
    expect(call.canCaption, isFalse);
    expect(call.hasTurnServer, isFalse);
    expect(call.remoteCameraEnabled, isTrue);
    expect(call.remoteMicMuted, isFalse);
    await call.startSharing();
    expect(call.captionError, contains('disabled'));
    call.dispose();
  });

  test('WebRtcCallService rejects invalid room ids immediately', () async {
    final call = WebRtcCallService(tokenProvider: () async => 'fake-token');
    await call.connectToRoom(
      signalingUrl: 'ws://127.0.0.1:8080',
      roomId: 'bad room!',
      asHost: true,
    );
    expect(call.connectionState, CallConnectionState.failed);
    expect(call.errorMessage, contains('Room ID'));
    call.dispose();
  });

  test('WebRtcCallService audio track summary and hangUp state transitions remain safe', () async {
    final call = WebRtcCallService(tokenProvider: () async => 'fake-token');
    expect(call.effectiveAudioSettings, isNull);
    await call.hangUp(notifyPeer: false, reason: 'HANGUP');
    expect(call.connectionState, CallConnectionState.ended);
    await call.hangUp(notifyPeer: false, reason: 'HANGUP');
    expect(call.connectionState, CallConnectionState.ended);
    call.dispose();
  });
}
