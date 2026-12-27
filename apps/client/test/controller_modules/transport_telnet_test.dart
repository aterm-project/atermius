import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:aterm_client/telnet/telnet_errors.dart';
import 'package:aterm_client/telnet/telnet_transport.dart';
import 'package:aterm_client/terminal/session_log.dart';
import 'package:aterm_client/terminal/telnet_sessions.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/terminal/transport_tabs.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(
  id: 'switch',
  name: 'Switch',
  address: 'switch.invalid',
  protocol: HostProtocol.telnet,
);
const _local = RemoteSourcePlan(source: null, route: RemoteSourceRoute.local);

class _Channel implements TelnetByteChannel {
  final incoming = StreamController<Uint8List>();
  @override
  Stream<Uint8List> get stream => incoming.stream;
  @override
  void add(Uint8List bytes) {}
  @override
  Future<void> close() async => unawaited(incoming.close());
}

void main() {
  late TelnetSessions sessions;
  late TerminalTabSession tab;
  late SessionLogBook logs;
  late String vault;
  late List<String> errors;
  late List<Object> egress;
  late List<TerminalTabSession> opened;

  setUp(() {
    errors = [];
    egress = [];
    opened = [];
    vault = 'vault';
    logs = SessionLogBook.memory();
    sessions = TelnetSessions(
      tabs: TransportTabs(
        create: (host, {required activate}) {
          tab = TerminalTabSession(id: 'tab', host: host);
          opened.add(tab);
          return tab;
        },
        isOpen: opened.contains,
        changed: () {},
        workspaceActive: () => true,
        scope: () => (vaultId: vault, accountId: 'account', deviceId: 'device'),
      ),
      savedHostFor: (_) => null,
      beginLog: (host) => logs.begin(host: host),
      openEgress:
          (
            device,
            host,
            port, {
            required protocol,
            required tabId,
            required cancel,
          }) async {
            egress.add((device, host, port, protocol, tabId));
            throw const RemoteAccessException(RemoteErrorCode.peerDenied);
          },
      friendlyError: (error) =>
          error is RemoteAccessException ? error.code : error.toString(),
      noteReconnectFailure: (_, _, {required remoteRefusal}) =>
          fail('unexpected recovery'),
      noteRemoteEgressRefusal: (_) {},
      setNotice: (_) {},
      setError: errors.add,
    );
  });

  tearDown(() async {
    for (final session in opened) {
      await session.outputSubscription?.cancel();
      await session.telnet?.close();
      session.resetOutputCoalescer();
    }
    await logs.close();
    logs.dispose();
  });

  test(
    'restore checks the Vault and saved Host before creating a tab',
    () async {
      for (final (expected, message) in [
        ('other', currentL10n.theVaultWasSwitchedWhilePreparing),
        ('vault', currentL10n.theWorkspaceHostWasRemovedFrom),
      ]) {
        await expectLater(
          sessions.open(
            _host,
            client: null,
            signedIn: false,
            sourcePlan: _local,
            expectedVaultId: expected,
          ),
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', message),
          ),
        );
      }
      expect(opened, isEmpty);
    },
  );

  test(
    'device refusal retains the remote reason without dialing locally',
    () async {
      await expectLater(
        sessions.open(
          _host,
          client: null,
          signedIn: true,
          sourcePlan: const RemoteSourcePlan(
            source: null,
            route: RemoteSourceRoute.device,
            deviceId: 'peer',
          ),
          connectorOverride: (_, _) => fail('must use device'),
        ),
        throwsA(
          isA<TelnetException>().having(
            (e) => e.failure,
            'failure',
            TelnetFailure.unreachable,
          ),
        ),
      );
      expect(egress, [('peer', _host.address, _host.port, 'telnet', tab.id)]);
      expect(errors, [RemoteErrorCode.peerDenied]);
      expect(tab.connectProgress.error, RemoteErrorCode.peerDenied);
    },
  );

  test(
    'cancelled attempt closes a late channel without failing its replacement',
    () async {
      final pending = Completer<TelnetByteChannel>();
      final first = sessions.open(
        _host,
        client: null,
        signedIn: true,
        sourcePlan: _local,
        connectorOverride: (_, _) => pending.future,
      );
      tab.telnetCancellation!.cancel();
      final second = _Channel();
      await sessions.open(
        _host,
        client: null,
        signedIn: true,
        sourcePlan: _local,
        reuseTab: tab,
        connectorOverride: (_, _) async => second,
      );
      await first;
      final lateChannel = _Channel();
      pending.complete(lateChannel);
      await pumpEventQueue();
      expect(lateChannel.incoming.isClosed, isTrue);
      expect(second.incoming.isClosed, isFalse);
      expect(tab.state, 'connected');
      expect(errors, isEmpty);
    },
  );

  for (final succeeds in [true, false]) {
    test(
      'stale Telnet completion ends progress and the log (success=$succeeds)',
      () async {
        final pending = Completer<TelnetByteChannel>();
        final opening = sessions.open(
          _host,
          client: null,
          signedIn: true,
          sourcePlan: _local,
          connectorOverride: (_, _) => pending.future,
        );
        expect(tab.state, 'connecting');
        vault = 'other';
        final channel = _Channel();
        if (succeeds) {
          pending.complete(channel);
        } else {
          pending.completeError(StateError('stale transport'));
        }
        await opening;
        expect(tab.state, 'failed');
        expect(tab.connectProgress.isLoading, isFalse);
        expect(tab.telnetCancellation, isNull);
        expect(tab.telnet, isNull);
        expect(logs.entries.single.status, SessionLogStatus.failed);
        if (succeeds) expect(channel.incoming.isClosed, isTrue);
        expect(errors, isEmpty);
      },
    );
  }

  test('scope changes suppress queued output as well as new output', () async {
    final channel = _Channel();
    await sessions.open(
      _host,
      client: null,
      signedIn: true,
      sourcePlan: _local,
      connectorOverride: (_, _) async => channel,
    );
    final output = <String>[];
    tab.addOutputFanout(output.add);
    channel.incoming.add(Uint8List.fromList('ok'.codeUnits));
    await pumpEventQueue();
    expect(output, ['ok']);
    tab.outputCoalescer!.add('x' * 4096);
    expect(tab.outputCoalescer!.pendingChars, greaterThan(0));
    vault = 'other';
    tab.outputCoalescer!.flush();
    channel.incoming.add(Uint8List.fromList('private'.codeUnits));
    await pumpEventQueue();
    expect(output, ['ok']);
    expect(tab.terminal.buffer.getText(), isNot(contains('private')));
  });
}
