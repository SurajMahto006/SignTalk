import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:dart_webrtc/dart_webrtc.dart';
import 'package:web/web.dart' as web;

import 'webrtc_media_nudge.dart';

Future<WebRtcVideoDomStatus> nudgeRemoteMediaPlayback({
  required String videoElementId,
  required String audioElementId,
  MediaStream? stream,
}) async {
  // Remove stale duplicate remote audio elements from earlier ended calls.
  await cleanupCallAudioDom(keepAudioElementId: audioElementId);

  final audioEl =
      web.document.getElementById(audioElementId) as web.HTMLAudioElement?;
  if (audioEl != null) {
    audioEl.autoplay = true;
    audioEl.muted = false;
    if (stream is MediaStreamWeb) {
      final jsAudioTracks = stream.jsStream.getAudioTracks().toDart;
      if (jsAudioTracks.isNotEmpty) {
        final current = audioEl.srcObject as web.MediaStream?;
        final currentIds = current?.getAudioTracks().toDart.map((t) => t.id).toSet() ?? {};
        if (current == null || currentIds.length != 1 || currentIds.first != jsAudioTracks.first.id) {
          final nextAudio = web.MediaStream();
          nextAudio.addTrack(jsAudioTracks.first);
          audioEl.srcObject = nextAudio;
        }
      }
    }
    try {
      await audioEl.play().toDart;
    } catch (_) {}
  }

  final audioCount = web.document
      .querySelectorAll('audio[id^="audio_RTCVideoRenderer-"]')
      .length;

  final videoEl =
      web.document.getElementById(videoElementId) as web.HTMLVideoElement?;
  if (videoEl == null) {
    return WebRtcVideoDomStatus(
      elementFound: false,
      audioElementsCount: audioCount,
    );
  }

  videoEl
    ..autoplay = true
    ..muted = true
    ..setAttribute('playsinline', 'true')
    ..setAttribute('autoplay', 'true');

  if (stream is MediaStreamWeb) {
    final jsVideoTracks = stream.jsStream.getVideoTracks().toDart;
    if (jsVideoTracks.isNotEmpty) {
      final current = videoEl.srcObject as web.MediaStream?;
      final currentCount = current?.getVideoTracks().toDart.length ?? 0;
      if (current == null || currentCount == 0) {
        final nextStream = web.MediaStream();
        for (final track in jsVideoTracks) {
          nextStream.addTrack(track);
        }
        videoEl.srcObject = nextStream;
      }
    }
  }

  try {
    await videoEl.play().toDart;
  } catch (_) {}

  return WebRtcVideoDomStatus(
    elementFound: true,
    videoWidth: videoEl.videoWidth,
    videoHeight: videoEl.videoHeight,
    readyState: videoEl.readyState,
    paused: videoEl.paused,
    audioElementsCount: audioCount,
  );
}

Future<void> enforceLocalAudioMuted({
  required String videoElementId,
  required String audioElementId,
}) async {
  final localVideo =
      web.document.getElementById(videoElementId) as web.HTMLVideoElement?;
  if (localVideo != null) {
    localVideo.muted = true;
    localVideo.volume = 0;
  }
  final localAudio =
      web.document.getElementById(audioElementId) as web.HTMLAudioElement?;
  if (localAudio != null) {
    localAudio
      ..muted = true
      ..volume = 0
      ..pause()
      ..srcObject = null
      ..remove();
  }
}

Future<void> cleanupCallAudioDom({String? keepAudioElementId}) async {
  final list =
      web.document.querySelectorAll('audio[id^="audio_RTCVideoRenderer-"]');
  for (var i = 0; i < list.length; i++) {
    final node = list.item(i);
    if (node != null && node.isA<web.HTMLAudioElement>()) {
      final audio = node as web.HTMLAudioElement;
      if (keepAudioElementId != null && audio.id == keepAudioElementId) {
        continue;
      }
      audio
        ..muted = true
        ..pause()
        ..srcObject = null
        ..remove();
    }
  }
}

Future<String> inspectAudioTrackSettings(MediaStream? stream) async {
  if (stream is! MediaStreamWeb) return '';
  final tracks = stream.jsStream.getAudioTracks().toDart;
  if (tracks.isEmpty) return 'none';
  final t = tracks.first;
  try {
    final settings = t.callMethod('getSettings'.toJS) as JSObject?;
    if (settings == null) return 'active';
    final aec = settings.getProperty('echoCancellation'.toJS);
    final ns = settings.getProperty('noiseSuppression'.toJS);
    final agc = settings.getProperty('autoGainControl'.toJS);
    final ch = settings.getProperty('channelCount'.toJS);
    final sr = settings.getProperty('sampleRate'.toJS);
    return 'AEC=${aec?.dartify()}, NS=${ns?.dartify()}, AGC=${agc?.dartify()}, ch=${ch?.dartify()}, sr=${sr?.dartify()}';
  } catch (_) {
    return 'active';
  }
}
