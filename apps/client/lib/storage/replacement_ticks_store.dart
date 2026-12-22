import 'replacement_ticks_store_native.dart'
    if (dart.library.js_interop) 'replacement_ticks_store_web.dart'
    as platform;

/// Which credentials the user ticked as replaced, as one JSON object. Record,
/// Vault and account IDs only.
///
/// A small file outside the Vault and profile stores; never synced, exported
/// or backed up.
abstract interface class ReplacementTicksStore {
  Future<String?> read();

  Future<void> write(String value);
}

ReplacementTicksStore createReplacementTicksStore() =>
    platform.createReplacementTicksStore();

/// In-memory store for tests.
class MemoryReplacementTicksStore implements ReplacementTicksStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async => this.value = value;
}
