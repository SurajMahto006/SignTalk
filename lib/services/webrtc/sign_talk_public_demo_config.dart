/// Optional public demo tunnel configuration.
///
/// Prefer `--dart-define=SIGNALING_URL=wss://...` at build/run time rather than
/// hardcoding ephemeral quick-tunnel URLs in source control.
abstract final class SignTalkPublicDemoConfig {
  static const cloudflareAppHost = '';
  static const cloudflareSignalingWss = '';

  /// Returns [cloudflareSignalingWss] when explicitly configured for [host].
  static String? signalingWssForPageHost(String host) {
    if (host.isEmpty || cloudflareAppHost.isEmpty || cloudflareSignalingWss.isEmpty) {
      return null;
    }
    if (host.toLowerCase() == cloudflareAppHost.toLowerCase()) {
      return cloudflareSignalingWss;
    }
    return null;
  }
}
