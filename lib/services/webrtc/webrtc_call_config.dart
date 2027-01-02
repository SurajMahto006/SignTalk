import 'sign_talk_public_demo_config.dart';

/// ICE and signaling defaults (override at build/run time via `--dart-define`).
class WebRtcCallConfig {
  WebRtcCallConfig._();

  static const defaultSignalingPort = 8765;

  /// Disabled by default for private calls to prevent uploading private audio
  /// to the unpaid Gemini API; enable explicitly only for synthetic demo tests.
  static bool get allowUnpaidGeminiDemoCaptions => const bool.fromEnvironment(
    'ALLOW_UNPAID_GEMINI_DEMO_CAPTIONS',
    defaultValue: false,
  );

  static const _defaultStunUrls = <String>[
    'stun:stun.l.google.com:19302',
    'stun:stun1.l.google.com:19302',
    'stun:stun2.l.google.com:19302',
  ];

  /// Build ICE server list from compile-time defines (no secrets in source).
  static List<Map<String, dynamic>> iceServers() {
    const stunUrl = String.fromEnvironment('STUN_URL', defaultValue: '');
    const turnUrl = String.fromEnvironment('TURN_URL', defaultValue: '');
    const turnUser = String.fromEnvironment('TURN_USERNAME', defaultValue: '');
    const turnCredential = String.fromEnvironment('TURN_CREDENTIAL', defaultValue: '');

    final servers = <Map<String, dynamic>>[
      {'urls': stunUrl.isNotEmpty ? stunUrl : _defaultStunUrls},
    ];

    if (turnUrl.isNotEmpty) {
      final turn = <String, dynamic>{'urls': turnUrl};
      if (turnUser.isNotEmpty) {
        turn['username'] = turnUser;
      }
      if (turnCredential.isNotEmpty) {
        turn['credential'] = turnCredential;
      }
      servers.add(turn);
    }

    return servers;
  }

  /// Parses ICE servers provided by the authenticated signaling server (`joined`),
  /// falling back to [iceServers] when omitted or invalid.
  static List<Map<String, dynamic>> mergeIceServers(List<dynamic>? serverProvided) {
    if (serverProvided == null || serverProvided.isEmpty) {
      return iceServers();
    }
    final parsed = <Map<String, dynamic>>[];
    for (final raw in serverProvided) {
      if (raw is! Map) continue;
      final urls = raw['urls'];
      final hasUrls = (urls is String && urls.trim().isNotEmpty) ||
          (urls is List && urls.whereType<String>().any((u) => u.trim().isNotEmpty));
      if (!hasUrls) continue;
      final entry = <String, dynamic>{
        'urls': urls is List ? urls.whereType<String>().toList() : urls.toString().trim(),
      };
      final username = raw['username']?.toString();
      final credential = raw['credential']?.toString();
      if (username != null && username.isNotEmpty) entry['username'] = username;
      if (credential != null && credential.isNotEmpty) {
        entry['credential'] = credential;
      }
      parsed.add(entry);
    }
    return parsed.isNotEmpty ? parsed : iceServers();
  }

  /// True when any ICE server entry includes a `turn:` or `turns:` relay URI.
  static bool hasTurnServer(List<Map<String, dynamic>> servers) {
    for (final entry in servers) {
      final urls = entry['urls'];
      if (urls is String &&
          (urls.startsWith('turn:') || urls.startsWith('turns:'))) {
        return true;
      }
      if (urls is List) {
        for (final item in urls) {
          if (item is String &&
              (item.startsWith('turn:') || item.startsWith('turns:'))) {
            return true;
          }
        }
      }
    }
    return false;
  }

  /// Optional full WebSocket URL (e.g. second HTTPS tunnel for signaling).
  /// Set at run/build time: `--dart-define=SIGNALING_URL=wss://your-signal-host.example`
  static String get signalingUrlOverride {
    const v = String.fromEnvironment('SIGNALING_URL', defaultValue: '');
    return v.trim();
  }

  /// Public HTTPS tunnels (Cloudflare quick tunnel, ngrok, etc.) expose only the app port.
  /// Signaling on :8765 needs a **second** tunnel — never `wss://<app-host>:8765`.
  static bool hostUsesAppOnlyQuickTunnel(String host) {
    final h = host.toLowerCase();
    if (h.isEmpty) return false;
    return h.endsWith('.trycloudflare.com') ||
        h.endsWith('.trycloudflare.com.') ||
        h.endsWith('.ngrok-free.app') ||
        h.endsWith('.ngrok.io') ||
        h.endsWith('.ngrok.app');
  }

  /// True when the UI should ask for a separate WSS URL (no override / demo pairing).
  static bool get needsSeparateSignalingTunnel {
    if (signalingUrlOverride.isNotEmpty) return false;
    final host = Uri.base.host;
    if (host.isEmpty) return false;
    if (SignTalkPublicDemoConfig.signalingWssForPageHost(host) != null) return false;
    return Uri.base.scheme == 'https' && hostUsesAppOnlyQuickTunnel(host);
  }

  static String get tunnelSignalingSetupHint {
    if (SignTalkPublicDemoConfig.signalingWssForPageHost(Uri.base.host) != null) {
      return 'Using configured public signaling tunnel (WSS). Same room ID on both devices.';
    }
    return 'Paste the WebSocket URL from your **signaling** Cloudflare/ngrok tunnel (port 8765 → wss://…). '
        'The app tunnel does not include signaling.';
  }

  /// Suggested signaling WebSocket URL from the page origin (LAN-friendly).
  static String signalingUrlForPage({int port = defaultSignalingPort}) {
    return signalingUrlForContext(
      scheme: Uri.base.scheme,
      host: Uri.base.host,
      port: port,
      pagePort: Uri.base.hasPort ? Uri.base.port : null,
      override: signalingUrlOverride,
    );
  }

  /// Testable signaling default from page scheme/host (and optional override).
  static String signalingUrlForContext({
    required String scheme,
    required String host,
    int port = defaultSignalingPort,
    int? pagePort,
    String override = '',
  }) {
    if (override.trim().isNotEmpty) return override.trim();

    final demoWss = SignTalkPublicDemoConfig.signalingWssForPageHost(host);
    if (demoWss != null && demoWss.isNotEmpty) return demoWss;

    if (host.isEmpty) {
      return 'ws://127.0.0.1:$port';
    }
    final loopback = host == 'localhost' || host == '127.0.0.1';
    if (loopback) {
      final effectivePort =
          (scheme == 'http' && pagePort != null && pagePort > 0)
          ? pagePort
          : port;
      return 'ws://$host:$effectivePort';
    }
    final isHttps = scheme == 'https';
    // Single-server architecture serves Flutter Web and WebSocket signaling on the
    // same port, so HTTPS quick tunnels (e.g. trycloudflare.com) use same-origin wss://.
    if (isHttps) {
      return 'wss://$host';
    }
    return 'ws://$host:$port';
  }

  static bool get pageIsSecureContext {
    final host = Uri.base.host;
    if (host == 'localhost' || host == '127.0.0.1') return true;
    return Uri.base.scheme == 'https';
  }

  static String get secureContextHint {
    if (pageIsSecureContext) {
      return 'Secure context — camera and microphone are allowed by the browser when you grant permission.';
    }
    return 'Plain HTTP on a LAN IP may block camera/microphone on Android Chrome. '
        'Use https:// with a trusted certificate, Chrome on localhost for the laptop, '
        'or a development tunnel (e.g. Cloudflare Tunnel / ngrok) for phone testing.';
  }
}
