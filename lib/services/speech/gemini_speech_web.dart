import 'dart:js_interop';

@JS('createGeminiSpeech')
external _Gemini _createGemini(JSFunction callback);

extension type _Gemini._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> start(String url, String token);
  external void stop();
}

class GeminiSpeech {
  _Gemini? _session;
  Future<void> start(
    String url,
    String token,
    void Function(String, String) callback,
  ) async {
    final session = _session = _createGemini(((JSString type, JSString value) =>
        callback(type.toDart, value.toDart)).toJS);
    await session.start(url, token).toDart;
  }
  void stop() { _session?.stop(); _session = null; }
}
