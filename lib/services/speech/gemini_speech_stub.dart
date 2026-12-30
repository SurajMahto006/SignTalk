class GeminiSpeech {
  Future<void> start(String url, void Function(String, String) callback) async {
    callback('error', 'Gemini speech is available in the web app.');
  }
  void stop() {}
}
