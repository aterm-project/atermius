import 'dart:async';

import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/auth/session_startup.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/offline_host_directory.dart';
import 'package:aterm_client/storage/offline_host_directory_cache.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';

const _base = 'https://example.test';
const _alice = SessionResumeHint(
  username: 'alice',
  accountId: 'a',
  deviceId: 'd',
);
const _bob = SessionResumeHint(username: 'bob', accountId: 'b', deviceId: 'd');

class _Lock implements SessionRefreshLock {
  Future<void> _tail = Future.value();

  @override
  Future<T> run<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }
}

class _Store extends ClientSecureStore {
  SessionResumeHint owner = _alice;
  String token = 'refresh';
  String? stored;
  int saves = 0;
  int clears = 0;
  Future<void>? readGate;
  Future<void>? saveGate;
  void Function()? onSave;

  @override
  Future<String?> deviceAccountId(String baseUrl) async => owner.accountId;

  @override
  Future<SessionResumeHint?> sessionResumeHint(String baseUrl) async => owner;

  @override
  Future<SessionSnapshotRead> readSessionSnapshot(
    String baseUrl,
    String username,
    String deviceId,
  ) async => SessionSnapshotRead.ready(
    SessionCredentials(
      accountId: username == 'alice' ? 'a' : 'b',
      deviceId: deviceId,
      accessToken: 'access',
      refreshToken: token,
      accessExpiresAt: DateTime.utc(2030),
    ),
  );

  @override
  Future<OfflineHostDirectory?> offlineHosts(String baseUrl) async {
    final data = stored;
    await readGate;
    return data == null ? null : OfflineHostDirectory.decode(data);
  }

  @override
  Future<void> saveOfflineHosts(
    String baseUrl, {
    required Map<String, Object> binding,
    required String signingPublicKey,
    required String directory,
  }) async {
    onSave?.call();
    await saveGate;
    saves++;
    stored = directory;
  }

  @override
  Future<void> clearOfflineHosts(String baseUrl) async {
    clears++;
    stored = null;
  }
}

void main() {
  late _Store store;
  late OfflineHostDirectoryCache cache;

  setUp(() {
    store = _Store();
    cache = OfflineHostDirectoryCache(store, _Lock());
  });

  Future<void> write(
    String? name, {
    SessionResumeHint hint = _alice,
    Future<void>? gate,
    bool Function()? current,
    bool force = false,
  }) => cache.write(
    baseUrl: _base,
    hint: hint,
    refreshToken: 'refresh',
    signingPublicKey: 'pinned',
    scope: 'vault',
    vaultName: 'Personal',
    hosts: [
      if (name != null)
        HostRecord(
          id: 'host',
          name: name,
          address: 'gateway.test',
          username: 'secret-login',
          credentialId: 'secret-id',
        ),
    ],
    binding: () async {
      await gate;
      return {'account_id': hint.accountId, 'device_id': hint.deviceId};
    },
    isCurrent: current ?? () => true,
    force: force,
  );

  test(
    'only display fields survive edits, deduplication and deletion',
    () async {
      await write('Gateway');
      expect(store.stored, isNot(contains('secret')));
      await write('Gateway');
      expect(store.saves, 1);
      await write('Gateway', force: true);
      expect(store.saves, 2);
      await write('Edited');
      await cache.read(_base, () {});
      expect(cache.visible?.hosts.single.name, 'Edited');
      cache.hide();
      expect(cache.visible, isNull);
      await write(null);
      expect(store.stored, isNull);
      expect(store.clears, 1);
    },
  );

  test('recovery or another read supersedes delayed offline startup', () async {
    await write('Old');
    var notifications = 0;
    final gate = Completer<void>();
    store.readGate = gate.future;
    final old = cache.read(_base, () => notifications++);
    store.readGate = null;
    await write('New');
    await cache.read(_base, () => notifications++);
    gate.complete();
    await old;
    expect(cache.visible?.hosts.single.name, 'New');
    expect(notifications, 1);
    final retry = cache.read(_base, () => notifications++);
    cache.hide();
    await retry;
    expect(cache.visible, isNull);
    expect(notifications, 1);
  });

  test('locking retires pending reads and writes across unlock', () async {
    await write('Old');
    final gate = Completer<void>();
    store.readGate = gate.future;
    final read = cache.read(_base, () => fail('retired read'));
    final lateWrite = write(null, gate: gate.future);
    cache.invalidate();
    gate.complete();
    await Future.wait([read, lateWrite]);
    expect(cache.visible, isNull);
    expect(store.clears, 0);
    await write('Old');
    expect(store.saves, 2);
  });

  test(
    'a new account supersedes pending edits and old login cleanup',
    () async {
      final gate = Completer<void>();
      final lateWrite = write('Old', gate: gate.future);
      await pumpEventQueue();
      store.owner = _bob;
      await write('New', hint: _bob);
      gate.complete();
      await lateWrite;
      await write(null);
      await cache.discard(_base, _alice, 'refresh', isCurrent: () => true);
      expect(store.saves, 1);
      expect(store.clears, 0);
      expect(store.stored, contains('New'));
    },
  );

  test(
    'stale workspace and rotated session cannot clear the directory',
    () async {
      await write('Original');
      var active = true;
      final removed = write(null, current: () => active);
      active = false;
      await removed;
      store.token = 'rotated';
      await write(null);
      await cache.discard(_base, _alice, 'refresh', isCurrent: () => true);
      expect(store.clears, 0);
      await cache.discard(_base, _alice, 'rotated', isCurrent: () => true);
      expect(store.clears, 1);
    },
  );

  test('undo during storage I/O restores the original directory', () async {
    await write('Original');
    final gate = Completer<void>();
    final started = Completer<void>();
    store.saveGate = gate.future;
    store.onSave = started.complete;
    final edit = write('Changed');
    await started.future;
    store.onSave = null;
    final undo = write('Original');
    await pumpEventQueue();
    gate.complete();
    await Future.wait([edit, undo]);
    expect(store.saves, 3);
    expect(store.stored, contains('Original'));
  });
}
