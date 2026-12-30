import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/domain/host_credential.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ssh/cloud_ssh_windows.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/terminal/cloud_ssh_sessions.dart';
import 'package:aterm_client/terminal/cloud_ssh_size.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/terminal/session_recovery.dart';
import 'package:aterm_client/terminal/terminal_join_api.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(id: 'host', name: 'Shell', address: 'host.invalid');
const _guest = CloudSshJoinable(
  sessionId: 'room',
  hostId: 'host',
  starter: 'starter',
  columns: 80,
  rows: 24,
  participants: 1,
);
const _gone = ApiException(statusCode: 404, code: 'gone', message: '');
const _offline = ApiTransportException(method: 'GET', path: '/ticket');

CloudSshSession _window([String id = 'room', String host = 'host']) =>
    CloudSshSession.fromJson({
      'session_id': id,
      'host_id': host,
      'host_name': 'Shell',
      'window_name': 'Shell',
      'state': 'running',
      'attached_devices': 1,
    });

class _Link extends Fake implements CloudSshAttachment {
  @override
  int columns = 80, rows = 24;
  @override
  bool remoteEnded = false, removed = false;
  @override
  final roster = ValueNotifier<CloudSshRoster?>(null);
  final text = StreamController<String>(sync: true);
  @override
  Stream<String> get output => text.stream;
  final closed = Completer<void>();
  @override
  Future<void> get done => closed.future;
  @override
  Future<void> close() async {
    if (closed.isCompleted) return;
    closed.complete();
    unawaited(text.close());
  }

  @override
  void resize(int width, int height) {
    columns = width;
    rows = height;
  }
}

/// Records calls at the client boundary. No HTTP, sockets or stored credentials.
class _Calls extends Fake implements CloudSshApi {
  final windows = <CloudSshSession>[];
  final attached = <String>[], started = <String>[], stopped = <String>[];
  final links = <_Link>[];
  int probes = 0;
  Object? attachError, startError, stopError;
  Completer<_Link>? pending;
  final attaching = Completer<void>();
  @override
  Future<List<CloudSshSession>> list() async => windows;
  @override
  Future<Map<String, dynamic>> probe(HostRecord host) async {
    probes++;
    return {'algorithm': 'ssh-ed25519', 'fingerprint': 'reviewed'};
  }

  @override
  Future<CloudSshSession> start({
    required String id,
    required HostRecord host,
    required CredentialRecord credential,
    required String fingerprint,
    required String windowName,
  }) async {
    expect(fingerprint, 'reviewed');
    started.add(id);
    if (startError case final error?) throw error;
    return _window(id);
  }

  @override
  Future<_Link> attach(
    String id, {
    required void Function(int, int) onResize,
    bool collaboration = false,
  }) async {
    attached.add(id);
    if (!attaching.isCompleted) attaching.complete();
    if (attachError case final error?) throw error;
    final link = pending == null ? _Link() : await pending!.future;
    links.add(link);
    return link;
  }

  @override
  Future<void> stop(String id) async {
    stopped.add(id);
    if (stopError case final error?) throw error;
  }
}

class _Tabs {
  final calls = _Calls();
  final tabs = <TerminalTabSession>[];
  final shown = <String>[];
  bool canWrite = true, locked = false, approved = true;
  String? server = 'https://server.invalid';
  String vault = 'vault';
  String login = 'user';
  HostRecord saved = _host;
  Future<bool>? gate;
  void Function()? reviewing;
  late final sessions = CloudSshSessions(
    windows: CloudSshWindows(
      savedHost: (_) => saved,
      latestHost: (_) => saved,
      resolveCredential: (_) => HostCredentialResolution(
        source: HostCredentialSource.hostOverride,
        credential: CredentialRecord(
          id: 'login',
          name: 'Login',
          username: login,
        ),
      ),
    ),
    size: CloudSshSize(isOpen: (tab) => !tab.closed, applySize: (_, _, _) {}),
    workspace: () => CloudSshWorkspace(
      serverUrl: server,
      accountId: 'account',
      vaultId: vault,
      capabilities: const [
        'cloud_ssh',
        cloudSshJoinCapability,
        terminalJoinCapability,
      ],
      canWrite: canWrite,
      locked: locked,
      active: true,
    ),
    apiFor: (_) => calls,
    joinContext: (_) => null,
    captureScope: () {
      final start = vault;
      return () => vault == start && !locked;
    },
    verify:
        ({
          required tab,
          required current,
          required advance,
          required connect,
        }) => connect((host, algorithm, fingerprint) async {
          expect(
            (host.id, algorithm, fingerprint),
            ('host', 'ssh-ed25519', 'reviewed'),
          );
          reviewing?.call();
          return approved;
        }),
    maintenanceGate: (_) => gate,
    noteHostRequested: (_) {},
    tabs: () => tabs,
    createTab: (host, {required activate}) {
      final tab = TerminalTabSession(id: 'tab-${tabs.length}', host: host);
      tabs.add(tab);
      if (activate) shown.add(tab.id);
      return tab;
    },
    showTab: shown.add,
    closeTab: (id) async =>
        tabs.singleWhere((tab) => tab.id == id).closed = true,
    isLive: (tab) => !tab.closed && !locked,
    changed: () {},
    friendlyError: (error) => error.toString(),
  );

  Future<void> dispose() async {
    for (final tab in tabs) {
      tab.closed = true;
      tab.cloudResizeDebounce?.cancel();
      await tab.outputSubscription?.cancel();
      await tab.terminal.closeMirror();
    }
    for (final link in calls.links) {
      await link.close();
      link.roster.dispose();
    }
  }
}

void main() {
  late _Tabs model;
  late CloudSshSessions sessions;
  late _Calls calls;
  setUp(() {
    model = _Tabs();
    sessions = model.sessions;
    calls = model.calls;
    addTearDown(model.dispose);
  });

  test('a background open reuses a host window and joining it selects the same tab', () async {
    calls.windows.addAll([_window('other', 'other'), _window()]);
    final opened = <String>[];
    await sessions.open(
      _host,
      activate: false,
      reuseHost: true,
      onTabOpened: opened.add,
    );
    final tab = model.tabs.single;
    expect(opened, [tab.id]);
    expect(model.shown, isEmpty);
    expect(tab.state, 'connected');
    await sessions.join(_window());
    expect(model.shown, [tab.id]);
    expect(calls.attached, ['room']);
    expect(calls.probes, 0);
    expect(calls.started, isEmpty);
  });

  test('explicit resume bypasses maintenance but cannot switch host or create a replacement', () async {
    model.gate = Future.value(false);
    await sessions.open(_host, activate: true);
    expect(model.tabs, isEmpty);
    calls.windows.addAll([_window('wrong'), _window('room', 'other')]);
    await expectLater(
      sessions.open(_host, activate: true, resumeSessionId: 'room'),
      throwsStateError,
    );
    expect(model.tabs.single.cloudEnded, isTrue);
    expect(model.tabs.single.connectProgress.phase, ConnectPhase.failed);
    expect(calls.attached, isEmpty);
    expect(calls.probes, 0);
  });

  test('a concurrent start reuses only the exact shared window', () async {
    final id = CloudSshWindows.sharedId('account', 'vault', 'host');
    calls.startError = const ApiException(
      statusCode: 409,
      code: 'CLOUD_SSH_EXISTS',
      message: '',
    );
    model.reviewing = () => calls.windows.addAll([
      _window('other'),
      _window(id, 'other'),
      _window(id),
    ]);
    await sessions.open(_host, activate: true, reuseHost: true);
    expect(calls.started, [id]);
    expect(calls.attached, [id]);
    expect(model.tabs.single.cloudSession?.hostId, _host.id);
  });

  test('a new independent window uses its own tab ID', () async {
    calls.windows.add(_window());
    await sessions.open(_host, activate: true);
    expect(calls.started, [model.tabs.single.id]);
    expect(calls.attached, calls.started);
  });

  test('host key rejection prevents sending credentials', () async {
    model.approved = false;
    await expectLater(
      sessions.open(_host, activate: true),
      throwsA(isA<SshHostKeyVerificationException>()),
    );
    expect(calls.started, isEmpty);
    expect(calls.attached, isEmpty);
  });

  for (final change in ['host', 'credential', 'scope']) {
    test('a changed $change during host key approval blocks start', () async {
      model.reviewing = () {
        switch (change) {
          case 'host':
            model.saved = _host.copyWith(port: 2222);
          case 'credential':
            model.login = 'other';
          case 'scope':
            model.vault = 'other';
        }
      };
      await expectLater(
        sessions.open(_host, activate: true),
        change == 'scope'
            ? throwsA(isA<SshConnectCancelledException>())
            : throwsStateError,
      );
      expect(calls.started, isEmpty);
    });
  }

  test('a viewer can join after approval, cannot stop, and needs fresh approval after removal', () async {
    model.canWrite = false;
    await expectLater(sessions.join(_window()), throwsStateError);
    await sessions.joinGuest(_guest);
    final tab = model.tabs.single;
    final recovery = tab.recovery = SessionRecovery(
      isCurrent: () => !tab.closed,
      reconnect: () => sessions.attach(tab),
    )..update(connected: true);
    addTearDown(recovery.dispose);
    expect(tab.cloudGuest, isTrue);
    expect(tab.sizeFollow.value?.canTake, isFalse);
    await sessions.end(tab);
    expect(calls.stopped, isEmpty);
    final link = calls.links.single..removed = true;
    await link.close();
    expect(tab.cloudEnded, isTrue);
    expect(recovery.ended, isTrue);
    expect(recovery.lastDisconnectMessage, currentL10n.sessionJoinRemoved);
    expect(recovery.canRetryManually, isFalse);
    expect(tab.sizeFollow.value, isNull);
    await sessions.attach(tab);
    expect(calls.attached, ['room']);
    await sessions.joinGuest(_guest);
    expect(model.tabs.single, same(tab));
    expect(calls.attached, ['room', 'room']);
    expect(tab.cloudEnded, isFalse);
    expect(recovery.interrupted, isFalse);
    expect(recovery.ended, isFalse);
    await calls.links.last.close();
    expect(recovery.canRetryManually, isTrue);
    calls.attachError = _gone;
    await recovery.retry();
    expect(recovery.ended, isTrue);
    calls.attachError = _offline;
    await expectLater(sessions.joinGuest(_guest), throwsA(same(_offline)));
    expect(recovery.canRetryManually, isTrue);
    calls.attachError = null;
    await recovery.retry();
    expect(recovery.interrupted, isFalse);
  });

  test('expired guest access is distinct from network failure', () async {
    calls.attachError = _gone;
    await expectLater(sessions.joinGuest(_guest), throwsA(same(_gone)));
    final tab = model.tabs.single;
    expect(tab.cloudEnded, isTrue);
    expect(tab.errorMessage, currentL10n.sessionJoinAccessEnded);
    calls.attachError = _offline;
    await expectLater(sessions.joinGuest(_guest), throwsA(same(_offline)));
    expect(tab.cloudEnded, isFalse);
    expect(tab.state, 'disconnected');
    expect(tab.connectProgress.phase, ConnectPhase.failed);
    calls.attachError = null;
    await sessions.attach(tab);
    expect(tab.state, 'connected');
    expect(tab.errorMessage, isNull);
  });

  test('failed automatic reattach keeps manual restore on the lost '
      'connection card until the hosted window ends', () async {
    await sessions.join(_window());
    final tab = model.tabs.single;
    final recovery = tab.recovery = SessionRecovery(
      isCurrent: () => !tab.closed,
      automatic: true,
      reconnect: () => sessions.attach(tab),
    )..update(connected: true);
    try {
      calls.attachError = _offline;
      await calls.links.single.close();
      expect(recovery.interrupted, isTrue);
      await recovery.retry(manual: false);
      expect(calls.attached, ['room', 'room']);
      expect(recovery.interrupted, isTrue);
      expect(recovery.busy, isFalse);
      expect(tab.connectProgress.isVisible, isFalse);
      await recovery.retry();
      expect(tab.connectProgress.isVisible, isFalse);

      calls.attachError = null;
      await recovery.retry();
      expect(calls.attached, ['room', 'room', 'room', 'room']);
      expect(recovery.interrupted, isFalse);
      expect(tab.state, 'connected');

      calls.attachError = _gone;
      await calls.links.last.close();
      await recovery.retry(manual: false);
      expect(tab.cloudEnded, isTrue);
      expect(recovery.ended, isTrue);
      expect(recovery.lastDisconnectMessage, tab.errorMessage);
      expect(recovery.canRetryManually, isFalse);
      expect(recovery.automaticEnabled, isFalse);
      expect(tab.connectProgress.isVisible, isFalse);
    } finally {
      tab.recovery?.dispose();
    }
  });

  test('scope switch during attach closes the late link without stopping the window', () async {
    final pending = calls.pending = Completer<_Link>();
    final opening = sessions.join(_window());
    await calls.attaching.future;
    model.vault = 'other';
    final link = _Link();
    pending.complete(link);
    await opening;
    expect(link.closed.isCompleted, isTrue);
    expect(model.tabs.single.cloudSsh, isNull);
    expect(model.tabs.single.connectProgress.phase, ConnectPhase.cancelled);
    expect(calls.stopped, isEmpty);
  });

  test(
    'offline and locked workspaces reject joins and cross-server stops',
    () async {
      model.server = null;
      await expectLater(sessions.joinGuest(_guest), throwsStateError);
      expect(sessions.canStart(_host), isFalse);
      model.server = 'https://server.invalid';
      model.locked = true;
      await expectLater(sessions.join(_window()), throwsStateError);
      model.locked = false;
      await sessions.join(_window());
      model.server = 'https://other.invalid';
      await expectLater(sessions.end(model.tabs.single), throwsStateError);
      expect(calls.stopped, isEmpty);
    },
  );

  test(
    'a dropped link permits rejoin, a remote end retires the window',
    () async {
      await sessions.join(_window());
      final tab = model.tabs.single;
      final link = calls.links.single;
      link.text.add('hello');
      expect(tab.terminal.buffer.getText(), contains('hello'));
      expect(tab.sizeFollow.value?.canTake, isTrue);
      await link.close();
      expect(tab.state, 'disconnected');
      expect(tab.cloudEnded, isFalse);
      expect(tab.sizeFollow.value?.canTake, isFalse);
      await sessions.join(_window());
      expect(model.tabs.single, same(tab));
      final rejoined = calls.links.last..remoteEnded = true;
      await rejoined.close();
      expect(tab.cloudEnded, isTrue);
      expect(tab.sizeFollow.value, isNull);
      expect(calls.stopped, isEmpty);
    },
  );

  test(
    'explicit end only closes the tab after stop succeeds or returns 404',
    () async {
      await sessions.join(_window());
      final tab = model.tabs.single;
      calls.stopError = _offline;
      await expectLater(sessions.end(tab), throwsA(same(_offline)));
      expect(tab.closed, isFalse);
      expect(tab.cloudEnded, isFalse);
      calls.stopError = _gone;
      await sessions.end(tab);
      await sessions.end(tab);
      expect(tab.closed, isTrue);
      expect(tab.cloudEnded, isTrue);
      expect(calls.stopped, ['room', 'room']);
    },
  );
  test(
    'a direct guest without a join context never falls back to hosted SSH',
    () async {
      const direct = CloudSshJoinable(
        sessionId: 'direct',
        hostId: 'host',
        starter: 'starter',
        columns: 80,
        rows: 24,
        participants: 1,
        direct: true,
      );
      await expectLater(sessions.joinGuest(direct), throwsStateError);
      expect(model.tabs.single.directJoin, isTrue);
      expect(calls.attached, isEmpty);
      expect(calls.started, isEmpty);
    },
  );

  test('a guest only sizes the PTY while holding the keyboard', () async {
    await sessions.joinGuest(_guest);
    final tab = model.tabs.single..viewGrid = (400, 220);
    final link = calls.links.single;
    link.roster.value = const CloudSshRoster(
      controller: 'me',
      you: 'me',
      participants: [],
    );
    expect(tab.cloudSizeOwner, isTrue);
    expect(tab.sizeFollow.value, isNull);
    expect(tab.cloudSizesInFlight, [(300, 200)]);
    sessions.size.resized(tab, 300, 200);
    expect(tab.cloudSizesInFlight, isEmpty);
    sessions.size.request(tab, 120, 40);
    link.roster.value = const CloudSshRoster(
      controller: 'starter',
      you: 'me',
      participants: [],
    );
    expect(tab.cloudSizeOwner, isFalse);
    expect(tab.cloudPendingSize, isNull);
    expect(tab.cloudResizeDebounce?.isActive, isFalse);
    expect(tab.sizeFollow.value?.canTake, isFalse);
  });

  test('a pending size can win on reconnect but an unseen remote resize wins offline', () async {
    await sessions.join(_window());
    final tab = model.tabs.single..cloudSizeOwner = true;
    sessions.size.send(tab, 120, 40);
    sessions.size.resized(tab, 100, 30);
    expect(tab.cloudSizeOwner, isFalse);
    sessions.size.resized(tab, 120, 40);
    expect(tab.cloudSizeOwner, isTrue);
    sessions.size.send(tab, 140, 50);
    sessions.size.snapshot(tab, 140, 50);
    expect(tab.cloudSizeOwner, isTrue);
    expect(tab.cloudSizesInFlight, isEmpty);
    sessions.size.snapshot(tab, 160, 60);
    expect(tab.cloudSizeOwner, isFalse);
    expect(tab.sizeFollow.value?.canTake, isTrue);
  });
}
