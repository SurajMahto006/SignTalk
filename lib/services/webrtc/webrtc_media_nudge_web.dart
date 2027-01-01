import 'dart:js_interop';

import 'package:dart_webrtc/dart_webrtc.dart';
import 'package:web/web.dart' as web;

import 'webrtc_media_nudge.dart';

Future<WebRtcVideoDomStatus> nudgeRemoteMediaPlayback({
  required String videoElementId,
  required String audioElementId,
  MediaStream? stream,
}) async {
  final audioEl =
      web.document.getElementById(audioElementId) as web.HTMLAudioElement?;
  if (audioEl != null) {
    audioEl.autoplay = true;
    try {
      await audioEl.play().toDart;
    } catch (_) {}
  }

  final videoEl =
      web.document.getElementById(videoElementId) as web.HTMLVideoElement?;
  if (videoEl == null) {
    return const WebRtcVideoDomStatus(elementFound: false);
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
  );
}
