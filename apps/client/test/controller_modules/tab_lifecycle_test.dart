import 'dart:async';

import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/remote_egress_socket.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/ssh/tmux_service.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/terminal/terminal_output_coalescer.dart';
import 'package:aterm_client/terminal/terminal_tab_recovery.dart';
import 'package:aterm_client/terminal/terminal_tab_resources.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/terminal/terminal_tabs.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(id: 'host', name: 'test', address: 'test.invalid');

class _Connection extends Fake implements SshConnection {
  int closes = 0;
  Completer<void>? gate;

  @override
  Future<void> close() async {
    closes++;
    await gate?.future;
  }
}

class _OutputSubscription extends Fake implements StreamSubscription<String> {
  int cancellations = 0;

  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

class _Display extends Fake implements DesktopSession {
  int closes = 0, disposals = 0;

  @override
  Future<void> close() async {
    closes++;
  }

  @override
  void dispose() => disposals++;
}

class _Channel extends Fake implements RemoteEgressSocket {
  final ended = Completer<void>();
  @override
  Future<void> get done => ended.future;
  @override
  String? closeCode;
}

class _Tmux extends Fake implements TmuxAttachHandle {
  int closes = 0;
  @override
  void close() => closes++;
}

class _Workspace {
  final tabs = TerminalTabs();
  final hosts = [_host];
  final events = <String>[];
  bool locked = false;
  int generation = 0;
  Completer<void>? windows, owner;
  _Tmux? handle;
  ReopenTab open = (_, _) async {};
  Future<void> Function(bool Function()) source = (_) async =>
      fail('unexpected source');

  TerminalTabSession add(String id, {bool activate = true}) {
    final tab = TerminalTabSession(id: id, host: _host);
    tabs.add(tab, activate: activate);
    recovery.install(tab);
    return tab;
  }

  late final TerminalTabRecovery recovery = TerminalTabRecovery(
    tabs: tabs,
    scope: () => locked
        ? null
        : (
            authGeneration: 1,
            vaultGeneration: generation,
            apiGeneration: 1,
            accountId: 'a',
            deviceId: 'd',
            vaultId: 'v',
          ),
    hosts: hosts,
    savedNow: (_) => hosts.single,
    requested: (_) => events.add('requested'),
    terminal: (host, tab) => open(host, tab),
    desktop: (_, _) async => fail('unexpected desktop'),
    bySource: (host, tab, current) => source(current),
    console: (_) async => fail('unexpected console'),
    attachCloud: (_) async => fail('unexpected attach'),
    attachRemote: (_) async => fail('unexpected remote attachment'),
    openCloud: (_) async => events.add('cloud'),
    disconnect: (id) => resources.disconnect(id),
    close: closer.close,
    friendlyError: (_) => 'refusal',
    changed: () => events.add('changed'),
  );

  late final resources = TerminalTabResources(
    tabs: tabs,
    locked: () => locked,
    invalidate: recovery.invalidate,
    closeTab: closer.close,
    detachHost: (_) async => events.add('detach'),
    cancelViewer: (_) => events.add('cancel viewer'),
    stopRemote: (tab) => events.add('stop ${tab.id}'),
    closePendingConsole: (_) {},
    detachTmux: (_) {
      final current = handle;
      handle = null;
      return current;
    },
    clearShell: (tab, {required clearHistory}) =>
        tab.disableShellIntegration(clearHistory: clearHistory),
    remoteRefusal: recovery.noteRemoteRefusal,
    cleanupEnded: TerminalTabResources.cleanup,
    friendlyError: (_) => 'transport failed',
    changed: () => events.add('changed'),
  );

  late final TerminalTabCloser closer = TerminalTabCloser(
    tabs: tabs,
    closeWindows: (tab) async {
      events.add('windows ${tab.id}');
      await windows?.future;
    },
    closeOwner: () async {
      events.add('owner');
      await owner?.future;
    },
    removed: (id) => events.add('remove $id'),
    cleared: () => events.add('clear'),
    release: (tab) => resources.release(tab),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Workspace w;
  setUp(() => w = _Workspace());
  tearDown(() => w.closer.closeAll());

  test(
    'background tabs, reorder and detached neighbours preserve visible focus',
    () async {
      final a = w.add('a');
      final b = w.add('b');
      final c = w.add('c', activate: false);
      final d = w.add('d', activate: false);
      expect(w.tabs.active, same(b));
      expect(w.tabs.reorder('c', 'missing'), isFalse);
      expect(w.tabs.reorder('d', 'b'), isTrue);
      expect(w.tabs.markDetached('d', true), isTrue);
      expect(w.tabs.all, [a, d, b, c]);
      expect(w.tabs.visible, [a, b, c]);
      expect(() => w.tabs.all.clear(), throwsUnsupportedError);
      await w.closer.close('b');
      expect(w.tabs.active, same(a));
      await w.closer.close('a');
      expect(w.tabs.active, same(c));
      w.tabs.markDetached('c', true);
      expect(w.tabs.active, isNull);
      w.tabs.markDetached('d', false);
      expect(w.tabs.active, same(d));
      expect(w.tabs.activate('b'), isFalse);
      expect(w.tabs.activate('d'), isFalse);
    },
  );

  test(
    'repeated close waits for the renderer and one transport release',
    () async {
      final tab = w.add('a');
      final ssh = _Connection()..gate = Completer<void>();
      tab.connection = ssh;
      w.windows = Completer<void>();
      final closing = w.closer.close(tab.id);
      expect(w.closer.close(tab.id), same(closing));
      expect(tab.closed, isFalse);
      expect(ssh.closes, 0);
      w.windows!.complete();
      await pumpEventQueue();
      expect(tab.closed, isTrue);
      expect(w.closer.close(tab.id), same(closing));
      var locked = false;
      final lock = w.closer.closeAll()..then((_) => locked = true);
      await pumpEventQueue();
      expect(locked, isFalse);
      ssh.gate!.complete();
      await Future.wait([lock, closing]);
      await w.closer.close(tab.id);
      expect(ssh.closes, 1);
      expect(w.events, ['windows a', 'remove a', 'stop a', 'owner', 'clear']);
    },
  );

  test(
    'lock wins a window close race and retires prompts, retries and timers',
    () async {
      final first = w.add('a');
      final second = w.add('b')..detached = true;
      final ssh = _Connection();
      first.connection = ssh;
      final cancellation = second.connectionCancellation!;
      final progress = second.connectProgress..begin();
      final answer = progress.ask('prompt');
      final recovery = second.recovery!;
      second.cloudResizeDebounce = Timer(const Duration(minutes: 1), () {});
      final output = second.outputCoalescer = TerminalOutputCoalescer(
        onFlush: (_) => fail('late output'),
      );
      w.windows = Completer<void>();
      final closing = w.closer.close(first.id);
      w.locked = true;
      await w.resources.disconnect(first.id);
      expect(first.connection, same(ssh));
      final lock = w.closer.closeAll();
      expect(w.closer.closeAll(), same(lock));
      await pumpEventQueue();
      expect(w.tabs.all, isEmpty);
      expect(w.tabs.active, isNull);
      expect(progress.retired, isTrue);
      expect(await answer, isFalse);
      expect(second.sshAuthenticationCancelled.isCompleted, isTrue);
      expect(cancellation.isCancelled, isTrue);
      expect(second.recovery, isNull);
      expect(recovery.available, isFalse);
      expect(output.isClosed, isTrue);
      expect(second.cloudResizeDebounce!.isActive, isFalse);
      w.windows!.complete();
      await Future.wait([lock, closing]);
      expect(ssh.closes, 1);
      expect(w.events, ['windows a', 'owner', 'clear', 'stop a', 'stop b']);
    },
  );

  test(
    'a later workspace can close while previous history is draining',
    () async {
      final drain = Completer<void>();
      w.add('old').shellHistoryPersistenceQueue = drain.future;
      final previous = w.closer.closeAll();
      await pumpEventQueue();
      final next = w.add('new');
      await w.closer.close(next.id);
      expect(next.closed, isTrue);
      final other = w.add('other');
      final current = w.closer.closeAll();
      await pumpEventQueue();
      expect(other.closed, isTrue);
      drain.complete();
      await Future.wait([previous, current]);
    },
  );

  test(
    'only an error cancels output and both dropped connections are drained',
    () async {
      final tab = w.add('a');
      final first = tab.connection = _Connection()..gate = Completer<void>();
      final done = tab.outputSubscription = _OutputSubscription();
      w.resources.ended(tab, first);
      final second = tab.connection = _Connection()..gate = Completer<void>();
      final failed = tab.outputSubscription = _OutputSubscription();
      w.resources.ended(tab, second, error: StateError('lost'));

      first.gate!.complete();
      await pumpEventQueue();
      var released = false;
      final close = w.closer.closeAll()..then((_) => released = true);
      await pumpEventQueue();
      final releasedEarly = released;
      second.gate!.complete();
      await close;
      expect(done.cancellations, 0, reason: 'onDone already ended the stream');
      expect(failed.cancellations, 1);
      expect(first.closes, 1);
      expect(second.closes, 1);
      expect(releasedEarly, isFalse, reason: 'the second close was pending');
      expect(released, isTrue);
    },
  );

  test(
    'old SSH end and remote refusal cannot overwrite a new interruption',
    () async {
      final tab = w.add('a');
      final old = _Connection();
      final current = _Connection();
      final channel = _Channel();
      tab.connection = old;
      tab.remoteEgress = channel;
      tab.recovery!.update(connected: true);
      w.resources.ended(tab, old);
      w.open = (host, target) async {
        target.connectionGeneration++;
        target.state = 'connected';
        target.connection = current;
      };
      await w.recovery.reconnect(tab.id);
      final coalescer = tab.outputCoalescer = TerminalOutputCoalescer(
        onFlush: (_) {},
      );
      w.resources.ended(tab, old, error: StateError('obsolete'));
      expect(tab.connection, same(current));
      expect(tab.state, 'connected');
      expect(coalescer.isClosed, isFalse);
      w.resources.ended(tab, current, error: StateError('current'));
      channel.closeCode = RemoteErrorCode.peerDenied;
      channel.ended.complete();
      await pumpEventQueue();
      expect(tab.errorMessage, 'transport failed');
      expect(tab.recovery!.lastDisconnectReason, 'transport_error');
      expect(tab.recovery!.lastDisconnectMessage, isNull);
      expect(old.closes, 1);
      expect(current.closes, 1);
    },
  );

  test('a thrown reconnect cannot leave the next restore stuck connecting', () async {
    final tab = w.add('a')..state = 'disconnected';
    final recovery = tab.recovery!;
    recovery.update(connected: true);
    recovery.update(connected: false);
    w.open = (_, target) async {
      target.state = 'connecting';
      throw StateError('offline');
    };
    await recovery.retry(manual: false);
    expect(tab.state, 'failed');
    expect(tab.connectProgress.isVisible, isFalse);
    w.open = (_, target) async {
      target.state = 'connected';
    };
    await recovery.retry();
    expect(tab.state, 'connected');
    expect(recovery.interrupted, isFalse);
  });

  test('a late refusal is ignored even during reconnect preparation', () async {
    final tab = w.add('a')..state = 'disconnected';
    final channel = tab.remoteEgress = _Channel();
    w.recovery.noteRemoteRefusal(tab);
    final preparing = Completer<void>();
    w.open = (_, _) => preparing.future;
    final reconnect = w.recovery.reconnect(tab.id);
    channel.closeCode = RemoteErrorCode.peerDenied;
    channel.ended.complete();
    await pumpEventQueue();
    expect(tab.errorMessage, isNull);
    preparing.complete();
    await reconnect;
    final active = tab.remoteEgress = _Channel();
    w.recovery.noteRemoteRefusal(tab);
    active.closeCode = RemoteErrorCode.peerDenied;
    active.ended.complete();
    await pumpEventQueue();
    expect(tab.errorMessage, 'refusal');
    expect(tab.recovery!.lastDisconnectMessage, 'refusal');
  });

  test('a superseded source lookup cannot act on the next retry', () async {
    final tab = w.add('a')..sourceErrorCode = RemoteErrorCode.targetOffline;
    w.recovery.fail(tab, tab.connectProgress.begin(), StateError('offline'));
    final gate = Completer<void>();
    var starts = 0;
    w.source = (current) async {
      await gate.future;
      if (current()) starts++;
    };
    final first = w.recovery.retry(tab.id);
    final next = w.recovery.retry(tab.id);
    gate.complete();
    await Future.wait([first, next]);
    expect(starts, 1);
  });

  test(
    'a stopped retry cannot surface its late precondition failure',
    () async {
      final tab = w.add('a');
      final progress = tab.connectProgress;
      w.recovery.fail(tab, progress.begin(), StateError('initial'));
      final failed = Completer<void>();
      w.open = (_, target) {
        target.connectProgress.begin();
        return failed.future;
      };
      final retry = w.recovery.retry(tab.id);
      final attempt = progress.attempt;
      await w.resources.cancel(tab.id);
      w.recovery.fail(tab, attempt, StateError('stale'));
      failed.completeError(StateError('late'));
      await retry;
      expect(progress.phase, ConnectPhase.cancelled);
      expect(tab.state, 'disconnected');
      expect(tab.errorMessage, isNull);
      expect(w.recovery.canRetry(tab.id), isTrue);
      w.hosts.clear();
      expect(w.recovery.canRetry(tab.id), isFalse);
      w.hosts.add(_host);
      w.generation++;
      expect(w.recovery.canRetry(tab.id), isFalse);
    },
  );

  test(
    'disconnect detaches immediately and final close waits for its cleanup',
    () async {
      final tab = w.add('a');
      final ssh = _Connection()..gate = Completer<void>();
      tab.connection = ssh;
      final stop = w.resources.disconnect(tab.id);
      expect(tab.connection, isNull);
      expect(w.tabs.active, same(tab));
      expect(tab.state, 'disconnected');
      var released = false;
      final close = w.closer.close(tab.id)..then((_) => released = true);
      await pumpEventQueue();
      expect(released, isFalse);
      ssh.gate!.complete();
      await Future.wait([stop, close]);
      expect(ssh.closes, 1);
    },
  );

  test('cancel keeps the closed desktop mounted until disposal', () async {
    final tab = w.add('a');
    final display = tab.desktop = _Display();
    tab.connectProgress.begin();
    await w.resources.cancel(tab.id);
    await w.resources.cancel(tab.id);
    expect(tab.desktop, same(display));
    expect(display.disposals, 0);
    await w.closer.close(tab.id);
    expect(display.closes, 1);
    expect(display.disposals, 1);
    expect(tab.desktop, isNull);
  });

  test(
    'failed output cancellation still releases tmux, SSH and the mirror',
    () async {
      final tab = w.add('a');
      final ssh = tab.connection = _Connection();
      final handle = w.handle = _Tmux();
      final stream = StreamController<String>(
        onCancel: () => throw StateError('cancel failed'),
      );
      tab.outputSubscription = stream.stream.listen((_) {});
      tab.terminal.onOutput = (_) {};
      await expectLater(w.closer.close(tab.id), throwsStateError);
      expect(tab.terminal.onOutput, isNull);
      expect(handle.closes, 1);
      expect(ssh.closes, 1);
      expect(tab.connection, isNull);
      expect(tab.outputSubscription, isNull);
      await stream.close();
    },
  );

  test('a close overtaken by lock waits for the same resource drain', () async {
    final tab = w.add('a');
    final ssh = tab.connection = _Connection()..gate = Completer<void>();
    w.windows = Completer<void>();
    var finished = false;
    final closing = w.closer.close(tab.id)..then((_) => finished = true);
    final lock = w.closer.closeAll();
    await pumpEventQueue();
    w.windows!.complete();
    await pumpEventQueue();
    expect(ssh.closes, 1);
    expect(finished, isFalse);
    ssh.gate!.complete();
    await Future.wait([closing, lock]);
    expect(ssh.closes, 1);
  });

  test('rapid retries only replace a failed cloud tab once', () async {
    final tab = w.add('a')..cloudVaultId = 'v';
    w.recovery.fail(tab, tab.connectProgress.begin(), StateError('failed'));
    w.windows = Completer<void>();
    final retry = w.recovery.retry(tab.id);
    final second = w.recovery.retry(tab.id);
    w.windows!.complete();
    await Future.wait([retry, second]);
    expect(w.events.where((event) => event == 'cloud'), hasLength(1));
  });

  test('a cloud retry cannot start a window in a changed workspace', () async {
    final tab = w.add('a')..cloudVaultId = 'v';
    w.recovery.fail(tab, tab.connectProgress.begin(), StateError('failed'));
    w.windows = Completer<void>();
    final retry = w.recovery.retry(tab.id);
    w.generation++;
    w.windows!.complete();
    await retry;
    expect(tab.closed, isTrue);
    expect(w.events, isNot(contains('cloud')));
  });
}
