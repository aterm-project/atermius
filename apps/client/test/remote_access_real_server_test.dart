// Remote access end to end on the REAL server binary (design §23, slice T1).
//
// Three headless devices in one process: A and B are devices of one account
// (B enrolled through A's approval, so their key pins are seeded), X belongs
// to another account. Each has its own remote-access directory and secure
// store prefix; their prompts are answered by the test. The scenarios run in
// order and share state:
//
//   A turns on Remote Access and a PIN → wrong-PIN lockout from B → idle
//   window (no application frames, no links) → SSH from B through A to a
//   temporary sshd: A opens the Host as its own tab, B is attached to it
//   (spawn.session) and answers A's host key review; SFTP and SCP through
//   A's egress → B closes its tab and A's tab carries on → "Save and
//   connect" opens on A; an unsaved Host runs on B through A's egress →
//   "Files" for A's own SSH session →
//   Telnet (spawned on A) → VNC through the route tunnel → the RDP route
//   tunnel → console spawn → serial byte-exact → attach to A's SSH tab →
//   PIN off, allow, revoke → lock and unlock → X sees nothing →
//   Remote Access off → the server log and database hold no secret.
//
// Run:
//   cargo build --locked   (in server/)
//   ATERMIUS_TEST_SERVER_BINARY=<target>/debug/atermius-server \
//     flutter test --dart-define=CONSOLE_ACCEPTANCE=true \
//     test/remote_access_real_server_test.dart
//
// The console scenario needs --dart-define=CONSOLE_ACCEPTANCE=true (it runs
// a real shell on this machine); the serial scenario needs socat; the SSH
// scenarios need /usr/sbin/sshd and ssh-keygen. The RDP engine itself is
// only exercised when ATERMIUS_RDP_LIBRARY is set; otherwise the route
// tunnel is checked against a TCP echo server.
@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/console/local_console.dart';
import 'package:aterm_client/console/serial_console_io.dart' as serial;
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/known_host.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/attach/remote_pane_state.dart';
import 'package:aterm_client/remote_access/attach/remote_tab_binding.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_client.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/core/remote_access_api.dart';
import 'package:aterm_client/remote_access/egress/route_tunnel.dart';
import 'package:aterm_client/ssh/scp_transfer_service.dart';
import 'package:aterm_client/terminal/session_preview.dart';
import 'package:aterm_client/ui/device_host_windows.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';

import 'remote_access/attach/support/socat_pair.dart';
import 'support/cloud_real_server.dart';
import 'support/l10n_fixture.dart';
import 'support/remote_access_fixtures.dart';

const _consoleAcceptance = bool.fromEnvironment('CONSOLE_ACCEPTANCE');
const _pin = 'Pq7-SENTINEL-PIN-93a1';
const _wrongPin = 'Wrong-PIN-000001';
const _username = 'owner@example.test';
const _aDeviceName = 'E2E Office A';
const _long = Timeout(Duration(minutes: 4));
const _uuid = Uuid();

Matcher _code(Object code) =>
    isA<RemoteAccessException>().having((e) => e.code, 'code', code);

void main() {
  if (realServerBinary == null || !File(realServerBinary!).existsSync()) {
    test(
      'remote access on a real server',
      () {},
      skip: 'set ATERMIUS_TEST_SERVER_BINARY to the built atermius-server',
    );
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  late SodiumSumo sodium;
  late TestServer server;
  late Directory root;
  late File serverLog;
  late RemoteParty a, b, x;
  // B keeps the Remote devices view open for the whole run, so A's state
  // reaches it through device.changed pushes.
  RemoteDirectorySubscription? bWatch;
  TemporarySshd? sshd;
  late HostRecord sshHost;
  String? aSshTabId;
  // The tab A opened for B's SSH Host (spawn.session) and B's tab on it.
  String? aOpenedTabId;
  String? bSpawnedTabId;
  final linkIds = <String>{};
  var consoleRan = false;
  var serialRan = false;
  var rateLimitWaits = 0;

  String aId() => a.deviceId;

  RemoteAccessApi apiOf(RemoteParty party) =>
      ApiClientRemoteAccessApi(party.app.api!);

  Map<String, Object?> egress(int port, String protocol) => {
    'kind': RemoteChannelKind.egressTcp,
    'host': '127.0.0.1',
    'port': port,
    'protocol': protocol,
    'window': 1048576,
  };

  /// B answers PIN prompts with the right PIN and confirms the rest.
  void answerPin() =>
      b.onPin = (tabId, request) async =>
          request.kind == RemotePromptKind.pin ? _pin : '';

  /// Opens an egress channel from B through A. A's handshake limit (10 per
  /// requester per minute, protocol §10.1) is real and this run makes many
  /// handshakes in a short time, so a refusal waits out `retry_after` once
  /// and tries again, as a user would.
  Future<RemoteChannel> openFromB(int port, [String protocol = 'ssh']) async {
    Future<RemoteChannel> open() => b.app.remoteAccess.openChannel(
      RemoteTargetRef(aId()),
      egress(port, protocol),
    );
    try {
      return await open();
    } on RemoteAccessException catch (error) {
      if (error.code != RemoteErrorCode.handshakeRateLimited) rethrow;
      final wait = error.retryAfter ?? const Duration(seconds: 60);
      expect(wait, lessThanOrEqualTo(const Duration(seconds: 60)));
      rateLimitWaits++;
      // ignore: avoid_print
      print('A limited B\'s handshakes; waiting ${wait.inSeconds} s');
      await Future<void>.delayed(wait + const Duration(seconds: 1));
      return open();
    }
  }

  /// Remembers the id of every link A currently serves (non-secret marker
  /// for the server log scan).
  void noteLinks() {
    for (final view in a.app.remoteAccess.inboundLinks) {
      linkIds.add(view.linkId);
    }
  }

  Future<List<int>> echoThrough(RemoteChannel channel, List<int> bytes) async {
    final got = <int>[];
    final sub = channel.data.listen(got.addAll);
    try {
      await channel.send(Uint8List.fromList(bytes));
      await waitUntil('echo through A', () => got.length >= bytes.length);
      return got;
    } finally {
      await sub.cancel();
    }
  }

  String text(TerminalTabSession tab) => tab.terminal.history.join();

  void dump(String why) {
    // ignore: avoid_print
    print('--- $why');
    for (final party in [a, b]) {
      // ignore: avoid_print
      print(
        '${party.name} link sockets: ${[for (final socket in party.sockets.sockets)
          if (socket.path.endsWith(RemoteAccessProtocol.linkPath)) '${socket.openedAt.toIso8601String().substring(11, 23)}'
                '${socket.closed ? '/${socket.closeCode}' : ''}']}',
      );
    }
    for (final party in [a, b]) {
      // ignore: avoid_print
      print('${party.name} events: ${party.app.remoteAccess.events}');
      // ignore: avoid_print
      print(
        '${party.name} control frames: ${[for (final f in party.sockets.frames)
          if (f.control) '${f.outgoing ? '>' : '<'}${f.type ?? f.length}']}',
      );
    }
  }

  setUpAll(() async {
    HttpOverrides.global = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FlutterSecureStorage.setMockInitialValues({});
    RemoteTerminalPanes.instance.reset();
    sodium = await SodiumSumoInit.init();
    root = await Directory(
      Platform.environment['TMPDIR'] ?? Directory.systemTemp.path,
    ).createTemp('ra-e2e-');
    serverLog = File('${root.path}/server.log');
    server = await TestServer.start(
      extraEnv: const {
        'ATERMIUS_REMOTE_ACCESS_ENABLED': 'true',
        'RUST_LOG': 'trace',
      },
      encryptedDatabase: false,
      logPath: serverLog.path,
    );
    a = await RemoteParty.create(sodium, 'a', root);
    await a.register(
      server.baseUrl,
      username: _username,
      bootstrap: server.bootstrapToken(),
    );
    b = await RemoteParty.create(sodium, 'b', root);
    await b.enrollThrough(a, server.baseUrl, username: _username);
    x = await RemoteParty.create(sodium, 'x', root);
    await x.register(
      server.baseUrl,
      username: 'other@example.test',
      invitation: server.accountInvitation('other@example.test'),
    );
    if (TemporarySshd.available) sshd = await TemporarySshd.start(root);
  });

  tearDownAll(() async {
    serial.serialPortsIncludePtyForTesting = false;
    bWatch?.cancel();
    for (final party in [x, b, a]) {
      try {
        await party.dispose();
      } on Object {
        // Keep tearing down.
      }
    }
    await sshd?.stop();
    await server.stop();
    debugDefaultTargetPlatformOverride = null;
    RemoteTerminalPanes.instance.reset();
    if (Platform.environment['RA_E2E_KEEP'] != null) {
      // ignore: avoid_print
      print('kept ${root.path}');
      return;
    }
    try {
      await root.delete(recursive: true);
    } on Object {
      // Best effort.
    }
  });

  test(
    'A turns on Remote Access and a PIN; B sees A online with a PIN',
    () async {
      expect(
        a.app.remoteAccess.available,
        isTrue,
        reason: a.app.remoteAccess.unavailableReason,
      );
      expect(
        a.app.remoteAccess.remoteAccessEnabled,
        isFalse,
        reason: 'off on a fresh install',
      );
      await a.app.remoteAccess.setRemoteAccessEnabled(true);
      await a.app.remoteAccess.enablePin(_pin);
      await a.app.remoteAccess.setSessionSyncEnabled(true);
      await waitUntil(
        'A online',
        () =>
            a.app.remoteAccess.connectionState ==
            RemoteAccessConnectionState.online,
      );
      bWatch = b.app.remoteAccess.directory.subscribe();
      try {
        await waitUntil('B sees A available with a PIN', () {
          final view = b.app.remoteAccess.directory.device(aId());
          return view != null &&
              view.availability == RemoteDeviceAvailability.available &&
              view.pinRequired &&
              view.advertVerified &&
              view.keyConfirmed;
        });
      } catch (_) {
        dump('directory');
        rethrow;
      }
      expect(
        a.sockets.frames.where((f) => f.control && f.type == 'error'),
        isEmpty,
        reason: 'the server accepted every control frame of A',
      );
    },
  );

  /// A's name in the account's devices list (device activity), as the
  /// requester's labels and A's Allow prompts show it.
  Future<String?> activityNameOfA() async {
    for (final row in await b.app.api!.devices()) {
      if (row['device_id'] != aId()) continue;
      final activity = row['activity'];
      return activity is Map ? activity['device_name'] as String? : null;
    }
    return null;
  }

  /// [deviceId]'s name in the account's device list: its activity name,
  /// else its enrollment name (design §13).
  Future<String?> accountNameOf(String deviceId) async {
    for (final row in await a.app.api!.devices()) {
      if (row['device_id'] != deviceId) continue;
      final activity = row['activity'];
      final name = activity is Map ? activity['device_name'] : null;
      return name is String && name.isNotEmpty ? name : row['name'] as String?;
    }
    return null;
  }

  Future<void> untilActivityNameOfA(String name, Duration timeout) async {
    final watch = Stopwatch()..start();
    while (await activityNameOfA() != name) {
      if (watch.elapsed > timeout) {
        fail('A\'s activity name is ${await activityNameOfA()}, not $name');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  test('A\'s renamed device reaches device activity at once while its '
      'control socket is up', () async {
    expect(a.app.remoteAccess.controlAuthenticated, isTrue);
    expect(await activityNameOfA(), isNot(_aDeviceName));
    await a.app.remoteAccess.setDeviceName(_aDeviceName);
    // Well inside the 15 s activity report, which skips while the socket
    // is up anyway: only the rename's own report can write it.
    await untilActivityNameOfA(_aDeviceName, const Duration(seconds: 5));
    expect(a.app.remoteAccess.controlAuthenticated, isTrue);
  });

  test('wrong PINs lock A; B stops asking; then an idle window carries no '
      'application frames and no links', () async {
    final echo = await LoopbackTcpServer.echo();
    addTearDown(echo.close);
    var asked = 0;
    b.onPin = (tabId, request) async {
      if (request.kind != RemotePromptKind.pin) return '';
      asked++;
      return _wrongPin;
    };
    // One link allows three hellos, so three wrong PINs per attempt.
    await expectLater(
      b.app.remoteAccess.openChannel(
        RemoteTargetRef(aId()),
        egress(echo.port, 'ssh'),
      ),
      throwsA(_code(RemoteErrorCode.pinInvalid)),
    );
    expect(asked, 3);
    final second = b.app.remoteAccess.openChannel(
      RemoteTargetRef(aId()),
      egress(echo.port, 'ssh'),
    );
    await expectLater(
      second,
      throwsA(
        _code(anyOf(RemoteErrorCode.pinLocked, RemoteErrorCode.pinInvalid)),
      ),
    );
    expect(asked, 5);
    await waitUntil(
      'A locked after five wrong PINs',
      () => a.app.remoteAccess.pinStatus.state == RemotePinState.locked,
    );
    // B has spent its five attempts for this target (15 min window).
    await expectLater(
      b.app.remoteAccess.openChannel(
        RemoteTargetRef(aId()),
        egress(echo.port, 'ssh'),
      ),
      throwsA(
        _code(
          anyOf(
            RemoteErrorCode.pinAttemptsExhausted,
            RemoteErrorCode.pinLocked,
          ),
        ),
      ),
    );
    expect(asked, 5, reason: 'no PIN prompt while locked or exhausted');
    expect(echo.accepted, 0, reason: 'nothing was dialled without the PIN');

    // Restart B's remote access (an app restart): its attempt counter is
    // in memory only. A stays locked for 30 s. When the lock ends A
    // advertises pin_locked:false once (and B's directory gets that change),
    // so the idle window starts only after that.
    await b.app.remoteAccess.stop();
    await b.app.remoteAccess.start();
    await waitUntil(
      'B subscribed again',
      () => b.app.remoteAccess.controlAuthenticated,
    );
    await waitUntil(
      'no link left',
      () => a.app.remoteAccess.inboundLinks.isEmpty,
    );
    await waitUntil('A\'s PIN lock over', () {
      final until = a.app.remoteAccess.pinStatus.lockedUntil;
      return until == null || DateTime.now().isAfter(until);
    }, timeout: const Duration(seconds: 40));
    await waitUntil(
      'B sees A unlocked',
      () => b.app.remoteAccess.directory.devices.any(
        (d) => d.deviceId == aId() && !d.pinLocked,
      ),
      timeout: const Duration(seconds: 10),
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    final start = DateTime.now();
    await Future<void>.delayed(const Duration(seconds: 30));
    final frames = [...a.sockets.since(start), ...b.sockets.since(start)];
    expect(
      [for (final f in frames) '${f.path} ${f.outgoing ? '>' : '<'} ${f.type}'],
      isEmpty,
      reason: 'idle: no application frame on any remote-access socket',
    );
    expect(a.sockets.openSockets(RemoteAccessProtocol.controlPath), 1);
    expect(b.sockets.openSockets(RemoteAccessProtocol.controlPath), 1);
    expect(a.sockets.openSockets(RemoteAccessProtocol.linkPath), 0);
    expect(b.sockets.openSockets(RemoteAccessProtocol.linkPath), 0);
    expect(await apiOf(a).listLinks(), isEmpty);
    expect(await apiOf(b).listLinks(), isEmpty);
    await waitUntil('A\'s PIN lock over', () {
      final until = a.app.remoteAccess.pinStatus.lockedUntil;
      return until == null || DateTime.now().isAfter(until);
    }, timeout: const Duration(seconds: 40));
  }, timeout: _long);

  test('SSH from B through A (source device:A): A opens the Host as its '
      'own tab, not selected; B is attached and answers A\'s host key '
      'review; SFTP and SCP through A\'s egress', () async {
    if (sshd == null) {
      markTestSkipped('sshd is not available');
      return;
    }
    final server = sshd!;
    answerPin();
    final base = HostRecord(
      id: _uuid.v4(),
      name: 'ra-sshd',
      address: '127.0.0.1',
      port: server.port,
      username: server.user,
      authKind: AuthKind.privateKey,
      login: HostLogin(
        kind: AuthKind.privateKey,
        privateKey: server.userPrivateKey,
      ),
    );
    await a.app.saveHost(base);
    await waitUntil(
      'B receiving the Host',
      () => b.app.hosts.any((h) => h.id == base.id),
      timeout: const Duration(seconds: 20),
    );
    // B's editor sets the source to A.
    await b.app.setHostConnectionSource(
      b.app.hosts.firstWhere((h) => h.id == base.id),
      HostConnectionSource.device(aId()),
    );
    sshHost = b.app.hosts.firstWhere((h) => h.id == base.id);
    expect(HostConnectionSource.ofHost(sshHost)?.deviceId, aId());
    await waitUntil(
      'A receiving the source',
      () => a.app.hosts.any(
        (h) =>
            h.id == sshHost.id &&
            HostConnectionSource.ofHost(h)?.deviceId == aId(),
      ),
      timeout: const Duration(seconds: 20),
    );
    // A's user is somewhere else; the review of the new host key is asked
    // in the tab A opens, so B can answer it.
    a.app.showWorkspacePage(WorkspacePage.hosts);
    final activeBefore = a.app.activeTerminalTabId;
    final pageBefore = a.app.page;
    final aTabsBefore = {for (final t in a.app.terminalTabs) t.id};
    final notices = <(String, String, String)>[];
    a.app.onRemoteHostOpened = (tabId, device, host) =>
        notices.add((tabId, device, host));
    final askBefore = a.app.askTrustHostApproval;
    a.app.askTrustHostApproval = null;
    addTearDown(() => a.app.askTrustHostApproval = askBefore);
    b.pinRequests.clear();
    String? tabId;
    unawaited(b.app.openTerminalTab(sshHost, onTabOpened: (id) => tabId = id));
    await waitUntil(
      'A\'s host key review reaches B',
      () =>
          b.app.terminalTabFor(tabId)?.connectProgress.question?.request
              is KnownHostApprovalRequest,
      timeout: const Duration(seconds: 60),
    );
    final tab = b.app.terminalTabFor(tabId)!;
    final question = tab.connectProgress.question!;
    final review = question.request as KnownHostApprovalRequest;
    expect(review.host, '127.0.0.1');
    expect(review.port, server.port);
    expect(review.tabId, tab.id, reason: 'asked in B\'s pane');
    final aTab = a.app.terminalTabs
        .where((t) => !aTabsBefore.contains(t.id))
        .single;
    expect(aTab.connectProgress.question, isNotNull, reason: 'and on A');
    tab.connectProgress.answer(question, true);
    await waitUntil('B\'s SSH tab connected', () {
      return tab.state == 'connected' || tab.state == 'failed';
    }, timeout: const Duration(seconds: 60));
    expect(tab.state, 'connected', reason: tab.errorMessage);
    expect(aTab.connectProgress.question, isNull);
    expect(aTab.state, 'connected');
    // A's tab is an ordinary SSH tab of A's, opened in the background.
    expect(aTab.host?.id, sshHost.id);
    expect(aTab.host?.name, 'ra-sshd');
    expect(aTab.connection, isNotNull, reason: 'A holds the SSH connection');
    expect(aTab.remoteOpenedFor, b.deviceId);
    expect(a.app.remoteOpenedForAttached(aTab.id), b.deviceId);
    expect(a.app.remoteSpawnedBy(aTab.id), isNull);
    expect(a.app.activeTerminalTabId, activeBefore, reason: 'I17');
    expect(a.app.page, pageBefore, reason: 'I17');
    expect(notices, hasLength(1));
    expect(notices.single.$1, aTab.id);
    // B has Remote Access off, so it never advertised: A still names it
    // (from the account's device list, learnt in the handshake), not by an
    // ID prefix.
    expect(b.app.remoteAccess.remoteAccessEnabled, isFalse);
    expect(notices.single.$2, isNot(b.deviceId.substring(0, 8)));
    expect(notices.single.$2, await accountNameOf(b.deviceId));
    expect(a.app.remoteDeviceDisplayName(b.deviceId), notices.single.$2);
    expect(notices.single.$3, 'ra-sshd');
    // B is attached to it, in control, and dials nothing itself.
    expect(tab.remoteSpawnedHost, isTrue);
    expect(tab.remoteDeviceId, aId());
    expect(tab.connection, isNull);
    expect(tab.remote?.sessionId, aTab.id);
    expect(tab.remote?.mode, RemoteTabMode.control);
    expect(tab.remote?.spawned, isFalse);
    expect(
      b.pinRequests
          .where((r) => r.$2.kind == RemotePromptKind.pin)
          .map((r) => r.$1),
      [tabId],
      reason: 'one PIN prompt, in the connecting tab',
    );
    expect(
      a.app.remoteAccess.pinStatus.consecutiveFailures,
      0,
      reason: 'a correct PIN resets the counter',
    );
    noteLinks();
    expect(linkIds, isNotEmpty);
    b.app.sendTerminalInputFor(tab.id, 'echo SSH-THROUGH-A-\$((6*7))\r');
    await waitUntil(
      'shell output on B',
      () => text(tab).contains('SSH-THROUGH-A-42'),
    );
    expect(text(aTab), contains('SSH-THROUGH-A-42'), reason: 'and on A');
    // A's keyboard is never blocked, also while B holds control (I16).
    final remote = tab.console! as RemoteAttachedConsole;
    await waitUntil('B holding the lease', () => remote.control.value.holding);
    a.app.sendTerminalInputFor(aTab.id, 'echo TYPED-ON-A-\$((8*8))\r');
    await waitUntil(
      'A\'s typing runs and shows on B',
      () => text(tab).contains('TYPED-ON-A-64'),
    );
    aOpenedTabId = aTab.id;
    bSpawnedTabId = tab.id;

    // SFTP and SCP need an SSH connection of B's own: "Files" goes through
    // A's egress (I33). B pulls the approval A stored for the new key once
    // the session is connected, so Files finds it trusted.
    await waitUntil(
      'B receiving A\'s host key approval',
      () => b.app.knownHosts.any(
        (record) =>
            record.endpoint ==
                endpointKey(host: '127.0.0.1', port: server.port) &&
            record.state == KnownHostState.trusted,
      ),
      timeout: const Duration(seconds: 20),
    );
    final before = {for (final t in b.app.terminalTabs) t.id};
    await b.app.openTerminalTabForFiles(sshHost);
    final files = b.app.terminalTabs.firstWhere((t) => !before.contains(t.id));
    await waitUntil(
      'B\'s Files connection through A',
      () => files.state == 'connected' || files.state == 'failed',
      timeout: const Duration(seconds: 60),
    );
    expect(files.state, 'connected', reason: files.errorMessage);
    expect(files.remoteDeviceId, aId());
    expect(files.remoteSpawnedHost, isFalse);
    final connection = files.connection!;
    final target = Directory('${root.path}/scp-target')..createSync();
    final payload = Uint8List.fromList(
      List<int>.generate(70000, (i) => (i * 31) & 0xff),
    );
    await SshFileTransferService(connection.client).upload(
      protocol: SshTransferProtocol.scp,
      remotePath: '${target.path}/upload.bin',
      source: Stream.value(payload),
      size: payload.length,
      cancellation: SshTransferCancellation(),
    );
    expect(File('${target.path}/upload.bin').readAsBytesSync(), payload);
    final sftp = await connection.client.sftp();
    final names = [
      for (final entry in await sftp.listdir(target.path)) entry.filename,
    ];
    sftp.close();
    expect(names, contains('upload.bin'));
    await b.app.closeTerminalTab(files.id);
  }, timeout: _long);

  test('B disconnects and reconnects to the same tab on A; B closes its tab: '
      'A\'s tab stays connected and A\'s user types into it', () async {
    answerPin();
    if (aOpenedTabId == null || bSpawnedTabId == null) {
      markTestSkipped('no spawned SSH session (sshd unavailable)');
      return;
    }
    final aTab = a.app.terminalTabFor(aOpenedTabId)!;
    final tab = b.app.terminalTabFor(bSpawnedTabId)!;
    final aTabCount = a.app.terminalTabs.length;
    await b.app.disconnectTerminalTab(tab.id);
    expect(tab.state, 'disconnected');
    await waitUntil(
      'B detached on A',
      () => a.app.remoteTerminalAttachments.viewerCount(aTab.id) == 0,
    );
    expect(aTab.state, 'connected', reason: 'a detach never ends it');
    await b.app.reconnectTerminalTab(tab.id);
    await waitUntil('B attached again', () => tab.state == 'connected');
    expect(tab.remote?.sessionId, aTab.id, reason: 'the same tab on A');
    expect(a.app.terminalTabs, hasLength(aTabCount), reason: 'none opened');
    b.app.sendTerminalInputFor(tab.id, 'echo REATTACHED-\$((3*3))\r');
    await waitUntil(
      'B\'s typing runs after the reattach',
      () => text(aTab).contains('REATTACHED-9'),
    );

    await b.app.closeTerminalTab(tab.id);
    await waitUntil(
      'B gone from A\'s tab',
      () => a.app.remoteTerminalAttachments.viewerCount(aTab.id) == 0,
    );
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(a.app.terminalTabFor(aTab.id), same(aTab));
    expect(aTab.state, 'connected', reason: 'B closing only detaches');
    expect(a.app.remoteOpenedForAttached(aTab.id), isNull);
    a.app.sendTerminalInputFor(aTab.id, 'echo STILL-ON-A-\$((4*5))\r');
    await waitUntil(
      'A\'s user types and it runs',
      () => text(aTab).contains('STILL-ON-A-20'),
    );
    // A's user closes it as any tab.
    await a.app.closeTerminalTab(aTab.id);
    bSpawnedTabId = null;
  }, timeout: _long);

  test('"Save and connect" on B: A pulls the new Host and opens it; a Host '
      'that is not saved runs on B through A\'s egress and says so', () async {
    answerPin();
    if (sshd == null) {
      markTestSkipped('sshd is not available');
      return;
    }
    final server = sshd!;
    // Quick connect saves the Host and connects at once: A has not synced
    // it yet when the OPEN arrives, so A pulls before it answers.
    final saved = HostConnectionSource.write(
      HostRecord(
        id: _uuid.v4(),
        name: 'ra-saved-now',
        address: '127.0.0.1',
        port: server.port,
        username: server.user,
        authKind: AuthKind.privateKey,
        login: HostLogin(
          kind: AuthKind.privateKey,
          privateKey: server.userPrivateKey,
        ),
      ),
      HostConnectionSource.device(aId()),
    );
    await b.app.saveHost(saved);
    final aTabsBefore = {for (final t in a.app.terminalTabs) t.id};
    String? savedTabId;
    await b.app.openTerminalTab(
      b.app.hosts.firstWhere((h) => h.id == saved.id),
      onTabOpened: (id) => savedTabId = id,
    );
    final savedTab = b.app.terminalTabFor(savedTabId)!;
    await waitUntil(
      'the new Host connected on A',
      () => savedTab.state == 'connected' || savedTab.state == 'failed',
      timeout: const Duration(seconds: 60),
    );
    expect(savedTab.state, 'connected', reason: savedTab.errorMessage);
    expect(savedTab.remoteSpawnedHost, isTrue, reason: text(savedTab));
    expect(text(savedTab), isNot(contains('Runs on this device')));
    final aSaved = a.app.terminalTabs
        .where((t) => !aTabsBefore.contains(t.id))
        .single;
    expect(aSaved.host?.id, saved.id);
    await b.app.closeTerminalTab(savedTab.id);
    await a.app.closeTerminalTab(aSaved.id);

    // Not saved in the Vault (its key is a saved credential): A cannot
    // open it, so B runs it through A's egress.
    final credential = CredentialRecord(
      id: _uuid.v4(),
      name: 'ra-key',
      username: server.user,
      kind: AuthKind.privateKey,
      privateKey: server.userPrivateKey,
    );
    await b.app.saveCredential(credential);
    final quick = HostConnectionSource.write(
      HostRecord(
        id: _uuid.v4(),
        name: 'ra-quick',
        address: '127.0.0.1',
        port: server.port,
        username: server.user,
        authKind: AuthKind.privateKey,
        credentialId: credential.id,
      ),
      HostConnectionSource.device(aId()),
    );
    final aTabsBeforeQuick = {for (final t in a.app.terminalTabs) t.id};
    String? tabId;
    await b.app.openTerminalTab(quick, onTabOpened: (id) => tabId = id);
    final tab = b.app.terminalTabFor(tabId)!;
    await waitUntil(
      'the unsaved Host connected',
      () => tab.state == 'connected' || tab.state == 'failed',
      timeout: const Duration(seconds: 60),
    );
    expect(tab.state, 'connected', reason: tab.errorMessage);
    expect(tab.remoteDeviceId, aId(), reason: 'the source stays A');
    expect(tab.remoteSpawnedHost, isFalse);
    expect(tab.connection, isNotNull, reason: 'B\'s own SSH connection');
    expect(
      text(tab),
      contains(
        'Runs on this device through $_aDeviceName: '
        'this Host isn\'t saved in the Vault',
      ),
    );
    expect(
      {for (final t in a.app.terminalTabs) t.id},
      aTabsBeforeQuick,
      reason: 'nothing opened on A',
    );
    b.app.sendTerminalInputFor(tab.id, 'echo QUICK-\$((2*21))\r');
    await waitUntil('quick output', () => text(tab).contains('QUICK-42'));
    await b.app.closeTerminalTab(tab.id);
  }, timeout: _long);

  test('"Files" for A\'s own SSH session opens that Host through A', () async {
    answerPin();
    if (sshd == null) {
      markTestSkipped('sshd is not available');
      return;
    }
    // A's copy names A itself as the source: it connects locally (I28).
    await waitUntil(
      'A receiving the source',
      () => a.app.hosts.any(
        (h) =>
            h.id == sshHost.id &&
            HostConnectionSource.ofHost(h)?.deviceId == aId(),
      ),
      timeout: const Duration(seconds: 20),
    );
    final onA = a.app.hosts.firstWhere((h) => h.id == sshHost.id);
    await a.app.openTerminalTab(onA, onTabOpened: (id) => aSshTabId = id);
    await waitUntil('A\'s local SSH tab connected', () {
      final tab = a.app.terminalTabFor(aSshTabId);
      return tab != null && (tab.state == 'connected' || tab.state == 'failed');
    }, timeout: const Duration(seconds: 60));
    final aTab = a.app.terminalTabFor(aSshTabId)!;
    expect(aTab.state, 'connected', reason: aTab.errorMessage);
    expect(aTab.remoteDeviceId, isNull, reason: 'device:<self> is Local');
    await waitUntil('B sees A\'s SSH session', () {
      final view = b.app.remoteAccess.directory.device(aId());
      return view != null &&
          view.sessions.any(
            (s) => s.sessionId == aSshTabId && s.hostId == sshHost.id,
          );
    }, timeout: const Duration(seconds: 20));
    final before = {for (final t in b.app.terminalTabs) t.id};
    await b.app.openTerminalTabForFiles(
      sshHost,
      sourceOverride: HostConnectionSource.device(aId()),
    );
    final files = b.app.terminalTabs.firstWhere((t) => !before.contains(t.id));
    await waitUntil(
      'B\'s Files connection through A',
      () => files.state == 'connected' || files.state == 'failed',
      timeout: const Duration(seconds: 60),
    );
    expect(files.state, 'connected', reason: files.errorMessage);
    expect(files.remoteDeviceId, aId());
    final sftp = await files.connection!.client.sftp();
    final names = [
      for (final entry in await sftp.listdir('${root.path}/scp-target'))
        entry.filename,
    ];
    sftp.close();
    expect(names, contains('upload.bin'));
    await b.app.closeTerminalTab(files.id);
  }, timeout: _long);

  test('Telnet from B through A to an in-process Telnet server: A opens it '
      'as its own tab, B is attached', () async {
    answerPin();
    final received = StringBuffer();
    final telnet = await LoopbackTcpServer.telnet(
      banner: 'ra-telnet ready',
      received: received,
    );
    addTearDown(telnet.close);
    final host = HostConnectionSource.write(
      HostRecord(
        id: _uuid.v4(),
        name: 'ra-telnet',
        address: '127.0.0.1',
        port: telnet.port,
        protocol: HostProtocol.telnet,
      ),
      HostConnectionSource.device(aId()),
    );
    await b.app.saveHost(host);
    await waitUntil(
      'A receiving the Host',
      () => a.app.hosts.any((h) => h.id == host.id),
      timeout: const Duration(seconds: 20),
    );
    final aTabsBefore = {for (final t in a.app.terminalTabs) t.id};
    String? tabId;
    await b.app.openTerminalTab(host, onTabOpened: (id) => tabId = id);
    await waitUntil(
      'Telnet output through A',
      () => text(b.app.terminalTabFor(tabId)!).contains('login:'),
      timeout: const Duration(seconds: 30),
    );
    final tab = b.app.terminalTabFor(tabId)!;
    expect(tab.remoteDeviceId, aId());
    expect(tab.remoteSpawnedHost, isTrue);
    expect(telnet.accepted, 1);
    final aTab = a.app.terminalTabs
        .where((t) => !aTabsBefore.contains(t.id))
        .single;
    expect(aTab.host?.protocol, HostProtocol.telnet);
    expect(aTab.remoteOpenedFor, b.deviceId);
    expect(text(aTab), contains('login:'));
    b.app.sendTerminalInputFor(tab.id, 'operator\r');
    await waitUntil(
      'Telnet input reaches the server',
      () => received.toString().contains('operator'),
    );
    await waitUntil(
      'the answer comes back',
      () => text(tab).contains('got: operator'),
    );
    await b.app.closeTerminalTab(tab.id);
    await waitUntil(
      'B gone from A\'s Telnet tab',
      () => a.app.remoteTerminalAttachments.viewerCount(aTab.id) == 0,
    );
    expect(a.app.terminalTabFor(aTab.id), same(aTab));
    await a.app.closeTerminalTab(aTab.id);
  }, timeout: _long);

  test(
    'VNC from B through A: the route tunnel reaches a fake RFB server',
    () async {
      answerPin();
      final rfb = await FakeRfbServer.start();
      addTearDown(rfb.close);
      final host = HostConnectionSource.write(
        HostRecord(
          id: _uuid.v4(),
          name: 'ra-vnc',
          address: '127.0.0.1',
          port: rfb.port,
          protocol: HostProtocol.vnc,
        ),
        HostConnectionSource.device(aId()),
      );
      await b.app.saveHost(host);
      String? tabId;
      unawaited(b.app.openTerminalTab(host, onTabOpened: (id) => tabId = id));
      expect(
        await rfb.clientVersion.future.timeout(const Duration(seconds: 30)),
        ascii.encode('RFB 003.008\n'),
      );
      await waitUntil(
        'a framebuffer update reaches B',
        () => rfb.updatesSent > 0,
        timeout: const Duration(seconds: 30),
      );
      final tab = b.app.terminalTabFor(tabId)!;
      expect(tab.desktop, isNotNull);
      expect(tab.remoteDeviceId, aId());
      expect(tab.sourceRoute, isNotNull);
      await b.app.closeTerminalTab(tab.id);
    },
    timeout: _long,
  );

  test('RDP route tunnel from B through A to a TCP echo server', () async {
    answerPin();
    final echo = await LoopbackTcpServer.echo();
    addTearDown(echo.close);
    final tunnel = await openRemoteRouteTunnel(
      openChannel: (cancel) => b.app.remoteAccess.openChannel(
        RemoteTargetRef(aId()),
        egress(echo.port, 'rdp'),
        cancel: cancel,
      ),
      describeError: (error) => '$error',
    );
    addTearDown(tunnel.close);
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      tunnel.port,
    );
    addTearDown(socket.destroy);
    final got = <int>[];
    socket.listen(got.addAll, onError: (Object _) {});
    final bytes = List<int>.generate(4096, (i) => (i * 7) & 0xff);
    socket.add(bytes);
    await socket.flush();
    await waitUntil(
      'RDP bytes echoed through A',
      () => got.length >= bytes.length,
    );
    expect(got, bytes);
    expect(echo.accepted, 1);
    expect(tunnel.accepted, 1);
    if (Platform.environment['ATERMIUS_RDP_LIBRARY'] == null) {
      // ignore: avoid_print
      print('RDP engine not checked: ATERMIUS_RDP_LIBRARY is not set');
      return;
    }
    // The bundled engine on an RDP Host whose source is A dials the route
    // tunnel; A's egress reaches this listener, which sees the engine's
    // X.224 Connection Request (TPKT version 3).
    final first = Completer<List<int>>();
    final rdp = await LoopbackTcpServer.start((client) {
      client.listen((bytes) {
        if (!first.isCompleted) first.complete(bytes);
      }, onError: (Object _) {});
    });
    addTearDown(rdp.close);
    final host = HostConnectionSource.write(
      HostRecord(
        id: _uuid.v4(),
        name: 'ra-rdp',
        address: '127.0.0.1',
        port: rdp.port,
        protocol: HostProtocol.rdp,
        username: 'operator',
        login: const HostLogin(kind: AuthKind.password, password: 'unused'),
      ),
      HostConnectionSource.device(aId()),
    );
    await b.app.saveHost(host);
    String? tabId;
    unawaited(b.app.openTerminalTab(host, onTabOpened: (id) => tabId = id));
    final request = await first.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        final tab = b.app.terminalTabFor(tabId);
        fail(
          'the engine sent nothing through the tunnel: tab '
          '${tab?.state} ${tab?.errorMessage} accepted=${rdp.accepted}',
        );
      },
    );
    expect(request.take(2), [3, 0], reason: 'TPKT header from the engine');
    expect(b.app.terminalTabFor(tabId)?.remoteDeviceId, aId());
    if (tabId != null) await b.app.closeTerminalTab(tabId!);
  }, timeout: _long);

  test('A\'s egress floor refuses cloud metadata, multicast, 0.0.0.0 and '
      'port 0 (G10)', () async {
    answerPin();
    for (final (host, port) in [
      ('169.254.169.254', 80),
      ('224.0.0.1', 80),
      ('0.0.0.0', 22),
      ('::ffff:169.254.169.254', 80),
      ('127.0.0.1', 0),
    ]) {
      await expectLater(
        b.app.remoteAccess.openChannel(RemoteTargetRef(aId()), {
          ...egress(port, 'ssh'),
          'host': host,
        }),
        throwsA(
          _code(
            anyOf(
              RemoteErrorCode.targetForbidden,
              RemoteErrorCode.protocolError,
            ),
          ),
        ),
        reason: '$host:$port',
      );
    }
  }, timeout: _long);

  test('console spawn on A: A\'s active tab and page do not change', () async {
    answerPin();
    if (!_consoleAcceptance) {
      markTestSkipped('needs --dart-define=CONSOLE_ACCEPTANCE=true');
      return;
    }
    final pty = await ensureFlutterPtyLoadable(root);
    if (pty != null) fail('CONSOLE_ACCEPTANCE: no local PTY library: $pty');
    a.app.showWorkspacePage(WorkspacePage.terminal);
    final activeBefore = a.app.activeTerminalTabId;
    final pageBefore = a.app.page;
    expect(activeBefore, isNotNull);
    final aTabsBefore = {for (final t in a.app.terminalTabs) t.id};
    final tabId = await b.app.openRemoteConsole(aId());
    expect(tabId, isNotNull);
    final tab = b.app.terminalTabFor(tabId)!;
    expect(tab.remote?.spawned, isTrue);
    await waitUntil(
      'B\'s console tab connected',
      () => tab.state == 'connected',
    );
    final spawned = a.app.terminalTabs
        .where((t) => !aTabsBefore.contains(t.id))
        .single;
    expect(a.app.remoteSpawnedBy(spawned.id), b.deviceId);
    expect(a.app.activeTerminalTabId, activeBefore);
    expect(a.app.page, pageBefore);
    b.app.sendTerminalInputFor(tab.id, 'echo SPAWNED-ON-A-\$((5*9))\r');
    await waitUntil(
      'spawned shell output on B',
      () => text(tab).contains('SPAWNED-ON-A-45'),
      timeout: const Duration(seconds: 20),
    );
    expect(text(spawned), contains('SPAWNED-ON-A-45'));
    await b.app.endRemoteSpawned(tab.id);
    await waitUntil(
      'the spawned tab ends on A',
      () => a.app.terminalTabFor(spawned.id) == null,
    );
    expect(a.app.activeTerminalTabId, activeBefore);
    consoleRan = true;
  }, timeout: _long);

  test('serial: B opens a socat pty on A and every byte value passes both '
      'ways unchanged', () async {
    answerPin();
    if (!SocatPtyPair.available) {
      markTestSkipped('socat is not installed');
      return;
    }
    serial.serialPortsIncludePtyForTesting = true;
    final pair = await SocatPtyPair.start();
    addTearDown(pair.close);
    final cable = serial.openSerialConsole(pair.second, baudRate: 115200);
    addTearDown(cable.close);
    final cableText = StringBuffer();
    unawaited(cable.output.forEach(cableText.write));
    final ports = await b.app.listRemoteSerialPorts(aId());
    expect(ports.map((p) => p.path), contains(pair.first));
    final tabId = (await b.app.openRemoteConsole(
      aId(),
      serialPort: pair.first,
      baudRate: 115200,
    ))!;
    final tab = b.app.terminalTabFor(tabId)!;
    await waitUntil(
      'B\'s serial tab connected',
      () => tab.state == 'connected',
    );
    final remote = tab.console! as RemoteAttachedConsole;
    expect(remote.raw, isTrue);
    final spawnedId = tab.remote!.sessionId;
    final spawned = a.app.terminalTabFor(spawnedId)!;
    expect(spawned.consoleSerialPort, pair.first);
    await waitUntil(
      'both ends open and raw',
      () =>
          cableText.toString().contains('8N1') && text(spawned).contains('8N1'),
    );
    final all = Uint8List.fromList(List<int>.generate(256, (i) => i));
    Future<List<int>> collect(Stream<Uint8List> stream) async {
      final out = <int>[];
      final sub = stream.listen(out.addAll);
      try {
        await waitUntil('256 bytes', () => out.length >= 256);
      } finally {
        await sub.cancel();
      }
      return out;
    }

    final toB = collect(remote.rawOutput);
    (cable as LocalConsoleRawBytes).inputBytes(all);
    expect(await toB, all);
    final toCable = collect((cable as LocalConsoleRawBytes).rawOutput);
    remote.inputBytes(all);
    expect(await toCable, all);
    await b.app.endRemoteSpawned(tab.id);
    serial.serialPortsIncludePtyForTesting = false;
    serialRan = true;
  }, timeout: _long);

  test('B attaches to A\'s SSH tab, types under the lease, detaches; A\'s tab '
      'is still connected', () async {
    answerPin();
    if (aSshTabId == null) {
      markTestSkipped('A has no SSH tab (sshd unavailable)');
      return;
    }
    await b.app.remoteAccess.directory.refresh();
    final view = b.app.remoteAccess.directory.device(aId())!;
    final session = view.sessions.firstWhere((s) => s.sessionId == aSshTabId);
    expect(session.attachable, isTrue);
    expect(session.protocol, RemoteSessionProtocol.ssh);
    expect(session.label, isNotNull, reason: 'label_ct opens on B');
    final tabId = (await b.app.openRemoteSession(
      RemoteTargetRef(aId()),
      session,
      control: true,
    ))!;
    final tab = b.app.terminalTabFor(tabId)!;
    await waitUntil('attached', () => tab.state == 'connected');
    final remote = tab.console! as RemoteAttachedConsole;
    await waitUntil('holding the lease', () => remote.control.value.holding);
    final aTab = a.app.terminalTabFor(aSshTabId)!;
    // History arrives first (A typed nothing yet, but the prompt is there).
    b.app.sendTerminalInputFor(tab.id, 'echo ATTACHED-FROM-B-\$((7*6))\r');
    await waitUntil(
      'B\'s typing reaches A\'s session',
      () => text(aTab).contains('ATTACHED-FROM-B-42'),
    );
    await waitUntil(
      'and its output comes back to B',
      () => text(tab).contains('ATTACHED-FROM-B-42'),
    );
    noteLinks();
    await b.app.detachRemote(tab.id);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(aTab.state, 'connected', reason: 'detach never ends A\'s session');
    expect(a.app.terminalTabFor(aSshTabId), isNotNull);
  }, timeout: _long);

  test('Home on B lists the Host of A\'s SSH tab and opens that tab; '
      'opening it again selects it', () async {
    answerPin();
    if (aSshTabId == null) {
      markTestSkipped('A has no SSH tab (sshd unavailable)');
      return;
    }
    await b.app.remoteAccess.directory.refresh();
    final aTab = a.app.terminalTabFor(aSshTabId)!;
    final windows = deviceHostWindows(
      b.app.remoteDirectory.devices,
      vaultId: b.app.currentVaultId,
      selfDeviceId: b.app.session?.deviceId,
      desktopAttach: b.app.remoteDesktopAttachOpener != null,
    );
    final found = windows[aTab.host!.id];
    final diag = [
      'vault=${b.app.currentVaultId} host=${aTab.host!.id} self=${b.app.session?.deviceId}',
      for (final d in b.app.remoteDirectory.devices)
        '${d.deviceId} self=${d.isSelf} avail=${d.availability} sync=${d.sessionSync} '
            'features=${d.features} sessions=${[for (final s in d.sessions) '${s.sessionId}/${s.kind}/${s.state}/${s.attachable}/${s.via}/${s.hostId}/${s.vaultId}']}',
    ].join('\n');
    expect(found, isNotNull, reason: 'A\'s Host is listed as open on A\n$diag');
    expect(found!.single.device.deviceId, aId());
    expect(found.single.session.sessionId, aSshTabId);
    final host = b.app.hosts.firstWhere((h) => h.id == aTab.host!.id);
    final tabId = (await b.app.openDeviceHostWindow(
      aId(),
      found.single.session,
      host: host,
      control: true,
    ))!;
    final tab = b.app.terminalTabFor(tabId)!;
    expect(tab.host?.name, contains(host.name));
    await waitUntil('attached', () => tab.state == 'connected');
    final remote = tab.console! as RemoteAttachedConsole;
    await waitUntil('holding the lease', () => remote.control.value.holding);
    b.app.sendTerminalInputFor(tab.id, 'echo FROM-HOME-\$((6*7))\r');
    await waitUntil(
      'B\'s typing reaches A\'s session',
      () => text(aTab).contains('FROM-HOME-42'),
    );
    final again = await b.app.openDeviceHostWindow(
      aId(),
      found.single.session,
      host: host,
      control: true,
    );
    expect(again, tabId, reason: 'the attached tab is selected, not doubled');
    noteLinks();
    await b.app.detachRemote(tab.id);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(aTab.state, 'connected');
  }, timeout: _long);

  test('B previews A\'s SSH tab with no PIN prompt after the earlier PIN '
      'handshakes; the preview is view-only and leaves A\'s tab alone', () async {
    if (aSshTabId == null) {
      markTestSkipped('A has no SSH tab (sshd unavailable)');
      return;
    }
    final prompts = <RemotePromptKind>[];
    b.onPin = (tabId, request) async {
      prompts.add(request.kind);
      return null;
    };
    await b.app.remoteAccess.directory.refresh();
    final view = b.app.remoteAccess.directory.device(aId())!;
    expect(view.features, contains(RemoteFeature.sessionPreview));
    final session = view.sessions.firstWhere((s) => s.sessionId == aSshTabId);
    final aTab = a.app.terminalTabFor(aSshTabId)!;
    a.app.sendTerminalInputFor(aTab.id, 'echo PREVIEW-MARK-\$((5*5))\r');
    await waitUntil(
      'A prints the mark',
      () => text(aTab).contains('PREVIEW-MARK-25'),
    );
    final preview = b.app.previewDeviceSession(aId(), session);
    try {
      await waitUntil(
        'the preview shows A\'s screen',
        () =>
            preview.status == SessionPreviewStatus.live &&
            preview.terminal!.buffer.lines
                .toList()
                .any((line) => line.toString().contains('PREVIEW-MARK-25')),
      );
      expect(prompts, isEmpty, reason: 'a preview never asks for the PIN');
      expect(
        (preview.terminal!.viewWidth, preview.terminal!.viewHeight),
        (aTab.terminal.viewWidth, aTab.terminal.viewHeight),
        reason: 'the thumbnail keeps the session\'s own grid',
      );
      // On A the preview is not a viewer and the link is tagged preview.
      await waitUntil(
        'A lists the preview link',
        () => a.app.remoteAccess.inboundLinks.any(
          (link) =>
              link.requesterDeviceId == b.app.session?.deviceId &&
              link.tier == RemoteRequesterTier.preview,
        ),
      );
      expect(a.app.remoteTerminalAttachments.viewerCount(aSshTabId!), 0);
      // A preview link cannot open anything else.
      await expectLater(
        b.app.remoteAccess.openPreviewChannel(RemoteTargetRef(aId()), {
          'kind': RemoteChannelKind.spawnConsole,
          'shell': true,
          'window': 65536,
        }),
        throwsA(_code(RemoteErrorCode.featureOff)),
      );
    } finally {
      await preview.close();
      preview.dispose();
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(aTab.state, 'connected');
  }, timeout: _long);

  test('PIN off: B is allowed on A, connects with no PIN, is revoked and '
      'then refused with PEER_DENIED', () async {
    final echo = await LoopbackTcpServer.echo();
    addTearDown(echo.close);
    await a.app.remoteAccess.disablePin(currentPin: _pin);
    expect(a.app.remoteAccess.pinStatus.state, RemotePinState.off);
    await waitUntil('B sees A without a PIN', () {
      final view = b.app.remoteAccess.directory.device(aId());
      return view != null && !view.pinRequired;
    });
    b.pinRequests.clear();
    a.allowRequests.clear();
    b.onPin = (tabId, request) async => switch (request.kind) {
      RemotePromptKind.pin => null, // never asked
      _ => '',
    };
    a.onAllow = (request) async => request.deviceId == b.deviceId;
    var channel = await openFromB(echo.port);
    expect(await echoThrough(channel, [9, 8, 7]), [9, 8, 7]);
    expect(a.allowRequests.map((r) => r.deviceId), [b.deviceId]);
    expect(
      b.pinRequests.map((r) => r.$2.kind),
      contains(RemotePromptKind.pinTurnedOff),
      reason: 'B saw the PIN before: it confirms the downgrade',
    );
    expect(
      b.pinRequests.map((r) => r.$2.kind),
      isNot(contains(RemotePromptKind.pin)),
    );
    expect(
      a.app.remoteAccess.requesters
          .firstWhere((r) => r.deviceId == b.deviceId)
          .state,
      RemoteRequesterState.allowed,
    );
    await channel.close();
    // A fresh process on B: no resumption secret, a full handshake that A
    // answers with auth: none because B is allowed.
    await b.app.remoteAccess.stop();
    await b.app.remoteAccess.start();
    b.pinRequests.clear();
    channel = await openFromB(echo.port);
    expect(await echoThrough(channel, [1, 2]), [1, 2]);
    expect(a.allowRequests, hasLength(1), reason: 'no second Allow prompt');
    expect(b.pinRequests, isEmpty, reason: 'auth: none asks nothing');
    final views = a.app.remoteAccess.inboundLinks
        .where((v) => v.requesterDeviceId == b.deviceId)
        .toList();
    expect(views, isNotEmpty);
    expect(views.first.pinVerified, isFalse);
    expect(views.first.tier, RemoteRequesterTier.strong);
    noteLinks();
    // Revoke: the open channel closes, the deny entry persists.
    final watch = Stopwatch()..start();
    await a.app.remoteAccess.revokeDevice(b.deviceId);
    try {
      await channel.done.timeout(const Duration(seconds: 3));
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(
        a.app.remoteAccess.requesters
            .firstWhere((r) => r.deviceId == b.deviceId)
            .state,
        RemoteRequesterState.denied,
      );
      await expectLater(
        b.app.remoteAccess.openChannel(
          RemoteTargetRef(aId()),
          egress(echo.port, 'ssh'),
        ),
        throwsA(_code(RemoteErrorCode.peerDenied)),
      );
      expect(
        a.allowRequests,
        hasLength(1),
        reason: 'a denied device is never offered for approval',
      );
    } finally {
      // Allow again for the next scenarios.
      await a.app.remoteAccess.allowDevice(b.deviceId);
    }
  }, timeout: _long);

  test('A locks: B\'s channels close within 3 s and A shows as locked; A '
      'unlocks and is online again', () async {
    final echo = await LoopbackTcpServer.echo();
    addTearDown(echo.close);
    final channel = await openFromB(echo.port);
    expect(await echoThrough(channel, [5]), [5]);
    noteLinks();
    final watch = Stopwatch()..start();
    await a.app.lock();
    try {
      final code = await channel.done.timeout(const Duration(seconds: 3));
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(code, RemoteErrorCode.deviceLocked);
      await waitUntil('B sees A locked', () {
        final view = b.app.remoteAccess.directory.device(aId());
        return view?.availability == RemoteDeviceAvailability.locked;
      });
      await expectLater(
        b.app.remoteAccess.openChannel(
          RemoteTargetRef(aId()),
          egress(echo.port, 'ssh'),
        ),
        throwsA(_code(RemoteErrorCode.deviceLocked)),
      );
      expect(
        a.app.remoteAccess.remoteAccessEnabled,
        isTrue,
        reason: 'lock keeps the stored setting',
      );
    } finally {
      await a.app.unlockLockedWorkspace(password: realServerPassword);
    }
    await waitUntil(
      'A online again',
      () =>
          a.app.remoteAccess.connectionState ==
          RemoteAccessConnectionState.online,
    );
    await waitUntil('B sees A available', () {
      final view = b.app.remoteAccess.directory.device(aId());
      return view?.availability == RemoteDeviceAvailability.available;
    });
    final again = await openFromB(echo.port);
    expect(await echoThrough(again, [6]), [6]);
    await again.close();
  }, timeout: _long);

  test('X (another account) cannot see or link A', () async {
    await x.app.remoteAccess.directory.refresh();
    expect(
      x.app.remoteAccess.directory.devices.map((d) => d.deviceId),
      isNot(contains(aId())),
    );
    await expectLater(
      x.app.remoteAccess.openChannel(RemoteTargetRef(aId()), egress(9, 'ssh')),
      throwsA(_code(RemoteErrorCode.deviceNotFound)),
    );
    await expectLater(
      apiOf(x).createLink(
        targetDeviceId: aId(),
        targetInstanceId: null,
        requesterInstanceId: null,
        requestId: _uuid.v4(),
      ),
      throwsA(_code(RemoteErrorCode.deviceNotFound)),
    );
    expect(linkIds, isNotEmpty);
    await expectLater(
      apiOf(x).deleteLink(linkIds.first),
      throwsA(isA<RemoteAccessException>()),
    );
    expect(await apiOf(x).listLinks(), isEmpty);
  }, timeout: _long);

  test('A turns Remote Access off: B\'s channels close within 3 s', () async {
    final echo = await LoopbackTcpServer.echo();
    addTearDown(echo.close);
    // Locking closed A's tabs; A opens its SSH Host again (locally).
    String? aTabId;
    if (sshd != null) {
      final onA = a.app.hosts.firstWhere((h) => h.id == sshHost.id);
      await a.app.openTerminalTab(onA, onTabOpened: (id) => aTabId = id);
      await waitUntil(
        'A\'s SSH tab connected again',
        () => a.app.terminalTabFor(aTabId)?.state == 'connected',
        timeout: const Duration(seconds: 60),
      );
    }
    final channel = await openFromB(echo.port);
    expect(await echoThrough(channel, [3]), [3]);
    noteLinks();
    final watch = Stopwatch()..start();
    await a.app.remoteAccess.setRemoteAccessEnabled(false);
    await channel.done.timeout(const Duration(seconds: 3));
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(a.app.remoteAccess.sessionSyncEnabled, isFalse);
    await waitUntil('B sees Remote Access off on A', () {
      final view = b.app.remoteAccess.directory.device(aId());
      return view?.availability == RemoteDeviceAvailability.remoteAccessOff;
    });
    await expectLater(
      b.app.remoteAccess.openChannel(
        RemoteTargetRef(aId()),
        egress(echo.port, 'ssh'),
      ),
      throwsA(_code(RemoteErrorCode.remoteAccessOff)),
    );
    // Without a control socket A's 15 s activity report carries its name,
    // never the OS host name (design §12).
    await waitUntil(
      'A\'s control socket closed',
      () => !a.app.remoteAccess.controlAuthenticated,
      timeout: const Duration(seconds: 5),
    );
    await Future<void>.delayed(const Duration(seconds: 16));
    expect(a.app.remoteAccess.controlAuthenticated, isFalse);
    expect(await activityNameOfA(), _aDeviceName);
    if (aTabId != null) {
      expect(
        a.app.terminalTabFor(aTabId)?.state,
        'connected',
        reason: 'turning Remote Access off never ends A\'s own sessions',
      );
    }
  }, timeout: _long);

  test('the server log and database hold no PIN, password or ticket', () async {
    if (_consoleAcceptance) {
      expect(consoleRan, isTrue, reason: 'CONSOLE_ACCEPTANCE: console ran');
    }
    if (SocatPtyPair.available) expect(serialRan, isTrue);
    // B's handshakes stay near A's per-requester limit only because the
    // scenarios are dense; needing more than a couple of waits means clients
    // started handshaking more often than they should.
    expect(rateLimitWaits, lessThanOrEqualTo(2));
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(serverLog.existsSync(), isTrue);
    expect(serverLog.lengthSync(), greaterThan(0), reason: 'non-empty log');
    expect(linkIds, isNotEmpty);
    expect(
      linkIds.any((id) => SentinelScan.contains(serverLog, id)),
      isTrue,
      reason: 'the log carries link ids, so the scan below is not vacuous',
    );
    final tickets = {
      ...a.sockets.tickets,
      ...b.sockets.tickets,
      ...x.sockets.tickets,
    };
    expect(tickets.length, greaterThan(4));
    final data = server.dataDir;
    final scan = SentinelScan([
      serverLog,
      for (final suffix in ['', '-wal', '-shm', '-journal'])
        File('$data/atermius.db$suffix'),
    ]);
    final hits = scan.find({
      'PIN': _pin,
      'wrong PIN': _wrongPin,
      'account password': realServerPassword,
      for (final (i, ticket) in tickets.indexed) 'ticket #$i': ticket,
    });
    expect(scan.scanned.keys, contains(serverLog.path));
    expect(scan.scanned.keys, contains('$data/atermius.db'));
    expect(hits, isEmpty);
  }, timeout: _long);
}
