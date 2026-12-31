import 'browser_isl_recognition_adapter.dart';
import 'http_isl_recognition_adapter.dart';
import 'isl_recognition_adapter.dart';
import 'isl_sidecar_config.dart';

IslRecognitionAdapter createIslRecognitionAdapter() {
  final browser = createBrowserIslRecognitionAdapter();
  if (browser.availability == IslRecognitionAvailability.ready) {
    return browser;
  }
  if (IslSidecarConfig.enabled) {
    return HttpIslRecognitionAdapter();
  }
  return DisconnectedIslRecognitionAdapter();
}
