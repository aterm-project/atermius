import 'dart:async';

import 'package:aterm_client/crypto/jcs.dart';
import 'package:aterm_client/domain/host_credential.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/native_ssh_connection.dart';
import 'package:aterm_client/ssh/ssh_route.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

const _target = HostRecord(
  id: 'target',
  name: 'Target',
  address: 'target.test',
  credentialId: 'user',
);
const _first = HostRecord(
  id: 'first',
  name: 'First',
  address: 'first.test',
  credentialId: 'user',
);
const _last = HostRecord(
  id: 'last',
  name: 'Last',
  address: 'last.test',
  protocol: HostProtocol.rdp,
  jumpHostId: 'first',
  otherEndpoints: [
    HostEndpoint(protocol: HostProtocol.ssh, port: 2222, credentialId: 'jump'),
  ],
);
const _user = CredentialRecord(
  id: 'user',
  name: 'User',
  username: 'user',
  secret: 'a',
);
const _jump = CredentialRecord(
  id: 'jump',
  name: 'Jump',
  username: 'jump',
  secret: 'b',
);

void main() {
  late Map<String, HostRecord> directory;
  late Map<String, CredentialRecord> credentials;
  late SshRouteResolver resolver;
  setUp(() {
    directory = {
      for (final host in [_target, _first, _last]) host.id: host,
    };
    credentials = {'user': _user, 'jump': _jump};
    resolver = SshRouteResolver(
      hosts: () => directory.values,
      savedHost: (held) => directory[held.id],
      vaultId: () => 'vault',
      resolveCredential: (host) => resolveCredentialReference(
        hostCredentialId: host.credentialId,
        groupId: host.groupId,
        groups: const [],
        credentials: credentials.values,
      ),
    );
  });

  test(
    'temporary multi-hop uses each SSH view and preserves the saved target',
    () async {
      final route = resolver.resolve(_target, temporaryJumpHostId: 'last');
      final hashes = await resolver.prepare(route, expectedVaultId: 'vault');
      expect(route.jumps.map((hop) => hop.host.id), ['first', 'last']);
      expect(route.jumps.last.host.port, 2222);
      expect(route.jumps.last.credential, same(_jump));
      expect(route.target.host.jumpHostId, isNull);
      expect(route.hostSnapshots['target'], canonicalJson(_target.toJson()));
      expect(hashes, {
        'target': await fingerprintSshCredential(_user),
        'first': await fingerprintSshCredential(_user),
        'last': await fingerprintSshCredential(_jump),
      });
      expect(hashes['target'], isNot(hashes['last']));
    },
  );

  test('cycles and missing jump logins fail before opening the transport', () {
    directory['first'] = _first.copyWith(jumpHostId: _target.id);
    expect(
      () => resolver.resolve(_target, temporaryJumpHostId: 'last'),
      throwsStateError,
    );
    directory['first'] = _first;
    credentials.remove('jump');
    expect(
      () => resolver.resolve(_target, temporaryJumpHostId: 'last'),
      throwsStateError,
    );
  });

  test(
    'jump credential replacement during fingerprinting invalidates the route',
    () async {
      final preparing = resolver.prepare(
        resolver.resolve(_target, temporaryJumpHostId: 'last'),
      );
      credentials['jump'] = const CredentialRecord(
        id: 'jump',
        name: 'Jump',
        username: 'jump',
        secret: 'new',
      );
      await expectLater(preparing, throwsStateError);
    },
  );

  test('saved workspace rejects a missing host or another Vault', () async {
    final route = resolver.resolve(_target);
    await expectLater(
      resolver.prepare(route, expectedVaultId: 'other'),
      throwsStateError,
    );
    directory.remove('target');
    await expectLater(
      resolver.prepare(route, expectedVaultId: 'vault'),
      throwsStateError,
    );
    await expectLater(resolver.prepare(route), completes);
  });

  test('same account and Vault after a switch cannot adopt an old attempt', () {
    var generation = 1;
    final current = captureTerminalConnectScope(
      () => (
        authGeneration: 1,
        vaultGeneration: generation,
        apiGeneration: 1,
        accountId: 'account',
        deviceId: 'device',
        vaultId: 'vault',
      ),
    );
    expect(current(), isTrue);
    generation++;
    expect(current(), isFalse);
  });

  final request = SSHUserInfoRequest('Login', '', [
    SSHUserInfoPrompt('OTP', false),
  ]);
  test('cancellation interrupts an unanswered challenge', () async {
    final stop = Completer<void>();
    final answer = Completer<List<String>?>();
    final pending = requestSshUserInfo(
      host: _target,
      request: request,
      current: () => true,
      cancelled: stop.future,
      ask: (host, question, cancelled) {
        expect(host, _target);
        expect(question, same(request));
        expect(cancelled, same(stop.future));
        return answer.future;
      },
    );
    stop.complete();
    await expectLater(pending, throwsA(isA<SshKeyboardInteractiveCancelled>()));
    answer.complete(['late']);
  });

  test('rejects stale or partial keyboard-interactive replies', () async {
    for (final stale in [false, true]) {
      var current = true;
      final response = requestSshUserInfo(
        host: _target,
        request: request,
        current: () => current,
        cancelled: Completer<void>().future,
        ask: (_, _, _) async {
          current = !stale;
          return stale ? ['reply'] : [];
        },
      );
      await expectLater(
        response,
        throwsA(isA<SshKeyboardInteractiveCancelled>()),
      );
    }
  });
}
