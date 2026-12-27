import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/server_source_ack.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:drift/native.dart';
import 'package:sodium/sodium_sumo.dart';

import 'egress_fakes.dart';

const sourceVaultId = '11111111-1111-4111-8111-111111111111';
const officeId = '22222222-2222-4222-8222-222222222222';
const _space = '33333333-3333-4333-8333-333333333333';
const _account = '44444444-4444-4444-8444-444444444444';
const _vault = VaultDescriptor(
  id: sourceVaultId,
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
);
const _allCapabilities = [
  'relay',
  'cloud_ssh',
  RemoteAccessProtocol.capability,
  RemoteAccessProtocol.serverDesktopGatewayCapability,
];

HostRecord sourceHost(
  String id, {
  HostProtocol protocol = HostProtocol.ssh,
  HostConnectionSource? source,
  String address = 'alpha.example.test',
  int? port,
}) {
  final host = HostRecord(
    id: id,
    name: 'Host $id',
    address: address,
    port: port ?? protocol.defaultPort,
    protocol: protocol,
    username: protocol == HostProtocol.ssh ? 'tester' : '',
    credentialId: protocol == HostProtocol.ssh ? 'cred' : null,
  );
  return source == null ? host : HostConnectionSource.write(host, source);
}

class SourceDispatchRig {
  SourceDispatchRig._(
    this.app,
    this.database,
    this.requester,
    this.acks,
    this.identity,
  );

  final AppController app;
  final ClientDatabase database;
  final FakeSourceRequester requester;
  final ServerSourceAckStore acks;
  final DeviceIdentity identity;
  final sshAttempts = <(String address, Completer<SshConnection>)>[];
  final telnetDials = <String>[];
  int confirms = 0;

  String get scope => serverSourceAckScope(
    serverSpaceId: _space,
    accountId: _account,
    deviceId: identity.deviceId,
  );

  static Future<SourceDispatchRig> create({
    List<String> capabilities = _allCapabilities,
    bool sshTestConnector = true,
    Future<List<Map<String, dynamic>>> Function(SyncRepository repository)?
    loadRecords,
  }) async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final identity = DeviceIdentity.create(sodium);
    final requester = FakeSourceRequester();
    final acks = ServerSourceAckStore.memory();
    final api = ApiClient(baseUrl: 'https://server.test');
    late final SourceDispatchRig rig;
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            repositoryForTesting: SyncRepository(
              api: api,
              database: database,
              crypto: VaultCrypto(sodium),
              identity: identity,
              serverSpaceId: _space,
              instanceId: '55555555-5555-4555-8555-555555555555',
              vaultId: sourceVaultId,
              keyEpoch: '1',
              membershipVersion: '1',
              serverGeneration: '66666666-6666-4666-8666-666666666666',
              vaultKey: Uint8List(32),
            ),
            remoteEgressRequesterForTesting: requester,
            serverSourceAckStoreForTesting: acks,
            loadRecordsForTesting: loadRecords,
            sshConnectorWithCancellationForTesting: !sshTestConnector
                ? null
                : ({
                    required host,
                    required credential,
                    required verifyHostKey,
                    required jumpHops,
                    required cancellation,
                    required onUserInfoRequest,
                  }) {
                    final result = Completer<SshConnection>();
                    rig.sshAttempts.add((host.address, result));
                    return result.future;
                  },
          )
          ..api = api
          ..session = AuthSession(
            accountId: _account,
            accessToken: 'test',
            expiresIn: 3600,
            refreshToken: 'test',
            deviceId: identity.deviceId,
            vaults: const [_vault],
          )
          ..identity = identity
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..activeVault = _vault
          ..instance = InstanceInfo(
            instanceId: '55555555-5555-4555-8555-555555555555',
            serverSpaceId: _space,
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: capabilities,
          )
          ..credentials.add(
            const CredentialRecord(
              id: 'cred',
              name: 'Credential',
              username: 'tester',
              secret: 'ephemeral-test-secret',
            ),
          );
    app.vaults.add(_vault);
    app.telnetConnectorForTesting = (address, port) async {
      rig.telnetDials.add(address);
      throw const SocketException('test: no telnet');
    };
    rig = SourceDispatchRig._(app, database, requester, acks, identity);
    return rig;
  }

  void addOffice({
    bool online = true,
    bool remoteAccessEnabled = true,
    bool locked = false,
  }) {
    requester.fakeDirectory.views[officeId] = deviceView(
      officeId,
      online: online,
      remoteAccessEnabled: remoteAccessEnabled,
      locked: locked,
    );
  }

  /// Opens [host] (saved first). Returns when the open finished or reached
  /// the SSH test connector (whose attempt stays pending); errors of the
  /// attempt are swallowed (the tab shows them).
  Future<void> open(
    HostRecord host, {
    bool userStarted = true,
    HostConnectionSource? sourceOverride,
  }) {
    if (!app.hosts.any((saved) => saved.id == host.id)) app.hosts.add(host);
    return settle(
      () => app.openTerminalTab(
        host,
        userStarted: userStarted,
        sourceOverride: sourceOverride,
      ),
    );
  }

  Future<void> settle(Future<void> Function() action) async {
    final before = sshAttempts.length;
    var finished = false;
    final running = action()
        .catchError((Object _) {})
        .whenComplete(() => finished = true);
    while (!finished && sshAttempts.length == before) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    unawaited(running);
  }

  List<TerminalTabSession> get tabs => app.terminalTabs;

  Future<void> dispose() async {
    for (final (_, attempt) in sshAttempts) {
      if (!attempt.isCompleted) {
        attempt.completeError(const SshConnectCancelledException());
      }
    }
    await app.disconnectAllTerminalTabs().catchError((Object _) {});
    app.dispose();
    await database.close();
  }
}
