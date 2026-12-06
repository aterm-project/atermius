import 'package:aterm_client/ssh/scp_transfer_types.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:aterm_client/terminal/live_terminal_window.dart';
import 'package:aterm_client/terminal/mirrored_terminal.dart';
import 'package:aterm_client/platform/window_tab_merge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

class _RealNetwork extends HttpOverrides {}

class _PoisonProxy extends HttpOverrides {
  int proxyLookups = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (_) {
          proxyLookups++;
          return 'PROXY 127.0.0.1:1';
        };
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
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  _networkTest('merge is acknowledged and restores the original terminal callbacks and history', () async {
    final inputs = <String>[];
    final terminal = MirroredTerminal(onOutput: inputs.add)
      ..write('preserved history\r\n');
    final broker = await LiveTerminalBroker.bind(
      terminal: terminal,
      title: 'shell',
    );
    final client = await connectLiveTerminalWindow(broker.launch);
    client.attach(Terminal());
    client.confirmReady();
    expect(await broker.ready, isTrue);
    broker.tabMerge.onRequest = (action, _) async =>
        action == WindowTabMergeAction.returnToSource;
    expect(await client.tabMerge!.mergeBack(), isTrue);
    expect(await broker.outcome, LiveTerminalWindowCloseReason.merged);
    await client.done;
    expect(terminal.buffer.getText(), contains('preserved history'));
    terminal.textInput('same session');
    expect(inputs, ['same session']);
    await client.close();
    await terminal.closeMirror();
  });

  _networkTest(
    'a rejected merge keeps the moved terminal connected and interactive',
    () async {
      final inputs = <String>[];
      final terminal = MirroredTerminal(onOutput: inputs.add);
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'shell',
      );
      final client = await connectLiveTerminalWindow(broker.launch);
      client.attach(Terminal());
      client.confirmReady();
      expect(await broker.ready, isTrue);
      broker.tabMerge.onRequest = (_, _) async => false;
      expect(await client.tabMerge!.mergeBack(), isFalse);
      expect(client.connected, isTrue);
      client.input('still connected');
      await _until(() => inputs.isNotEmpty);
      expect(inputs, ['still connected']);
      await broker.close();
      await client.close();
      await terminal.closeMirror();
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  _networkTest(
    'authenticated child replays output and forwards input/resize to the same SSH callbacks',
    () async {
      final input = <String>[];
      final sizes = <(int, int)>[];
      final fileRequests = <SshTransferProtocol>[];
      final terminal = MirroredTerminal(
        onOutput: input.add,
        onResize: (columns, rows, _, _) => sizes.add((columns, rows)),
      );
      terminal.write('before-window\r\n');
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'test session',
        onOpenFiles: fileRequests.add,
      );
      final client = await connectLiveTerminalWindow(broker.launch);
      expect(client.canOpenFiles, isTrue);
      // The tab the window makes for the session: its terminal is bound to
      // the client the way a connection would be.
      final view = Terminal();
      view.onOutput = client.input;
      view.onResize = client.resize;
      client.attach(view);
      expect(view.buffer.getText(), contains('before-window'));
      var sourceReady = false;
      unawaited(broker.ready.then((value) => sourceReady = value));
      expect(
        sourceReady,
        isFalse,
        reason: 'A socket alone is not a painted child terminal.',
      );
      client.confirmReady();
      expect(await broker.ready, isTrue);
      await _until(() => terminal.onOutput == null);
      view.textInput('echo live\n');
      await _until(() => input.contains('echo live\n'));
      client.openFiles();
      client.openFiles(SshTransferProtocol.scp);
      await _until(() => fileRequests.length == 2);
      expect(fileRequests, [SshTransferProtocol.sftp, SshTransferProtocol.scp]);
      view.resize(120, 40, 1200, 800);
      await _until(() => sizes.contains((120, 40)));
      terminal.write('after-window\r\n');
      await _until(
        () => view.buffer.getText().contains('after-window'),
      );
      await client.close();
      expect(await broker.outcome, LiveTerminalWindowCloseReason.transportLost);
      expect(terminal.onOutput, isNotNull);
      terminal.textInput('still-alive');
      expect(input.last, 'still-alive');
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'historical VT queries are silent and each live query replies exactly once',
    () async {
      final replies = <String>[];
      final terminal = MirroredTerminal(onOutput: replies.add);
      terminal.write('\x1b[6n');
      expect(replies, hasLength(1));
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'queries',
      );
      final client = await connectLiveTerminalWindow(broker.launch);
      final view = Terminal()..onOutput = client.input;
      client.attach(view);
      expect(
        replies,
        hasLength(1),
        reason: 'History must never replay device replies into SSH.',
      );
      client.confirmReady();
      await broker.ready;
      // owner packet precedes this live output on the same ordered socket.
      terminal.write('\x1b[6n');
      await _until(() => replies.length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(replies, hasLength(2));
      await client.close();
      await broker.closed;
      terminal.write('\x1b[6n');
      expect(
        replies,
        hasLength(3),
        reason: 'Transport loss restores source reply ownership.',
      );
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'wrong capability and browser Origin are rejected without consuming the one-use receiver',
    () async {
      final terminal = MirroredTerminal(onOutput: (_) {});
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'auth',
      );
      final launch = broker.launch;
      final url = 'ws://127.0.0.1:${launch.port}/live/${launch.sessionId}';
      Future<WebSocket> connect(String cap, String origin) => WebSocket.connect(
        url,
        protocols: ['atermius-terminal-v1'],
        headers: {'Origin': origin, 'Authorization': 'Bearer $cap'},
      );
      await expectLater(
        connect('x' * 43, 'atermius://terminal-window'),
        throwsA(isA<WebSocketException>()),
      );
      await expectLater(
        connect(launch.capability, 'https://evil.example'),
        throwsA(isA<WebSocketException>()),
      );
      final client = await connectLiveTerminalWindow(launch);
      client.confirmReady();
      await broker.ready;
      await expectLater(
        connect(launch.capability, 'atermius://terminal-window'),
        throwsA(isA<WebSocketException>()),
      );
      await client.close();
      await broker.closed;
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'explicit child close intent is distinguished from transport loss',
    () async {
      final terminal = MirroredTerminal(onOutput: (_) {});
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'user close',
      );
      final client = await connectLiveTerminalWindow(broker.launch);
      client.confirmReady();
      await broker.ready;
      await client.requestUserClose();
      expect(await broker.outcome, LiveTerminalWindowCloseReason.user);
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'a receiver that does not acknowledge output is disconnected without stopping source SSH',
    () async {
      final input = <String>[];
      final terminal = MirroredTerminal(onOutput: input.add);
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'backpressure',
      );
      final launch = broker.launch;
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${launch.port}/live/${launch.sessionId}',
        protocols: ['atermius-terminal-v1'],
        headers: {
          'Origin': 'atermius://terminal-window',
          'Authorization': 'Bearer ${launch.capability}',
        },
      );
      final subscription = socket.listen(
        (_) {},
      ); // Deliberately omit ready/acks.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      terminal.write('x' * (1024 * 1024));
      await broker.closed;
      expect(await broker.ready, isFalse);
      expect(await broker.outcome, LiveTerminalWindowCloseReason.transportLost);
      terminal.textInput('source-survives');
      expect(input.last, 'source-survives');
      expect(terminal.retainedBytes, lessThanOrEqualTo(512 * 1024));
      await subscription.cancel();
      await socket.close();
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'unclaimed child launch times out and leaves original terminal callbacks intact',
    () async {
      final input = <String>[];
      final terminal = MirroredTerminal(onOutput: input.add);
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'timeout',
        readyTimeout: const Duration(milliseconds: 20),
      );
      expect(await broker.ready, isFalse);
      expect(await broker.outcome, LiveTerminalWindowCloseReason.startupFailed);
      terminal.textInput('still-here');
      expect(input, ['still-here']);
      await terminal.closeMirror();
    },
  );
  test(
    'mirrored raw history is bounded and preserves multi-byte characters at chunk boundaries',
    () async {
      final terminal = MirroredTerminal(maxHistoryBytes: 8192);
      final chunks = <String>[];
      final subscription = terminal.mirroredOutput.listen(
        (chunk) => chunks.add(chunk.data),
      );
      final output = '${'x' * 4095}🌍${'界' * 5000}';
      terminal.write(output);
      expect(chunks.join(), output);
      expect(chunks.any((chunk) => chunk.contains('\ufffd')), isFalse);
      expect(terminal.retainedBytes, lessThanOrEqualTo(8192));
      expect(terminal.historyTruncated, isTrue);
      expect(
        utf8.encode(terminal.history.join()).length,
        terminal.retainedBytes,
      );
      await subscription.cancel();
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'terminal capability connection bypasses inherited proxy configuration',
    () async {
      final terminal = MirroredTerminal(onOutput: (_) {});
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'direct only',
      );
      final poison = _PoisonProxy();
      final client = await HttpOverrides.runWithHttpOverrides(
        () => connectLiveTerminalWindow(broker.launch),
        poison,
      );
      client.confirmReady();
      expect(await broker.ready, isTrue);
      expect(
        poison.proxyLookups,
        0,
        reason: 'No proxy may observe a loopback capability.',
      );
      await client.close();
      await broker.closed;
      await terminal.closeMirror();
    },
  );
  _networkTest(
    'oversized authenticated frames are rejected by the native WebSocket parser',
    () async {
      final input = <String>[];
      final terminal = MirroredTerminal(onOutput: input.add);
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'native frame bound',
      );
      final launch = broker.launch;
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${launch.port}/live/${launch.sessionId}',
        protocols: ['atermius-terminal-v1'],
        headers: {
          'Origin': 'atermius://terminal-window',
          'Authorization': 'Bearer ${launch.capability}',
        },
      );
      final initialized = Completer<int>(), done = Completer<void>();
      final subscription = socket.listen(
        (message) {
          final data = jsonDecode(message as String) as Map<String, dynamic>;
          if (data['type'] == 'init')
            initialized.complete(data['sequence'] as int);
        },
        onDone: () {
          done.complete();
        },
        onError: (Object _) {
          if (!done.isCompleted) done.complete();
        },
      );
      socket.add(
        jsonEncode({'type': 'ready', 'sequence': await initialized.future}),
      );
      await broker.ready;
      socket.add(jsonEncode({'type': 'input', 'data': 'x' * 100000}));
      await done.future.timeout(const Duration(seconds: 3));
      // Dart's maxPayloadLength contract rejects the frame as protocolError
      // (1002), before our application-level normal close path can run.
      expect(socket.closeCode, WebSocketStatus.protocolError);
      expect(await broker.outcome, LiveTerminalWindowCloseReason.transportLost);
      expect(input, isEmpty);
      await subscription.cancel();
      await socket.close();
      await terminal.closeMirror();
    },
  );

  group('a workspace window that shows the tab', () {
    _networkTest(
      'output printed while the window is still starting waits for the tab, in order, and a busy session is not taken for a stalled window',
      () async {
        final replies = <String>[];
        final terminal = MirroredTerminal(onOutput: replies.add);
        terminal.write('first\r\n');
        final broker = await LiveTerminalBroker.bind(
          terminal: terminal,
          title: 'busy',
          hostId: 'host-1',
        );
        final client = await connectLiveTerminalWindow(broker.launch);
        expect(client.hostId, 'host-1');
        // More chunks than the broker lets a receiver leave unacknowledged
        // (256), with a query among them that the source already answered.
        // They arrive over several turns of the event loop, as SSH output
        // does, and are acknowledged although no tab shows them yet.
        for (var i = 0; i < 400; i++) {
          terminal.write('line $i\r\n');
          if (i % 25 == 24) {
            await Future<void>.delayed(const Duration(milliseconds: 3));
          }
        }
        terminal.write('\x1b[6n');
        expect(replies, hasLength(1));
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(client.connected, isTrue);
        final view = Terminal(maxLines: 2000)
          ..onOutput = client.input
          ..onResize = client.resize;
        client.attach(view);
        final text = view.buffer.getText();
        expect(text, contains('first'));
        expect(text, contains('line 0'));
        expect(text, contains('line 399'));
        expect(text.indexOf('line 7\n'), lessThan(text.indexOf('line 399')));
        client.confirmReady();
        expect(await broker.ready, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          replies,
          hasLength(1),
          reason: 'What was printed before this window answers is silent.',
        );
        terminal.write('\x1b[6n');
        await _until(() => replies.length == 2);
        await client.close();
        await broker.closed;
        await terminal.closeMirror();
      },
    );
    _networkTest(
      'the size the tab has here reaches the session once the tab is confirmed',
      () async {
        final sizes = <(int, int)>[];
        final terminal = MirroredTerminal(
          onOutput: (_) {},
          onResize: (columns, rows, _, _) => sizes.add((columns, rows)),
        );
        final broker = await LiveTerminalBroker.bind(
          terminal: terminal,
          title: 'size',
        );
        final client = await connectLiveTerminalWindow(broker.launch);
        final view = Terminal()
          ..onOutput = client.input
          ..onResize = client.resize;
        client.attach(view);
        // Laid out before the first frame, i.e. before the confirmation.
        view.resize(132, 43, 0, 0);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(sizes, isEmpty);
        client.confirmReady();
        await broker.ready;
        await _until(() => sizes.contains((132, 43)));
        await client.close();
        await broker.closed;
        await terminal.closeMirror();
      },
    );
    _networkTest(
      'a paste larger than one message, and than a second of input, arrives whole',
      () async {
        final input = StringBuffer();
        final terminal = MirroredTerminal(onOutput: input.write);
        final broker = await LiveTerminalBroker.bind(
          terminal: terminal,
          title: 'paste',
        );
        final client = await connectLiveTerminalWindow(broker.launch);
        final view = Terminal()..onOutput = client.input;
        client.attach(view);
        client.confirmReady();
        await broker.ready;
        // 400 KiB with a surrogate pair on every piece boundary candidate.
        final pasted = '😀' * (200 * 1024);
        client.input(pasted);
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (input.length < pasted.length &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(client.connected, isTrue);
        expect(input.toString(), pasted);
        await client.close();
        await broker.closed;
        await terminal.closeMirror();
      },
    );
    _networkTest(
      'ending the mirror tells the window, which then takes the tab away',
      () async {
        final terminal = MirroredTerminal(onOutput: (_) {});
        final broker = await LiveTerminalBroker.bind(
          terminal: terminal,
          title: 'release',
        );
        expect(broker.claimed, isFalse);
        final client = await connectLiveTerminalWindow(broker.launch);
        expect(broker.claimed, isTrue);
        client.confirmReady();
        await broker.ready;
        var ended = false;
        unawaited(client.done.then((_) => ended = true));
        // The owner revokes the tab (its session closed, or it locked).
        await broker.close();
        await _until(() => ended);
        expect(client.connected, isFalse);
        expect(await broker.outcome, LiveTerminalWindowCloseReason.parentClosed);
        await terminal.closeMirror();
      },
    );
    test('a process that never connected is not a window yet', () async {
      final terminal = MirroredTerminal(onOutput: (_) {});
      final broker = await LiveTerminalBroker.bind(
        terminal: terminal,
        title: 'unclaimed',
      );
      await broker.close();
      expect(broker.claimed, isFalse);
      await terminal.closeMirror();
    });
    test('launch arguments start a workspace window and name the workspace', () {
      const capability = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      const session = 'BBBBBBBBBBBBBBBBBBBBBB';
      final arguments = liveTerminalWindowArguments(
        port: 4242,
        sessionId: session,
        workspace: movedTabCloudWorkspace,
      );
      expect(arguments.first, '--new-window');
      // The Windows runner gives windows started with this prefix an icon
      // and taskbar group of their own; a workspace window keeps the app's.
      expect(
        arguments.any((value) => value.startsWith('--terminal-window-port=')),
        isFalse,
      );
      // The macOS runner only passes on arguments with this prefix.
      expect(
        arguments.skip(1).every((v) => v.startsWith('--terminal-window-')),
        isTrue,
      );
      final launch = detectLiveTerminalWindow(
        arguments,
        environment: {'ATERMIUS_TERMINAL_WINDOW_CAPABILITY': capability},
      )!;
      expect(launch.port, 4242);
      expect(launch.sessionId, session);
      expect(launch.workspace, movedTabCloudWorkspace);
      expect(detectLiveTerminalWindow(const ['--new-window']), isNull);
      for (final bad in [
        // The terminal-only window of earlier versions.
        ['--terminal-window-port=4242', '--terminal-window-session=$session'],
        [...arguments, '--terminal-window-tab-port=1'],
        [arguments[0], arguments[1]],
        [...arguments.take(3), '--terminal-window-tab-workspace=other'],
      ]) {
        expect(
          () => detectLiveTerminalWindow(
            bad,
            environment: {'ATERMIUS_TERMINAL_WINDOW_CAPABILITY': capability},
          ),
          throwsFormatException,
          reason: '$bad',
        );
      }
      expect(
        () => detectLiveTerminalWindow(arguments, environment: const {}),
        throwsFormatException,
        reason: 'No capability in the environment.',
      );
    });
  });
}
