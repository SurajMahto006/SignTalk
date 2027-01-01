import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'webrtc_media_nudge.dart';

Future<WebRtcVideoDomStatus> nudgeRemoteMediaPlayback({
  required String videoElementId,
  required String audioElementId,
  MediaStream? stream,
}) async {
  return const WebRtcVideoDomStatus(elementFound: false);
}
