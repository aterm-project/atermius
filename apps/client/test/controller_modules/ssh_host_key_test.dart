import 'dart:async';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/known_host_trust.dart';
import 'package:aterm_client/ssh/ssh_host_key.dart';
import 'package:aterm_client/ssh/ssh_host_key_verifier.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/sync/sync_repository.dart'
    show KnownHostTrustStatus;
import 'package:flutter_test/flutter_test.dart';

const _scope = (accountId: 'account', deviceId: 'device', vaultId: 'vault');
const _host = HostRecord(
  id: 'host',
  name: 'Host',
  address: 'Host.Example',
  port: 2222,
);
const _key = VerifiedTerminalHostKey(
  host: 'host.example',
  port: 2222,
  algorithm: 'ssh-ed25519',
  fingerprint: 'first',
);

void main() {
  late KnownHostScope scope;
  late int generation;
  late KnownHostTrustStatus status;
  late List<KnownHostApprovalRequest> questions;
  late List<VerifiedTerminalHostKey> verified;
  late List<int> closed;
  late int attempts;
  late SshHostKeyVerifier verifier;
  late Future<bool> Function(KnownHostApprovalRequest) answer;

  KnownHostVault vault({Future<void>? refresh}) => KnownHostVault(
    scope: scope,
    identityDeviceId: 'device',
    generation: generation,
    repository: null,
    inWorkspace: true,
    refresh: refresh,
  );

  setUp(() {
    scope = _scope;
    generation = 0;
    status = KnownHostTrustStatus.trusted;
    questions = [];
    verified = [];
    closed = [];
    attempts = 0;
    answer = (_) async => true;
    verifier = SshHostKeyVerifier(
      trust: KnownHostTrust(
        vault: vault,
        requireWritable: () => fail('Lookup must not attempt to edit'),
        onChanged: (_) => fail('Lookup must not publish an edit'),
        lookupForTesting:
            ({
              required host,
              required port,
              required algorithm,
              required fingerprint,
            }) async {
              expect(host, _key.host);
              expect(port, _key.port);
              return status;
            },
      ),
      confirm: (request) {
        questions.add(request);
        return answer(request);
      },
      approve: (key, replacing) async {
        expect(key.proofKey, _key.proofKey);
        status = KnownHostTrustStatus.trusted;
      },
    );
  });

  Future<int> run({
    String tabId = 'tab',
    String Function(int)? fingerprint,
    bool Function()? current,
    void Function(int)? beforeHandshake,
  }) => verifier.connect<int>(
    reviewTabId: tabId,
    hostCount: 1,
    scope: _scope,
    attemptCurrent: current ?? () => true,
    advance: (_) {},
    onVerified: verified.add,
    close: (value) async => closed.add(value),
    connect: (verify) async {
      final attempt = ++attempts;
      beforeHandshake?.call(attempt);
      await verify(
        _host,
        _key.algorithm,
        fingerprint?.call(attempt) ?? _key.fingerprint,
      );
      return attempt;
    },
  );

  test(
    'revoked keys require explicit review outside the closed transport',
    () async {
      status = KnownHostTrustStatus.revoked;
      answer = (request) async {
        expect(closed, [1]);
        expect(request.previouslyRevoked, isTrue);
        expect(request.tabId, 'tab');
        expect(request.host, _key.host);
        return true;
      };
      expect(await run(), 2);
      expect(verified.single.proofKey, _key.proofKey);
      expect(await run(), 4);
      expect(closed, [1, 3]);
      expect(questions, hasLength(1));
    },
  );

  for (final different in [
    KnownHostTrustStatus.changed,
    KnownHostTrustStatus.conflict,
  ]) {
    test('$different asks before the new key is used', () async {
      status = different;
      answer = (request) async {
        expect(closed, [1]);
        expect(request.changed, isTrue);
        expect(request.previouslyRevoked, isFalse);
        return true;
      };
      expect(await run(), 2);
      expect(questions, hasLength(1));
      expect(verified.single.proofKey, _key.proofKey);
    });

    test('$different stays untrusted when the new key is declined', () async {
      status = different;
      answer = (_) async => false;
      await expectLater(
        run(),
        throwsA(
          isA<SshHostKeyVerificationException>().having(
            (e) => e.failure,
            'failure',
            SshHostKeyFailure.changed,
          ),
        ),
      );
      expect(questions, hasLength(1));
      expect(status, different);
      expect(verified, isEmpty);
      expect(closed, [1]);
    });
  }

  test(
    'the same endpoint cannot reuse a proof for a different fingerprint',
    () async {
      await expectLater(
        run(fingerprint: (attempt) => 'key-$attempt'),
        throwsStateError,
      );
      expect(closed, [1, 2, 3]);
      expect(verified, isEmpty);
    },
  );

  test(
    'an invalidated proof needs a fresh decision before authentication',
    () async {
      expect(
        await run(
          beforeHandshake: (attempt) {
            if (attempt == 2) generation++;
          },
        ),
        3,
      );
      expect(closed, [1, 2]);
      expect(verified, hasLength(1));
    },
  );

  test('Vault switch between handshakes invalidates the exact key', () async {
    await expectLater(
      run(
        beforeHandshake: (attempt) {
          if (attempt == 2) {
            scope = (
              accountId: 'account',
              deviceId: 'device',
              vaultId: 'other',
            );
          }
        },
      ),
      throwsStateError,
    );
    expect(verified, isEmpty);
    expect(questions, isEmpty);
  });

  test(
    'a stopped attempt cannot store an answer returned after cancellation',
    () async {
      status = KnownHostTrustStatus.unknown;
      var live = true;
      answer = (_) async {
        live = false;
        return true;
      };
      await expectLater(
        run(current: () => live),
        throwsA(isA<SshHostKeyVerificationException>()),
      );
      expect(status, KnownHostTrustStatus.unknown);
      expect(verified, isEmpty);
    },
  );

  test(
    'a failed review releases the next tab and keeps the original tab id',
    () async {
      status = KnownHostTrustStatus.unknown;
      final first = Completer<bool>();
      final asked = Completer<void>();
      answer = (request) {
        if (request.tabId == 'one') {
          asked.complete();
          return first.future;
        }
        return Future.value(true);
      };
      final failed = expectLater(run(tabId: 'one'), throwsStateError);
      await asked.future;
      final next = run(tabId: 'two');
      await Future<void>.delayed(Duration.zero);
      expect(questions.map((q) => q.tabId), ['one']);
      first.completeError(StateError('window closed'));
      await failed;
      await next;
      expect(questions.map((q) => q.tabId), ['one', 'two']);
      expect(verified, hasLength(1));
    },
  );

  test(
    'a failing membership refresh is never reported as an unknown key',
    () async {
      final refresh = Completer<void>();
      final trust = KnownHostTrust(
        vault: () => vault(refresh: refresh.future),
        requireWritable: () => fail('unexpected edit'),
        onChanged: (_) => fail('unexpected edit'),
      );
      final error = StateError('membership refresh failed');
      final pending = trust.decide(_key);
      refresh.completeError(error);
      await expectLater(pending, throwsA(same(error)));
    },
  );
}
