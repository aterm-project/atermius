import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/auth/retired_workspace_secrets.dart';
import 'package:aterm_client/auth/session_exit.dart';
import 'package:aterm_client/crypto/account_recovery_crypto.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/vault/repository_retirement.dart';
import 'package:flutter_test/flutter_test.dart';

class _Reader extends Fake implements SyncRepository {
  _Reader(this.vaultId);
  @override
  final String vaultId;
  final done = Completer<void>();
  int calls = 0;
  @override
  Future<void> retireAndWaitForKeyOperations() {
    calls++;
    return done.future;
  }
}

class _Device extends Fake implements DeviceIdentity {
  int calls = 0;
  @override
  void dispose() => calls++;
}

class _Recovery extends Fake implements RecoveryIdentity {
  int calls = 0;
  @override
  void dispose() {
    calls++;
    throw StateError('platform release error');
  }
}

void main() {
  test('retirement waits for all previous readers of a Vault, including late arrivals', () async {
    final completed = <String>[];
    final registry = RepositoryRetirement(completed.add);
    final first = _Reader('a');
    final other = _Reader('b');
    final last = _Reader('a');
    final retiring = registry.retire(first);
    expect(registry.retire(first), same(retiring));
    expect(first.calls, 1);
    unawaited(registry.retire(other));
    var released = false;
    final draining = registry.wait(vaultId: 'a')..then((_) => released = true);
    unawaited(registry.retire(last));
    first.done.complete();
    await retiring;
    await pumpEventQueue();
    expect(released, isFalse);
    last.done.complete();
    await draining;
    expect(released, isTrue);
    expect(completed, ['a', 'a']);
    expect(registry.isEmpty, isFalse);
    other.done.complete();
    await registry.wait();
    expect(completed, ['a', 'a', 'b']);
    expect(registry.isEmpty, isTrue);
  });

  test(
    'a failed repository drain remains a barrier to every attempted wipe',
    () async {
      final reader = _Reader('a');
      final registry = RepositoryRetirement(
        (_) => fail('reader still owns keys'),
      );
      final bytes = Uint8List.fromList([1, 2, 3]);
      final secrets = RetiredWorkspaceSecrets(
        vaultKeys: {bytes},
        accountKey: null,
        device: null,
        recovery: null,
      );
      unawaited(registry.retire(reader));
      final release = expectLater(
        secrets.releaseAfter(drains: registry.pending, jobs: const []),
        throwsStateError,
      );
      reader.done.completeError(StateError('lost drain barrier'));
      await release;
      await expectLater(registry.wait(), throwsStateError);
      await expectLater(registry.retire(reader), throwsStateError);
      expect(reader.calls, 1);
      expect(bytes, [1, 2, 3]);
      expect(registry.isEmpty, isFalse);
    },
  );

  test('failed best-effort work settles before keys and both identities retire once', () async {
    final account = Uint8List.fromList([1, 2, 3]);
    final vault = Uint8List.fromList([4, 5, 6]);
    final device = _Device();
    final recovery = _Recovery();
    final secrets = RetiredWorkspaceSecrets(
      vaultKeys: {vault},
      accountKey: account,
      device: device,
      recovery: recovery,
    );
    final job = Completer<void>();
    final drained = Completer<void>();
    final release = secrets.releaseAfter(
      drains: [drained.future],
      jobs: [job.future],
    );
    drained.complete();
    await pumpEventQueue();
    expect(account, [1, 2, 3]);
    expect(vault, [4, 5, 6]);
    expect(device.calls, 0);
    job.completeError(StateError('socket already closed'));
    await release;
    secrets.wipe();
    expect(account, [0, 0, 0]);
    expect(vault, [0, 0, 0]);
    expect(device.calls, 1);
    expect(recovery.calls, 1);
  });

  test('a login owns its operation across reentry and replacement', () async {
    final operations = SessionOperation<void>();
    final original = Object();
    final replacement = Object();
    final first = Completer<void>();
    final next = Completer<void>();
    late Future<void> reentry;
    final started = operations.run(original, () {
      reentry = operations.run(original, () => fail('duplicate operation'));
      return first.future;
    });
    expect(reentry, same(started));
    final active = operations.run(replacement, () => next.future);
    first.complete();
    await started;
    expect(operations.active(original), isNull);
    expect(operations.active(replacement), same(active));
    next.complete();
    await active;
    expect(operations.active(replacement), isNull);
  });

  test(
    'failed sign-out propagates to both callers and permits a retry',
    () async {
      final operations = SessionOperation<void>();
      final login = Object();
      final result = operations.run(login, () => throw StateError('remote'));
      expect(operations.run(login, () => fail('duplicate')), same(result));
      await expectLater(result, throwsStateError);
      var retried = false;
      await operations.run(login, () async {
        retried = true;
      });
      expect(retried, isTrue);
    },
  );
}
