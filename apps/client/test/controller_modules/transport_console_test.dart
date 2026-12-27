import 'dart:async';

import 'package:aterm_client/console/local_console.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/terminal/console_sessions.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_local_console.dart';

class _PendingPort extends FakeLocalConsole implements LocalConsoleStartup {
  final permission = Completer<void>();
  @override
  Future<void> get ready => permission.future;
}

void main() {
  late ConsoleSessions sessions;
  late TerminalTabSession tab;

  setUp(() {
    sessions = ConsoleSessions(
      newId: () => 'host',
      createTab: (host, {required activate}) =>
          tab = TerminalTabSession(id: 'tab', host: host),
      isOpen: (candidate) => identical(candidate, tab) && !candidate.closed,
      changed: () {},
      openerOverride: () => null,
    );
  });

  tearDown(() async {
    tab.closed = true;
    await tab.outputSubscription?.cancel();
    tab.resetOutputCoalescer();
    await tab.console?.close();
  });

  test('late USB denial cannot clear a retry waiting for permission', () async {
    final first = _PendingPort(), second = _PendingPort();
    final opening = sessions.open(
      serialPort: 'usb:1',
      consoleOpener: () => first,
    );
    expect(tab.pendingConsole, same(first));
    tab.connectionGeneration++;
    ConsoleSessions.closePending(tab);
    expect(first.closed, isTrue);
    final retry = sessions.open(
      serialPort: 'usb:1',
      baudRate: 9600,
      reuseTab: tab,
      consoleOpener: () => second,
    );
    first.permission.completeError(const LocalConsoleStartException('denied'));
    expect(await opening, isNull);
    expect(tab.pendingConsole, same(second));
    expect(tab.connectProgress.phase, ConnectPhase.loading);
    second.permission.complete();
    expect(await retry, tab.id);
    expect(tab.pendingConsole, isNull);
    expect(tab.console, same(second));
    expect(tab.consoleBaudRate, 9600);
    expect(tab.consoleShell, isNull);
    expect(tab.errorMessage, isNull);
  });

  test('PTY stdout can finish after the exit code', () async {
    final console = FakeLocalConsole();
    await sessions.open(consoleOpener: () => console);
    console.completeExitCodeOnly(0);
    await pumpEventQueue();
    expect(tab.state, 'disconnected');
    console.emit('tail-after-exit');
    await console.finishOutput();
    expect(tab.terminal.buffer.getText(), contains('tail-after-exit'));
    expect(tab.outputCoalescer, isNull);
  });

  test('unexpected launch errors never echo the native exception', () async {
    final id = await sessions.open(
      consoleOpener: () => throw StateError('private-path'),
    );
    expect(id, tab.id);
    expect(tab.state, 'disconnected');
    expect(tab.connectProgress.error, currentL10n.couldntStartTheLocalShell);
    expect(tab.terminal.buffer.getText(), isNot(contains('private-path')));
  });
}
