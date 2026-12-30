import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

class CallAudio {
  Future<void> start(MediaStream stream, void Function(Uint8List) send) async {
    throw UnsupportedError('Call captions require a supported browser.');
  }

  void stop() {}
}
