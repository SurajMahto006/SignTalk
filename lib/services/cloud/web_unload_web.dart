import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

void registerPageUnloadHandler(VoidCallback onUnload) {
  final listener = ((web.Event _) {
    onUnload();
  }).toJS;
  web.window.addEventListener('pagehide', listener);
  web.window.addEventListener('beforeunload', listener);
}
