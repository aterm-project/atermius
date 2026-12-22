import 'package:web/web.dart' as web;

import 'replacement_ticks_store.dart';

/// Browser store in localStorage.
class BrowserReplacementTicksStore implements ReplacementTicksStore {
  static const _key = 'atermius.replacement-ticks.v1';

  @override
  Future<String?> read() async => web.window.localStorage.getItem(_key);

  @override
  Future<void> write(String value) async =>
      web.window.localStorage.setItem(_key, value);
}

ReplacementTicksStore createReplacementTicksStore() =>
    BrowserReplacementTicksStore();
