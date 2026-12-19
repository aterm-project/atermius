import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/local_profile_ssh_controller.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/sync/known_host_decision_lock.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _fingerprint = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

/// Local profile SSH routes through multi-protocol Hosts
/// (docs/MULTI-PROTOCOL-HOSTS.md): a Host that opens RDP by default but
/// offers SSH is a Jump Host through its SSH endpoint and SSH login only.
void main() {
  late Directory directory;
  late LocalProfileCatalog catalog;
  late VaultCrypto crypto;
  late UnlockedLocalProfile profile;
  late LocalVaultDatabase database;
  late LocalHostRepository repository;

  setUpAll(() async {
    crypto = VaultCrypto(await SodiumSumoInit.init());
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('atermius-mp-ssh-');
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/catalog.sqlite')),
    );
    profile = await LocalProfileService(
      catalog: catalog,
      crypto: crypto,
    ).create(password: 'correct horse battery staple');
    database = await LocalVaultDatabase.openForTesting(
      executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
      profileId: profile.record.profileId,
      localDataDomainId: profile.record.localDataDomainId,
      localVaultId: profile.record.localVaultId,
    );
    repository = LocalHostRepository(
      database: database,
      profile: profile,
      crypto: crypto,
    );
  });

  tearDown(() async {
    await database.close();
    await profile.lock();
    await catalog.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  const target = HostRecord(
    id: '1f36e3d1-153a-4f62-aab0-97518e0b3234',
    name: 'Behind the gateway',
    address: 'target.example.test',
    port: 2222,
    username: 'deploy',
  );
  const credential = CredentialRecord(
    id: 'eb3c5844-4170-4fc8-9b69-d6b20a4348dc',
    name: 'deploy password',
    username: 'deploy',
    kind: AuthKind.password,
    secret: 'deploy-secret',
  );

  test(
    'an RDP-default Host is a Jump Host through its SSH endpoint and login',
    () async {
      const gatewayId = '11111111-1111-4111-8111-111111111111';
      await repository.createHost(
        const HostRecord(
          id: gatewayId,
          name: 'Gateway',
          address: 'gateway.example.test',
          protocol: HostProtocol.rdp,
          username: 'Administrator',
          login: HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
          otherEndpoints: [
            HostEndpoint(
              protocol: HostProtocol.ssh,
              port: 2201,
              username: 'gate',
              login: HostLogin(kind: AuthKind.password, password: 'ssh-secret'),
            ),
          ],
        ),
        recordId: gatewayId,
      );
      final service = _TestService(
        decisionLock: repository.knownHostDecisionLock,
      );
      final controller = LocalProfileSshController(
        repository: repository,
        serviceForTesting: service.service,
      );
      final connection = await controller.connect(
        host: target.copyWith(jumpHostId: gatewayId),
        credential: credential,
        askApproval: (_) async => true,
      );
      addTearDown(connection.close);

      // Only the SSH endpoint is dialed and only SSH users sign in: the RDP
      // port, user and password never reach an SSH server.
      expect(service.dialed.toSet(), {('gateway.example.test', 2201)});
      expect(service.forwardedTargets.toSet(), {('target.example.test', 2222)});
      expect(service.authenticatedUsernames.toSet(), {'gate', 'deploy'});
      expect(service.passwords, isNot(contains('rdp-secret')));
      expect(service.passwords, contains('ssh-secret'));
      final trusted = await repository.listKnownHosts();
      expect(trusted.map((record) => '${record.host}:${record.port}').toSet(), {
        'gateway.example.test:2201',
        'target.example.test:2222',
      });
    },
  );

  test(
    'a Jump Host without an SSH endpoint is refused before any socket',
    () async {
      const desktopId = '22222222-2222-4222-8222-222222222222';
      await repository.createHost(
        const HostRecord(
          id: desktopId,
          name: 'Desktop only',
          address: 'desktop.example.test',
          protocol: HostProtocol.rdp,
          otherEndpoints: [HostEndpoint(protocol: HostProtocol.vnc)],
        ),
        recordId: desktopId,
      );
      final service = _TestService(
        decisionLock: repository.knownHostDecisionLock,
      );
      final controller = LocalProfileSshController(
        repository: repository,
        serviceForTesting: service.service,
      );
      await expectLater(
        controller.connect(
          host: target,
          credential: credential,
          temporaryJumpHostId: desktopId,
          askApproval: (_) async => true,
        ),
        throwsA(isA<StateError>()),
      );
      expect(service.dialed, isEmpty);
    },
  );
}

class _TestService {
  _TestService({required this.decisionLock}) {
    service = SshService(
      api: null,
      deviceId: 'local-test-device',
      useRelay: false,
      knownHostDecisionLock: decisionLock,
      directSocketConnector: (host, port) async {
        dialed.add((host, port));
        return _FakeSocket(host);
      },
      sshClientFactory:
          ({
            required socket,
            required username,
            required identities,
            required onPasswordRequest,
            required onUserInfoRequest,
            required onVerifyHostKey,
            required handshakeTimeout,
            required authTimeout,
          }) {
            return _FakeClient(
              session: _FakeSession(),
              forward: (host, port) async {
                forwardedTargets.add((host, port));
                return _FakeSocket(host);
              },
              authenticate: () async {
                final accepted = await onVerifyHostKey(
                  'ssh-ed25519',
                  Uint8List.fromList(utf8.encode(_fingerprint)),
                );
                if (!accepted) throw SSHAuthFailError('host key not accepted');
                final password = await onPasswordRequest?.call();
                if (password != null) passwords.add(password);
                authenticatedUsernames.add(username);
              },
            );
          },
    );
  }

  final KnownHostDecisionLock decisionLock;
  late final SshService service;
  final dialed = <(String, int)>[];
  final forwardedTargets = <(String, int)>[];
  final authenticatedUsernames = <String>[];
  final passwords = <String>[];
}

class _FakeClient implements SSHClient {
  _FakeClient({
    required this.session,
    required this.forward,
    required Future<void> Function() authenticate,
  }) : _authenticated = authenticate();

  final SSHSession session;
  final Future<SSHForwardChannel> Function(String host, int port) forward;
  final Future<void> _authenticated;

  @override
  Future<void> get authenticated => _authenticated;

  @override
  Future<SSHForwardChannel> forwardLocal(
    String remoteHost,
    int remotePort, {
    String localHost = 'localhost',
    int localPort = 0,
  }) => forward(remoteHost, remotePort);

  @override
  Future<SSHSession> shell({
    SSHPtyConfig? pty = const SSHPtyConfig(),
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async => session;

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements SSHSession {
  @override
  Stream<Uint8List> get stdout => const Stream<Uint8List>.empty();

  @override
  Stream<Uint8List> get stderr => const Stream<Uint8List>.empty();

  @override
  void close() {}

  @override
  void write(Uint8List data) {}

  @override
  void resizeTerminal(
    int width,
    int height, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSocket implements SSHSocket, SSHForwardChannel {
  _FakeSocket(this.host);

  final String host;
  final _closed = Completer<void>();

  @override
  Stream<Uint8List> get stream => const Stream<Uint8List>.empty();

  @override
  StreamSink<List<int>> get sink => StreamController<List<int>>().sink;

  @override
  Future<void> get done => _closed.future;

  @override
  Future<void> close() async {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  void destroy() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> flush() async {}
}
