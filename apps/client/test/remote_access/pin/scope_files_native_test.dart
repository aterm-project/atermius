// Native scope files (design §16): 0700 directory, 0600 files, atomic
// writes, symlink refusal and the cross-instance `pin` lock.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/pin/pin_authority.dart';
import 'package:aterm_client/remote_access/pin/pin_store.dart';
import 'package:aterm_client/remote_access/storage/file_lock_names.dart';
import 'package:aterm_client/remote_access/storage/scope.dart';
import 'package:aterm_client/remote_access/storage/scope_files_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';

import '../crypto/support/harness.dart';

void main() {
  late Directory root;
  late RemoteAccessScope scope;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ra-scope-');
    scope = RemoteAccessScope(
      serverSpaceId: testServerSpace,
      accountId: testAccountId,
      deviceId: testTargetId,
    );
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  String mode(String path) {
    final stat = FileStat.statSync(path);
    return (stat.mode & 0x1ff).toRadixString(8);
  }

  test('the scope directory is 0700 and files are 0600', () async {
    final files = openRemoteScopeFiles(scope: scope, appSupportPath: root.path);
    expect(files.path, p.join(root.path, 'remote-access-v1', scope.hash));
    await files.writeJson(RemoteScopeFile.pin, {'v': 1});
    if (!Platform.isWindows) {
      expect(mode(files.path!), '700');
      expect(mode(p.dirname(files.path!)), '700');
      expect(mode(p.join(files.path!, RemoteScopeFile.pin)), '600');
    }
    expect(await files.readJson(RemoteScopeFile.pin), {'v': 1});
    expect(await files.exists(RemoteScopeFile.pin), isTrue);
    await files.delete(RemoteScopeFile.pin);
    expect(await files.exists(RemoteScopeFile.pin), isFalse);
    // No temporary files are left behind.
    expect(
      Directory(files.path!).listSync().map((e) => p.basename(e.path)),
      isNot(contains(startsWith('pin.json.tmp'))),
    );
  });

  test('symlinks, oversize and malformed files are not read', () async {
    final files = openRemoteScopeFiles(scope: scope, appSupportPath: root.path);
    await files.writeJson(RemoteScopeFile.settings, {'v': 1});
    final dir = files.path!;
    final outside = File(p.join(root.path, 'outside.json'))
      ..writeAsStringSync('{"v":1,"device_id":"x"}');
    if (!Platform.isWindows) {
      Link(p.join(dir, RemoteScopeFile.peers)).createSync(outside.path);
      expect(await files.readJson(RemoteScopeFile.peers), isNull);
    }
    File(p.join(dir, RemoteScopeFile.guard)).writeAsStringSync('[1]');
    expect(await files.readJson(RemoteScopeFile.guard), isNull);
    File(p.join(dir, RemoteScopeFile.guard)).writeAsStringSync('x' * 100);
    expect(await files.readJson(RemoteScopeFile.guard, maxBytes: 10), isNull);
  });

  test('the pin lock serializes two instances of the same directory', () async {
    final a = openRemoteScopeFiles(scope: scope, appSupportPath: root.path);
    final b = openRemoteScopeFiles(scope: scope, appSupportPath: root.path);
    final order = <String>[];
    // Each instance prepares the directory asynchronously before locking.
    // Establish who holds the lock before testing the other writer.
    final entered = Completer<void>();
    final first = a.locked(RemoteLockName.pin, () async {
      order.add('a start');
      entered.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      order.add('a end');
    });
    await entered.future.timeout(const Duration(seconds: 5));
    final second = b.locked(RemoteLockName.pin, () async {
      order.add('b start');
      order.add('b end');
    });
    await Future.wait([first, second]);
    expect(order, ['a start', 'a end', 'b start', 'b end']);
  });

  test('watch reports changes made by another instance', () async {
    final a = openRemoteScopeFiles(scope: scope, appSupportPath: root.path);
    final b = openRemoteScopeFiles(scope: scope, appSupportPath: root.path);
    await a.writeJson(RemoteScopeFile.pin, {'v': 1});
    final changed = Completer<void>();
    final sub = a
        .watch(RemoteScopeFile.pin, interval: const Duration(milliseconds: 20))
        .listen((_) {
          if (!changed.isCompleted) changed.complete();
        });
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await b.writeJson(RemoteScopeFile.pin, {'v': 2, 'longer': true});
    await changed.future.timeout(const Duration(seconds: 5));
    await sub.cancel();
  });

  test('the PIN authority works over real files across instances', () async {
    final sodium = await SodiumSumoInit.init();
    final secrets = MemoryRemoteDeviceSecrets();
    RemotePinAuthorityImpl open() => RemotePinAuthorityImpl(
      sodium: sodium,
      store: RemotePinStore.open(
        scope: scope,
        appSupportPath: root.path,
        secrets: secrets,
        sodium: sodium,
      )!,
      accountId: testAccountId,
      argonOps: 1,
      argonMem: 1024 * 1024,
    );
    final first = open();
    await first.setPin('246810');
    for (var i = 0; i < 5; i++) {
      expect(await first.verify('135790'), isFalse);
    }
    final second = open();
    final status = await second.status();
    expect(status.state, RemotePinState.locked);
    expect(status.consecutiveFailures, 5);
    final text = File(p.join(scope.directory(root.path), RemoteScopeFile.pin))
        .readAsStringSync();
    expect(text, isNot(contains('246810')));
    expect((jsonDecode(text) as Map)['generation'], 1);
    first.dispose();
    second.dispose();
  });
}
