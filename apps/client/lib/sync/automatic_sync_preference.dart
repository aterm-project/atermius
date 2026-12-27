import '../storage/sync_preference_store.dart';

/// Load state of the device-local "Automatic sync" choice.
enum AutomaticSyncPreferenceState {
  /// Not read yet; automatic transfer stays inactive.
  loading,

  /// Stored choice (or the default when none exists) is in effect.
  ready,

  /// A stored choice exists but could not be read. Automatic transfer stays
  /// inactive so an earlier "off" is never overridden by the default.
  readFailed,
}

/// Applies this device's choice before notifying observers. A persistent
/// store starts closed until read, so a previous opt-out is never bypassed.
class AutomaticSyncPreference {
  AutomaticSyncPreference({
    SyncPreferenceStore? store,
    required this.applyGate,
    required this.onChanged,
  }) : _store = store ?? MemorySyncPreferenceStore(),
       state = store == null
           ? AutomaticSyncPreferenceState.ready
           : AutomaticSyncPreferenceState.loading;

  final SyncPreferenceStore _store;
  final void Function(bool) applyGate;
  final void Function() onChanged;
  AutomaticSyncPreferenceState state;
  bool enabled = true;
  bool saving = false;
  bool saveFailed = false;
  bool get active => state == AutomaticSyncPreferenceState.ready && enabled;

  int _revision = 0;
  Future<void> _writes = Future<void>.value();
  bool _disposed = false;

  void dispose() => _disposed = true;

  void _publish() {
    applyGate(active);
    onChanged();
  }

  Future<void> load() async {
    if (_disposed) return;
    final revision = ++_revision;
    if (state != AutomaticSyncPreferenceState.loading) {
      state = AutomaticSyncPreferenceState.loading;
      _publish();
    }
    bool? stored;
    var failed = false;
    try {
      stored = await _store.readAutomaticSync();
    } on Object {
      failed = true;
    }
    // An explicit user choice made while the read was in flight wins.
    if (_disposed || revision != _revision) {
      return;
    }
    if (failed) {
      state = AutomaticSyncPreferenceState.readFailed;
    } else {
      enabled = stored ?? true;
      state = AutomaticSyncPreferenceState.ready;
    }
    _publish();
  }

  /// Stores and applies this device's automatic sync choice. The choice takes
  /// effect immediately for this session (turning it off stops automatic
  /// transfer even if storing fails); queued encrypted edits stay in the
  /// outbox either way. Writes are serialized so the stored value always
  /// matches the latest choice. Returns whether the latest choice was stored.
  Future<bool> setEnabled(bool enabled) async {
    if (_disposed) return false;
    final revision = ++_revision;
    this.enabled = enabled;
    state = AutomaticSyncPreferenceState.ready;
    saving = true;
    saveFailed = false;
    _publish();
    final write = _writes.then((_) => _store.writeAutomaticSync(enabled));
    _writes = write.then<void>((_) {}, onError: (Object _) {});
    var stored = true;
    try {
      await write;
    } on Object {
      stored = false;
    }
    if (_disposed || revision != _revision) {
      return stored;
    }
    saving = false;
    saveFailed = !stored;
    onChanged();
    return stored;
  }

  /// Retries whatever failed last: re-reads an unreadable stored choice, or
  /// re-stores the current choice after a failed save.
  Future<void> retry() async {
    if (_disposed) return;
    if (state == AutomaticSyncPreferenceState.readFailed) {
      await load();
    } else if (saveFailed && !saving) {
      await setEnabled(enabled);
    }
  }
}
