import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/vault/vault_key_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('retirement waits for each lease and rechecks published keys', () async {
    final archive = Completer<void>();
    final recovery = Completer<void>();
    final repositories = Completer<void>();
    final calls = <String>[];
    final retired = Uint8List.fromList([7]);
    final borrowed = Uint8List.fromList([8]);
    final retained = Uint8List.fromList([9]);
    RepositoryKeys? repository = (vaultId: 'v', buffers: [borrowed, retired]);
    final store = VaultKeyStore(
      repositoryKeys: () => repository,
      waitForArchive: () {
        calls.add('archive');
        return archive.future;
      },
      waitForRecovery: () {
        calls.add('recovery');
        return recovery.future;
      },
      waitForRepositories: (id) {
        calls.add(id);
        return repositories.future;
      },
    );
    store.replace(
      {'v': retired},
      {
        'v': {'1:1': retired, '1:2': retained},
      },
    );
    await store.trackLoad(() async {
      store.replace(
        {'v': retained},
        {
          'v': {'1:2': retained},
        },
      );
    });
    expect(calls, ['archive']);
    archive.complete();
    await pumpEventQueue();
    expect(calls, ['archive', 'recovery']);
    recovery.complete();
    await pumpEventQueue();
    expect(calls, ['archive', 'recovery', 'v']);
    repository = (vaultId: 'v', buffers: [borrowed]);
    expect(retired.single, 7);
    repositories.complete();
    await pumpEventQueue();
    expect(retired.single, 0);
    expect(borrowed.single, 8);
    repository = null;
    store.retryWipe('v');
    await pumpEventQueue();
    expect(borrowed.single, 0);
    expect(retained.single, 9);
    expect(store.detach(), {retained});
    expect(store.active, isEmpty);
    expect(store.byVersion, isEmpty);
  });

  test('failed loads settle barriers but failed drains retain keys', () async {
    final load = Completer<void>();
    final key = Uint8List.fromList([42]);
    final store = VaultKeyStore(
      repositoryKeys: () => null,
      waitForArchive: () async {},
      waitForRecovery: () async {},
      waitForRepositories: (_) async => throw StateError('still busy'),
    );
    store.active['v'] = key;
    final failed = expectLater(
      store.trackLoad(() => load.future),
      throwsStateError,
    );
    store.active.clear();
    var settled = false;
    final barrier = store.waitForLoads().then((_) => settled = true);
    await pumpEventQueue();
    expect(settled, isFalse);
    load.completeError(StateError('scope ended'));
    await failed;
    await barrier;
    await pumpEventQueue();
    expect(store.loadBarriers, isEmpty);
    expect(store.detach(), {key});
    expect(key.single, 42);
  });

  test('a later retirement cannot reuse an earlier drain', () async {
    final drains = <Completer<void>>[];
    final store = VaultKeyStore(
      repositoryKeys: () => null,
      waitForArchive: () async {},
      waitForRecovery: () async {},
      waitForRepositories: (_) {
        final drain = Completer<void>();
        drains.add(drain);
        return drain.future;
      },
    );
    final first = Uint8List.fromList([1]);
    final second = Uint8List.fromList([2]);
    store.active['v'] = first;
    await store.trackLoad(() async {
      store.active['v'] = second;
    });
    await pumpEventQueue();
    await store.trackLoad(() async {
      store.active.clear();
    });
    await pumpEventQueue();
    expect(drains, hasLength(2));
    drains.first.complete();
    await pumpEventQueue();
    expect(first.single, 0);
    expect(second.single, 2);
    drains.last.complete();
    await pumpEventQueue();
    expect(second.single, 0);
    expect(store.detach(), isEmpty);
  });
}
