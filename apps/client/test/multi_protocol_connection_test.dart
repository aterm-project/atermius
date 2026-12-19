@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/host_share_plan.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/rdp_certificate_persistence.dart';
import 'package:aterm_client/domain/host_operating_system.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/quick_connect.dart';
import 'package:aterm_client/domain/window_combination.dart';
import 'package:aterm_client/remote_access/attach/remote_session_host_protocol.dart';
import 'package:aterm_client/remote_access/attach/spawn_session.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/core/inbound_host_label.dart';
import 'package:aterm_client/ssh/host_operating_system_persistence.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/telnet/telnet_transport.dart';
import 'package:aterm_client/ui/group_session_layout.dart';
import 'package:aterm_client/ui/jump_host_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

/// One machine with several protocols: SSH is the default (port 22), RDP,
/// VNC and Telnet each have their own port and login.
HostRecord _machine({String id = 'machine'}) => HostRecord(
  id: id,
  name: 'Machine',
  address: 'machine.example.test',
  username: 'root',
  credentialId: 'ssh-credential',
  otherEndpoints: [
    HostEndpoint(
      protocol: HostProtocol.rdp,
      port: 3390,
      username: 'Administrator',
      login: HostLogin(kind: AuthKind.password, password: 'rdp-test-only'),
    ),
    HostEndpoint(
      protocol: HostProtocol.vnc,
      port: 5901,
      login: HostLogin(kind: AuthKind.password, password: 'vnc-test-only'),
    ),
    const HostEndpoint(protocol: HostProtocol.telnet, port: 2323),
  ],
);

/// A Windows machine whose default is RDP; SSH and Telnet are extra.
HostRecord _desktopFirst({
  String id = 'desktop-first',
  String address = 'desktop-first.example.test',
  String? jumpHostId,
}) => HostRecord(
  id: id,
  name: 'Desktop first',
  address: address,
  port: 3389,
  username: 'Administrator',
  protocol: HostProtocol.rdp,
  jumpHostId: jumpHostId,
  otherEndpoints: const [
    HostEndpoint(
      protocol: HostProtocol.ssh,
      port: 2200,
      username: 'jump',
      credentialId: 'jump-credential',
    ),
    HostEndpoint(protocol: HostProtocol.telnet, port: 2323),
  ],
);

const _vault = VaultDescriptor(
  id: 'vault-multi',
  role: 'owner',
  activeKeyEpoch: 'epoch',
  membershipVersion: 'membership',
);

class _Desktop implements DirectDesktopConnection {
  final controller = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => controller.stream;
  @override
  Future<void> close() async {
    if (!controller.isClosed) await controller.close();
  }

  @override
  void send(List<Object> command) {}
  @override
  void paste(String text) {}
}

class _Telnet implements TelnetByteChannel {
  final incoming = StreamController<Uint8List>();
  @override
  Stream<Uint8List> get stream => incoming.stream;
  @override
  void add(Uint8List bytes) {}
  @override
  Future<void> close() async {
    if (!incoming.isClosed) unawaited(incoming.close());
  }
}

class _SshConnection implements SshConnection {
  final _output = StreamController<String>.broadcast(sync: true);
  @override
  Stream<String> get output => _output.stream;
  @override
  void input(String text) {}
  @override
  void resize(int columns, int rows) {}
  @override
  Future<void> close() async {
    if (!_output.isClosed) await _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<(AppController, ClientDatabase)> _controller({
  DirectDesktopConnection Function(HostRecord host)? desktop,
  SshConnectorWithRouteForTesting? routeConnector,
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final identity = DeviceIdentity.create(sodium);
  final app =
      AppController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
          desktopConnectionForTesting: desktop,
          sshConnectorForTesting:
              ({required host, required credential, required verifyHostKey}) =>
                  throw StateError('the route connector handles SSH here'),
          sshConnectorWithRouteForTesting: routeConnector,
        )
        ..api = ApiClient(baseUrl: 'https://server.test')
        ..session = AuthSession(
          accountId: 'account-multi',
          accessToken: 'access-multi',
          expiresIn: 3600,
          refreshToken: 'refresh-multi',
          deviceId: identity.deviceId,
          vaults: const [],
        )
        ..identity = identity
        ..stage = ClientStage.workspace
        ..activeVault = _vault;
  return (app, database);
}

void main() {
  useAppLocaleFixture('en');
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a protocol view connects with its own endpoint', () {
    test('an RDP view of an SSH-default Host uses the RDP port and login', () async {
      final attempts = <HostRecord>[];
      final session = DesktopSession(
        directConnectionForTesting: (host) {
          attempts.add(host);
          return _Desktop();
        },
      );
      final view = _machine().forProtocol(HostProtocol.rdp);
      await session.connectLocal(view);
      final dialed = attempts.single;
      expect(dialed.id, 'machine');
      expect(dialed.protocol, HostProtocol.rdp);
      expect(dialed.address, 'machine.example.test');
      expect(dialed.port, 3390);
      expect(dialed.username, 'Administrator');
      expect(dialed.login?.password, 'rdp-test-only');
      // The SSH credential is never offered to the RDP server.
      expect(dialed.credentialId, isNull);
      await session.close();
      session.dispose();
    });

    test('openTerminalTab opens a VNC view as a VNC tab of the same Host', () async {
      final dialed = <HostRecord>[];
      final (app, database) = await _controller(
        desktop: (host) {
          dialed.add(host);
          return _Desktop();
        },
      );
      final machine = _machine();
      app.hosts.add(machine);
      try {
        await app.openTerminalTab(machine.forProtocol(HostProtocol.vnc));
        final tab = app.activeTerminalTab!;
        expect(dialed.single.protocol, HostProtocol.vnc);
        expect(dialed.single.port, 5901);
        expect(dialed.single.login?.password, 'vnc-test-only');
        expect(tab.host!.id, machine.id);
        expect(tab.host!.protocol, HostProtocol.vnc);
        expect(tab.desktop, isNotNull);
        // The saved list keeps the canonical record.
        expect(app.hosts.single.protocol, HostProtocol.ssh);
        expect(app.hosts.single.isProtocolView, isFalse);
      } finally {
        await app.disconnectAllTerminalTabs();
        app.dispose();
        await database.close();
      }
    });
  });

  test('a tab keeps its protocol when a sync changes the Host and ends like '
      'a deleted Host when its protocol is removed', () async {
    final dialed = <HostRecord>[];
    final connections = <_Desktop>[];
    final (app, database) = await _controller(
      desktop: (host) {
        dialed.add(host);
        final connection = _Desktop();
        connections.add(connection);
        return connection;
      },
    );
    final machine = _machine();
    app.hosts.add(machine);
    try {
      await app.openTerminalTab(machine.forProtocol(HostProtocol.vnc));
      final tab = app.activeTerminalTab!;
      connections.last.controller.addError(StateError('Disconnected'));
      await _settle();
      expect(tab.desktop!.state, 'disconnected');

      // A sync moves VNC to another port and changes the SSH port too.
      final synced = machine
          .withEndpoint(
            HostEndpoint(
              protocol: HostProtocol.vnc,
              port: 5902,
              login: HostLogin(kind: AuthKind.password, password: 'vnc-test-only'),
            ),
          )
          .copyWith(port: 2222);
      app.hosts[0] = synced;
      await app.reconnectTerminalTab(tab.id);
      expect(dialed.last.protocol, HostProtocol.vnc);
      expect(dialed.last.port, 5902);

      // The view's own "Restore connection" re-reads the canonical record and
      // still reconnects with VNC.
      connections.last.controller.addError(StateError('Disconnected'));
      await _settle();
      app.hosts[0] = synced.withEndpoint(
        HostEndpoint(
          protocol: HostProtocol.vnc,
          port: 5903,
          login: HostLogin(kind: AuthKind.password, password: 'vnc-test-only'),
        ),
      );
      await tab.desktop!.reconnect();
      expect(dialed.last.protocol, HostProtocol.vnc);
      expect(dialed.last.port, 5903);
      expect(app.savedHostFor(tab.host!)?.port, 5903);
      expect(app.hostProtocolRemoved(tab.host!), isFalse);

      // VNC is removed from the Host: the tab is like one whose Host is gone.
      connections.last.controller.addError(StateError('Disconnected'));
      await _settle();
      app.hosts[0] = app.hosts[0].withoutProtocol(HostProtocol.vnc);
      final before = dialed.length;
      expect(app.hostProtocolRemoved(tab.host!), isTrue);
      expect(app.savedHostFor(tab.host!), isNull);
      expect(tab.recovery?.available, isFalse);
      await app.reconnectTerminalTab(tab.id);
      await tab.desktop!.reconnect();
      expect(dialed, hasLength(before));
      expect(tab.host!.protocol, HostProtocol.vnc);
    } finally {
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await database.close();
    }
  });

  test('a Jump Host whose SSH is a secondary protocol routes with its SSH view', () async {
    HostRecord? target;
    CredentialRecord? targetCredential;
    List<SshJumpHop>? hops;
    final (app, database) = await _controller(
      routeConnector:
          ({
            required host,
            required credential,
            required verifyHostKey,
            required jumpHops,
          }) async {
            target = host;
            targetCredential = credential;
            hops = jumpHops;
            return _SshConnection();
          },
    );
    app.credentials.addAll(const [
      CredentialRecord(
        id: 'jump-credential',
        name: 'Jump',
        username: 'jump',
        secret: 'jump-test-only',
      ),
      CredentialRecord(
        id: 'target-credential',
        name: 'Target',
        username: 'deploy',
        secret: 'target-test-only',
      ),
    ]);
    final bastion = _desktopFirst(id: 'bastion', address: 'bastion.example.test');
    final machine = HostRecord(
      id: 'target',
      name: 'Target',
      address: 'target.example.test',
      protocol: HostProtocol.vnc,
      port: 5900,
      jumpHostId: 'bastion',
      otherEndpoints: const [
        HostEndpoint(
          protocol: HostProtocol.ssh,
          username: 'deploy',
          credentialId: 'target-credential',
        ),
      ],
    );
    app.hosts.addAll([bastion, machine]);
    try {
      // The picker offers the RDP-default bastion, as its SSH view.
      final candidates = jumpHostCandidates(app.hosts, targetId: 'target');
      expect(candidates.map((h) => (h.id, h.protocol, h.port)), [
        ('bastion', HostProtocol.ssh, 2200),
      ]);

      await app.openTerminalTab(machine.forProtocol(HostProtocol.ssh));
      expect(target?.id, 'target');
      expect(target?.protocol, HostProtocol.ssh);
      expect(target?.port, 22);
      expect(targetCredential?.id, 'target-credential');
      final hop = hops!.single;
      expect(hop.host.id, 'bastion');
      expect(hop.host.protocol, HostProtocol.ssh);
      expect(hop.host.port, 2200);
      expect(hop.host.username, 'jump');
      expect(hop.credential.id, 'jump-credential');
      expect(app.activeTerminalTab!.host!.protocol, HostProtocol.ssh);
    } finally {
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await database.close();
    }
  });

  test('a remote spawn request opens the secondary protocol it asks for', () async {
    final dialed = <(String, int)>[];
    final (app, database) = await _controller();
    app.telnetConnectorForTesting = (address, port) async {
      dialed.add((address, port));
      return _Telnet();
    };
    final host = _desktopFirst();
    app.hosts.add(host);
    try {
      final tabId = await app.openRemoteSpawnedHost(
        RemoteHostSpawnRequest(
          spawnedBy: 'requester-device',
          vaultId: _vault.id,
          hostId: host.id,
          protocol: RemoteSessionProtocol.telnet,
          columns: 80,
          rows: 24,
        ),
      );
      await _settle();
      expect(dialed, [('desktop-first.example.test', 2323)]);
      final tab = app.terminalTabs.singleWhere((tab) => tab.id == tabId);
      expect(tab.host!.id, host.id);
      expect(tab.host!.protocol, HostProtocol.telnet);
      expect(tab.remoteOpenedFor, 'requester-device');
      // The requester's active tab never changes on the target.
      expect(app.activeTerminalTab?.id, isNot(tabId));
    } finally {
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await database.close();
    }
  });

  group('session write-backs land in the endpoint in use', () {
    late VaultCrypto crypto;
    late LocalProfileCatalog catalog;
    late UnlockedLocalProfile profile;
    late LocalVaultDatabase database;
    late LocalHostRepository repository;
    late HostRecord original;
    final pin = 'a' * 64;
    setUpAll(() async {
      crypto = VaultCrypto(await SodiumSumoInit.init());
    });
    setUp(() async {
      catalog = LocalProfileCatalog.forTesting(NativeDatabase.memory());
      profile = await LocalProfileService(
        catalog: catalog,
        crypto: crypto,
      ).create(password: 'multi protocol write-back test');
      final r = profile.record;
      database = await LocalVaultDatabase.openForTesting(
        executor: NativeDatabase.memory(),
        profileId: r.profileId,
        localDataDomainId: r.localDataDomainId,
        localVaultId: r.localVaultId,
      );
      repository = LocalHostRepository(
        database: database,
        profile: profile,
        crypto: crypto,
      );
      original = await repository.createHost(
        HostRecord(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Machine',
          address: 'machine.example.test',
          username: 'root',
          otherEndpoints: [
            HostEndpoint(
              protocol: HostProtocol.rdp,
              port: 3390,
              username: 'Administrator',
              login: HostLogin(
                kind: AuthKind.password,
                password: 'rdp-test-only',
              ),
            ),
            const HostEndpoint(protocol: HostProtocol.vnc, port: 5901),
          ],
        ),
      );
    });
    tearDown(() async {
      await database.close();
      await profile.lock();
      await catalog.close();
    });

    test('a trusted RDP certificate is stored in the RDP endpoint and SSH stays', () async {
      final saved = await RdpCertificatePersistence.saveLocal(
        repository: repository,
        reviewed: original.forProtocol(HostProtocol.rdp),
        pin: pin,
        isCurrent: () => true,
      );
      expect(saved.protocol, HostProtocol.rdp);
      expect(saved.port, 3390);
      expect(saved.rdpCertificateSha256, pin);

      final stored = (await repository.getHost(original.id))!;
      expect(stored.defaultProtocol, HostProtocol.ssh);
      expect(stored.protocol, HostProtocol.ssh);
      expect(stored.port, 22);
      expect(stored.username, 'root');
      expect(stored.rdpCertificateSha256, isNull);
      expect(stored.endpointFor(HostProtocol.rdp)?.rdpCertificateSha256, pin);
      expect(stored.endpointFor(HostProtocol.rdp)?.login?.password, 'rdp-test-only');
      expect(stored.endpointFor(HostProtocol.vnc)?.port, 5901);
    });

    test('trust is refused for a view of another protocol or a moved RDP port', () async {
      await expectLater(
        RdpCertificatePersistence.saveLocal(
          repository: repository,
          reviewed: original,
          pin: pin,
          isCurrent: () => true,
        ),
        throwsStateError,
      );
      final moved = await repository.updateHost(
        host: original.withEndpoint(
          original.endpointFor(HostProtocol.rdp)!.copyWith(port: 3391),
        ),
        baseRevisionId: original.revisionId!,
      );
      await expectLater(
        RdpCertificatePersistence.saveLocal(
          repository: repository,
          reviewed: original.forProtocol(HostProtocol.rdp),
          pin: pin,
          isCurrent: () => true,
        ),
        throwsStateError,
      );
      expect(
        (await repository.getHost(original.id))?.revisionId,
        moved.revisionId,
      );
    });

    test('the system an RDP server states is saved without losing SSH', () async {
      final windows = HostOperatingSystem(
        family: HostOperatingSystemFamily.windows,
        displayName: 'Windows',
        version: '10.0.22631',
        detectedAt: DateTime.utc(2026, 12, 17),
      );
      final saved = await HostOperatingSystemPersistence.saveLocal(
        repository: repository,
        connectedHost: original.forProtocol(HostProtocol.rdp),
        observation: windows,
        isCurrentConnection: () => true,
      );
      expect(saved?.protocol, HostProtocol.rdp);
      expect(saved?.detectedOperatingSystem?.sameSystem(windows), isTrue);
      final stored = (await repository.getHost(original.id))!;
      expect(stored.protocol, HostProtocol.ssh);
      expect(stored.port, 22);
      expect(stored.protocols, [
        HostProtocol.ssh,
        HostProtocol.rdp,
        HostProtocol.vnc,
      ]);
      expect(
        stored
            .forProtocol(HostProtocol.rdp)
            .detectedOperatingSystem
            ?.sameSystem(windows),
        isTrue,
      );
      expect(stored.endpointFor(HostProtocol.rdp)?.port, 3390);
    });
  });

  group('protocol carried by saved and transported references', () {
    test('quick connect matches any endpoint and opens that protocol', () {
      final machine = _machine();
      final rdp = const QuickConnectRequest(
        QuickConnectKind.rdp,
        address: 'machine.example.test',
        port: 3390,
      ).matchingView(machine);
      expect(rdp?.id, machine.id);
      expect(rdp?.protocol, HostProtocol.rdp);
      expect(rdp?.username, 'Administrator');
      expect(
        const QuickConnectRequest(
          QuickConnectKind.rdp,
          address: 'machine.example.test',
          port: 3389,
        ).matches(machine),
        isFalse,
      );
      expect(
        const QuickConnectRequest(
          QuickConnectKind.ssh,
          address: 'machine.example.test',
          username: 'Administrator',
          port: 22,
        ).matches(machine),
        isFalse,
      );
      expect(
        const QuickConnectRequest(
          QuickConnectKind.ssh,
          address: 'machine.example.test',
          username: 'root',
          port: 22,
        ).matchingView(machine)?.protocol,
        HostProtocol.ssh,
      );
    });

    test('window combination panes re-read their protocol view', () {
      final machine = _machine();
      final vnc = CombinationPane(kind: 'vnc', hostId: machine.id);
      expect(vnc.hostProtocol, HostProtocol.vnc);
      expect(vnc.hostViewIn([machine])?.port, 5901);
      expect(
        vnc.hostViewIn([machine.withoutProtocol(HostProtocol.vnc)]),
        isNull,
      );
      final files = CombinationPane(kind: 'sftp', hostId: 'desktop-first');
      final view = files.hostViewIn([_desktopFirst()]);
      expect(view?.protocol, HostProtocol.ssh);
      expect(view?.port, 2200);
      expect(CombinationPane(kind: 'console').hostViewIn([machine]), isNull);
    });

    test('remote sessions map to the Host view of their protocol', () {
      final machine = _machine();
      expect(
        hostViewForRemoteSession(machine, RemoteSessionProtocol.rdp)?.port,
        3390,
      );
      expect(
        hostViewForRemoteSession(machine, RemoteSessionProtocol.console),
        isNull,
      );
      expect(
        hostViewForRemoteSession(
          _desktopFirst(),
          RemoteSessionProtocol.vnc,
        ),
        isNull,
      );
      expect(
        remoteSessionProtocolOfHost(HostProtocol.telnet),
        RemoteSessionProtocol.telnet,
      );
      // An inbound connection to the RDP port names the saved machine.
      expect(
        remoteSavedHostLabel(
          [machine],
          address: 'machine.example.test',
          port: 3390,
          protocol: 'rdp',
        ),
        'Machine',
      );
      expect(
        remoteSavedHostLabel(
          [machine],
          address: 'machine.example.test',
          port: 4000,
        ),
        isNull,
      );
    });

    test('terminal panes and group sessions use a terminal or SSH view', () {
      final desktop = _desktopFirst();
      final terminal = AppController.terminalViewOf(desktop);
      expect(terminal.protocol, HostProtocol.ssh);
      expect(terminal.port, 2200);
      final vncOnly = const HostRecord(
        id: 'vnc-only',
        name: 'VNC only',
        address: 'vnc.example.test',
        protocol: HostProtocol.vnc,
      );
      expect(AppController.terminalViewOf(vncOnly).protocol, HostProtocol.vnc);

      expect(
        matchesGroupHostConnection(
          desktop.forProtocol(HostProtocol.ssh),
          desktop,
        ),
        isTrue,
      );
      expect(matchesGroupHostConnection(desktop, desktop), isFalse);
      const group = GroupRecord(id: 'group', name: 'Group');
      final members = GroupSessionLayout.groupHosts(group, const [group], [
        _desktopFirst().copyWith(groupId: 'group'),
        vncOnly.copyWith(groupId: 'group'),
      ]);
      expect(members.map((h) => (h.id, h.protocol)), [
        ('desktop-first', HostProtocol.ssh),
      ]);
    });

    test('sharing a multi-protocol Host copies every protocol and credential', () {
      final host = _desktopFirst();
      const credential = CredentialRecord(
        id: 'jump-credential',
        name: 'Jump',
        username: 'jump',
        secret: 'jump-test-only',
      );
      final plan = planHostShare(
        selected: [host],
        vaultHosts: [host],
        vaultCredentials: const [credential],
        vaultKnownHosts: const [],
        vaultGroups: const [],
      );
      expect(plan.blockers, isEmpty);
      expect(plan.credentials.map((c) => c.id), ['jump-credential']);
      var next = 0;
      final copies = remapForSharingVault(plan, () => 'new-${next++}');
      final copy = copies.hosts.single;
      final newCredential = copies.credentials.single.id;
      expect(copy.id, isNot(host.id));
      expect(copy.protocol, HostProtocol.rdp);
      expect(copy.protocols, host.protocols);
      expect(copy.endpointFor(HostProtocol.ssh)?.credentialId, newCredential);
      expect(copy.endpointFor(HostProtocol.ssh)?.port, 2200);

      // A missing credential of a secondary protocol blocks the share.
      final blocked = planHostShare(
        selected: [host],
        vaultHosts: [host],
        vaultCredentials: const [],
        vaultKnownHosts: const [],
        vaultGroups: const [],
      );
      expect(blocked.canProceed, isFalse);
    });
  });
}
