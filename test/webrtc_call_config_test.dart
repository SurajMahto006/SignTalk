import 'package:flutter_test/flutter_test.dart';
import 'package:signtalk/services/webrtc/webrtc_call_config.dart';

void main() {
  test('iceServers includes STUN by default', () {
    final servers = WebRtcCallConfig.iceServers();
    expect(servers, isNotEmpty);
    final urls = servers.first['urls'];
    expect(urls.toString(), contains('stun:'));
    expect(WebRtcCallConfig.hasTurnServer(servers), isFalse);
  });

  test('mergeIceServers adopts server-supplied TURN and falls back safely', () {
    final merged = WebRtcCallConfig.mergeIceServers([
      {'urls': 'stun:stun.l.google.com:19302'},
      {
        'urls': 'turn:turn.example.com:3478',
        'username': 'u1',
        'credential': 'p1',
      },
    ]);
    expect(merged.length, 2);
    expect(WebRtcCallConfig.hasTurnServer(merged), isTrue);
    expect(merged[1]['username'], 'u1');

    final fallback = WebRtcCallConfig.mergeIceServers(const []);
    expect(WebRtcCallConfig.hasTurnServer(fallback), isFalse);
    expect(fallback, isNotEmpty);
  });

  test('signalingUrlForPage returns ws loopback when host empty', () {
    // Uri.base in tests is typically empty or test binding — should not throw.
    final url = WebRtcCallConfig.signalingUrlForPage();
    expect(url.startsWith('ws://'), isTrue);
    expect(url, contains('8765'));
  });

  test('signalingUrlOverride is empty in unit tests by default', () {
    expect(WebRtcCallConfig.signalingUrlOverride, isEmpty);
  });

  test('quick tunnel host uses same-origin wss for single-server signaling', () {
    final url = WebRtcCallConfig.signalingUrlForContext(
      scheme: 'https',
      host: 'concrete-folks-sql-combine.trycloudflare.com',
    );
    expect(url, 'wss://concrete-folks-sql-combine.trycloudflare.com');
    expect(
      WebRtcCallConfig.hostUsesAppOnlyQuickTunnel('concrete-folks-sql-combine.trycloudflare.com'),
      isTrue,
    );
  });

  test('quick tunnel defaults to same-origin wss unless overridden', () {
    final url = WebRtcCallConfig.signalingUrlForContext(
      scheme: 'https',
      host: 'highway-advisor-starts-provinces.trycloudflare.com',
    );
    expect(url, 'wss://highway-advisor-starts-provinces.trycloudflare.com');
  });

  test('loopback page uses its active http port for same-server signaling', () {
    final url = WebRtcCallConfig.signalingUrlForContext(
      scheme: 'http',
      host: '127.0.0.1',
      pagePort: 8080,
    );
    expect(url, 'ws://127.0.0.1:8080');
  });

  test('explicit override sets signaling URL for quick tunnel hosts', () {
    final url = WebRtcCallConfig.signalingUrlForContext(
      scheme: 'https',
      host: 'concrete-folks-sql-combine.trycloudflare.com',
      override: 'wss://signal.example.com',
    );
    expect(url, 'wss://signal.example.com');
  });

  test('LAN http host still uses ws on same host', () {
    final url = WebRtcCallConfig.signalingUrlForContext(
      scheme: 'http',
      host: '192.168.1.10',
    );
    expect(url, 'ws://192.168.1.10:8765');
  });

  test('deployed https host uses same-origin wss without port 8765', () {
    final url = WebRtcCallConfig.signalingUrlForContext(
      scheme: 'https',
      host: 'signtalk.fly.dev',
    );
    expect(url, 'wss://signtalk.fly.dev');
  });
}
