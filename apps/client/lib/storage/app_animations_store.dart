import 'app_animations_store_native.dart'
    if (dart.library.js_interop) 'app_animations_store_web.dart'
    as platform;

/// Device-local choice of the app's animations: on (`1`) or off (`0`). No
/// value means the default for this computer (see AppAnimationsController).
///
/// A single non-secret flag outside the Vault and profile stores, readable by
/// every window before anything is unlocked; never synced, exported or backed
/// up.
abstract interface class AppAnimationsStore {
  Future<String?> read();

  Future<void> write(String value);
}

AppAnimationsStore createAppAnimationsStore() =>
    platform.createAppAnimationsStore();

/// In-memory store for tests.
class MemoryAppAnimationsStore implements AppAnimationsStore {
  MemoryAppAnimationsStore([this.value]);

  String? value;
  int writes = 0;
  Object? failWith;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async {
    writes++;
    if (failWith case final error?) throw error;
    this.value = value;
  }
}
