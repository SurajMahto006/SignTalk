import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'webrtc_media_nudge.dart';

Future<WebRtcVideoDomStatus> nudgeRemoteMediaPlayback({
  required String videoElementId,
  required String audioElementId,
  MediaStream? stream,
}) async {
  return const WebRtcVideoDomStatus(elementFound: false);
}

Future<void> enforceLocalAudioMuted({
  required String videoElementId,
  required String audioElementId,
}) async {}

Future<void> cleanupCallAudioDom({String? keepAudioElementId}) async {}

Future<String> inspectAudioTrackSettings(MediaStream? stream) async => '';

Future<List<String>> listVideoInputDeviceIds() async => const [];

Future<String?> getCurrentVideoTrackDeviceId(MediaStream? stream) async => null;
