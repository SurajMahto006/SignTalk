bool isAndroidMobileBrowser() => false;

void primeSpeechSynthesisSync(String locale) {}

void cancelBrowserSpeech() {}

bool speakViaBrowser(
  String text,
  String locale, {
  void Function()? onStart,
  void Function()? onEnd,
  void Function(Object error)? onError,
}) =>
    false;

Future<bool> speakViaBrowserWithRetries(
  String text,
  String locale, {
  void Function()? onStart,
  void Function()? onEnd,
  void Function(Object error)? onError,
}) async =>
    false;
