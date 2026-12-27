// Socket integration only. Excluded from the service-free VM checks.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/platform/server_hosted.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/egress_tcp_handler.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/l10n_fixture.dart';
import 'support/egress_fakes.dart';

import 'support/source_dispatch_fixture.dart';

void main() {
  useAppLocaleFixture('en');
  TestWidgetsFlutterBinding.ensureInitialized();

  late SourceDispatchRig rig;
  tearDown(() async {
    debugServerHostedOverride = null;
    await rig.dispose();
  });

  group('Remote client', () {
    test('Web + device:X never opens Server Sync; SSH runs through the '
        'egress', () async {
      debugServerHostedOverride = true;
      final banner = Completer<String>();
      final server = await LoopbackServer.start((client) {
        client.add(utf8.encode('SSH-2.0-OpenSSH_9.9 test\r\n'));
        client.listen((bytes) {
          if (!banner.isCompleted) banner.complete(latin1.decode(bytes));
        }, onError: (Object _) {});
      });
      addTearDown(server.close);
      rig = await SourceDispatchRig.create(sshTestConnector: false);
      rig.addOffice();
      rig.requester.handler = EgressTcpHandler();
      final host = sourceHost(
        'office-ssh',
        address: '127.0.0.1',
        port: server.port,
        source: HostConnectionSource.device(officeId),
      );
      expect(rig.app.canStartCloudSsh(host), isTrue);
      unawaited(rig.open(host));
      expect(
        await banner.future.timeout(const Duration(seconds: 10)),
        startsWith('SSH-2.0-'),
      );
      final tab = rig.tabs.single;
      expect(tab.cloudVaultId, isNull, reason: 'never Server Sync');
      expect(tab.remoteDeviceId, officeId);
      final (deviceId, open) = rig.requester.opens.single;
      expect(deviceId, officeId);
      expect(open['kind'], RemoteChannelKind.egressTcp);
      expect(open['host'], '127.0.0.1');
      expect(open['port'], server.port);
      expect(open['protocol'], 'ssh');
      await rig.app.closeTerminalTab(tab.id);
    });

    test('Telnet runs end to end through the egress', () async {
      final received = <int>[];
      final server = await LoopbackServer.start((client) {
        client.add(utf8.encode('login: '));
        client.listen(received.addAll, onError: (Object _) {});
      });
      addTearDown(server.close);
      rig = await SourceDispatchRig.create();
      rig.addOffice();
      rig.requester.handler = EgressTcpHandler();
      final host = sourceHost(
        'office-telnet',
        protocol: HostProtocol.telnet,
        address: '127.0.0.1',
        port: server.port,
        source: HostConnectionSource.device(officeId),
      );
      await rig.open(host);
      final tab = rig.tabs.single;
      expect(tab.state, 'connected');
      expect(tab.remoteDeviceId, officeId);
      expect(tab.sourceRoute, RemoteSourceRoute.device);
      expect(
        rig.app.remoteSessionReporter.viaOf!(tab.id),
        RemoteSessionVia.device,
        reason: 'reported as connected through a device',
      );
      expect(rig.telnetDials, isEmpty, reason: 'not dialled locally');
      expect(rig.requester.opens.single.$2['protocol'], 'telnet');
      await waitFor(
        () => tab.terminal.buffer.getText().contains('login:'),
        reason: 'remote output',
      );
      rig.app.sendTerminalInputFor(tab.id, 'operator\r');
      await waitFor(
        () => latin1.decode(received).contains('operator'),
        reason: 'input reaches the destination',
      );
      await rig.app.closeTerminalTab(tab.id);
    });

    test('native VNC through a remote client uses the route tunnel', () async {
      final version = Completer<List<int>>();
      final server = await LoopbackServer.start((client) {
        client.add('RFB 003.008\n'.codeUnits);
        final buffer = <int>[];
        client.listen((bytes) {
          buffer.addAll(bytes);
          if (buffer.length >= 12 && !version.isCompleted) {
            version.complete(buffer.sublist(0, 12));
          }
        }, onError: (Object _) {});
      });
      addTearDown(server.close);
      rig = await SourceDispatchRig.create();
      rig.addOffice();
      rig.requester.handler = EgressTcpHandler();
      final host = sourceHost(
        'office-vnc',
        protocol: HostProtocol.vnc,
        address: '127.0.0.1',
        port: server.port,
        source: HostConnectionSource.device(officeId),
      );
      unawaited(rig.open(host));
      expect(
        await version.future.timeout(const Duration(seconds: 10)),
        'RFB 003.008\n'.codeUnits,
      );
      final tab = rig.tabs.single;
      expect(tab.desktop, isNotNull);
      expect(tab.remoteDeviceId, officeId);
      final open = rig.requester.opens.single.$2;
      expect(open['host'], '127.0.0.1');
      expect(open['port'], server.port);
      expect(open['protocol'], 'vnc');
      await rig.app.closeTerminalTab(tab.id);
    });

    /// A Telnet tab connected through the office PC (end to end over the
    /// egress), and the requester side of its link.
    Future<(TerminalTabSession, MuxPair)> openConnectedTelnet() async {
      final server = await LoopbackServer.start((client) {
        client.add(utf8.encode('login: '));
        client.listen((_) {}, onError: (Object _) {});
      });
      addTearDown(server.close);
      rig = await SourceDispatchRig.create();
      rig.addOffice();
      rig.requester.handler = EgressTcpHandler();
      await rig.open(
        sourceHost(
          'office-telnet',
          protocol: HostProtocol.telnet,
          address: '127.0.0.1',
          port: server.port,
          source: HostConnectionSource.device(officeId),
        ),
      );
      final tab = rig.tabs.single;
      expect(tab.state, 'connected');
      await waitFor(
        () => tab.terminal.buffer.getText().contains('login:'),
        reason: 'remote output',
      );
      return (tab, rig.requester.pairs.single);
    }

    String reason(String code) => remoteSourceErrorText(
      RemoteAccessException(code, deviceId: officeId),
      deviceName: 'Office PC',
    );

    test('Remote Access turned off on the remote client: the connected tab '
        'says so at once and keeps reconnecting (§7.3)', () async {
      final (tab, link) = await openConnectedTelnet();
      // A's LINK_CLOSE REMOTE_ACCESS_OFF ends every channel of the link.
      link.requester.closeAll(RemoteErrorCode.remoteAccessOff);
      await waitFor(() => tab.state == 'disconnected', reason: 'ended');
      expect(tab.errorMessage, reason(RemoteErrorCode.remoteAccessOff));
      expect(
        tab.terminal.buffer.getText(),
        contains(reason(RemoteErrorCode.remoteAccessOff)),
      );
      expect(
        tab.recovery!.automaticEnabled,
        isTrue,
        reason: 'it may be turned on again',
      );
    });

    test('this device revoked on the remote client: the tab says why and no '
        'automatic reconnect follows', () async {
      final (tab, link) = await openConnectedTelnet();
      link.requester.closeAll(RemoteErrorCode.peerDenied);
      await waitFor(() => tab.state == 'disconnected', reason: 'ended');
      expect(tab.errorMessage, reason(RemoteErrorCode.peerDenied));
      expect(
        tab.terminal.buffer.getText(),
        contains(reason(RemoteErrorCode.peerDenied)),
      );
      expect(tab.recovery!.automaticEnabled, isFalse);
      expect(tab.recovery!.nextAttemptIn, isNull);
    });

    test('the Connection lost card gives the remote client\'s reason, also '
        'when it refuses a reconnect', () async {
      final (tab, link) = await openConnectedTelnet();
      link.requester.closeAll(RemoteErrorCode.peerDenied);
      await waitFor(
        () => tab.errorMessage != null,
        reason: 'the refusal is noted',
      );
      expect(tab.recovery!.interrupted, isTrue);
      expect(tab.recovery!.lastDisconnectReason, 'remote_closed');
      expect(
        tab.recovery!.lastDisconnectMessage,
        reason(RemoteErrorCode.peerDenied),
      );
      // Reconnect: the PIN prompt is cancelled on this device.
      rig.requester.open = (_, _) async =>
          throw const RemoteAccessException(RemoteErrorCode.pinCancelled);
      await rig.app.reconnectTerminalTab(tab.id).catchError((Object _) {});
      expect(tab.recovery!.interrupted, isTrue);
      expect(
        tab.recovery!.lastDisconnectMessage,
        reason(RemoteErrorCode.pinCancelled),
      );
      // Reconnect: the directory says Remote Access is off there.
      rig.addOffice(remoteAccessEnabled: false);
      await rig.app.reconnectTerminalTab(tab.id).catchError((Object _) {});
      expect(tab.sourceErrorCode, RemoteErrorCode.remoteAccessOff);
      expect(tab.recovery!.lastDisconnectMessage, tab.errorMessage);
      expect(
        tab.recovery!.lastDisconnectMessage,
        reason(RemoteErrorCode.remoteAccessOff),
      );
    });

    test('an ordinary end of the destination is no refusal', () async {
      final (tab, link) = await openConnectedTelnet();
      link.requester.closeAll(RemoteErrorCode.linkClosed);
      await waitFor(() => tab.state == 'disconnected', reason: 'ended');
      expect(tab.errorMessage, isNull);
      expect(tab.recovery!.automaticEnabled, isTrue);
    });

    test('a reconnect refused for good stops the automatic attempts; a '
        'temporary refusal does not', () async {
      final (tab, link) = await openConnectedTelnet();
      link.requester.closeAll(RemoteErrorCode.linkClosed);
      await waitFor(() => tab.state == 'disconnected', reason: 'ended');
      rig.requester.open = (_, _) async =>
          throw const RemoteAccessException(RemoteErrorCode.targetTimeout);
      await rig.app.reconnectTerminalTab(tab.id).catchError((Object _) {});
      expect(tab.state, 'failed');
      expect(tab.recovery!.automaticEnabled, isTrue);
      rig.requester.open = (_, _) async =>
          throw const RemoteAccessException(RemoteErrorCode.peerDenied);
      await rig.app.reconnectTerminalTab(tab.id).catchError((Object _) {});
      expect(tab.errorMessage, reason(RemoteErrorCode.peerDenied));
      expect(tab.recovery!.automaticEnabled, isFalse);
      expect(tab.recovery!.nextAttemptIn, isNull);
    });

    test('a reconnect of a connected tab whose remote client is unavailable '
        'keeps the terminal and the Connection lost card', () async {
      final (tab, link) = await openConnectedTelnet();
      link.requester.closeAll(RemoteErrorCode.linkClosed);
      await waitFor(() => tab.state == 'disconnected', reason: 'ended');
      rig.addOffice(online: false);
      await rig.app.reconnectTerminalTab(tab.id).catchError((Object _) {});
      expect(tab.sourceErrorCode, RemoteErrorCode.targetOffline);
      expect(tab.state, 'failed');
      expect(tab.connectProgress.isVisible, isFalse);
      expect(tab.terminal.buffer.getText(), contains('login:'));
      expect(tab.terminal.buffer.getText(), contains(tab.errorMessage!));
      expect(tab.recovery!.interrupted, isTrue);
      expect(tab.recovery!.automaticEnabled, isTrue);
    });
  });
}
