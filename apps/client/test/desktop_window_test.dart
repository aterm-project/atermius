import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:aterm_client/credential_visibility/sensitive_clipboard.dart';
import 'package:aterm_client/desktop/desktop_audio.dart';
import 'package:aterm_client/desktop/desktop_devices.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/desktop/window/desktop_window.dart';
import 'package:aterm_client/platform/window_tab_merge.dart';
import 'package:aterm_client/desktop/window/monitor_windows.dart';
import 'package:aterm_client/platform/application_windows.dart';
import 'package:aterm_client/platform/local_clipboard.dart';
import 'package:aterm_client/platform/window_chrome.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/terminal/live_terminal_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fake_local_clipboard.dart';
import 'support/l10n_fixture.dart';

class _Fake implements DirectDesktopConnection {
  final controller = StreamController<DesktopEvent>();
  final sent = <List<Object>>[];
  final pasted = <String>[];
  @override
  Stream<DesktopEvent> get events => controller.stream;
  @override
  void send(List<Object> command) => sent.add(command);
  @override
  void paste(String text) => pasted.add(text);
  @override
  Future<void> close() async {
    if (!controller.isClosed) await controller.close();
  }
}

class _Devices implements DesktopDeviceHandler {
  final calls = <String>[];
  @override
  Future<bool> setDrive(DesktopDrive drive, bool mapped) async {
    calls.add('${drive.path} $mapped');
    return true;
  }

  @override
  Future<bool> setUsb(DesktopUsbDevice device, bool redirected) async {
    calls.add('${device.id} $redirected');
    return true;
  }

  @override
  Future<void> refresh() async {}
}

Uint8List _solid(int w, int h, int b, int g, int r) {
  final out = Uint8List(w * h * 4);
  for (var i = 0; i < out.length; i += 4) {
    out[i] = b;
    out[i + 1] = g;
    out[i + 2] = r;
    out[i + 3] = 255;
  }
  return out;
}

Future<void> _until(bool Function() condition, {String what = 'condition'}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<(DesktopSession, _Fake)> _connected([HostProtocol protocol = HostProtocol.rdp]) async {
  final fake = _Fake();
  final session = DesktopSession(directConnectionForTesting: (_) => fake);
  await session.connectLocal(
    HostRecord(id: 'r', name: 'R', address: 'r', protocol: protocol),
  );
  var acked = 0;
  fake.controller.add(DesktopFrame(64, 48, _solid(64, 48, 10, 20, 30), onConsumed: () => acked++));
  await _until(() => acked == 1 && session.state == 'connected', what: 'first frame');
  return (session, fake);
}

void main() {
  test(
    'merge ends only the desktop mirror and releases its held input',
    () async {
      final (session, fake) = await _connected();
      final broker = await DesktopWindowBroker.bind(
        session: session,
        spec: const DesktopWindowSpec(title: 'Win'),
      );
      final child = await connectDesktopWindow(broker.launch);
      child.confirmReady();
      expect(await broker.ready, isTrue);
      await _until(
        () => child.display.size == const Size(64, 48),
        what: 'snapshot',
      );
      child.send(['key', 0x61, 1]);
      await _until(() => fake.sent.isNotEmpty, what: 'key pressed');
      broker.tabMerge.onRequest = (action, _) async =>
          action == WindowTabMergeAction.returnToSource;
      expect(await child.tabMerge.mergeBack(), isTrue);
      expect(await broker.outcome, LiveTerminalWindowCloseReason.merged);
      await child.done;
      expect(session.state, 'connected');
      expect(fake.sent.last, ['key', 0x61, 0]);
      await session.close();
    },
  );

  useAppLocaleFixture('zh');
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding mocks HttpClient; these tests need real loopback sockets.
  setUp(() => HttpOverrides.global = null);

  test('monitor specs map each monitor into the spanning framebuffer', () {
    final specs = monitorWindowSpecs(
      RdpMonitorLayout.normalize(const [
        RdpMonitorLayout(x: -1920, y: 120, width: 1920, height: 1080, primary: false),
        RdpMonitorLayout(x: 0, y: 0, width: 2560, height: 1440, primary: true),
      ]),
      'Win',
    );
    expect(specs, hasLength(2));
    expect(specs[0].viewport, const Rect.fromLTWH(0, 120, 1920, 1080));
    expect(specs[1].viewport, const Rect.fromLTWH(1920, 0, 2560, 1440));
    expect(specs[1].coverMonitor, const Rect.fromLTWH(0, 0, 2560, 1440));
    expect(specs[1].title, contains('主'));
    expect(monitorWindowSpecs(const [], 'x'), isEmpty);
  });

  test('child mirrors frames and returns validated input; credentials never cross', () async {
    final (session, fake) = await _connected(HostProtocol.vnc);
    final broker = await DesktopWindowBroker.bind(
      session: session,
      spec: const DesktopWindowSpec(title: 'Win'),
    );
    final child = await connectDesktopWindow(broker.launch);
    expect(child.useWindowsSystemCursor, isTrue);
    child.confirmReady();
    expect(await broker.ready, isTrue);
    await _until(() => child.display.size == const Size(64, 48), what: 'snapshot');
    expect(child.state, 'connected');
    // A partial update after the snapshot reaches the child.
    var acked = 0;
    fake.controller.add(
      DesktopFrame(64, 48, _solid(4, 4, 1, 2, 3), x: 8, y: 8, regionWidth: 4, regionHeight: 4,
          onConsumed: () => acked++),
    );
    await _until(() => acked == 1, what: 'partial frame');
    child.send(['key', 0x61, 1]);
    child.send(['key', 0x1008ff13, 1]); // XF86AudioRaiseVolume (29-bit keysym)
    child.send(['mouse', 10, 12, 1]);
    child.paste('hi');
    await _until(() => fake.sent.length >= 3 && fake.pasted.isNotEmpty, what: 'input');
    expect(fake.sent, containsAllInOrder([
      ['key', 0x61, 1],
      ['key', 0x1008ff13, 1],
      ['mouse', 10, 12, 1],
    ]));
    expect(fake.pasted, ['hi']);
    // The child is a renderer only: it has no Host or protocol connection.
    expect(child.protocol, isNull);
    expect(child.rdpConfig, isNull);
    await broker.close();
    await _until(() => child.state == 'disconnected', what: 'revocation reaches child');
    await session.close();
  });

  test('a window shows and changes the sound and devices of its session',
      () async {
    final (session, _) = await _connected();
    session.audio.state = DesktopSoundState.playing;
    final handler = _Devices();
    session.devices.handler = handler;
    session.devices.publish(
      drives: const [DesktopDrive(path: '/a', name: 'A')],
      usb: const [
        DesktopUsbDevice(
          id: '1234:5678',
          name: 'Token',
          block: DesktopUsbBlock.permission,
        ),
      ],
    );
    final broker = await DesktopWindowBroker.bind(
      session: session,
      spec: const DesktopWindowSpec(title: 'Win'),
    );
    final child = await connectDesktopWindow(broker.launch);
    child.confirmReady();
    expect(await broker.ready, isTrue);
    await _until(
      () =>
          child.audio.state == DesktopSoundState.playing &&
          child.devices.usb.isNotEmpty,
      what: 'sound and devices',
    );
    expect(child.devices.drives, session.devices.drives);
    expect(child.devices.usb, session.devices.usb);

    child.audio.setMuted(true);
    await _until(() => session.audio.muted, what: 'mute');
    child.audio.setVolume(.5);
    await _until(
      () => !session.audio.muted && session.audio.volume == .5,
      what: 'volume',
    );
    session.audio.setMuted(true);
    await _until(() => child.audio.muted, what: 'mute from the main window');
    expect(child.audio.volume, .5);

    await child.devices.setDrive(child.devices.drives.single, true);
    await child.devices.setUsb(child.devices.usb.single, true);
    await _until(() => handler.calls.length == 2, what: 'device changes');
    expect(handler.calls, ['/a true', '1234:5678 true']);
    expect(broker.claimed, isTrue);
    expect(child.state, 'connected');
    await child.close();
    await session.close();
  });

  test('clipboard sync: windows offer through the parent, never twice', () async {
    final clipboard = FakeLocalClipboard(android: false);
    LocalClipboard.debugInstance = clipboard;
    addTearDown(() => LocalClipboard.debugInstance = null);
    final (session, fake) = await _connected();
    final broker = await DesktopWindowBroker.bind(
      session: session,
      spec: const DesktopWindowSpec(title: 'Win'),
    );
    final child = await connectDesktopWindow(broker.launch);
    child.confirmReady();
    expect(await broker.ready, isTrue);
    await _until(() => child.clipboardSyncActive, what: 'sync state');

    // Text copied in another app, read when the window gains focus.
    clipboard.copy('from window');
    await child.clipboardSync.localMayHaveChanged();
    await _until(() => fake.pasted.isNotEmpty, what: 'window offer');
    await child.clipboardSync.localMayHaveChanged();
    child.offerClipboardText('from window'); // a second window, same text
    await session.clipboardSync.localMayHaveChanged(); // the tab's own focus
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fake.pasted, ['from window']);

    // Remote text is written once, by the parent, and the window does not
    // offer it back on focus.
    fake.controller.add(DesktopClipboard('from remote'));
    await _until(() => child.display.clipboard == 'from remote', what: 'relay');
    await child.clipboardSync.localMayHaveChanged();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(clipboard.writes, ['from remote']);
    expect(fake.pasted, ['from window']);

    // A secret copied in the main window is skipped, and the window that
    // offered it is told why.
    SensitiveClipboard.markSecret('main-window secret');
    addTearDown(SensitiveClipboard.debugForgetSecrets);
    final notices = <String>[];
    child.onNotice = notices.add;
    clipboard.copy('main-window secret');
    await child.clipboardSync.localMayHaveChanged();
    await _until(() => notices.isNotEmpty, what: 'notice in the window');
    expect(notices, [currentL10n.desktopClipboardSecretSkipped]);
    expect(fake.pasted, ['from window']);

    // The parent tab can replace an offer without the server echoing it.
    clipboard.copy('from window');
    await child.clipboardSync.localMayHaveChanged();
    await _until(() => fake.pasted.length == 2, what: 'first window offer');
    clipboard.copy('from tab');
    await session.clipboardSync.localMayHaveChanged();
    clipboard.copy('from window');
    await child.clipboardSync.localMayHaveChanged();
    await _until(() => fake.pasted.length == 4, what: 'repeated window offer');
    expect(fake.pasted.last, 'from window');

    // JSON escapes can expand valid text beyond the raw clipboard byte limit.
    final escaped = '\u0001' * 65536;
    child.paste(escaped);
    await _until(() => fake.pasted.last == escaped, what: 'escaped clipboard');
    expect(child.clipboardSyncActive, isTrue);

    await broker.close();
    await _until(() => child.state == 'disconnected', what: 'revocation');
    expect(child.clipboardSyncActive, isFalse);
    await session.close();
  });

  test('broker rejects wrong capability, browser origins, reuse and out-of-range input', () async {
    final (session, fake) = await _connected();
    final broker = await DesktopWindowBroker.bind(
      session: session,
      spec: const DesktopWindowSpec(title: 'Win', viewport: Rect.fromLTWH(0, 0, 32, 32)),
    );
    final launch = broker.launch;
    final wrong = DesktopWindowLaunch(
      port: launch.port,
      sessionId: launch.sessionId,
      capability: 'A' * 43,
    );
    await expectLater(connectDesktopWindow(wrong), throwsA(isA<WebSocketException>()));
    final browser = await HttpClient().getUrl(
      Uri.parse('http://127.0.0.1:${launch.port}/desktop/${launch.sessionId}'),
    );
    browser.headers
      ..set('origin', 'http://localhost')
      ..set(HttpHeaders.authorizationHeader, 'Bearer ${launch.capability}');
    expect((await browser.close()).statusCode, HttpStatus.forbidden);
    final child = await connectDesktopWindow(launch);
    child.confirmReady();
    await broker.ready;
    // The capability is single-use.
    await expectLater(connectDesktopWindow(launch), throwsA(isA<WebSocketException>()));
    // A monitor viewport window may not resize the remote desktop.
    child.send(['size', 1000, 800]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(fake.sent.where((c) => c[0] == 'size'), isEmpty);
    // Out-of-range pointer input is a protocol violation and ends the window.
    child.send(['mouse', 9999, 0, 0]);
    expect(await broker.outcome, LiveTerminalWindowCloseReason.transportLost);
    expect(fake.sent.where((c) => c[0] == 'mouse'), isEmpty);
    await session.close();
  });

  test('user close is reported as user and owner revocation closes desktop windows', () async {
    final (session, _) = await _connected();
    final chrome = _Chrome();
    final children = <_Child>[];
    final manager = ApplicationWindows(
      windowChrome: chrome,
      liveWindowsSupported: true,
      desktopOpener: ({required session, required spec, onReady, receiver}) async {
        final child = _Child(onReady);
        children.add(child);
        return child.handle;
      },
    );
    final owner = Object();
    final events = <String>[];
    Future<bool> open(String id) => manager.detachDesktop(
      owner: owner,
      windowId: id,
      session: session,
      spec: DesktopWindowSpec(title: id),
      onDetached: () => events.add('detached:$id'),
      onUserClosed: () => events.add('user:$id'),
      onRestored: () => events.add('restored:$id'),
    );
    final a = open('tab#0'), b = open('tab#1');
    await Future<void>.delayed(Duration.zero);
    for (final c in children) {
      c.ready();
    }
    expect(await a, isTrue);
    expect(await b, isTrue);
    expect(manager.detachedSessionIds(owner), {'tab#0', 'tab#1'});
    children[0].finish(LiveTerminalWindowCloseReason.user);
    await _until(() => events.contains('user:tab#0'), what: 'user close');
    await manager.closeOwner(owner);
    expect(children[1].ownerCloses, 1);
    expect(manager.detachedSessionIds(owner), isEmpty);
    expect(events, isNot(contains('restored:tab#1')));
    await session.close();
  });

  group('review fixes', () {
    test('transport loss releases keys and buttons the child held', () async {
      final (session, fake) = await _connected();
      final broker = await DesktopWindowBroker.bind(
        session: session,
        // A monitor window: closing its mirror is a lost renderer. (As a tab
        // of a workspace window, closing ends the session instead.)
        spec: const DesktopWindowSpec(
          title: 'Win',
          viewport: Rect.fromLTWH(0, 0, 64, 64),
        ),
      );
      final child = await connectDesktopWindow(broker.launch);
      child.confirmReady();
      await broker.ready;
      child.send(['key', 0xffe3, 1]); // Ctrl down
      child.send(['mouse', 10, 10, 1]); // left button down
      await _until(() => fake.sent.length >= 2, what: 'input');
      await child.close(); // child dies / socket lost without key-up
      expect(await broker.outcome, LiveTerminalWindowCloseReason.transportLost);
      expect(fake.sent, containsAllInOrder([
        ['key', 0xffe3, 1],
        ['mouse', 10, 10, 1],
        ['key', 0xffe3, 0],
        ['mouse', 10, 10, 0],
      ]));
      // The parent session itself is untouched.
      expect(session.state, 'connected');
      await session.close();
    });

    test('owner revocation also releases input; released keys are not repeated', () async {
      final (session, fake) = await _connected();
      final broker = await DesktopWindowBroker.bind(
        session: session,
        spec: const DesktopWindowSpec(title: 'Win'),
      );
      final child = await connectDesktopWindow(broker.launch);
      child.confirmReady();
      await broker.ready;
      child.send(['key', 0x61, 1]);
      child.send(['key', 0x61, 0]);
      child.send(['key', 0xffe9, 1]); // Alt held
      await _until(() => fake.sent.length >= 3, what: 'input');
      await broker.close();
      final ups = fake.sent.where((c) => c[0] == 'key' && c[2] == 0).toList();
      expect(ups, [
        ['key', 0x61, 0],
        ['key', 0xffe9, 0],
      ]);
      await _until(() => child.state == 'disconnected', what: 'child notified');
      await session.close();
    });

    test('user close of a covered monitor window ends only the renderer process', () async {
      final (session, fake) = await _connected();
      final process = _FakeProcess();
      late MirroredDesktopSession child;
      final handle = await openDesktopWindow(
        session: session,
        spec: const DesktopWindowSpec(
          title: 'Win · 显示器 2',
          viewport: Rect.fromLTWH(0, 0, 32, 24),
          coverMonitor: Rect.fromLTWH(1920, 0, 1920, 1080),
        ),
        startProcess: (exe, args, env) async {
          final port = int.parse(args[0].split('=').last);
          final id = args[1].split('=').last;
          final capability = env.values.single;
          // The "child process": a renderer connecting with the launch data.
          unawaited(() async {
            child = await connectDesktopWindow(
              DesktopWindowLaunch(port: port, sessionId: id, capability: capability),
            );
            child.confirmReady();
          }());
          return process;
        },
      );
      expect(await handle.ready, isTrue);
      expect(child.coverMonitor, const Rect.fromLTWH(1920, 0, 1920, 1080));
      // The close icon's guarded path ends in requestUserClose + process exit;
      // even if the child never exits by itself, the parent terminates it.
      await child.requestUserClose();
      expect(await handle.outcome, LiveTerminalWindowCloseReason.user);
      await handle.processExited.timeout(const Duration(seconds: 5));
      expect(process.killed, isTrue);
      expect(session.state, 'connected');
      expect(fake.controller.isClosed, isFalse);
      await session.close();
    });
  });

  group('a whole desktop moved into a workspace window', () {
    const capability = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    const sessionId = 'BBBBBBBBBBBBBBBBBBBBBB';
    const environment = {'ATERMIUS_DESKTOP_WINDOW_CAPABILITY': capability};

    test('is started as a workspace window, a monitor region as a renderer', () {
      final tab = desktopWindowArguments(
        spec: const DesktopWindowSpec(
          title: 'Win',
          workspace: movedTabLocalWorkspace,
        ),
        port: 5151,
        sessionId: sessionId,
      );
      expect(tab.first, '--new-window');
      // No renderer identity (own icon and taskbar group) on Windows.
      expect(
        tab.any((value) => value.startsWith('--desktop-window-port=')),
        isFalse,
      );
      // The macOS runner only passes on arguments with this prefix.
      expect(
        tab.skip(1).every((value) => value.startsWith('--desktop-window-')),
        isTrue,
      );
      final launch = detectDesktopWindow(tab, environment: environment)!;
      expect(launch.tab, isTrue);
      expect(launch.port, 5151);
      expect(launch.workspace, movedTabLocalWorkspace);

      final monitor = desktopWindowArguments(
        spec: const DesktopWindowSpec(
          title: 'Win',
          viewport: Rect.fromLTWH(0, 0, 32, 24),
        ),
        port: 5151,
        sessionId: sessionId,
      );
      expect(monitor, [
        '--desktop-window-port=5151',
        '--desktop-window-session=$sessionId',
      ]);
      expect(detectDesktopWindow(monitor, environment: environment)!.tab, isFalse);
      expect(
        () => detectDesktopWindow([...tab, ...monitor], environment: environment),
        throwsFormatException,
        reason: 'A window is one or the other.',
      );
      expect(
        () => detectDesktopWindow([
          ...tab.take(3),
          '--desktop-window-tab-workspace=other',
        ], environment: environment),
        throwsFormatException,
      );
    });

    test('closing the tab there ends the desktop here; the window goes on', () async {
      final (session, fake) = await _connected();
      final process = _FakeProcess();
      late MirroredDesktopSession child;
      late List<String> arguments;
      final handle = await openDesktopWindow(
        session: session,
        spec: const DesktopWindowSpec(
          title: 'Win',
          workspace: movedTabCloudWorkspace,
          hostId: 'host-7',
        ),
        startProcess: (exe, args, env) async {
          arguments = args;
          unawaited(() async {
            child = await connectDesktopWindow(
              detectDesktopWindow(args, environment: env)!,
            );
            child.confirmReady();
          }());
          return process;
        },
      );
      expect(await handle.ready, isTrue);
      expect(arguments.first, '--new-window');
      expect(child.hostId, 'host-7');
      var ended = false;
      unawaited(child.done.then((_) => ended = true));
      // What closing the tab in the other window does.
      await child.close();
      expect(await handle.outcome, LiveTerminalWindowCloseReason.user);
      await handle.processExited.timeout(const Duration(seconds: 5));
      expect(ended, isTrue);
      expect(
        process.killed,
        isFalse,
        reason: 'It is a whole Atermius window with tabs of its own.',
      );
      expect(fake.controller.isClosed, isFalse);
      await session.close();
    });

    test('revoking the tab takes it away from a window that keeps running', () async {
      final (session, _) = await _connected();
      final process = _FakeProcess();
      late MirroredDesktopSession child;
      final handle = await openDesktopWindow(
        session: session,
        spec: const DesktopWindowSpec(title: 'Win'),
        startProcess: (exe, args, env) async {
          unawaited(() async {
            child = await connectDesktopWindow(
              detectDesktopWindow(args, environment: env)!,
            );
            child.confirmReady();
          }());
          return process;
        },
      );
      expect(await handle.ready, isTrue);
      await handle.close();
      expect(await handle.outcome, LiveTerminalWindowCloseReason.parentClosed);
      await child.done.timeout(const Duration(seconds: 5));
      await handle.processExited.timeout(const Duration(seconds: 5));
      expect(process.killed, isFalse);
      await session.close();
    });

    test('a window that never connected is ended with the attempt', () async {
      final (session, _) = await _connected();
      final process = _FakeProcess();
      final handle = await openDesktopWindow(
        session: session,
        spec: const DesktopWindowSpec(title: 'Win'),
        readyTimeout: const Duration(milliseconds: 80),
        startProcess: (exe, args, env) async => process,
      );
      expect(await handle.ready, isFalse);
      expect(await handle.outcome, LiveTerminalWindowCloseReason.startupFailed);
      await handle.processExited.timeout(const Duration(seconds: 5));
      expect(process.killed, isTrue);
      await session.close();
    });
  });
}

class _Chrome extends WindowChromeController {
  _Chrome() : super(supported: true);
  @override
  WindowChromeState get state => const WindowChromeState(enabled: true);
  @override
  Future<void> start() async {}
  @override
  Future<void> setCloseGuard(Future<void> Function()? guard) async {}
  @override
  Future<void> hide() async {}
  @override
  Future<void> show() async {}
  @override
  Future<void> closeNow() async {}
}

class _Child {
  _Child(this.onReady);
  final VoidCallback? onReady;
  final _ready = Completer<bool>(), _outcome = Completer<LiveTerminalWindowCloseReason>();
  final _exited = Completer<void>();
  int ownerCloses = 0;
  late final handle = LiveTerminalWindowHandle(
    ready: _ready.future,
    closed: _outcome.future.then((_) {}),
    outcome: _outcome.future,
    processExited: _exited.future,
    close: () async {
      ownerCloses++;
      finish(LiveTerminalWindowCloseReason.parentClosed);
    },
    port: 1,
    sessionId: 'x',
  );
  void ready() {
    onReady?.call();
    _ready.complete(true);
  }

  void finish(LiveTerminalWindowCloseReason reason) {
    if (!_ready.isCompleted) _ready.complete(false);
    if (!_outcome.isCompleted) _outcome.complete(reason);
    if (!_exited.isCompleted) _exited.complete();
  }
}


class _FakeProcess implements Process {
  final _exit = Completer<int>();
  bool killed = false;
  @override
  int get pid => 4242;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exit.isCompleted) _exit.complete(-1);
    return true;
  }

  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
