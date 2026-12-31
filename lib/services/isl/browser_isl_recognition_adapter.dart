import 'browser_isl_adapter_stub.dart'
    if (dart.library.js_interop) 'browser_isl_adapter_web.dart';
import 'isl_recognition_adapter.dart';

IslRecognitionAdapter createBrowserIslRecognitionAdapter() =>
    createBrowserIslRecognitionAdapterImpl();

