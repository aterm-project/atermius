// AppController wiring of terminal attach and console spawn (design §7.7,
// §7.8, §9, §21.4): two controllers in one process, the requester's OPENs
// routed to the target's handlers in-process. Console processes are fakes.

import 'dart:async';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/console/local_console.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/attach/remote_pane_state.dart';
import 'package:aterm_client/remote_access/attach/remote_tab_binding.dart';
import 'package:aterm_client/remote_access/attach/serial_access.dart';
import 'package:aterm_client/remote_access/attach/serial_ports_handler.dart';
import 'package:aterm_client/remote_access/attach/session_end_handler.dart';
import 'package:aterm_client/remote_access/attach/spawn_console_handler.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_handler.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/terminal_size_follow.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../../support/fake_local_console.dart';
import '../../support/l10n_fixture.dart';
import 'support/attach_fakes.dart';

class _SerialAccess implements RemoteSerialAccess {
  _SerialAccess(this.paths, {Set<String>? usable})
    : usableSet = usable ?? paths.toSet();
  final List<String> paths;
  final Set<String> usableSet;
  final opened = <String>[];

  @override
  Future<List<RemoteSerialCandidate>> ports() async => [
    for (final path in paths) RemoteSerialCandidate(path, 'Port $path'),
  ];

  @override
  Future<bool> usable(String path) async => usableSet.contains(path);

  @override
  LocalConsole open(String path, int baudRate) =>
      throw StateError('the test opener takes precedence');
}

class _Device {
  _Device(this.app, this.database, this.consoles);
  final AppController app;
  final ClientDatabase database;
  final FakeConsoleFactory consoles;
}

Future<_Device> _device() async {
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final consoles = FakeConsoleFactory();
  final app = AppController(
    sodium: await SodiumSumoInit.init(),
    database: database,
    secureStore: ClientSecureStore(),
  )..stage = ClientStage.workspace;
  app.localConsoleOpenerForTesting = consoles.call;
  return _Device(app, database, consoles);
}

Matcher _code(String code) =>
    throwsA(isA<RemoteAccessException>().having((e) => e.code, 'code', code));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');
  late _Device a, c;
  late Map<String, RemoteChannelHandler> handlers;
  final targets = <TestChannel>[];
  final prompts = <String?>[];

  setUp(() async {
    RemoteTerminalPanes.instance.reset();
    a = await _device();
    c = await _device();
    final attachments = a.app.remoteTerminalAttachments;
    handlers = {
      for (final handler in <RemoteChannelHandler>[
        TerminalAttachHandler(attachments),
        SpawnConsoleHandler(attachments),
        SerialPortsHandler(attachments),
        SessionEndHandler(attachments),
      ])
        handler.kind: handler,
    };
    targets.clear();
    prompts.clear();
    c.app.askRemotePin = (tabId, request) async {
      prompts.add(tabId);
      return '123456';
    };
    c.app.remoteOpenChannelForTesting =
        (target, open, {pinPrompt, cancel}) async {
          expect(target.deviceId, 'dev-a');
          // The PIN prompt of an opening tab belongs to that tab's pane.
          await pinPrompt!(
            const RemotePinRequest(
              kind: RemotePromptKind.pin,
              deviceId: 'dev-a',
              deviceName: 'A',
              keyFingerprint: 'SHA256:a',
            ),
          );
          return loopOpen(
            handlers[open['kind']]!,
            open,
            requester: 'dev-c',
            onTarget: targets.add,
          );
        };
  });

  tearDown(() async {
    for (final device in [a, c]) {
      await device.app.disconnectAllTerminalTabs();
      device.app.dispose();
      await device.database.close();
    }
    RemoteTerminalPanes.instance.reset();
  });

  Future<String> localShellOnA() async {
    final id = await a.app.openLocalShellTab();
    a.app.page = WorkspacePage.terminal;
    return id!;
  }

  test('a remote shell spawn never changes A\'s active tab or page; typing '
      'and output flow both ways', () async {
    final local = await localShellOnA();
    a.app.page = WorkspacePage.hosts;
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final view = c.app.terminalTabFor(tabId)!;
    expect(prompts, [tabId]);
    expect(view.remote?.spawned, isTrue);
    expect(view.remote?.mode, RemoteTabMode.control);
    expect(view.state, 'connected');

    final spawnedId = view.remote!.sessionId;
    expect(spawnedId, isNotEmpty);
    final spawned = a.app.terminalTabFor(spawnedId)!;
    expect(a.app.activeTerminalTabId, local);
    expect(a.app.page, WorkspacePage.hosts);
    expect(a.app.remoteSpawnedBy(spawnedId), 'dev-c');
    expect(spawned.state, 'connected');
    expect(spawned.consoleShell, isNotNull);

    c.app.sendTerminalInputFor(tabId, 'whoami\r');
    await pumpEventQueue();
    final console = a.consoles.opened.last;
    expect(console.inputs, ['whoami\r']);
    console.emit('root\r\n');
    await pumpEventQueue(times: 30);
    expect(
      view.terminal.buffer.lines[0].toString() +
          view.terminal.buffer.lines[1].toString(),
      contains('root'),
    );
  });

  test(
    'a lost console link reattaches without spawning or replaying input',
    () async {
      final id = (await c.app.openRemoteConsole('dev-a'))!;
      final tab = c.app.terminalTabFor(id)!;
      final session = tab.remote!.sessionId;
      final shell = a.consoles.opened.single;
      c.app.sendTerminalInputFor(id, 'first\r');
      await pumpEventQueue();
      targets.single.drop();
      await pumpEventQueue();
      expect(tab.recovery!.canRetryManually, isTrue);
      c.app.sendTerminalInputFor(id, 'while offline\r');
      await tab.recovery!.retry();
      await pumpEventQueue();
      expect(tab.state, 'connected');
      expect(tab.remote!.sessionId, session);
      expect(tab.remote!.mode, RemoteTabMode.control);
      expect(tab.recovery!.interrupted, isFalse);
      expect(a.consoles.opened, [shell]);
      expect(shell.inputs, ['first\r']);
      expect(a.app.remoteTerminalAttachments.viewerCount(session), 1);
      await c.app.endRemoteSpawned(id);
      expect(a.app.terminalTabFor(session), isNull);
    },
  );

  test(
    'a late serial reattach after closing the viewer detaches quietly',
    () async {
      final first = TestChannel(
        info: const {'session_id': 'port', 'controller': 'you'},
      );
      final pending = Completer<RemoteChannel>();
      late Future<void> cancelled;
      c.app.remoteOpenChannelForTesting =
          (target, open, {pinPrompt, cancel}) async {
            if (open['kind'] == RemoteChannelKind.spawnConsole) return first;
            expect(open['kind'], RemoteChannelKind.attachTerminal);
            expect(open['encoding'], 'raw');
            expect(open['session_id'], 'port');
            expect(open['mode'], 'control');
            cancelled = cancel!;
            return pending.future;
          };
      final id = (await c.app.openRemoteConsole('dev-a', serialPort: 'COM3'))!;
      first.drop();
      await pumpEventQueue();
      final retry = c.app.terminalTabFor(id)!.recovery!.retry();
      await pumpEventQueue();
      await c.app.closeTerminalTab(id);
      await cancelled;
      final lateChannel = TestChannel();
      pending.complete(lateChannel);
      await retry;
      expect(lateChannel.closeReason, RemoteAttachCloseCode.detached);
      expect(c.app.terminalTabs, isEmpty);
    },
  );

  test(
    'a replacement tab stops the old viewer from reclaiming control',
    () async {
      final local = await localShellOnA();
      final info = RemoteSessionInfo(
        sessionId: local,
        protocol: RemoteSessionProtocol.console,
        kind: RemoteSessionKind.console,
        state: RemoteSessionState.connected,
        attachable: true,
        via: RemoteSessionVia.local,
        startedAt: DateTime.utc(2026),
      );
      const target = RemoteTargetRef('dev-a');
      final id = (await c.app.openRemoteSession(target, info, control: true))!;
      final old = c.app.terminalTabFor(id)!;
      final next = await c.app.openRemoteSession(target, info, control: true);
      await pumpEventQueue();
      expect(old.recovery!.ended, isTrue);
      expect(old.recovery!.automaticEnabled, isFalse);
      await c.app.reconnectTerminalTab(id);
      expect(targets, hasLength(2));
      expect(c.app.terminalTabFor(next)!.state, 'connected');
    },
  );

  test('detach keeps the spawned session; End on device closes it', () async {
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final spawnedId = c.app.terminalTabFor(tabId)!.remote!.sessionId;
    await c.app.detachRemote(tabId);
    expect(c.app.terminalTabFor(tabId), isNull);
    await pumpEventQueue();
    final spawned = a.app.terminalTabFor(spawnedId)!;
    expect(spawned.state, 'connected');
    expect(a.consoles.opened.last.closed, isFalse);
    expect(a.app.remoteTerminalAttachments.spawnDetached(spawnedId), isTrue);

    // Attach again, then end it on A.
    final again = (await c.app.openRemoteSession(
      const RemoteTargetRef('dev-a'),
      RemoteSessionInfo(
        sessionId: spawnedId,
        protocol: RemoteSessionProtocol.console,
        kind: RemoteSessionKind.console,
        state: RemoteSessionState.connected,
        attachable: true,
        via: RemoteSessionVia.local,
        startedAt: DateTime.utc(2026, 12, 4),
        spawnedBy: 'dev-c',
      ),
      control: true,
    ))!;
    expect(c.app.terminalTabFor(again)!.remote!.spawned, isFalse);
    // Only a tab that spawned the session offers End on device.
    await expectLater(
      c.app.endRemoteSpawned(again),
      _code(RemoteErrorCode.sessionNotFound),
    );
    final third = (await c.app.openRemoteConsole('dev-a'))!;
    final thirdSession = c.app.terminalTabFor(third)!.remote!.sessionId;
    await c.app.endRemoteSpawned(third);
    expect(c.app.terminalTabFor(third), isNull);
    expect(a.app.terminalTabFor(thirdSession), isNull);
    expect(a.app.terminalTabFor(spawnedId)?.state, 'connected');
  });

  test('a remote view is never copied into a local shell (Duplicate, '
      'Split)', () async {
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final before = c.app.terminalTabs.length;
    final spawnedOnA = a.consoles.opened.length;
    expect(await c.app.duplicateConsoleTab(tabId), isNull);
    await pumpEventQueue();
    expect(c.app.terminalTabs, hasLength(before));
    expect(c.consoles.opened, isEmpty, reason: 'no local shell on C');
    expect(a.consoles.opened, hasLength(spawnedOnA));
  });

  test('attach to A\'s own tab: view only until control is taken; detach and '
      'a lost link leave A\'s tab connected', () async {
    final local = await localShellOnA();
    final console = a.consoles.opened.single;
    console.emit('prompt\$ ');
    await pumpEventQueue(times: 30);
    final info = RemoteSessionInfo(
      sessionId: local,
      protocol: RemoteSessionProtocol.console,
      kind: RemoteSessionKind.console,
      state: RemoteSessionState.connected,
      attachable: true,
      via: RemoteSessionVia.local,
      startedAt: DateTime.utc(2026, 12, 4),
      label: 'bash',
    );
    final tabId = (await c.app.openRemoteSession(
      const RemoteTargetRef('dev-a'),
      info,
    ))!;
    final view = c.app.terminalTabFor(tabId)!;
    expect(view.remote?.mode, RemoteTabMode.view);
    expect(view.host?.name, contains('bash'));
    expect(RemoteTerminalPanes.instance.viewOnly(tabId), isNotNull);
    await pumpEventQueue(times: 30);
    expect(view.terminal.buffer.lines[0].toString(), contains('prompt'));

    c.app.sendTerminalInputFor(tabId, 'reboot\r');
    await pumpEventQueue();
    expect(console.inputs, isEmpty);

    await RemoteTerminalPanes.instance.viewOnly(tabId)!.takeControl!();
    await pumpEventQueue();
    expect(view.remote?.mode, RemoteTabMode.control);
    expect(RemoteTerminalPanes.instance.viewOnly(tabId), isNull);
    c.app.sendTerminalInputFor(tabId, 'uptime\r');
    await pumpEventQueue();
    expect(console.inputs, ['uptime\r']);

    await c.app.releaseRemoteControl(tabId);
    await pumpEventQueue();
    expect(view.remote?.mode, RemoteTabMode.view);
    expect(a.app.remoteTerminalAttachments.remoteController(local), isFalse);

    // Link loss: the view says so, A's tab is untouched.
    targets.last.drop();
    await pumpEventQueue(times: 30);
    expect(view.state, 'disconnected');
    expect(view.errorMessage, isNotNull);
    expect(a.app.terminalTabFor(local)?.state, 'connected');
    expect(console.closed, isFalse);

    // Attach again and detach: still connected.
    final second = (await c.app.openRemoteSession(
      const RemoteTargetRef('dev-a'),
      info,
      control: true,
    ))!;
    await c.app.detachRemote(second);
    await pumpEventQueue();
    expect(a.app.terminalTabFor(local)?.state, 'connected');
    expect(console.closed, isFalse);
    expect(a.app.remoteTerminalAttachments.viewerCount(local), 0);
  });

  test('Home opens a shared Host tab once and selects it afterwards', () async {
    final local = await localShellOnA();
    const host = HostRecord(
      id: 'host-build',
      name: 'Build box',
      address: 'build.example.test',
    );
    final info = RemoteSessionInfo(
      sessionId: local,
      protocol: RemoteSessionProtocol.ssh,
      kind: RemoteSessionKind.host,
      state: RemoteSessionState.connected,
      attachable: true,
      via: RemoteSessionVia.local,
      startedAt: DateTime.utc(2026, 12, 5),
      hostId: host.id,
      label: 'root@build',
    );
    final first = (await c.app.openDeviceHostWindow(
      'dev-a',
      info,
      host: host,
      control: true,
    ))!;
    final view = c.app.terminalTabFor(first)!;
    expect(view.remote?.mode, RemoteTabMode.control);
    expect(view.host?.name, contains('Build box'));
    expect(targets, hasLength(1));

    // Another tab and page in front: opening the Host again selects the
    // attached tab instead of attaching a second time.
    await c.app.openLocalShellTab();
    c.app.page = WorkspacePage.hosts;
    final again = await c.app.openDeviceHostWindow(
      'dev-a',
      info,
      host: host,
      control: true,
    );
    expect(again, first);
    expect(targets, hasLength(1));
    expect(c.app.activeTerminalTabId, first);
    expect(c.app.page, WorkspacePage.terminal);

    // Detached, it attaches anew; view mode asks for no lease.
    await c.app.detachRemote(first);
    final viewOnly = (await c.app.openDeviceHostWindow(
      'dev-a',
      info,
      host: host,
      control: false,
    ))!;
    expect(viewOnly, isNot(first));
    expect(c.app.terminalTabFor(viewOnly)!.remote?.mode, RemoteTabMode.view);
    expect(targets, hasLength(2));
  });

  test('A ending the session tells the viewer', () async {
    final local = await localShellOnA();
    final tabId = (await c.app.openRemoteSession(
      const RemoteTargetRef('dev-a'),
      RemoteSessionInfo(
        sessionId: local,
        protocol: RemoteSessionProtocol.console,
        kind: RemoteSessionKind.console,
        state: RemoteSessionState.connected,
        attachable: true,
        via: RemoteSessionVia.local,
        startedAt: DateTime.utc(2026, 12, 4),
      ),
    ))!;
    await a.app.closeTerminalTab(local);
    await pumpEventQueue(times: 30);
    final view = c.app.terminalTabFor(tabId)!;
    expect(view.state, 'disconnected');
    expect(view.errorMessage, contains('ended'));
  });

  test('the controller\'s size applies to A\'s hidden spawned tab', () async {
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final spawnedId = c.app.terminalTabFor(tabId)!.remote!.sessionId;
    final spawned = a.app.terminalTabFor(spawnedId)!;
    c.app.resizeTerminalFor(tabId, 140, 45);
    await pumpEventQueue();
    expect(spawned.terminal.viewWidth, 140);
    expect(spawned.terminal.viewHeight, 45);
    expect(a.consoles.opened.last.resizes, contains((140, 45)));
  });

  test('a view keeps the grid of A\'s tab instead of reflowing to its own '
      'size, and follows when A resizes', () async {
    final local = await localShellOnA();
    final mine = a.app.terminalTabFor(local)!;
    mine.terminal.resize(100, 30);
    await pumpEventQueue();
    final info = RemoteSessionInfo(
      sessionId: local,
      protocol: RemoteSessionProtocol.console,
      kind: RemoteSessionKind.console,
      state: RemoteSessionState.connected,
      attachable: true,
      via: RemoteSessionVia.local,
      startedAt: DateTime.utc(2026, 12, 6),
      label: 'claude',
    );
    final tabId = (await c.app.openRemoteSession(
      const RemoteTargetRef('dev-a'),
      info,
    ))!;
    await pumpEventQueue(times: 30);
    final view = c.app.terminalTabFor(tabId)!;
    expect(view.sizeFollow.value, const TerminalSizeFollow(100, 30));
    expect((view.terminal.viewWidth, view.terminal.viewHeight), (100, 30));

    // C's window fits 60×20: A's visible tab still decides, and C keeps
    // following it (the frame scales that grid; terminal_size_frame_test).
    c.app.terminalViewGridChanged(tabId, 60, 20);
    await pumpEventQueue(times: 30);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (100, 30));
    expect(view.sizeFollow.value, const TerminalSizeFollow(100, 30));

    mine.terminal.resize(132, 43);
    await pumpEventQueue(times: 30);
    expect(view.sizeFollow.value, const TerminalSizeFollow(132, 43));
    expect((view.terminal.viewWidth, view.terminal.viewHeight), (132, 43));

    // The view stops following once the session ends.
    await a.app.closeTerminalTab(local);
    await pumpEventQueue(times: 30);
    expect(view.sizeFollow.value, isNull);
  });

  test('the grid of the controller\'s view applies to A\'s hidden spawned tab '
      'and comes back as the size the view keeps', () async {
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final view = c.app.terminalTabFor(tabId)!;
    final spawned = a.app.terminalTabFor(view.remote!.sessionId)!;
    c.app.terminalViewGridChanged(tabId, 90, 28);
    await pumpEventQueue(times: 30);
    expect((spawned.terminal.viewWidth, spawned.terminal.viewHeight), (90, 28));
    // The view holds the lease: it may take the size (nothing to take here).
    expect(
      view.sizeFollow.value,
      const TerminalSizeFollow(90, 28, canTake: true),
    );
    expect((view.terminal.viewWidth, view.terminal.viewHeight), (90, 28));
  });

  test('a view that holds the lease takes the size (Fit to this window, or '
      'typing there); A\'s shown tab keeps that grid scaled until A\'s user '
      'types or takes it back, or the view lets go of the lease', () async {
    final local = await localShellOnA();
    final mine = a.app.terminalTabFor(local)!;
    a.app.terminalViewGridChanged(local, 100, 30);
    mine.terminal.resize(100, 30);
    await pumpEventQueue();
    final tabId = (await c.app.openRemoteSession(
      const RemoteTargetRef('dev-a'),
      RemoteSessionInfo(
        sessionId: local,
        protocol: RemoteSessionProtocol.console,
        kind: RemoteSessionKind.console,
        state: RemoteSessionState.connected,
        attachable: true,
        via: RemoteSessionVia.local,
        startedAt: DateTime.utc(2026, 12, 6),
        label: 'claude',
      ),
      control: true,
    ))!;
    await pumpEventQueue(times: 30);
    final view = c.app.terminalTabFor(tabId)!;
    final shell = a.consoles.opened.last;
    c.app.terminalViewGridChanged(tabId, 60, 20);
    await pumpEventQueue(times: 30);
    // A's shown tab decides; the view keeps its grid and can take it.
    expect(
      view.sizeFollow.value,
      const TerminalSizeFollow(100, 30, canTake: true),
    );
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (100, 30));

    // Fit to this window on C: A's tab keeps C's grid, scaled.
    c.app.takeTerminalSize(tabId);
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isTrue);
    expect(
      mine.sizeFollow.value,
      const TerminalSizeFollow(60, 20, canTake: true),
    );
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (60, 20));
    expect(shell.resizes.last, (60, 20));
    expect(
      view.sizeFollow.value,
      const TerminalSizeFollow(60, 20, canTake: true),
    );
    expect((view.terminal.viewWidth, view.terminal.viewHeight), (60, 20));
    // C's window changes: the size C took goes with it. A's window
    // changing does not take it back.
    c.app.terminalViewGridChanged(tabId, 70, 22);
    a.app.terminalViewGridChanged(local, 110, 32);
    await pumpEventQueue(times: 30);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (70, 22));
    expect(mine.viewerOwnsSize, isTrue);

    // A reply A's terminal sends while rendering output is not typing.
    mine.terminal.write('\x1b[6n');
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isTrue);

    // A's user types: A's tab decides again, at its own grid.
    mine.terminal.textInput('x');
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isFalse);
    expect(mine.sizeFollow.value, isNull);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (110, 32));
    expect(shell.resizes.last, (110, 32));
    expect(
      view.sizeFollow.value,
      const TerminalSizeFollow(110, 32, canTake: true),
    );
    // C's window changing alone does not take it again...
    c.app.terminalViewGridChanged(tabId, 72, 22);
    await pumpEventQueue(times: 30);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (110, 32));
    // ...typing on C does.
    view.terminal.textInput('y');
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isTrue);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (72, 22));
    expect(shell.inputs.join(), contains('y'));

    // Fit to this window on A takes it back.
    a.app.takeTerminalSize(local);
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isFalse);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (110, 32));

    // C takes it again and gives the lease back: A decides again, and the
    // view (no longer controlling) can no longer take it.
    c.app.takeTerminalSize(tabId);
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isTrue);
    await c.app.releaseRemoteControl(tabId);
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isFalse);
    expect((mine.terminal.viewWidth, mine.terminal.viewHeight), (110, 32));
    expect(view.sizeFollow.value, const TerminalSizeFollow(110, 32));
    c.app.takeTerminalSize(tabId);
    await pumpEventQueue(times: 30);
    expect(mine.viewerOwnsSize, isFalse);
  });

  test('focusing a spawned tab on A makes it an ordinary tab', () async {
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final spawnedId = c.app.terminalTabFor(tabId)!.remote!.sessionId;
    a.app.page = WorkspacePage.terminal;
    a.app.activateTerminalTab(spawnedId);
    expect(a.app.remoteSpawnedBy(spawnedId), isNull);
    await expectLater(
      c.app.endRemoteSpawned(tabId),
      _code(RemoteErrorCode.sessionNotFound),
    );
    expect(a.app.terminalTabFor(spawnedId)?.state, 'connected');
  });

  test('dragging a spawned tab into its own window on A takes it over, with '
      'the main window elsewhere', () async {
    final tabId = (await c.app.openRemoteConsole('dev-a'))!;
    final spawnedId = c.app.terminalTabFor(tabId)!.remote!.sessionId;
    // Not picked first: a background tab can be dragged straight out.
    expect(a.app.remoteSpawnedBy(spawnedId), 'dev-c');
    a.app.markTerminalDetached(spawnedId, true);
    expect(a.app.remoteSpawnedBy(spawnedId), isNull);
    await expectLater(
      c.app.endRemoteSpawned(tabId),
      _code(RemoteErrorCode.sessionNotFound),
    );
    expect(a.app.terminalTabFor(spawnedId)?.state, 'connected');
  });

  test('serial spawn: exact match of the current list, SERIAL_BUSY while a '
      'tab has the port open', () async {
    a.app.remoteSerialAccessForTesting = _SerialAccess(['COM3', 'COM4']);
    expect(await c.app.listRemoteSerialPorts('dev-a'), [
      const RemoteSerialPort('COM3', 'Port COM3'),
      const RemoteSerialPort('COM4', 'Port COM4'),
    ]);
    await expectLater(
      c.app.openRemoteConsole('dev-a', serialPort: r'\\.\PhysicalDrive0'),
      _code(RemoteErrorCode.serialUnavailable),
    );
    // A failed open leaves no tab behind on either side.
    expect(c.app.terminalTabs, isEmpty);
    expect(a.app.terminalTabs, isEmpty);

    final tabId = (await c.app.openRemoteConsole(
      'dev-a',
      serialPort: 'COM3',
      baudRate: 9600,
    ))!;
    final view = c.app.terminalTabFor(tabId)!;
    expect(view.remote?.protocol, RemoteSessionProtocol.serial);
    final spawned = a.app.terminalTabFor(view.remote!.sessionId)!;
    expect(spawned.consoleSerialPort, 'COM3');
    expect(spawned.consoleBaudRate, 9600);
    expect(a.consoles.opened.last.serialPort, 'COM3');

    expect(
      (await c.app.listRemoteSerialPorts('dev-a')).first,
      const RemoteSerialPort('COM3', 'Port COM3', busy: true),
    );
    await expectLater(
      c.app.openRemoteConsole('dev-a', serialPort: 'COM3'),
      _code(RemoteErrorCode.serialBusy),
    );
  });

  test('a console that fails to start leaves no spawned tab on A', () async {
    a.consoles.failWith = StateError('no pty');
    await expectLater(
      c.app.openRemoteConsole('dev-a'),
      _code(RemoteErrorCode.consoleUnsupported),
    );
    expect(a.app.terminalTabs, isEmpty);
    expect(c.app.terminalTabs, isEmpty);
  });

  test('the reporter sees A\'s own tabs, never remote views', () async {
    await localShellOnA();
    await a.app.openConsoleTab(serialPort: 'COM5', baudRate: 19200);
    final tabs = a.app.remoteReportedTabsForTesting;
    expect(tabs.map((t) => t.protocol), [
      RemoteSessionProtocol.console,
      RemoteSessionProtocol.serial,
    ]);
    expect(tabs.every((t) => t.kind == RemoteSessionKind.console), isTrue);
    expect(tabs.last.label, 'COM5 · 19200');
    expect(tabs.every((t) => t.ownsTransport && !t.remoteView), isTrue);

    await c.app.openRemoteConsole('dev-a');
    final views = c.app.remoteReportedTabsForTesting;
    expect(views.single.remoteView, isTrue);
  });
}
