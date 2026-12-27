import 'dart:convert';
import 'dart:typed_data';

import '../api/api_client.dart' show VaultDescriptor;
import '../domain/models.dart';
import '../domain/shell_history_record.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';
import '../sync/sync_repository.dart';
import 'encrypted_shell_history_repository.dart';
import 'shell_history_storage.dart';

typedef _Choice = ({ShellHistoryScope owner, String vaultId, int selection});

/// Opt-in is specific to a server, login, device and selected Vault. Writes
/// are serialized across live events and backfill so both can use the local
/// entry ID without racing a duplicate create.
class ShellHistorySync {
  ShellHistorySync({
    required this.storage,
    required this.preferences,
    required this.vault,
    required this.selection,
    required this.repository,
    required this.vaultKey,
    required this.hosts,
    required this.reload,
    required this.scheduleSync,
    required this.changed,
  });

  final ShellHistoryStorage storage;
  final ClientSecureStore preferences;
  final VaultDescriptor? Function() vault;
  final int Function() selection;
  final SyncRepository? Function() repository;
  final Uint8List? Function(String vaultId) vaultKey;
  final Iterable<HostRecord> hosts;
  final Future<void> Function() reload;
  final void Function() scheduleSync;
  final void Function() changed;

  int _revision = 0;
  _Choice? _enabledFor;
  _Choice? _enablingFor;
  _Choice? _changing;
  Future<void> _writes = Future.value();
  Future<void> _changes = Future.value();
  Future<void>? _disabling;

  /// Lock must let an accepted opt-out remove uncommitted history before
  /// retiring the original device and Vault key.
  Future<void>? get pendingOptOut => _disabling;

  _Choice? get _choice {
    final id = vault()?.id;
    final owner = storage.scope();
    if (id == null ||
        owner.baseUrl == null ||
        owner.accountId == null ||
        owner.identity == null) {
      return null;
    }
    return (owner: owner, vaultId: id, selection: selection());
  }

  bool get enabled =>
      storage.available() && _enabledFor != null && _enabledFor == _choice;

  void reset() {
    ++_revision;
    _enabledFor = null;
    _enablingFor = null;
    _changing = null;
  }

  Future<void> load({bool Function()? isCurrent}) async {
    if (isCurrent != null && !isCurrent()) return;
    final target = _choice;
    if (target == null) {
      reset();
      return;
    }
    if (_changing == target) return;
    // During unlock the controller hydrates preferences while still locked.
    // Only the guarded load that started in this state may finish there.
    final available = storage.available();
    if (!available && isCurrent == null) return;
    final revision = ++_revision;
    _enablingFor = null;
    _changing = null;
    var optedIn = false;
    try {
      final disabling = _disabling;
      if (disabling != null) {
        await disabling;
        if (_revision != revision || _choice != target) return;
      }
      optedIn = await preferences.terminalHistorySyncEnabled(
        baseUrl: target.owner.baseUrl!,
        accountId: target.owner.accountId!,
        deviceId: target.owner.identity!.deviceId,
        vaultId: target.vaultId,
      );
    } on Object {
      // A keychain failure must fail closed without blocking unlock.
    }
    if (_revision != revision ||
        _choice != target ||
        storage.available() != available ||
        (isCurrent != null && !isCurrent())) {
      return;
    }
    _enabledFor = optedIn ? target : null;
    changed();
  }

  bool _writable(_Choice target, SyncRepository repo) {
    final active = vault();
    return storage.available() &&
        target == _choice &&
        identical(repository(), repo) &&
        target.vaultId == repo.vaultId &&
        identical(target.owner.identity, repo.identity) &&
        (repo.accountId == null || repo.accountId == target.owner.accountId) &&
        repo.canWrite &&
        !repo.deletionPending &&
        active?.canWrite == true &&
        active?.status == 'active';
  }

  Future<void> setEnabled(bool value) async {
    final target = _choice;
    if (target == null || !storage.available()) {
      throw StateError(currentL10n.chooseAndUnlockAVaultFirst);
    }
    final repo = repository();
    if (value && (repo == null || !_writable(target, repo))) {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly6);
    }
    final revision = ++_revision;
    _changing = target;
    _enablingFor = value ? target : null;
    if (!value) _enabledFor = null;
    // Serialize durable choices. Opt-out closes the in-memory gate now,
    // including while an earlier opt-in is awaiting a keychain write.
    final next = _changes.then(
      (_) => value ? _enable(target, repo!, revision) : _disable(target, repo),
    );
    _changes = next.then<void>((_) {}, onError: (Object _) {});
    if (!value) {
      _disabling = _changes;
      changed();
    }
    try {
      await next;
    } finally {
      if (_revision == revision) {
        _changing = null;
        _enablingFor = null;
      }
    }
  }

  Future<void> _saveChoice(_Choice target, bool enabled) =>
      preferences.setTerminalHistorySyncEnabled(
        baseUrl: target.owner.baseUrl!,
        accountId: target.owner.accountId!,
        deviceId: target.owner.identity!.deviceId,
        vaultId: target.vaultId,
        enabled: enabled,
      );

  Future<void> _enable(
    _Choice target,
    SyncRepository repo,
    int revision,
  ) async {
    void check() {
      if (_revision != revision || !_writable(target, repo)) {
        throw StateError(currentL10n.theVaultWasSwitchedCommandHistory);
      }
    }

    check();
    final local = storage.open();
    if (local == null) {
      throw StateError(currentL10n.thisDevicesEncryptedHistoryRepositoryIsnt);
    }
    try {
      final eligible = hosts.map((host) => host.id).toSet();
      final entries = await local.load();
      check();
      for (final entry in entries) {
        if (!eligible.contains(entry.hostId)) continue;
        await _enqueue(target, repo, entry);
        check();
      }
      await _writes;
      check();
      await _saveChoice(target, true);
      check();
      _enabledFor = target;
      _enablingFor = null;
      await reload();
      if (_revision != revision || !_writable(target, repo)) return;
      scheduleSync();
      changed();
    } finally {
      local.close();
    }
  }

  Future<void> _disable(_Choice target, SyncRepository? repo) async {
    // Revocation is for the original durable namespace, even when the UI
    // locks before this queued operation starts. Reads still require ownership.
    bool sameDevice() => storage.scope() == target.owner;
    Object? preferenceError;
    StackTrace? preferenceStack;
    try {
      await _saveChoice(target, false);
    } on Object catch (error, stackTrace) {
      preferenceError = error;
      preferenceStack = stackTrace;
    }
    // Even a failed preference write must not leave queued history behind.
    if (sameDevice()) await _writes;
    final id = target.vaultId;
    final key = sameDevice() ? vaultKey(id) : null;
    if (key != null) {
      final source = repo?.vaultId == id ? repo : null;
      final pending = await storage.database.allPendingOperations(
        id,
        instanceId: source?.instanceId,
        serverSpaceId: source?.serverSpaceId,
      );
      final identity = target.owner.identity!;
      bool current() => sameDevice() && identical(vaultKey(id), key);
      void requireOwner() {
        if (!current()) {
          throw StateError(currentL10n.thePendingCommandHistoryCouldntBe);
        }
      }

      requireOwner();
      for (final operation in pending) {
        requireOwner();
        if (operation.status != 'queued') continue;
        final dynamic envelope;
        try {
          envelope = jsonDecode(operation.envelopeJson);
        } on Object {
          continue;
        }
        if (envelope is! Map || envelope['header'] is! Map) continue;
        final header = envelope['header'] as Map;
        if (header['device_id'] != identity.deviceId ||
            header['operation'] != 'create' ||
            header['vault_id'] != id ||
            header['record_id'] != operation.recordId) {
          continue;
        }
        final Map<String, dynamic> plaintext;
        try {
          plaintext = await storage.crypto.decryptRecord(
            vaultKey: key,
            envelope: Map<String, dynamic>.from(envelope),
            authorPublicKey: identity.signing.publicKey,
          );
        } on Object catch (_, stackTrace) {
          preferenceError = StateError(
            currentL10n.thePendingVaultRecordsCouldntBe,
          );
          preferenceStack = stackTrace;
          break;
        }
        requireOwner();
        if (plaintext['type'] != 'shellHistory') continue;
        await storage.database.discardQueuedCreateOperationIfUncommitted(
          vaultId: id,
          recordId: operation.recordId,
          instanceId: source?.instanceId,
          serverSpaceId: source?.serverSpaceId,
        );
      }
    } else if (preferenceError == null) {
      preferenceError = StateError(
        currentL10n.thePendingCommandHistoryCouldntBe,
      );
      preferenceStack = StackTrace.current;
    }
    if (preferenceError != null) {
      Error.throwWithStackTrace(preferenceError, preferenceStack!);
    }
  }

  Future<void> recorded(
    String vaultId,
    DecryptedShellHistoryEntry entry,
  ) async {
    final target = _choice;
    final repo = repository();
    if (target == null ||
        target.vaultId != vaultId ||
        repo == null ||
        !_accepting(target)) {
      return;
    }
    await _enqueue(target, repo, entry);
  }

  bool _accepting(_Choice target) =>
      _enabledFor == target || _enablingFor == target;

  Future<void> _enqueue(
    _Choice target,
    SyncRepository repo,
    DecryptedShellHistoryEntry entry,
  ) {
    bool current() =>
        _accepting(target) &&
        _writable(target, repo) &&
        hosts.any((host) => host.id == entry.hostId);
    final next = _writes.then((_) async {
      if (!current()) return;
      final cached = await storage.database.cachedEnvelope(
        target.vaultId,
        entry.entryId,
        instanceId: repo.instanceId,
        serverSpaceId: repo.serverSpaceId,
      );
      if (cached != null || !current()) return;
      final pending = await storage.database.allPendingOperations(
        target.vaultId,
        instanceId: repo.instanceId,
        serverSpaceId: repo.serverSpaceId,
      );
      if (pending.any((item) => item.recordId == entry.entryId) || !current()) {
        return;
      }
      final record = ShellHistoryRecord(
        id: entry.entryId,
        hostRecordId: entry.hostId,
        command: entry.command,
        exitStatus: entry.exitStatus,
        startedAtMs: entry.startedAt.millisecondsSinceEpoch,
        completedAtMs: entry.completedAt.millisecondsSinceEpoch,
        sourceDeviceId: target.owner.identity!.deviceId,
      );
      await repo.saveRecord(
        recordId: record.id,
        plaintext: record.toJson(),
        operation: 'create',
      );
      if (current()) scheduleSync();
    });
    _writes = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
}
