import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/cloud/host_writeback.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/desktop_tab_sessions.dart';
import 'package:aterm_client/desktop/desktop_tunnels.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/terminal/session_recovery.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/terminal/transport_tabs.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _rdp = HostRecord(
  id: 'host',
  name: 'Desk',
  address: 'desk.invalid',
  protocol: HostProtocol.rdp,
  revisionId: 'original',
);
const _local = RemoteSourcePlan(source: null, route: RemoteSourceRoute.local);

class _Direct implements DirectDesktopConnection {
  final eventsIn = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => eventsIn.stream;
  @override
  Future<void> close() async => unawaited(eventsIn.close());
  @override
  void paste(String text) {}
  @override
  void send(List<Object> command) {}
}

class _NoTunnels extends Fake implements DesktopTunnels {}

class _HostStore extends Fake implements CloudHostWriteback {
  HostRecord saved = _rdp;
  final started = Completer<void>();
  final allowWrite = Completer<void>();

  @override
  HostWritebackScope get hostWritebackScope => (vaultId: 'vault', token: this);
  @override
  HostRecord? savedHostFor(HostRecord held) => saved;
  @override
  Future<void> saveHostAtRevision(
    HostRecord host, {
    required String expectedRevisionId,
    bool Function()? isCurrentContext,
  }) async {
    started.complete();
    await allowWrite.future;
    if (isCurrentContext!() && saved.revisionId == expectedRevisionId) {
      saved = host.copyWith(revisionId: 'pinned');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ApiClient client;
  late DesktopTabSessions sessions;
  late TerminalTabSession tab;
  late List<_Direct> connections;
  late List<DesktopSession> retired;
  late _HostStore store;
  late String device;
  late bool available;

  setUp(() {
    // Select the direct RDP path without a native engine or a gateway.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    client = ApiClient(baseUrl: 'https://unused.invalid');
    store = _HostStore();
    connections = [];
    retired = [];
    available = true;
    device = 'device';
    tab = TerminalTabSession(id: 'tab', host: _rdp)
      ..recovery = SessionRecovery(
        reconnect: () async {},
        isCurrent: () => available,
      );
    sessions = DesktopTabSessions(
      tabs: TransportTabs(
        create: (_, {required activate}) => tab,
        isOpen: (candidate) => identical(candidate, tab) && !tab.closed,
        scope: () => (accountId: 'account', deviceId: device, vaultId: 'vault'),
        workspaceActive: () => true,
        changed: () {},
      ),
      writeback: store,
      latestHost: (_) => store.saved,
      noteHostRequested: (_) {},
      serverSound: () => false,
      tunnels: _NoTunnels(),
      openBridge: (_, _, _) => fail('unexpected desktop bridge'),
      deviceName: (_) => null,
      friendlyError: (error) => error.toString(),
      disposeAfterFrame: retired.add,
      directConnection: (host) {
        final connection = _Direct();
        connections.add(connection);
        return connection;
      },
    );
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    tab.closed = true;
    tab.recovery?.dispose();
    for (final session in [...retired, ?tab.desktop]) {
      await session.close();
      session.dispose();
    }
    client.close();
  });

  for (final switched in [false, true]) {
    test(
      switched
          ? 'switching devices during certificate approval prevents write and retry'
          : 'certificate approval updates the tab before a fresh connection',
      () async {
        await sessions.open(
          _rdp,
          client: client,
          signedIn: true,
          plan: _local,
          userStarted: false,
        );
        final pin = 'a' * 64;
        connections.single.eventsIn.addError(RdpCertificateException(pin));
        await pumpEventQueue();
        expect(tab.state, 'certificate');
        expect(tab.connectProgress.stage, ConnectStage.awaitingUser);
        final desktop = tab.desktop!;
        final saving = desktop.trustCertificate(desktop.certificateRequest!);
        await store.started.future;
        expect(connections, hasLength(1));
        if (switched) device = 'other';
        store.allowWrite.complete();
        expect(await saving, !switched);
        expect(tab.host!.rdpCertificateSha256, switched ? isNull : pin);
        expect(store.saved.revisionId, switched ? 'original' : 'pinned');
        expect(connections, hasLength(switched ? 1 : 2));
        expect(desktop.reconnectAllowed!(), !switched);
      },
    );
  }

  test('VNC retry replaces only a live tab and defers disposal', () async {
    const vnc = HostRecord(
      id: 'vnc',
      name: 'VNC',
      address: 'vnc.invalid',
      protocol: HostProtocol.vnc,
    );
    final opened = <String>[];
    Future<void> open({TerminalTabSession? reuse}) => sessions.open(
      vnc,
      client: client,
      plan: _local,
      signedIn: true,
      reuseTab: reuse,
      onTabOpened: opened.add,
    );
    await open();
    final first = tab.desktop!;
    connections.single.eventsIn.addError(StateError('closed'));
    await pumpEventQueue();
    expect(tab.connectProgress.phase, ConnectPhase.failed);
    available = false;
    await open(reuse: tab);
    expect(tab.desktop, same(first));
    expect(retired, isEmpty);
    available = true;
    await open(reuse: tab);
    expect(tab.desktop, isNot(same(first)));
    expect(retired, [first]);
    expect(opened, [tab.id]);
    expect(connections, hasLength(2));
    expect(tab.connectProgress.phase, ConnectPhase.loading);
  });
}
