import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'wallpaper_store.dart';

/// Browser wallpaper store: the small settings record in localStorage and the
/// copied image content in an app-owned IndexedDB object store (localStorage
/// quotas are too small for image bytes and would need base64). An account's
/// settings key ends in its owner id, and its image keys begin with it.
class BrowserWallpaperStore implements WallpaperStore {
  BrowserWallpaperStore() : this._(null, null);

  BrowserWallpaperStore._(this._owner, this._parent);

  /// Null for the device's own compartment.
  final WallpaperOwner? _owner;
  final BrowserWallpaperStore? _parent;

  static const _ownerKey = 'atermius.wallpaper.owner.v1';

  String get _settingsKey => switch (_owner) {
    null => 'atermius.wallpaper.v1',
    final owner => 'atermius.wallpaper.v1.${owner.id}',
  };

  String _imageKey(String id) => switch (_owner) {
    null => id,
    final owner => '${owner.id}:$id',
  };

  /// Whether an image key is one of this compartment's.
  bool _owns(String key) => switch (_owner) {
    null => !key.contains(':'),
    final owner => key.startsWith('${owner.id}:'),
  };

  @override
  WallpaperStore forOwner(WallpaperOwner owner) => _parent != null
      ? _parent.forOwner(owner)
      : owner == WallpaperOwner.device
      ? this
      : BrowserWallpaperStore._(owner, this);

  @override
  Future<WallpaperOwner?> readOwner() async =>
      switch (web.window.localStorage.getItem(_ownerKey)) {
        null => null,
        final id => WallpaperOwner.parse(id) ?? WallpaperOwner.nobody,
      };

  @override
  Future<void> writeOwner(WallpaperOwner owner) async =>
      web.window.localStorage.setItem(_ownerKey, owner.id);

  static const _databaseName = 'atermius-wallpaper-v1';
  static const _objectStore = 'images';

  Future<web.IDBDatabase>? _database;

  /// Storage access errors propagate (they are not "no wallpaper"); an
  /// oversized record is returned as-is and rejected by the parser.
  @override
  Future<String?> readSettings() async =>
      web.window.localStorage.getItem(_settingsKey);

  @override
  Future<void> writeSettings(String json) async =>
      web.window.localStorage.setItem(_settingsKey, json);

  @override
  Future<Uint8List?> readImage(String id, {required int maxBytes}) async {
    if (!isValidWallpaperImageId(id)) return null;
    final database = await _open();
    final transaction = database.transaction(_objectStore.toJS, 'readonly');
    final result = await _request(
      transaction.objectStore(_objectStore).get(_imageKey(id).toJS),
    );
    if (result == null || !result.isA<JSUint8Array>()) return null;
    final bytes = (result as JSUint8Array).toDart;
    return bytes.length > maxBytes ? null : bytes;
  }

  @override
  Future<void> writeImage(String id, Uint8List bytes) async {
    if (!isValidWallpaperImageId(id)) throw ArgumentError.value(id, 'id');
    final database = await _open();
    final transaction = database.transaction(_objectStore.toJS, 'readwrite');
    final done = _complete(transaction);
    transaction.objectStore(_objectStore).put(bytes.toJS, _imageKey(id).toJS);
    await done;
  }

  @override
  Future<void> deleteImage(String id) async {
    if (!isValidWallpaperImageId(id)) return;
    final database = await _open();
    final transaction = database.transaction(_objectStore.toJS, 'readwrite');
    final done = _complete(transaction);
    transaction.objectStore(_objectStore).delete(_imageKey(id).toJS);
    await done;
  }

  @override
  Future<void> deleteImagesExcept(String? keepId) async {
    final database = await _open();
    final transaction = database.transaction(_objectStore.toJS, 'readwrite');
    final done = _complete(transaction);
    final store = transaction.objectStore(_objectStore);
    final keys = await _request(store.getAllKeys());
    if (keys != null && keys.isA<JSArray>()) {
      for (final key in (keys as JSArray).toDart) {
        if (key == null || !key.isA<JSString>()) continue;
        final name = (key as JSString).toDart;
        if (!_owns(name)) continue;
        if (keepId != null && name == _imageKey(keepId)) continue;
        store.delete(key);
      }
    }
    await done;
  }

  Future<web.IDBDatabase> _open() {
    if (_parent case final parent?) return parent._open();
    final pending = _database;
    if (pending != null) return pending;
    final completer = Completer<web.IDBDatabase>();
    final request = web.window.indexedDB.open(_databaseName, 1);
    request.onupgradeneeded = ((web.Event _) {
      final database = request.result as web.IDBDatabase;
      if (!database.objectStoreNames.contains(_objectStore)) {
        database.createObjectStore(_objectStore);
      }
    }).toJS;
    request.onsuccess = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.complete(request.result as web.IDBDatabase);
      }
    }).toJS;
    request.onerror = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Wallpaper storage unavailable'));
      }
    }).toJS;
    final future = completer.future;
    _database = future;
    // A failed open may be retried by a later call.
    unawaited(future.then<void>((_) {}, onError: (Object _) => _database = null));
    return future;
  }

  static Future<JSAny?> _request(web.IDBRequest request) {
    final completer = Completer<JSAny?>();
    request.onsuccess = ((web.Event _) => completer.complete(request.result))
        .toJS;
    request.onerror = ((web.Event _) => completer.completeError(
      StateError('Wallpaper storage request failed'),
    )).toJS;
    return completer.future;
  }

  static Future<void> _complete(web.IDBTransaction transaction) {
    final completer = Completer<void>();
    transaction.oncomplete = ((web.Event _) => completer.complete()).toJS;
    void fail(web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Wallpaper storage write failed'));
      }
    }

    transaction.onerror = fail.toJS;
    transaction.onabort = fail.toJS;
    return completer.future;
  }
}

WallpaperStore createWallpaperStore() => BrowserWallpaperStore();

/// Browsers hand picked files over as bytes; there is no path to read.
Future<Uint8List> readWallpaperSourceFile(String path, int maxBytes) =>
    Future<Uint8List>.error(UnsupportedError('No file paths on the web'));
