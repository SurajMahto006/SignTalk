import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_webrtc/dart_webrtc.dart';
import 'package:web/web.dart' as web;

@JS('createCaptionTap')
external _Tap _createTap(web.MediaStream stream, JSFunction callback);

extension type _Tap(JSObject _) implements JSObject {
  external JSPromise<JSAny?> start();
  external void stop();
}

class CallAudio {
  _Tap? _tap;
  Future<void> start(MediaStream stream, void Function(Uint8List) send) async {
    final tap = _tap = _createTap(
      (stream as MediaStreamWeb).jsStream,
      ((JSUint8Array frame) => send(frame.toDart)).toJS,
    );
    await tap.start().toDart;
  }

  void stop() {
    _tap?.stop();
    _tap = null;
  }
}
