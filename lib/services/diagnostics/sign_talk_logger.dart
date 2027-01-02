import 'package:flutter/foundation.dart';

/// Structured diagnostic logger for SignTalk.
/// Format: `[SignTalk][<Category>][<LEVEL>] <message>`
///
/// Never pass tokens, passwords, credentials, or private media content.
class SignTalkLogger {
  SignTalkLogger._();

  /// Enable verbose DEBUG logs explicitly when diagnosing issues.
  static bool debugMode = kDebugMode;

  static final _sensitiveKeyPattern = RegExp(
    r'(token|password|secret|credential|apikey|api_key|authorization)',
    caseSensitive: false,
  );

  static String _sanitize(String message) {
    if (!_sensitiveKeyPattern.hasMatch(message)) return message;
    return message.replaceAllMapped(
      RegExp(
        r'((?:token|password|secret|credential|apikey|api_key|authorization)\s*[=:]\s*)[^\s,;}\]]+',
        caseSensitive: false,
      ),
      (m) => '${m.group(1)}[REDACTED]',
    );
  }

  static void _emit(
    String category,
    String level,
    String message, {
    Object? error,
  }) {
    if (level == 'DEBUG' && !debugMode) return;
    final cleanMsg = _sanitize(message);
    final errPart = error != null ? ' | error=${_sanitize(error.toString())}' : '';
    debugPrint('[SignTalk][$category][$level] $cleanMsg$errPart');
  }

  static void debug(String category, String message) =>
      _emit(category, 'DEBUG', message);

  static void info(String category, String message) =>
      _emit(category, 'INFO', message);

  static void warn(String category, String message, {Object? error}) =>
      _emit(category, 'WARN', message, error: error);

  static void error(String category, String message, {Object? error}) =>
      _emit(category, 'ERROR', message, error: error);
}
