import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/terminal/encrypted_shell_history_repository.dart';
import 'package:aterm_client/terminal/shell_history_storage.dart';
import 'package:aterm_client/terminal/shell_history_sync.dart';
import 'package:flutter_test/flutter_test.dart';

const _vault = VaultDescriptor(
  id: 'vault',
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
);
const _host = HostRecord(
  id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  name: 'Host',
  address: 'host.invalid',
);
final _entry = DecryptedShellHistoryEntry(
  entryId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  hostId: _host.id,
  command: 'echo example',
  exitStatus: 0,
  startedAt: DateTime.utc(2026),
  completedAt: DateTime.utc(2026, 1, 2),
);

class _Identity extends Fake implements DeviceIdentity {
  @override
  String get deviceId => 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
}

class _Crypto extends Fake implements VaultCrypto {}

class _Preferences extends Fake implements ClientSecureStore {
  final writes = <bool>[];
  final writing = Completer<void>();
  Completer<void>? delayWrite;
  Completer<bool>? delayRead;
  bool fail = false;

  @override
  Future<bool> terminalHistorySyncEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required String vaultId,
  }) async {
    if (fail) throw StateError('unavailable');
    return delayRead?.future ?? Future.value(true);
  }

  @override
  Future<void> setTerminalHistorySyncEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required String vaultId,
    required bool enabled,
  }) async {
    writes.add(enabled);
    if (!writing.isCompleted) writing.complete();
    await delayWrite?.future;
    if (fail) throw StateError('unavailable');
  }
}

class _Rows extends Fake implements ClientDatabase {
  final checking = Completer<void>();
  Completer<void>? delayCheck;
  int reads = 0;

  @override
  Future<List<TerminalHistoryCiphertextEntry>>
  terminalHistoryCiphertextEntries({
    required String serverNamespace,
    required String accountId,
    required String deviceId,
  }) async => const [];

  @override
  Future<EncryptedRecord?> cachedEnvelope(
    String vaultId,
    String recordId, {
    String? instanceId,
    String? serverSpaceId,
  }) async {
    if (!checking.isCompleted) checking.complete();
    await delayCheck?.future;
    return null;
  }

  @override
  Future<List<PendingOperation>> allPendingOperations(
    String vaultId, {
    String? instanceId,
    String? serverSpaceId,
  }) async {
    reads++;
    return const [];
  }
}

class _Outbox extends Fake implements SyncRepository {
  @override
  final identity = _Identity();
  @override
  String get vaultId => _vault.id;
  @override
  String get accountId => 'account';
  @override
  String get serverSpaceId => 'space';
  @override
  String get instanceId => 'instance';
  @override
  bool canWrite = true;
  @override
  bool deletionPending = false;
  final created = <Map<String, Object?>>[];

  @override
  Future<Map<String, Object?>> saveRecord({
    required String recordId,
    required Map<String, Object?> plaintext,
    String? baseRevisionId,
    String? expectedCachedHeadRevisionId,
    Map<String, String>? expectedVaultHeadRevisionIds,
    bool preserveOutboxChain = false,
    String operation = 'create',
    bool cleanupAttachmentJobsOnDelete = false,
  }) async {
    expect(operation, 'create');
    created.add(plaintext);
    return plaintext;
  }
}

void main() {
  late _Preferences preferences;
  late _Rows rows;
  late _Outbox outbox;
  late ShellHistorySync sync;
  String? account;
  final hosts = <HostRecord>[];
  final key = Uint8List(32);
  var unlocked = true;
  var login = 0, selection = 0, changes = 0, schedules = 0, reloads = 0;

  setUp(() {
    preferences = _Preferences();
    rows = _Rows();
    outbox = _Outbox();
    account = 'account';
    hosts
      ..clear()
      ..add(_host);
    unlocked = true;
    changes = schedules = reloads = 0;
    sync = ShellHistorySync(
      storage: ShellHistoryStorage(
        database: rows,
        crypto: _Crypto(),
        scope: () => (
          login: login,
          accountId: account,
          baseUrl: 'https://history.invalid',
          identity: outbox.identity,
        ),
        available: () => unlocked,
      ),
      vault: () => _vault,
      selection: () => selection,
      repository: () => outbox,
      vaultKey: (_) => key,
      hosts: hosts,
      preferences: preferences,
      reload: () async {
        reloads++;
      },
      scheduleSync: () => schedules++,
      changed: () => changes++,
    );
  });

  test('a missing session or unreadable preference fails closed', () async {
    account = null;
    await sync.load();
    expect(sync.enabled, isFalse);
    await expectLater(sync.setEnabled(true), throwsStateError);
    account = 'account';
    await sync.load();
    expect(sync.enabled, isTrue);
    preferences.fail = true;
    await sync.load();
    expect(sync.enabled, isFalse);
    await sync.recorded(_vault.id, _entry);
    expect(outbox.created, isEmpty);
  });

  test(
    'lock rejects stale reads but guarded unlock can restore a preference',
    () async {
      final read = preferences.delayRead = Completer<bool>();
      final pending = sync.load(isCurrent: () => true);
      unlocked = false;
      read.complete(true);
      await pending;
      expect(changes, 0);
      await sync.load(isCurrent: () => true);
      expect(sync.enabled, isFalse);
      unlocked = true;
      expect(sync.enabled, isTrue);
      selection++;
      expect(sync.enabled, isFalse);
    },
  );

  test('newer choice wins over an in-flight preference read', () async {
    final read = preferences.delayRead = Completer<bool>();
    final pending = sync.load();
    await sync.setEnabled(false);
    read.complete(true);
    await pending;
    expect(sync.enabled, isFalse);
    expect(changes, 1);
    expect(preferences.writes, [false]);
  });

  test(
    'a lock between opt-out and its queued write cannot revive history',
    () async {
      await sync.load();
      final disabling = sync.setEnabled(false);
      unlocked = false;
      await disabling;
      expect(preferences.writes, [false]);
      expect(rows.reads, 1);
      expect(sync.enabled, isFalse);
    },
  );

  test(
    'opt-out records the original choice and reports lost access to the queue',
    () async {
      final wait = preferences.delayWrite = Completer<void>();
      final disabling = sync.setEnabled(false);
      await preferences.writing.future;
      login++;
      sync.reset();
      wait.complete();
      await expectLater(disabling, throwsStateError);
      expect(preferences.writes, [false]);
      expect(rows.reads, 0);
      expect(sync.enabled, isFalse);
    },
  );

  test('opt-out closes the gate even if storing it fails', () async {
    await sync.load();
    preferences.fail = true;
    final pending = sync.setEnabled(false);
    expect(sync.enabled, isFalse);
    await expectLater(pending, throwsStateError);
    expect(rows.reads, 1);
    expect(sync.enabled, isFalse);
  });

  test('interleaved choices cannot resurrect a superseded opt-in', () async {
    final wait = preferences.delayWrite = Completer<void>();
    final enabling = expectLater(sync.setEnabled(true), throwsStateError);
    await preferences.writing.future;
    final disabling = sync.setEnabled(false);
    wait.complete();
    await enabling;
    await disabling;
    expect(sync.enabled, isFalse);
    expect(preferences.writes, [true, false]);
    expect(reloads, 0);
    expect(schedules, 0);
  });

  test('logout invalidates a delayed opt-in even for another login with the same IDs', () async {
    final wait = preferences.delayWrite = Completer<void>();
    final enabling = expectLater(sync.setEnabled(true), throwsStateError);
    await preferences.writing.future;
    login++;
    wait.complete();
    await enabling;
    expect(sync.enabled, isFalse);
    expect([changes, reloads, schedules], [0, 0, 0]);
  });

  test(
    'only the current writable vault and host receive new records',
    () async {
      await sync.load();
      await sync.recorded('another', _entry);
      outbox.deletionPending = true;
      await sync.recorded(_vault.id, _entry);
      outbox.deletionPending = false;
      hosts.clear();
      await sync.recorded(_vault.id, _entry);
      hosts.add(_host);
      await sync.recorded(_vault.id, _entry);
      expect(outbox.created.single['id'], _entry.entryId);
      expect(
        outbox.created.single['source_device_id'],
        outbox.identity.deviceId,
      );
      expect(schedules, 1);
      sync.reset();
      await sync.recorded(_vault.id, _entry);
      expect(outbox.created, hasLength(1));
    },
  );

  test(
    'an account change during deduplication invalidates queued writes',
    () async {
      await sync.load();
      final wait = rows.delayCheck = Completer<void>();
      final first = sync.recorded(_vault.id, _entry);
      final second = sync.recorded(_vault.id, _entry);
      await rows.checking.future;
      account = 'other';
      wait.complete();
      await Future.wait([first, second]);
      expect(outbox.created, isEmpty);
      expect(schedules, 0);
      expect(sync.enabled, isFalse);
    },
  );
}
