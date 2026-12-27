// AppController.openTerminalTab as the single dispatch by Connection Source
// (design §13.3, §7.9a; I27, I28, I30, I35): Local, Server (Server Sync /
// relay, acknowledgement), a remote client (egress) and unavailable sources.
@TestOn('vm')
library;

import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/app_mcp_workspace.dart';
import 'package:aterm_client/platform/server_hosted.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/egress_tcp_handler.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/l10n_fixture.dart';

import 'support/source_dispatch_fixture.dart';

void main() {
  useAppLocaleFixture('en');
  TestWidgetsFlutterBinding.ensureInitialized();

  late SourceDispatchRig rig;
  tearDown(() async {
    debugServerHostedOverride = null;
    await rig.dispose();
  });

  group('Local', () {
    test('unset and Local SSH connect on this device', () async {
      rig = await SourceDispatchRig.create();
      await rig.open(sourceHost('a'));
      await rig.open(sourceHost('b', source: HostConnectionSource.local));
      expect(rig.sshAttempts.map((a) => a.$1), [
        'alpha.example.test',
        'alpha.example.test',
      ]);
      expect(rig.requester.opens, isEmpty);
      expect(rig.tabs.every((tab) => tab.cloudVaultId == null), isTrue);
      expect(rig.tabs.every((tab) => tab.remoteDeviceId == null), isTrue);
    });

    test('device:self connects locally without Remote Access (I28)', () async {
      rig = await SourceDispatchRig.create(capabilities: const ['relay']);
      await rig.open(
        sourceHost(
          'self',
          source: HostConnectionSource.device(rig.identity.deviceId),
        ),
      );
      expect(rig.sshAttempts, hasLength(1));
      expect(rig.requester.opens, isEmpty);
      expect(rig.tabs.single.sourceErrorCode, isNull);
      expect(rig.tabs.single.remoteDeviceId, isNull);
    });
  });

  group('Server', () {
    test(
      'native Server SSH uses Server Sync from the UI and from MCP',
      () async {
        rig = await SourceDispatchRig.create();
        final host = sourceHost('srv', source: HostConnectionSource.server);
        await rig.acks.acknowledge(rig.scope, host.id);
        await rig.open(host);
        expect(rig.tabs, hasLength(1));
        expect(
          rig.tabs.single.cloudVaultId,
          sourceVaultId,
          reason: 'Server Sync',
        );
        // MCP opens with userStarted: false through the same dispatch.
        rig.app.hosts.add(host);
        await appMcpWorkspace(rig.app).connect(host).catchError((Object _) {});
        expect(rig.tabs, hasLength(2));
        expect(rig.tabs.last.cloudVaultId, sourceVaultId);
        expect(rig.sshAttempts, isEmpty, reason: 'never a local connection');
        expect(rig.requester.opens, isEmpty);
      },
    );

    test('the Files page never gets Server Sync (SFTP/SCP: relay)', () async {
      rig = await SourceDispatchRig.create();
      final host = sourceHost('srv', source: HostConnectionSource.server);
      await rig.acks.acknowledge(rig.scope, host.id);
      rig.app.hosts.add(host);
      await rig.settle(() => rig.app.openTerminalTabForFiles(host));
      expect(rig.tabs.single.cloudVaultId, isNull);
      expect(rig.tabs.single.sourceErrorCode, isNull);
      expect(rig.sshAttempts, hasLength(1));
    });

    test('Server SSH without Server Sync goes over the relay', () async {
      rig = await SourceDispatchRig.create(capabilities: const ['relay']);
      final host = sourceHost('srv', source: HostConnectionSource.server);
      await rig.acks.acknowledge(rig.scope, host.id);
      await rig.open(host);
      expect(rig.tabs.single.cloudVaultId, isNull);
      expect(rig.tabs.single.sourceErrorCode, isNull);
      expect(rig.tabs.single.sourceRoute, RemoteSourceRoute.server);
      expect(
        rig.app.remoteSessionReporter.viaOf!(rig.tabs.single.id),
        RemoteSessionVia.server,
      );
      // The test connector stands in for SshService(useRelay: true).
      expect(rig.sshAttempts, hasLength(1));
    });

    test('a Server source the server lacks fails without a fallback', () async {
      rig = await SourceDispatchRig.create(capabilities: const []);
      final host = sourceHost(
        'tel',
        protocol: HostProtocol.telnet,
        source: HostConnectionSource.server,
      );
      await rig.acks.acknowledge(rig.scope, host.id);
      await rig.open(host);
      expect(
        rig.tabs.single.sourceErrorCode,
        RemoteSourceError.serverUnavailable,
      );
      expect(rig.telnetDials, isEmpty);
      expect(rig.sshAttempts, isEmpty);
    });

    test('unacknowledged: asks once, null callback → '
        'SERVER_SOURCE_UNCONFIRMED, MCP never asks', () async {
      rig = await SourceDispatchRig.create();
      final host = sourceHost('srv', source: HostConnectionSource.server);
      // No callback installed.
      await rig.open(host);
      final failed = rig.tabs.single;
      expect(failed.sourceErrorCode, RemoteErrorCode.serverSourceUnconfirmed);
      expect(failed.cloudVaultId, isNull);
      expect(failed.connectProgress.error, contains(host.name));
      expect(rig.sshAttempts, isEmpty);

      // Installed: two concurrent connects share one dialog.
      final answer = Completer<bool>();
      rig.app.askServerSourceConfirm = (asked) {
        rig.confirms++;
        expect(asked.id, host.id);
        return answer.future;
      };
      final first = rig.open(host);
      final second = rig.open(host);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(rig.confirms, 1);
      answer.complete(true);
      await Future.wait([first, second]);
      expect(rig.confirms, 1);
      expect(
        rig.tabs.where((tab) => tab.cloudVaultId == sourceVaultId),
        hasLength(2),
      );
      expect(await rig.app.isServerSourceAcknowledged(host), isTrue);
      // Acknowledged now: no further dialog.
      await rig.open(host);
      expect(rig.confirms, 1);

      // MCP (not user-started) never prompts.
      final other = sourceHost('srv2', source: HostConnectionSource.server);
      await rig.open(other, userStarted: false);
      expect(rig.confirms, 1);
      expect(
        rig.tabs.last.sourceErrorCode,
        RemoteErrorCode.serverSourceUnconfirmed,
      );
      expect(rig.sshAttempts, isEmpty);
    });

    test(
      'a confirmation cannot grant the server source after a Vault switch',
      () async {
        rig = await SourceDispatchRig.create();
        final host = sourceHost('pending', source: HostConnectionSource.server);
        final asked = Completer<void>();
        final answer = Completer<bool>();
        rig.app.askServerSourceConfirm = (_) {
          asked.complete();
          return answer.future;
        };
        final opening = rig.open(host);
        await asked.future;
        rig.app.activeVault = const VaultDescriptor(
          id: 'other',
          role: 'owner',
          activeKeyEpoch: '1',
          membershipVersion: '1',
        );
        answer.complete(true);
        await opening;
        expect(await rig.app.isServerSourceAcknowledged(host), isFalse);
        expect(rig.tabs, isEmpty);
      },
    );

    test('declining opens nothing', () async {
      rig = await SourceDispatchRig.create();
      rig.app.askServerSourceConfirm = (_) async => false;
      await rig.open(sourceHost('srv', source: HostConnectionSource.server));
      expect(rig.tabs, isEmpty);
      expect(rig.sshAttempts, isEmpty);
    });

    test('seeded Server hosts connect without a prompt', () async {
      rig = await SourceDispatchRig.create();
      final host = sourceHost('seeded', source: HostConnectionSource.server);
      await rig.acks.seed(rig.scope, sourceVaultId, [host.id]);
      rig.app.askServerSourceConfirm = (_) async {
        rig.confirms++;
        return false;
      };
      await rig.open(host);
      expect(rig.confirms, 0);
      expect(rig.tabs.single.cloudVaultId, sourceVaultId);
    });

    test(
      'retrying an unconfirmed tab asks, then connects in that tab',
      () async {
        rig = await SourceDispatchRig.create(capabilities: const ['relay']);
        final host = sourceHost('srv', source: HostConnectionSource.server);
        await rig.open(host, userStarted: false);
        final tab = rig.tabs.single;
        expect(tab.sourceErrorCode, RemoteErrorCode.serverSourceUnconfirmed);
        rig.app.askServerSourceConfirm = (_) async {
          rig.confirms++;
          return true;
        };
        await rig.settle(() => rig.app.retryTerminalConnect(tab.id));
        expect(rig.confirms, 1);
        expect(rig.tabs.single, same(tab));
        expect(tab.sourceErrorCode, isNull);
        expect(rig.sshAttempts, hasLength(1));
      },
    );

    test('only the first run seeds: a host switched to Server later, in '
        'a Vault first loaded afterwards, asks (I35)', () async {
      const shared = VaultDescriptor(
        id: '77777777-7777-4777-8777-777777777777',
        role: 'member',
        activeKeyEpoch: '1',
        membershipVersion: '1',
      );
      final before = sourceHost('before', source: HostConnectionSource.server);
      final later = sourceHost('later', source: HostConnectionSource.server);
      final rows = <String, List<HostRecord>>{
        sourceVaultId: [before],
        shared.id: [],
      };
      late SourceDispatchRig created;
      created = await SourceDispatchRig.create(
        loadRecords: (_) async => [
          const CredentialRecord(
            id: 'cred',
            name: 'Credential',
            username: 'tester',
            secret: 'ephemeral-test-secret',
          ).toJson(),
          for (final host in rows[created.app.activeVault!.id]!)
            {...host.toJson(), '_record_id': host.id},
        ],
      );
      rig = created;
      rig.app.vaults.add(shared);
      // The upgrade: this version first runs with the personal Vault.
      await rig.app.reloadRecords();
      expect(await rig.app.isServerSourceAcknowledged(before), isTrue);
      // A Vault member switches a host of the shared Vault to Server after
      // that; this device loads the shared Vault for the first time later.
      rows[shared.id] = [later];
      rig.app.activeVault = shared;
      await rig.app.reloadRecords();
      expect(rig.app.hosts.map((host) => host.id), ['later']);
      expect(await rig.app.isServerSourceAcknowledged(later), isFalse);
      rig.app.askServerSourceConfirm = (asked) async {
        rig.confirms++;
        expect(asked.id, later.id);
        return false;
      };
      await rig.open(later);
      expect(rig.confirms, 1, reason: 'never sent silently');
      expect(rig.tabs, isEmpty);
      // MCP fails instead of prompting.
      await rig.open(later, userStarted: false);
      expect(rig.confirms, 1);
      expect(
        rig.tabs.single.sourceErrorCode,
        RemoteErrorCode.serverSourceUnconfirmed,
      );
      expect(rig.sshAttempts, isEmpty);
    });

    test('a first run with an empty Vault still records it: Server hosts '
        'that sync in later ask', () async {
      final synced = sourceHost('synced', source: HostConnectionSource.server);
      var loaded = <HostRecord>[];
      rig = await SourceDispatchRig.create(
        loadRecords: (_) async => [
          for (final host in loaded) {...host.toJson(), '_record_id': host.id},
        ],
      );
      await rig.app.reloadRecords();
      expect(rig.app.hosts, isEmpty);
      loaded = [synced];
      await rig.app.reloadRecords();
      expect(rig.app.hosts.single.id, synced.id);
      expect(await rig.app.isServerSourceAcknowledged(synced), isFalse);
    });

    test('choosing Server in the editor acknowledges it', () async {
      rig = await SourceDispatchRig.create();
      final host = sourceHost('h');
      final edited = HostConnectionSource.write(
        host,
        HostConnectionSource.server,
      );
      expect(await rig.app.isServerSourceAcknowledged(edited), isFalse);
      await rig.app.acknowledgeServerSource(edited);
      expect(await rig.app.isServerSourceAcknowledged(edited), isTrue);
    });
  });

  group('Remote client', () {
    final unavailable =
        <String, (void Function(SourceDispatchRig rig), String)>{
          'offline': (
            (rig) => rig.addOffice(online: false),
            RemoteErrorCode.targetOffline,
          ),
          'Remote Access off': (
            (rig) => rig.addOffice(remoteAccessEnabled: false),
            RemoteErrorCode.remoteAccessOff,
          ),
          'locked': (
            (rig) => rig.addOffice(locked: true),
            RemoteErrorCode.deviceLocked,
          ),
          'unknown device': ((_) {}, RemoteErrorCode.deviceNotFound),
        };
    for (final MapEntry(key: name, value: (setUp, code))
        in unavailable.entries) {
      test('$name: an error tab and no transport attempt', () async {
        rig = await SourceDispatchRig.create();
        setUp(rig);
        rig.requester.handler = EgressTcpHandler();
        for (final protocol in HostProtocol.values) {
          await rig.open(
            sourceHost(
              'h-${protocol.name}',
              protocol: protocol,
              source: HostConnectionSource.device(officeId),
            ),
          );
        }
        expect(rig.tabs, hasLength(HostProtocol.values.length));
        for (final tab in rig.tabs) {
          expect(tab.sourceErrorCode, code, reason: tab.host!.protocol.name);
          expect(tab.state, 'failed');
          expect(tab.connectProgress.error, isNotEmpty);
          expect(tab.desktop, isNull);
          expect(tab.cloudVaultId, isNull);
          expect(tab.remoteDeviceId, officeId);
        }
        expect(rig.requester.opens, isEmpty);
        expect(rig.sshAttempts, isEmpty);
        expect(rig.telnetDials, isEmpty);
        if (code == RemoteErrorCode.deviceNotFound) {
          expect(rig.requester.fakeDirectory.refreshes, greaterThan(0));
        }
      });
    }

    test('a server without Remote Access fails the same way', () async {
      rig = await SourceDispatchRig.create(
        capabilities: const ['relay', 'cloud_ssh'],
      );
      rig.addOffice();
      await rig.open(
        sourceHost('h', source: HostConnectionSource.device(officeId)),
      );
      expect(rig.tabs.single.sourceErrorCode, RemoteErrorCode.disabled);
      expect(rig.sshAttempts, isEmpty);
      expect(rig.requester.opens, isEmpty);
    });

    test(
      'a source retry cannot dial in the Vault selected during refresh',
      () async {
        rig = await SourceDispatchRig.create();
        final host = sourceHost(
          'device-telnet',
          protocol: HostProtocol.telnet,
          source: HostConnectionSource.device(officeId),
        );
        await rig.open(host);
        final tab = rig.tabs.single;
        expect(tab.sourceErrorCode, RemoteErrorCode.deviceNotFound);
        rig.requester.fakeDirectory.onRefresh = () {
          rig.addOffice();
          rig.app.activeVault = const VaultDescriptor(
            id: 'b',
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          );
        };
        await rig.app.retryTerminalConnect(tab.id);
        expect(rig.app.activeVault?.id, 'b');
        expect(rig.requester.opens, isEmpty);
        expect(rig.telnetDials, isEmpty);
        expect(tab.sourceErrorCode, RemoteErrorCode.deviceNotFound);
      },
    );

    test('a source override applies to the tab and its retries', () async {
      rig = await SourceDispatchRig.create();
      rig.addOffice(online: false);
      final host = sourceHost('h');
      await rig.open(
        host,
        sourceOverride: HostConnectionSource.device(officeId),
      );
      final tab = rig.tabs.single;
      expect(tab.sourceErrorCode, RemoteErrorCode.targetOffline);
      expect(tab.sourceOverride, HostConnectionSource.device(officeId));
      expect(rig.sshAttempts, isEmpty);
      // The device comes online: the retry connects in the same tab.
      rig.addOffice();
      await rig.settle(() => rig.app.retryTerminalConnect(tab.id));
      expect(rig.tabs.single, same(tab));
      expect(tab.sourceErrorCode, isNull);
      expect(tab.remoteDeviceId, officeId);
      // The SSH test connector stands in for SshService over the egress.
      expect(rig.sshAttempts, hasLength(1));
    });

    test('an egress REJECT shows the remote client\'s reason', () async {
      rig = await SourceDispatchRig.create();
      rig.addOffice();
      rig.requester.open = (_, _) async =>
          throw const RemoteAccessException(RemoteErrorCode.targetForbidden);
      await rig.open(
        sourceHost(
          'tel',
          protocol: HostProtocol.telnet,
          source: HostConnectionSource.device(officeId),
        ),
      );
      final tab = rig.tabs.single;
      expect(tab.state, 'failed');
      expect(rig.requester.opens, hasLength(1));
      expect(
        tab.errorMessage,
        remoteSourceErrorText(
          const RemoteAccessException(
            RemoteErrorCode.targetForbidden,
            deviceId: officeId,
          ),
          deviceName: 'Office PC',
        ),
      );
    });
  });
}
