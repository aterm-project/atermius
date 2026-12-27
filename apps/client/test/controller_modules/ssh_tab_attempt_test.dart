import 'dart:async';

import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/host_credential.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:aterm_client/ssh/ssh_route.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/ssh/ssh_tab_attempt.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/terminal/session_log.dart';
import 'package:aterm_client/terminal/session_recovery.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/terminal/terminal_tabs.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(
  id: 'target',
  name: 'Target',
  address: 'target.invalid',
  jumpHostId: 'jump',
);
const _jump = HostRecord(id: 'jump', name: 'Jump', address: 'jump.invalid');
const _key = VerifiedTerminalHostKey(
  host: 'target.invalid',
  port: 22,
  algorithm: 'ssh-ed25519',
  fingerprint: 'verified',
);
const _plan = RemoteSourcePlan(source: null, route: RemoteSourceRoute.local);

class _Connection extends Fake implements SshConnection {
  final outputEvents = StreamController<String>.broadcast(sync: true);
  @override
  Stream<String> get output => outputEvents.stream;
  (int, int)? size;
  @override
  void resize(int columns, int rows) => size = (columns, rows);
}

void main() {
  final routes = SshRouteResolver(
    hosts: () => [_host, _jump],
    savedHost: (host) => host,
    vaultId: () => 'vault',
    resolveCredential: (host) => HostCredentialResolution(
      source: HostCredentialSource.hostOverride,
      credential: CredentialRecord(
        id: host.id,
        name: host.name,
        username: 'tester',
        secret: 'password-${host.id}',
      ),
    ),
  );
  late TerminalTabs tabs;
  late TerminalTabSession tab;
  late SshRoute route;
  late Map<String, String> fingerprints;
  late bool scopeCurrent;
  late bool recoverable;

  setUp(() async {
    tabs = TerminalTabs();
    tab = TerminalTabSession(id: 'tab', host: _host);
    tabs.add(tab);
    scopeCurrent = recoverable = true;
    tab.connectionGeneration = 5;
    tab.recovery = SessionRecovery(
      reconnect: () async {},
      isCurrent: () => recoverable && tabs.isOpen(tab),
    );
    route = routes.resolve(_host);
    fingerprints = await routes.prepare(route, expectedVaultId: 'vault');
  });

  tearDown(() async {
    await tab.outputSubscription?.cancel();
    tab.resetOutputCoalescer();
    tab.recovery?.dispose();
    tab.connectProgress.dispose();
  });

  SshTabPreparation pending() {
    tab.connectProgress.begin();
    return SshTabPreparation.pending(tabs, tab);
  }

  SshTabPreparation retry() =>
      SshTabPreparation.retry(tabs, tab, tab.connectionGeneration);

  SshTabAttempt? start(SshTabPreparation preparation) => preparation.start(
    route: route,
    fingerprints: fingerprints,
    plan: _plan,
    sourceOverride: HostConnectionSource.local,
    scopeCurrent: () => scopeCurrent,
  );

  bool reportFailure(SshTabAttempt attempt) => attempt.fail(
    StateError('failure'),
    friendlyError: (_) => 'friendly',
    progressMessage: (_) => 'progress',
  );

  void unexpectedEnd(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  }) => fail('unexpected output completion');

  test('target and jump snapshots replace previous bindings by value', () {
    tab.connectionCredentialFingerprints['old'] = 'hash';
    tab.connectionHostSnapshots['old'] = 'host';
    tab.verifiedHostKeys[_key.key] = _key;
    final attempt = start(pending())!;
    final original = Map.of(fingerprints);
    fingerprints.clear();
    expect(tab.connectionCredentialFingerprints, original);
    expect(original['target'], isNot(original['jump']));
    expect(tab.connectionHostSnapshots, route.hostSnapshots);
    expect(tab.verifiedHostKeys, isEmpty);
    expect(tab.connectionGeneration, 5);
    expect(tab.connectionCancellation, same(attempt.cancellation));
    expect(
      tab.sshAuthenticationCancelled.future,
      same(attempt.authenticationCancelled),
    );
    expect(tab.sourceOverride, HostConnectionSource.local);
    attempt.verified(_key);
    expect(tab.verifiedHostKeys[_key.key], same(_key));
  });

  test('a closed tab cannot replace its successor after preparation', () {
    final early = pending();
    tabs.remove(tab);
    final replacement = TerminalTabSession(id: tab.id, host: _jump);
    tabs.add(replacement);
    expect(start(early), isNull);
    expect(tabs.active, same(replacement));
    expect(tab.connectionCredentialFingerprints, isEmpty);
  });

  test(
    'retry reserves progress immediately but defers generation until ready',
    () {
      final first = start(pending())!;
      expect(reportFailure(first), isTrue);
      expect(tab.connectProgress.error, 'progress');
      expect(tab.errorMessage, 'friendly');
      final preparing = retry();
      expect(tab.connectProgress.isLoading, isTrue);
      expect(tab.connectionGeneration, 5);
      final second = start(preparing)!;
      expect(tab.connectionGeneration, 6);
      second.advance(ConnectStage.awaitingUser);
      first.advance(ConnectStage.authenticating);
      first.verified(_key);
      expect(reportFailure(first), isFalse);
      first.finish();
      expect(tab.verifiedHostKeys, isEmpty);
      expect(tab.connectProgress.stage, ConnectStage.awaitingUser);
      expect(tab.connectProgress.isLoading, isTrue);
      expect(tab.sshAuthenticationCancelled.isCompleted, isFalse);
      expect(tab.state, 'connecting');
    },
  );

  test('preparation errors only reach the retry that owns the progress', () {
    tab.connectProgress.begin();
    final stale = retry();
    final active = retry();
    stale.failRetry(StateError('stale'), (_) => 'old');
    expect(tab.connectProgress.isLoading, isTrue);
    active.failRetry(StateError('invalid'), (_) => 'current');
    expect(tab.connectProgress.error, 'current');
    expect(tab.connectionGeneration, 5);
    expect(tab.connectionCredentialFingerprints, isEmpty);
  });

  test('a stopped retry cannot overwrite a newer preparation', () {
    tab.connectProgress.begin();
    final old = retry();
    tab.connectionGeneration++;
    final newer = retry();
    expect(start(old), isNull);
    expect(tab.connectProgress.isCurrent(newer.progressAttempt!), isTrue);
    expect(tab.connectionCredentialFingerprints, isEmpty);
  });

  test(
    'scope loss rejects key and transport but leaves progress with its owner',
    () {
      final attempt = start(pending())!;
      scopeCurrent = false;
      attempt.verified(_key);
      expect(attempt.current(), isFalse);
      expect(attempt.ownsTab, isTrue);
      expect(attempt.attach(_Connection(), ended: unexpectedEnd), isFalse);
      expect(tab.verifiedHostKeys, isEmpty);
      expect(tab.connection, isNull);
      attempt.finish();
      expect(tab.connectProgress.phase, ConnectPhase.failed);
    },
  );

  test(
    'recovery has no initial progress and must remain available until attach',
    () {
      tab.sourceOverride = HostConnectionSource.server;
      tab.recovery!.update(connected: true);
      tab.recovery!.update(connected: false);
      final attempt = start(retry())!;
      expect(attempt.progressAttempt, isNull);
      expect(tab.sourceOverride, HostConnectionSource.server);
      recoverable = false;
      expect(attempt.attach(_Connection(), ended: unexpectedEnd), isFalse);
      expect(start(retry()), isNull);
      expect(tab.connectionGeneration, 6);
      expect(tab.connectProgress.phase, ConnectPhase.idle);
    },
  );

  test('failure cancels authentication and records a failed session', () async {
    final logs = SessionLogBook.memory();
    addTearDown(logs.dispose);
    final attempt = start(pending())!;
    tab.log = logs.begin(host: _host);
    expect(reportFailure(attempt), isTrue);
    await expectLater(attempt.authenticationCancelled, completes);
    attempt.finish();
    expect(logs.entries.single.status, SessionLogStatus.failed);
    expect(tab.connectProgress.error, 'progress');
    expect(tab.state, 'failed');
  });

  for (final replaceConnection in [true, false]) {
    test(
      'late output is discarded after changing the ${replaceConnection ? 'transport' : 'generation'}',
      () async {
        final attempt = start(pending())!;
        final logs = SessionLogBook.memory();
        addTearDown(logs.dispose);
        tab.log = logs.begin(host: _host);
        final connection = _Connection();
        final output = <String>[];
        tab.addOutputFanout(output.add);
        expect(attempt.attach(connection, ended: unexpectedEnd), isTrue);
        expect(connection.size, (
          tab.terminal.viewWidth,
          tab.terminal.viewHeight,
        ));
        expect(tab.connectProgress.phase, ConnectPhase.idle);
        expect(logs.entries.single.status, SessionLogStatus.connected);
        expect(tab.connectionCancellation, isNull);
        connection.outputEvents.add('current');
        connection.outputEvents.add('x' * 3000);
        expect(tab.outputCoalescer!.pendingChars, 3000);
        if (replaceConnection) {
          tab.connection = _Connection();
        } else {
          tab.connectionGeneration++;
        }
        connection.outputEvents.add('late');
        tab.outputCoalescer!.flush();
        expect(output, ['current']);
        expect(tab.outputCoalescer!.inputChunks, 2);
        await tab.outputSubscription!.cancel();
        await connection.outputEvents.close();
      },
    );
  }
}
