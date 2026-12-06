import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/platform/files_window_launch.dart';
import 'package:aterm_client/platform/application_windows.dart';
import 'package:aterm_client/platform/window_chrome.dart';
import 'package:aterm_client/platform/window_tab_merge.dart';
import 'package:aterm_client/platform/window_tab_transfer.dart';
import 'package:aterm_client/terminal/live_terminal_window.dart';
import 'package:aterm_client/terminal/mirrored_terminal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

class _RealNetwork extends HttpOverrides {}

class _Chrome extends WindowChromeController {
  _Chrome() : super(supported: true);
  @override
  WindowChromeState get state => const WindowChromeState(enabled: true);
  @override
  Future<void> show() async {}
  @override
  Future<void> hide() async {}
  @override
  Future<void> closeNow() async {}
}

void _networkTest(String name, Future<void> Function() body) => test(
  name,
  () => HttpOverrides.runWithHttpOverrides(body, _RealNetwork()),
  timeout: const Timeout(Duration(seconds: 15)),
);

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not reached.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late WindowTabTransfer source, target;
  late Object owner, destination;
  var sourceScope = 'local:profile', targetScope = 'local:profile';
  var visible = true, received = 0, cleared = 0, activated = 0;
  final inserted = <String>[];
  final clients = <LiveTerminalWindowClient>[];
  final views = <Terminal>[];

  setUp(
    () => HttpOverrides.runWithHttpOverrides(() async {
      folder = await Directory.systemTemp.createTemp('atermius-tab-transfer-');
      source = WindowTabTransfer(
        directory: () async => folder,
        supported: true,
      );
      target = WindowTabTransfer(
        directory: () async => folder,
        supported: true,
        activate: () async => activated++,
      );
      owner = Object();
      destination = Object();
      sourceScope = targetScope = 'local:profile';
      visible = true;
      received = cleared = activated = 0;
      inserted.clear();
      views.clear();
      clients.clear();
      source.register(
        owner: owner,
        scope: () => sourceScope,
        receive: (_) async => null,
      );
      target.register(
        owner: destination,
        scope: () => targetScope.isEmpty ? null : targetScope,
        receive: (moved) async {
          final client = await moved.takeTerminal();
          if (client == null) return null;
          final view = Terminal();
          client.attach(view);
          clients.add(client);
          views.add(view);
          client.confirmReady();
          return 'received-${++received}';
        },
        receiveFiles: (launch, current) async =>
            current() ? 'files:${launch.initialPath}' : null,
      );
      final unregister = WindowTabMergeTarget.register(
        destination,
        WindowTabMergeTarget(
          hitTest: (id, point) async =>
              visible && point.dx == 200 && point.dy == 20
              ? () => inserted.add(id)
              : null,
          clear: () => cleared++,
        ),
      );
      addTearDown(unregister);
      await Future.wait([source.ready, target.ready]);
    }, _RealNetwork()),
  );

  tearDown(() async {
    for (final client in clients) {
      await client.close();
    }
    await source.close();
    await target.close();
    await folder.delete(recursive: true);
  });

  _networkTest('existing window receives the same live terminal, once, at its insertion marker', () async {
    final input = <String>[];
    final terminal = MirroredTerminal(onOutput: input.add)
      ..write('existing history\r\n');
    final broker = await LiveTerminalBroker.bind(
      terminal: terminal,
      title: 'shell',
    );
    addTearDown(() async {
      await broker.close();
      await terminal.closeMirror();
    });
    final receiver = await source.destination(owner, const Offset(200, 20));
    expect(receiver, isNotNull);
    final launch = WindowTabLaunch(terminal: broker.launch);
    expect(await receiver!(launch), isTrue);
    expect(await broker.ready, isTrue);
    expect(await receiver(launch), isTrue);
    expect(received, 1);
    expect(activated, 1);
    expect(inserted, ['received-1']);
    expect(views.single.buffer.getText(), contains('existing history'));
    terminal.write('still running');
    await _until(() => views.single.buffer.getText().contains('still running'));
    clients.single.input('same SSH session');
    await _until(() => input.isNotEmpty);
    expect(input, ['same SSH session']);
    final discovery = await folder
        .list()
        .where((entity) => entity is File)
        .cast<File>()
        .toList();
    for (final file in discovery) {
      expect(
        await file.readAsString(),
        isNot(contains(broker.launch.capability)),
      );
      if (!Platform.isWindows) {
        expect(
          (await Process.run(
            'stat',
            Platform.isMacOS
                ? ['-f', '%Lp', file.path]
                : ['-c', '%a', file.path],
          )).stdout.toString().trim(),
          '600',
        );
      }
    }
  });

  _networkTest(
    'locked, other-profile, and covered windows reject the drop',
    () async {
      targetScope = 'local:other';
      expect(await source.destination(owner, const Offset(200, 20)), isNull);
      targetScope = '';
      expect(await source.destination(owner, const Offset(200, 20)), isNull);
      targetScope = sourceScope;
      visible = false;
      expect(await source.destination(owner, const Offset(200, 20)), isNull);
      expect(received, 0);
      expect(inserted, isEmpty);
    },
  );

  _networkTest('a workspace switch after hover refuses delivery without consuming the session', () async {
    final receiver = await source.destination(owner, const Offset(200, 20));
    targetScope = 'local:other';
    final terminal = MirroredTerminal();
    final broker = await LiveTerminalBroker.bind(
      terminal: terminal,
      title: 'shell',
    );
    addTearDown(() async {
      await broker.close();
      await terminal.closeMirror();
    });
    expect(await receiver!(WindowTabLaunch(terminal: broker.launch)), isFalse);
    expect(broker.claimed, isFalse);
    expect(received, 0);
    expect(inserted, isEmpty);
  });

  _networkTest('cancelling a drag clears the destination marker', () async {
    expect(await source.destination(owner, const Offset(200, 20)), isNotNull);
    source.clear(owner);
    await _until(() => cleared > 0);
    expect(received, 0);
  });

  _networkTest(
    'file tabs keep their protocol and path when received',
    () async {
      final receiver = await source.destination(owner, const Offset(200, 20));
      final launch = FilesWindowLaunch(
        workspace: FilesWindowWorkspace.local,
        scopeId: 'profile',
        hostId: 'host',
        protocol: FilesWindowProtocol.scp,
        initialPath: '/home/user/Documents',
      );
      expect(await receiver!(WindowTabLaunch(files: launch)), isTrue);
      expect(inserted, ['files:/home/user/Documents']);
    },
  );

  _networkTest(
    'browser origins and incorrect endpoint keys cannot offer a tab',
    () async {
      final files = await folder
          .list()
          .where((entity) => entity is File)
          .cast<File>()
          .toList();
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      try {
        for (final file in files) {
          final descriptor = jsonDecode(await file.readAsString()) as Map;
          for (final browserOrigin in [true, false]) {
            final request = await client.postUrl(
              Uri.parse('http://127.0.0.1:${descriptor['port']}/tab'),
            );
            request.headers.set(
              'origin',
              browserOrigin
                  ? 'http://localhost'
                  : 'atermius://workspace-tab-transfer',
            );
            request.headers.set(
              'authorization',
              'Bearer ${browserOrigin ? descriptor['key'] : 'wrong'}',
            );
            request.write('{}');
            final response = await request.close();
            expect(response.statusCode, HttpStatus.forbidden);
            await response.drain<void>();
          }
        }
      } finally {
        client.close(force: true);
      }
      expect(received, 0);
    },
  );

  _networkTest(
    'a process on a stale entry\'s port cannot pose as a window',
    () async {
      // A window died without removing its entry; another process now
      // listens on that port and agrees to everything.
      final rogue = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final bodies = <String>[];
      rogue.listen((request) async {
        bodies.add(await utf8.decodeStream(request));
        request.response.write('{"accepted":true}');
        await request.response.close();
      });
      addTearDown(() => rogue.close(force: true));
      final stale = File('${folder.path}/stale.json');
      await stale.writeAsString(
        jsonEncode({'port': rogue.port, 'key': 'k' * 43}),
      );
      visible = false;

      final receiver = await source.destination(owner, const Offset(200, 20));

      expect(receiver, isNull);
      expect(bodies, isNotEmpty);
      expect(bodies.join(), isNot(contains('local:profile')));
      expect(await stale.exists(), isFalse);
      // The real window still answers once its tab bar is under the point.
      visible = true;
      expect(
        await source.destination(owner, const Offset(200, 20)),
        isNotNull,
      );
    },
  );

  if (supportsLiveTerminalWindows) {
    _networkTest('a tab moves to two existing windows and returns without reconnecting', () async {
      const channel = MethodChannel('atermius/window_geometry');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async =>
                call.method == 'tabDropPosition' ? call.arguments : null,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final third = WindowTabTransfer(
        directory: () async => folder,
        supported: true,
      );
      final thirdOwner = Object();
      var rejectThirdWindow = false;
      third.register(
        owner: thirdOwner,
        scope: () => sourceScope,
        receive: (moved) async {
          if (rejectThirdWindow) return null;
          final client = await moved.takeTerminal();
          if (client == null) return null;
          clients.add(client);
          final view = Terminal();
          views.add(view);
          client.attach(view);
          client.confirmReady();
          return 'third-window';
        },
      );
      addTearDown(third.close);
      addTearDown(
        WindowTabMergeTarget.register(
          thirdOwner,
          WindowTabMergeTarget(
            hitTest: (_, point) async => point.dx == 400 ? () {} : null,
            clear: () {},
          ),
        ),
      );
      addTearDown(
        WindowTabMergeTarget.register(
          owner,
          WindowTabMergeTarget(
            hitTest: (id, point) async =>
                point.dx == 600 ? () => inserted.add('original:$id') : null,
            clear: () {},
          ),
        ),
      );
      await third.ready;
      final input = <String>[];
      final terminal = MirroredTerminal(onOutput: input.add)
        ..write('running process\r\n');
      final manager = ApplicationWindows(
        windowChrome: _Chrome(),
        tabTransfer: source,
        liveWindowsSupported: true,
      );
      var restored = 0, ended = 0;
      addTearDown(() async {
        await manager.closeAll();
        await terminal.closeMirror();
      });
      final receiver = await source.destination(owner, const Offset(200, 20));
      expect(
        await manager.detach(
          owner: owner,
          sessionId: 'shell',
          terminal: terminal,
          title: 'shell',
          receiver: receiver,
          onDetached: () {},
          onRestored: () => restored++,
          onUserClosed: () => ended++,
        ),
        isTrue,
      );
      final first = clients.single;
      await manager.requestParentClose();
      expect(
        await first.tabMerge!.mergeBack(viewPosition: const Offset(400, 20)),
        isTrue,
      );
      await _until(
        () => clients.length == 2 && manager.isDetached(owner, 'shell'),
      );
      expect(restored, 0);
      expect(ended, 0);
      expect(first.connected, isFalse);
      final second = clients.last;
      expect(views.last.buffer.getText(), contains('running process'));
      second.input('still original');
      await _until(() => input.isNotEmpty);
      expect(input, ['still original']);
      await manager.showParent();
      expect(
        await second.tabMerge!.mergeBack(viewPosition: const Offset(600, 20)),
        isTrue,
      );
      await _until(() => restored == 1);
      expect(manager.isDetached(owner, 'shell'), isFalse);
      expect(inserted.last, 'original:shell');
      expect(ended, 0);
      terminal.textInput('back in original');
      expect(input.last, 'back in original');
      // A window can still disappear/refuse after accepting the drop position.
      // The original session must return instead of ending with its old mirror.
      expect(
        await manager.detach(
          owner: owner,
          sessionId: 'shell',
          terminal: terminal,
          title: 'shell',
          receiver: await source.destination(owner, const Offset(200, 20)),
          onDetached: () {},
          onRestored: () => restored++,
          onUserClosed: () => ended++,
        ),
        isTrue,
      );
      rejectThirdWindow = true;
      expect(
        await clients.last.tabMerge!.mergeBack(
          viewPosition: const Offset(400, 20),
        ),
        isTrue,
      );
      await _until(() => restored == 2);
      expect(ended, 0);
      expect(manager.detachedSessionIds(owner), isEmpty);
      terminal.textInput('survived refused handoff');
      expect(input.last, 'survived refused handoff');
    });
  }
}
