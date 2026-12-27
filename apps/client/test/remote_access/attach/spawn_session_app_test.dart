// spawn.session end to end between two AppControllers in one process
// (design §7.7a): C opens a saved Host whose Connection Source is A; A opens
// it as an ordinary tab of its own (not selected) and C is attached to it.
// SSH transports are test connectors; the channel is in memory.
@TestOn('vm')
library;

import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/attach/remote_pane_state.dart';
import 'package:aterm_client/remote_access/attach/remote_tab_binding.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../../support/fake_local_console.dart';
import '../../support/l10n_fixture.dart';
import '../egress/support/egress_fakes.dart';
import 'support/attach_fakes.dart';

const _vaultId = '11111111-1111-4111-8111-111111111111';
const _otherVaultId = '77777777-7777-4777-8777-777777777777';
const _account = '44444444-4444-4444-8444-444444444444';
const _devA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _devC = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

VaultDescriptor _vault(String id) => VaultDescriptor(
  id: id,
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
);

/// The same saved Host on both devices: its Connection Source is A.
HostRecord _host({
  String id = 'host-1',
  HostProtocol protocol = HostProtocol.ssh,
  List<SshPortForwardProfile> forwards = const [],
}) => HostConnectionSource.write(
  HostRecord(
    id: id,
    name: 'Build box',
    address: 'build.example.test',
    port: protocol.defaultPort,
    protocol: protocol,
    username: 'tester',
    credentialId: 'cred',
    portForwardProfiles: forwards,
  ),
  HostConnectionSource.device(_devA),
);

class _Attempt {
  _Attempt(this.host, this.verifyHostKey, this.userInfo, this.cancellation);
  final HostRecord host;
  final Future<bool> Function(String type, String fingerprint) verifyHostKey;
  final Future<List<String>?> Function(HostRecord, SSHUserInfoRequest) userInfo;
  final SshConnectCancellation cancellation;
  final result = Completer<SshConnection>();
}

class _Connection implements SshConnection {
  final _output = StreamController<String>.broadcast(sync: true);
  final inputs = <String>[];

  void emit(String text) => _output.add(text);

  @override
  Stream<String> get output => _output.stream;

  @override
  void input(String text) => inputs.add(text);

  @override
  void resize(int columns, int rows) {}

  @override
  Future<void> close() async {
    if (!_output.isClosed) await _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Device {
  _Device(this.app, this.database, this.attempts, this.deviceId);
  final AppController app;
  final ClientDatabase database;
  final List<_Attempt> attempts;
  final String deviceId;
  KnownHostTrustStatus trust = KnownHostTrustStatus.trusted;
}

Future<_Device> _device(
  String deviceId, {
  FakeSourceRequester? requester,
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final identity = DeviceIdentity.create(sodium);
  final attempts = <_Attempt>[];
  late final _Device device;
  final app =
      AppController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
          remoteEgressRequesterForTesting: requester,
          knownHostTrustStatusForTesting: ({
            required host,
            required port,
            required algorithm,
            required fingerprint,
          }) async => device.trust,
          sshConnectorWithCancellationForTesting:
              ({
                required host,
                required credential,
                required verifyHostKey,
                required jumpHops,
                required cancellation,
                required onUserInfoRequest,
              }) {
                final attempt = _Attempt(
                  host,
                  verifyHostKey,
                  onUserInfoRequest,
                  cancellation,
                );
                attempts.add(attempt);
                return attempt.result.future;
              },
        )
        ..api = ApiClient(baseUrl: 'https://server.test')
        ..session = AuthSession(
          accountId: _account,
          accessToken: 'test',
          expiresIn: 3600,
          refreshToken: 'test',
          deviceId: deviceId,
          vaults: [_vault(_vaultId)],
        )
        ..identity = identity
        ..stage = ClientStage.workspace
        ..page = WorkspacePage.hosts
        ..activeVault = _vault(_vaultId)
        ..instance = const InstanceInfo(
          instanceId: '55555555-5555-4555-8555-555555555555',
          serverSpaceId: '33333333-3333-4333-8333-333333333333',
          generation: '1',
          protocolVersion: 1,
          setupRequired: false,
          capabilities: ['relay', RemoteAccessProtocol.capability],
        )
        ..credentials.add(
          const CredentialRecord(
            id: 'cred',
            name: 'Credential',
            username: 'tester',
            secret: 'ephemeral-test-secret',
          ),
        );
  app.vaults.add(_vault(_vaultId));
  app.localConsoleOpenerForTesting = FakeConsoleFactory().call;
  device = _Device(app, database, attempts, deviceId);
  return device;
}

Future<void> _until(bool Function() condition, {String? reason}) async {
  for (var i = 0; i < 400; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('timed out: ${reason ?? 'condition'}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');
  late _Device a, c;
  late FakeSourceRequester requester;

  /// C's requester ends of the spawn.session channels, newest last.
  final channels = <RemoteChannel>[];

  Future<void> setUpDevices({
    Set<String> features = const {
      RemoteFeature.egress,
      RemoteFeature.spawnSession,
    },
  }) async {
    RemoteTerminalPanes.instance.reset();
    requester = FakeSourceRequester();
    a = await _device(_devA);
    c = await _device(_devC, requester: requester);
    a.app.hosts.add(_host());
    c.app.hosts.add(_host());
    requester.fakeDirectory.views[_devA] = deviceView(
      _devA,
      name: 'Office PC',
      features: features,
    );
    channels.clear();
    requester.open = (deviceId, open) async {
      expect(deviceId, _devA);
      if (open['kind'] != RemoteChannelKind.spawnSession) {
        throw const RemoteAccessException(RemoteErrorCode.targetUnreachable);
      }
      final channel = await loopOpen(
        a.app.remoteSessionSpawnHandler!,
        open,
        requester: _devC,
      );
      channels.add(channel);
      return channel;
    };
  }

  tearDown(() async {
    for (final device in [a, c]) {
      for (final attempt in device.attempts) {
        if (!attempt.result.isCompleted) {
          attempt.result.completeError(const SshConnectCancelledException());
        }
      }
      await device.app.disconnectAllTerminalTabs();
      device.app.dispose();
      await device.database.close();
    }
    RemoteTerminalPanes.instance.reset();
  });

  List<Map<String, Object?>> spawnOpens() => [
    for (final (_, open) in requester.opens)
      if (open['kind'] == RemoteChannelKind.spawnSession) open,
  ];

  /// C opens the Host; A's connection attempt is returned (not finished).
  Future<(TerminalTabSession, TerminalTabSession, _Attempt)> openOnA() async {
    unawaited(c.app.openTerminalTab(_host()).catchError((Object _) {}));
    await _until(() => a.attempts.isNotEmpty, reason: 'A dials');
    await _until(
      () => c.app.terminalTabs.singleOrNull?.console != null,
      reason: 'C attached',
    );
    return (
      a.app.terminalTabs.singleWhere((tab) => tab.remoteOpenedFor != null),
      c.app.terminalTabs.single,
      a.attempts.single,
    );
  }

  Future<(TerminalTabSession, TerminalTabSession, _Connection)>
  connectedOnA() async {
    final (aTab, cTab, attempt) = await openOnA();
    final connection = _Connection();
    attempt.result.complete(connection);
    await _until(() => cTab.state == 'connected', reason: 'C connected');
    return (aTab, cTab, connection);
  }

  test('A opens the Host as an ordinary tab of its own, without selecting '
      'it, and says so; C is attached in control mode', () async {
    await setUpDevices();
    final notices = <(String, String, String)>[];
    a.app.onRemoteHostOpened = (tab, device, host) =>
        notices.add((tab, device, host));
    final local = await a.app.openLocalShellTab();
    a.app.page = WorkspacePage.hosts;
    final (aTab, cTab, attempt) = await openOnA();
    // What A connects with is A's own copy of the Host, from A.
    expect(attempt.host.id, 'host-1');
    expect(c.attempts, isEmpty, reason: 'C dials nothing itself');
    expect(aTab.host?.name, 'Build box');
    expect(aTab.remoteOpenedFor, _devC);
    expect(aTab.remote, isNull, reason: 'an ordinary tab of A');
    expect(aTab.remoteDeviceId, isNull, reason: 'it connects from A');
    expect(a.app.remoteSpawnedBy(aTab.id), isNull, reason: 'not "spawned"');
    expect(a.app.activeTerminalTabId, local, reason: 'not selected (I17)');
    expect(a.app.page, WorkspacePage.hosts, reason: 'page unchanged (I17)');
    expect(notices, [(aTab.id, 'cccccccc', 'Build box')]);
    expect(a.app.remoteOpenedForAttached(aTab.id), _devC);

    final open = spawnOpens().single;
    expect(open['vault_id'], _vaultId);
    expect(open['host_id'], 'host-1');
    expect(open['protocol'], 'ssh');
    expect(open.containsKey('session_id'), isFalse);
    expect(cTab.remoteSpawnedHost, isTrue);
    expect(cTab.remote?.sessionId, aTab.id);
    expect(cTab.remote?.mode, RemoteTabMode.control);
    expect(cTab.remote?.spawned, isFalse, reason: 'no End on device');
    expect(cTab.state, 'connecting');
    expect(cTab.connectProgress.isLoading, isTrue);

    final connection = _Connection();
    attempt.result.complete(connection);
    await _until(() => cTab.state == 'connected', reason: 'connected');
    expect(cTab.connectProgress.isVisible, isFalse);
    expect(cTab.recovery?.everConnected, isTrue);
  });

  test('C never advertised (Remote Access off on C): A names it from what '
      'A knows of the account\'s devices, not by an ID prefix', () async {
    await setUpDevices();
    a.app.devices = [
      {'device_id': _devC, 'name': 'Laptop C'},
    ];
    final notices = <(String, String, String)>[];
    a.app.onRemoteHostOpened = (tab, device, host) =>
        notices.add((tab, device, host));
    final (aTab, _, _) = await openOnA();
    expect(a.app.remoteDirectory.device(_devC), isNull, reason: 'no advert');
    expect(notices, [(aTab.id, 'Laptop C', 'Build box')]);
    // The tab's remote badge (AppShell) reads the same name.
    expect(a.app.remoteOpenedForAttached(aTab.id), _devC);
    expect(a.app.remoteDeviceDisplayName(_devC), 'Laptop C');
    expect(a.app.remoteDeviceDisplayName(_devA), isNull, reason: 'unknown');
  });

  test('output and input flow both ways; A\'s own keyboard always works, '
      'also while C holds control (I16)', () async {
    await setUpDevices();
    final (aTab, cTab, connection) = await connectedOnA();
    connection.emit('hello from build box\r\n');
    await _until(
      () => cTab.terminal.buffer.getText().contains('hello from build box'),
      reason: 'output on C',
    );
    c.app.sendTerminalInputFor(cTab.id, 'uptime\r');
    await _until(
      () => connection.inputs.join().contains('uptime\r'),
      reason: 'C types',
    );
    expect(a.app.remoteTerminalAttachments.remoteController(aTab.id), isTrue);
    a.app.sendTerminalInputFor(aTab.id, 'whoami\r');
    expect(connection.inputs.join(), contains('whoami\r'));
  });

  test('closing the tab on C only detaches: A\'s tab and session stay and '
      'A can keep typing', () async {
    await setUpDevices();
    final (aTab, cTab, connection) = await connectedOnA();
    await c.app.closeTerminalTab(cTab.id);
    await _until(
      () => a.app.remoteTerminalAttachments.viewerCount(aTab.id) == 0,
      reason: 'detached',
    );
    expect(a.app.terminalTabs.single, same(aTab));
    expect(aTab.state, 'connected');
    expect(a.app.remoteOpenedForAttached(aTab.id), isNull, reason: 'badge off');
    a.app.sendTerminalInputFor(aTab.id, 'date\r');
    expect(connection.inputs.join(), contains('date\r'));
  });

  test('only the original requester keeps access until the target closes', () async {
    await setUpDevices();
    final (aTab, cTab, _) = await connectedOnA();
    final sessions = a.app.remoteSessionSpawnHandler!.sessions;
    final observed = sessions.spawnedSession(aTab.id, _devC);
    expect(observed, isNotNull);
    expect(sessions.spawnedSession(aTab.id, _devA), isNull);
    expect(sessions.openedCount(_devA), 0);
    await c.app.closeTerminalTab(cTab.id);
    expect(sessions.openedCount(_devC), 1);
    expect(sessions.spawnedSession(aTab.id, _devC), same(observed));
    await a.app.closeTerminalTab(aTab.id);
    expect(sessions.openedCount(_devC), 0);
    expect(sessions.spawnedSession(aTab.id, _devC), isNull);
    observed!.retry();
    expect(a.attempts, hasLength(1));
  });

  test('Disconnect on C detaches; reconnecting attaches to the same tab on '
      'A again', () async {
    await setUpDevices();
    final (aTab, cTab, _) = await connectedOnA();
    await c.app.disconnectTerminalTab(cTab.id);
    expect(cTab.state, 'disconnected');
    await _until(
      () => a.app.remoteTerminalAttachments.viewerCount(aTab.id) == 0,
      reason: 'detached',
    );
    expect(aTab.state, 'connected');
    await c.app.reconnectTerminalTab(cTab.id);
    expect(cTab.state, 'connected');
    expect(spawnOpens().last['session_id'], aTab.id);
    expect(channels.last.info['reattached'], isTrue);
    expect(a.app.terminalTabs, [aTab], reason: 'nothing opened again');
  });

  test('the Host\'s source changed to Local while attached: reconnecting '
      'connects from C and leaves A\'s tab alone', () async {
    await setUpDevices();
    final (aTab, cTab, _) = await connectedOnA();
    await c.app.disconnectTerminalTab(cTab.id);
    final local = HostConnectionSource.write(
      c.app.hosts.single,
      HostConnectionSource.local,
    );
    c.app.hosts
      ..clear()
      ..add(local);
    unawaited(c.app.reconnectTerminalTab(cTab.id).catchError((Object _) {}));
    await _until(() => c.attempts.isNotEmpty, reason: 'C dials itself');
    expect(cTab.remoteSpawnedHost, isFalse);
    expect(cTab.remote, isNull);
    expect(spawnOpens(), hasLength(1));
    expect(aTab.state, 'connected');
    expect(a.app.terminalTabs, [aTab]);
  });

  test('a lost link: C reconnects to the same tab', () async {
    await setUpDevices();
    final (aTab, cTab, _) = await connectedOnA();
    (channels.single as TestChannel).drop();
    await _until(() => cTab.state == 'disconnected', reason: 'dropped');
    expect(cTab.recovery!.interrupted, isTrue);
    expect(cTab.recovery!.automaticEnabled, isTrue);
    await c.app.reconnectTerminalTab(cTab.id);
    expect(cTab.state, 'connected');
    expect(channels.last.info['session_id'], aTab.id);
    expect(a.app.terminalTabs, hasLength(1));
  });

  test('A\'s user closing the tab ends it on C; nothing reopens it on its '
      'own, Retry opens the Host on A again', () async {
    await setUpDevices();
    final (aTab, cTab, _) = await connectedOnA();
    await a.app.closeTerminalTab(aTab.id);
    await _until(() => cTab.state == 'disconnected', reason: 'ended');
    expect(cTab.errorMessage, contains('Session ended'));
    expect(cTab.recovery!.automaticEnabled, isFalse);
    expect(cTab.remote?.sessionId, isEmpty);
    unawaited(c.app.reconnectTerminalTab(cTab.id));
    await _until(() => a.attempts.length == 2, reason: 'opened again');
    expect(spawnOpens().last.containsKey('session_id'), isFalse);
  });

  test('a first connection that fails on A shows A\'s reason on C; Retry on '
      'C retries A\'s tab', () async {
    await setUpDevices();
    final (aTab, cTab, attempt) = await openOnA();
    attempt.result.completeError(StateError('Permission denied (publickey)'));
    await _until(() => cTab.state == 'failed', reason: 'failed');
    expect(cTab.connectProgress.error, contains('Permission denied'));
    expect(aTab.state, 'failed', reason: 'A keeps its tab');
    expect(c.app.canRetryTerminalConnect(cTab.id), isTrue);
    unawaited(c.app.retryTerminalConnect(cTab.id));
    await _until(() => a.attempts.length == 2, reason: 'A retries');
    expect(a.app.terminalTabs, [aTab], reason: 'in the same tab');
    a.attempts.last.result.complete(_Connection());
    await _until(() => cTab.state == 'connected', reason: 'connected');
    expect(cTab.connectProgress.isVisible, isFalse);
  });

  group('prompts', () {
    /// The server presents its key: the connector's check only records it;
    /// the review follows once that attempt ends.
    Future<void> presentKey(_Attempt attempt) async {
      expect(await attempt.verifyHostKey('ssh-ed25519', 'SHA256:abc'), isFalse);
      attempt.result.completeError(StateError('host key not trusted yet'));
    }

    test('an unknown host key on A is asked on both; C\'s answer is A\'s; '
        'C\'s copy closes when A answers', () async {
      await setUpDevices();
      a.trust = KnownHostTrustStatus.unknown;
      a.app.askTrustHostApproval = null;
      final (aTab, cTab, attempt) = await openOnA();
      await presentKey(attempt);
      await _until(
        () => cTab.connectProgress.question != null,
        reason: 'asked on C',
      );
      final request =
          cTab.connectProgress.question!.request as KnownHostApprovalRequest;
      expect(request.host, 'build.example.test');
      expect(request.fingerprint, 'SHA256:abc');
      expect(request.tabId, cTab.id, reason: 'in C\'s pane');
      expect(aTab.connectProgress.question, isNotNull, reason: 'and on A');
      // A's user answers first: C's copy closes without an answer.
      aTab.connectProgress.answer(aTab.connectProgress.question!, false);
      await _until(
        () => cTab.connectProgress.question == null,
        reason: 'closed on C',
      );
      await _until(() => cTab.state == 'failed', reason: 'rejected on A');
    });

    test('rejecting on C rejects on A, and the failure shows on C', () async {
      await setUpDevices();
      a.trust = KnownHostTrustStatus.unknown;
      a.app.askTrustHostApproval = null;
      final (aTab, cTab, attempt) = await openOnA();
      await presentKey(attempt);
      await _until(() => aTab.connectProgress.question != null);
      await _until(() => cTab.connectProgress.question != null);
      cTab.connectProgress.answer(cTab.connectProgress.question!, false);
      await _until(() => aTab.connectProgress.question == null);
      await _until(() => aTab.state == 'failed', reason: 'rejected');
      await _until(() => cTab.state == 'failed', reason: 'shown on C');
      expect(a.attempts, hasLength(1), reason: 'no second attempt');
    });

    test('a key revoked before needs the confirmation, which C\'s review '
        'gives', () async {
      await setUpDevices();
      a.trust = KnownHostTrustStatus.revoked;
      a.app.askTrustHostApproval = null;
      final (aTab, cTab, attempt) = await openOnA();
      await presentKey(attempt);
      await _until(() => cTab.connectProgress.question != null);
      final request =
          cTab.connectProgress.question!.request as KnownHostApprovalRequest;
      expect(request.previouslyRevoked, isTrue);
      // A bare approval over the wire is refused on A.
      final channel = channels.single;
      expect(channel.isClosed, isFalse);
      await channel.sendControl({
        't': 'prompt.answer',
        'id': 'p1',
        'approve': true,
      });
      await pumpEventQueue();
      expect(aTab.connectProgress.question, isNotNull, reason: 'refused');
      // C's review approves with the confirmation.
      cTab.connectProgress.answer(cTab.connectProgress.question!, true);
      await _until(() => aTab.connectProgress.question == null);
    });

    test('a password asked on A is answered on C; A\'s in-pane prompt '
        'closes', () async {
      await setUpDevices();
      final aAsked = <String>[];
      final aCancelled = Completer<void>();
      a.app.askSshUserInfoInTab = (tabId, host, request, cancelled) async {
        aAsked.add(tabId);
        await cancelled;
        aCancelled.complete();
        return null;
      };
      final cAsked = <(String, String)>[];
      c.app.askSshUserInfoInTab = (tabId, host, request, cancelled) async {
        cAsked.add((tabId, request.prompts.single.promptText));
        return ['correct horse'];
      };
      final (aTab, cTab, attempt) = await openOnA();
      final responses = await attempt.userInfo(
        attempt.host,
        SSHUserInfoRequest('', 'Two-factor', [
          SSHUserInfoPrompt('Password: ', false),
        ]),
      );
      expect(responses, ['correct horse']);
      expect(aAsked, [aTab.id], reason: 'asked in A\'s pane too');
      expect(cAsked, [(cTab.id, 'Password: ')]);
      await aCancelled.future.timeout(const Duration(seconds: 2));
    });

    test('answered on A first: C\'s prompt is cancelled', () async {
      await setUpDevices();
      a.app.askSshUserInfoInTab = (tabId, host, request, cancelled) async => [
        'typed on A',
      ];
      final cCancelled = Completer<void>();
      c.app.askSshUserInfoInTab = (tabId, host, request, cancelled) async {
        await cancelled;
        cCancelled.complete();
        return null;
      };
      final (_, _, attempt) = await openOnA();
      // C's prompt is shown before A answers.
      a.app.askSshUserInfoInTab = (tabId, host, request, cancelled) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return ['typed on A'];
      };
      final responses = await attempt.userInfo(
        attempt.host,
        SSHUserInfoRequest('', '', [SSHUserInfoPrompt('Password: ', false)]),
      );
      expect(responses, ['typed on A']);
      await cCancelled.future.timeout(const Duration(seconds: 2));
    });
  });

  group('runs on C through A\'s egress instead', () {
    String text(TerminalTabSession tab) => tab.terminal.buffer.getText();

    test('a quick-connect Host (not saved): no spawn, one line', () async {
      await setUpDevices();
      final quick = _host(id: 'quick');
      unawaited(c.app.openTerminalTab(quick).catchError((Object _) {}));
      await _until(() => c.attempts.isNotEmpty, reason: 'C dials');
      expect(spawnOpens(), isEmpty);
      expect(a.app.terminalTabs, isEmpty);
      final tab = c.app.terminalTabs.single;
      expect(tab.remoteDeviceId, _devA, reason: 'the source stays A');
      expect(tab.remoteSpawnedHost, isFalse);
      expect(
        text(tab),
        contains(
          'Runs on this device through Office PC: '
          'this Host isn\'t saved in the Vault',
        ),
      );
    });

    test('A has another Vault open: HOST_NOT_FOUND, then egress with the '
        'reason; retries stay on egress without a second line', () async {
      await setUpDevices();
      a.app.activeVault = _vault(_otherVaultId);
      unawaited(c.app.openTerminalTab(_host()).catchError((Object _) {}));
      await _until(() => c.attempts.isNotEmpty, reason: 'C dials');
      expect(spawnOpens(), hasLength(1));
      expect(a.app.terminalTabs, isEmpty);
      final tab = c.app.terminalTabs.single;
      expect(tab.remoteSpawnFallback, isNotNull);
      expect(tab.remote, isNull);
      const line =
          'Runs on this device through Office PC: that device doesn\'t '
          'have this Host in the Vault it has open';
      expect(text(tab), contains(line));
      c.attempts.single.result.completeError(StateError('unreachable'));
      await _until(() => !tab.connectProgress.isLoading);
      unawaited(c.app.retryTerminalConnect(tab.id));
      await _until(() => c.attempts.length == 2, reason: 'retried');
      expect(spawnOpens(), hasLength(1), reason: 'not asked again');
      expect(line.allMatches(text(tab)), hasLength(1));
    });

    test('A runs an older version (no spawn_session)', () async {
      await setUpDevices(features: const {RemoteFeature.egress});
      unawaited(c.app.openTerminalTab(_host()).catchError((Object _) {}));
      await _until(() => c.attempts.isNotEmpty, reason: 'C dials');
      expect(spawnOpens(), isEmpty);
      expect(
        text(c.app.terminalTabs.single),
        contains('that device can\'t open Hosts itself'),
      );
    });

    test('A refuses with UNSUPPORTED_KIND', () async {
      await setUpDevices();
      requester.open = (deviceId, open) async =>
          throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
      unawaited(c.app.openTerminalTab(_host()).catchError((Object _) {}));
      await _until(() => c.attempts.isNotEmpty, reason: 'C dials');
      expect(c.app.terminalTabs.single.remoteSpawnFallback, isNotNull);
    });

    test('a Host with port forwards keeps them on C', () async {
      await setUpDevices();
      final forwarding = _host(
        id: 'fwd',
        forwards: const [
          SshPortForwardProfile(
            id: 'f1',
            name: 'Web',
            type: SshPortForwardType.local,
            bindAddress: '127.0.0.1',
            bindPort: 18080,
            destinationAddress: '127.0.0.1',
            destinationPort: 80,
          ),
        ],
      );
      c.app.hosts.add(forwarding);
      unawaited(c.app.openTerminalTab(forwarding).catchError((Object _) {}));
      await _until(() => c.attempts.isNotEmpty, reason: 'C dials');
      expect(spawnOpens(), isEmpty);
      expect(
        text(c.app.terminalTabs.single),
        contains('its port forwards run on this device'),
      );
    });

    test(
      'a refusal that applies to egress too is shown, not bypassed',
      () async {
        await setUpDevices();
        requester.open = (deviceId, open) async =>
            throw const RemoteAccessException(RemoteErrorCode.peerDenied);
        await c.app.openTerminalTab(_host());
        final tab = c.app.terminalTabs.single;
        expect(c.attempts, isEmpty);
        expect(tab.state, 'failed');
        expect(tab.connectProgress.phase, ConnectPhase.failed);
      },
    );

    test('the Files page and MCP keep this device\'s own connection, '
        'silently', () async {
      await setUpDevices();
      unawaited(c.app.openTerminalTabForFiles(_host()).catchError((_) {}));
      await _until(() => c.attempts.isNotEmpty, reason: 'C dials');
      expect(spawnOpens(), isEmpty);
      final tab = c.app.terminalTabs.single;
      expect(tab.remoteSpawnAllowed, isFalse);
      expect(text(tab), isNot(contains('Runs on this device')));
    });
  });
}
