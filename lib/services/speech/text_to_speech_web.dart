import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../diagnostics/sign_talk_logger.dart';

bool _voiceListenerRegistered = false;
List<web.SpeechSynthesisVoice> _cachedVoices = const [];

bool isAndroidMobileBrowser() {
  final ua = web.window.navigator.userAgent.toLowerCase();
  return ua.contains('android') && (ua.contains('chrome') || ua.contains('crios'));
}

void _refreshCachedVoices(web.SpeechSynthesis synth) {
  try {
    final voices = synth.getVoices().toDart;
    if (voices.isNotEmpty) {
      _cachedVoices = voices;
    }
  } catch (e) {
    SignTalkLogger.warn('TTS', 'Could not enumerate browser voices', error: e);
  }
}

void _ensureVoiceListener(web.SpeechSynthesis synth) {
  if (_voiceListenerRegistered) return;
  _voiceListenerRegistered = true;
  _refreshCachedVoices(synth);
  try {
    synth.addEventListener(
      'voiceschanged',
      ((web.Event _) => _refreshCachedVoices(synth)).toJS,
    );
  } catch (_) {}
}

String _readSpeechErrorCode(web.Event ev) {
  try {
    final raw = (ev as JSObject).getProperty('error'.toJS);
    if (raw != null && raw.isA<JSString>()) {
      final code = (raw as JSString).toDart.trim();
      if (code.isNotEmpty) return code;
    }
  } catch (_) {}
  return ev.type;
}

web.SpeechSynthesisVoice? _pickVoiceForLocale(
  web.SpeechSynthesis synth,
  String lang,
) {
  try {
    _ensureVoiceListener(synth);
    _refreshCachedVoices(synth);
    final voices = _cachedVoices;
    if (voices.isEmpty) return null;
    final lower = lang.toLowerCase();
    final prefix = lower.split('-').first;
    web.SpeechSynthesisVoice? prefixMatch;
    web.SpeechSynthesisVoice? defaultVoice;
    for (final v in voices) {
      final vLang = v.lang.toLowerCase();
      if (vLang == lower) return v;
      if (prefixMatch == null && vLang.startsWith(prefix)) {
        prefixMatch = v;
      }
      if (defaultVoice == null && v.default_) {
        defaultVoice = v;
      }
    }
    return prefixMatch ?? defaultVoice;
  } catch (e) {
    SignTalkLogger.warn('TTS', 'Could not enumerate browser voices', error: e);
    return null;
  }
}

/// Call synchronously from user gestures (Chrome / Android autoplay policy).
void primeSpeechSynthesisSync(String locale) {
  try {
    final synth = web.window.speechSynthesis;
    _ensureVoiceListener(synth);
    synth.resume();
    final lang = locale.replaceAll('_', '-');
    final unlock = web.SpeechSynthesisUtterance('');
    unlock.lang = lang;
    unlock.volume = 0;
    unlock.rate = 1;
    synth.speak(unlock);
    SignTalkLogger.debug('TTS', 'Primed speechSynthesis for locale=$lang');
  } catch (e) {
    SignTalkLogger.warn('TTS', 'Could not prime speechSynthesis', error: e);
  }
}

void cancelBrowserSpeech() {
  if (isAndroidMobileBrowser()) {
    // cancel() on Android Chrome often kills speech until page reload.
    try {
      web.window.speechSynthesis.resume();
    } catch (e) {
      SignTalkLogger.warn('TTS', 'Failed to resume Android speechSynthesis', error: e);
    }
    return;
  }
  try {
    web.window.speechSynthesis.cancel();
  } catch (e) {
    SignTalkLogger.warn('TTS', 'Failed to cancel speechSynthesis', error: e);
  }
}

bool speakViaBrowser(
  String text,
  String locale, {
  void Function()? onStart,
  void Function()? onEnd,
  void Function(Object error)? onError,
}) {
  try {
    final synth = web.window.speechSynthesis;
    _ensureVoiceListener(synth);
    synth.resume();
    final android = isAndroidMobileBrowser();
    if (!android && synth.speaking) {
      synth.cancel();
    } else if (android && synth.speaking) {
      SignTalkLogger.debug('TTS', 'Skipping overlapping utterance on Android');
      return true;
    }

    final lang = locale.replaceAll('_', '-');
    final utterance = web.SpeechSynthesisUtterance(text);
    final voice = _pickVoiceForLocale(synth, lang);
    if (voice != null) {
      utterance.voice = voice;
      utterance.lang = voice.lang;
      SignTalkLogger.info('TTS', 'Selected voice: ${voice.lang} (${voice.name})');
    } else {
      utterance.lang = lang;
      SignTalkLogger.info('TTS', 'Selected voice: $lang (browser default)');
    }
    utterance.rate = android ? 0.9 : 0.95;
    utterance.volume = 1;
    utterance.pitch = 1;

    utterance.onstart = ((web.Event _) {
      SignTalkLogger.info('TTS', 'Speech started');
      onStart?.call();
    }).toJS;
    utterance.onend = ((web.Event _) {
      SignTalkLogger.info('TTS', 'Speech completed');
      onEnd?.call();
    }).toJS;
    utterance.onerror = ((web.Event ev) {
      final code = _readSpeechErrorCode(ev);
      SignTalkLogger.error('TTS', 'Speech playback failed ($code)', error: code);
      onError?.call(code);
    }).toJS;

    synth.speak(utterance);
    if (android) {
      synth.resume();
    }
    return true;
  } catch (e) {
    SignTalkLogger.error('TTS', 'Speech playback failed', error: e);
    onError?.call(e);
    return false;
  }
}

/// Extra attempts for Android (no cancel between tries).
Future<bool> speakViaBrowserWithRetries(
  String text,
  String locale, {
  void Function()? onStart,
  void Function()? onEnd,
  void Function(Object error)? onError,
}) async {
  var startedOrEnded = false;
  var failedNotAllowed = false;

  void handleStart() {
    startedOrEnded = true;
    onStart?.call();
  }

  void handleEnd() {
    startedOrEnded = true;
    onEnd?.call();
  }

  void handleError(Object err) {
    startedOrEnded = true;
    if (err.toString() == 'not-allowed') failedNotAllowed = true;
    onError?.call(err);
  }

  if (speakViaBrowser(
    text,
    locale,
    onStart: handleStart,
    onEnd: handleEnd,
    onError: handleError,
  )) {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final synth = web.window.speechSynthesis;
    if (startedOrEnded || synth.speaking || synth.pending) {
      return !failedNotAllowed;
    }
  }
  if (!isAndroidMobileBrowser() || failedNotAllowed) return false;

  for (final ms in [150, 350, 700]) {
    await Future<void>.delayed(Duration(milliseconds: ms));
    try {
      web.window.speechSynthesis.resume();
    } catch (_) {}
    if (speakViaBrowser(
      text,
      locale,
      onStart: handleStart,
      onEnd: handleEnd,
      onError: handleError,
    )) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final synth = web.window.speechSynthesis;
      if (startedOrEnded || synth.speaking || synth.pending) {
        return !failedNotAllowed;
      }
    }
    if (failedNotAllowed) return false;
  }
  SignTalkLogger.warn(
    'TTS',
    'Speech playback failed: browser speechSynthesis did not start (locale=$locale)',
  );
  onEnd?.call();
  return false;
}
