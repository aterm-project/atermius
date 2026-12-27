// Change signals for the scope files (design I15): file-system events where
// the platform has them, so an idle scope does no I/O, and the 500 ms poll
// only where it has none or the watch fails.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:aterm_client/remote_access/storage/scope.dart';
import 'package:aterm_client/remote_access/core/settings_store_native.dart';
import 'package:aterm_client/remote_access/storage/file_watch_native.dart';
import 'package:aterm_client/remote_access/storage/scope_files_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ra-watch-');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Future<void> atomicWrite(String name, String text) async {
    final temporary = File(p.join(directory.path, '$name.tmp-0011223344'));
    await temporary.writeAsString(text, flush: true);
    await temporary.rename(p.join(directory.path, name));
  }

  final events = FileSystemEntity.isWatchSupported;

  test('with file-system events an idle file signals nothing; a write '
      'signals at once', () async {
    var ticks = 0;
    final subscription = watchRemoteScopeFile(
      directory,
      'settings.json',
      pollInterval: const Duration(milliseconds: 20),
    ).listen((_) => ticks++);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(ticks, 0, reason: 'no polling while nothing changes');
    // Other files of the scope (locks, guard.json) do not wake it.
    await atomicWrite('guard.json', '{}');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(ticks, 0);
    await atomicWrite('settings.json', '{"v":1}');
    final deadline = DateTime.now().add(const Duration(seconds: 1));
    while (ticks == 0 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ticks, greaterThan(0));
  }, skip: events ? false : 'no file-system events on this platform');

  test('without file-system events it ticks every poll interval', () async {
    var ticks = 0;
    final subscription = watchRemoteScopeFile(
      directory,
      'settings.json',
      pollInterval: const Duration(milliseconds: 20),
      eventsSupported: false,
    ).listen((_) => ticks++);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(ticks, greaterThanOrEqualTo(5));
  });

  test('a watch that fails falls back to polling', () async {
    var ticks = 0;
    final subscription = watchRemoteScopeFile(
      Directory(p.join(directory.path, 'missing')),
      'settings.json',
      pollInterval: const Duration(milliseconds: 20),
    ).listen((_) => ticks++, onError: (Object _) {});
    addTearDown(subscription.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(ticks, greaterThanOrEqualTo(5));
  }, skip: events ? false : 'no file-system events on this platform');

  test(
    'a late directory recovers event delivery and stops fast polling',
    () async {
      final lateDirectory = Directory(p.join(directory.path, 'late'));
      final first = Completer<void>();
      final second = Completer<void>();
      var count = 0;
      final subscription =
          watchRemoteScopeFile(
            lateDirectory,
            'settings.json',
            pollInterval: const Duration(milliseconds: 25),
          ).listen((_) {
            count++;
            if (!first.isCompleted) {
              first.complete();
            } else if (!second.isCompleted) {
              second.complete();
            }
          });
      addTearDown(subscription.cancel);
      await first.future.timeout(const Duration(seconds: 1));
      await lateDirectory.create();
      await second.future.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final idle = count;
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(count, idle);
      await File(p.join(lateDirectory.path, 'settings.json'))
          .writeAsString('{}', flush: true);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (count == idle && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(count, greaterThan(idle));
    },
    skip: events ? false : 'no file-system events on this platform',
  );

  test(
    'settings.json written by another window arrives without polling',
    () async {
      final watched = NativeRemoteScopeStore(
        directory,
        deviceId: 'dev-a',
        pollInterval: const Duration(hours: 1),
      );
      final writer = NativeRemoteScopeStore(
        directory,
        deviceId: 'dev-a',
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(watched.close);
      addTearDown(writer.close);
      final seen = Completer<bool>();
      final subscription = watched.watchSettings().listen((settings) {
        if (settings.remoteAccess && !seen.isCompleted) seen.complete(true);
      });
      addTearDown(subscription.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await writer.updateSettings((s) => s.copyWith(remoteAccess: true));
      expect(await seen.future.timeout(const Duration(seconds: 1)), isTrue);
    },
    skip: events ? false : 'no file-system events on this platform',
  );

  test(
    'pin.json written by another instance arrives without polling',
    () async {
      final scopeDirectory = p.join(directory.path, 'scope');
      final a = NativeRemoteScopeFiles(scopeDirectory);
      final b = NativeRemoteScopeFiles(scopeDirectory);
      await a.writeJson(RemoteScopeFile.pin, {'v': 1});
      final changed = Completer<void>();
      final subscription = a
          .watch(RemoteScopeFile.pin, interval: const Duration(hours: 1))
          .listen((_) {
            if (!changed.isCompleted) changed.complete();
          });
      addTearDown(subscription.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await b.writeJson(RemoteScopeFile.pin, {'v': 2, 'longer': true});
      await changed.future.timeout(const Duration(seconds: 1));
    },
    skip: events ? false : 'no file-system events on this platform',
  );
}
