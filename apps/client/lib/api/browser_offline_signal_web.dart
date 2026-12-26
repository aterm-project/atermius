import 'dart:js_interop';

import 'package:web/web.dart' as web;

bool get browserReportsOffline => !web.window.navigator.onLine;

void Function() listenToBrowserConnectivity(
  void Function(bool online) changed,
) {
  final listener = ((web.Event _) => changed(!browserReportsOffline)).toJS;
  web.window.addEventListener('offline', listener);
  web.window.addEventListener('online', listener);
  return () {
    web.window.removeEventListener('offline', listener);
    web.window.removeEventListener('online', listener);
  };
}
