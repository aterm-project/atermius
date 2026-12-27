import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/snippet_invocation.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/ssh_host_key.dart';
import 'package:aterm_client/ssh/ssh_route.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/terminal/snippet_execution_service.dart';
import 'package:aterm_client/terminal/snippet_review.dart';
import 'package:flutter_test/flutter_test.dart';

const _credential = CredentialRecord(
  id: 'token',
  name: 'Test credential',
  username: 'ops',
  secret: 'sample',
);
const _jump = HostRecord(
  id: 'jump',
  name: 'Jump',
  address: 'jump.example.test',
  username: 'ops',
);
const _snippet = SnippetRecord(
  id: 'command',
  title: 'Run',
  executionMode: SnippetExecutionMode.bashCommand,
  body: '',
  program: 'tool',
  parameters: [
    SnippetParameter.credential(name: 'key', credentialId: 'token'),
    SnippetParameter.credential(name: 'unused', credentialId: 'missing'),
  ],
  arguments: [SnippetArgument.reference('key')],
);

void main() {
  late SnippetExecutionService service;
  late List<PreparedSnippetExecution> targets;
  late SnippetInvocationPreview preview;
  late SshExecCancellation cancellation;
  late CredentialRecord sshCredential;
  late List<ResolvedSshHop> jumps;
  late Future<SshExecResult> Function() finish;
  late Future<void> Function() duringFingerprint;
  late Future<bool> Function(VerifiedTerminalHostKey) trust;
  late List<String> dispatched;
  late Uint8List input;
  late String command;

  setUp(() {
    final hosts = {
      for (final id in ['a', 'b'])
        id: HostRecord(
          id: id,
          name: id,
          address: '$id.example.test',
          username: 'ops',
        ),
    };
    final identities = {for (final id in hosts.keys) id: Object()};
    cancellation = SshExecCancellation();
    dispatched = [];
    sshCredential = _credential;
    jumps = [];
    duringFingerprint = () async {};
    trust = (_) async => true;
    finish = () async => const SshExecResult(
      stdout: 'sample|sample',
      stderr: 'sample',
      exitCode: 0,
      exitSignal: null,
      outputTruncated: true,
    );
    final review = SnippetReview(
      hostFor: (id) => hosts[id],
      snippetFor: (id) => id == _snippet.id ? _snippet : null,
      credentialFor: (id) => id == _credential.id ? _credential : null,
      sessionFor: (id) {
        final host = hosts[id]!;
        return SnippetSession(
          id: host.id,
          host: host,
          connectionIdentity: identities[id]!,
          hasUnresolvedExecOpen: () => false,
          credentialFingerprints: {host.id: 'connected', _jump.id: 'connected'},
          verifiedHostKeys: [
            VerifiedTerminalHostKey(
              host: host.address,
              port: host.port,
              algorithm: 'ssh-ed25519',
              fingerprint: 'proof',
            ),
          ],
          input: (_) => fail('Bash commands never use the interactive shell'),
          execute:
              (
                text, {
                required cancellation,
                required stdinData,
                required bashUnavailableMarker,
              }) {
                dispatched.add(host.id);
                command = text;
                input = stdinData!;
                return finish();
              },
        );
      },
    );
    service = SnippetExecutionService(
      review: review,
      resolveCredential: (_) => sshCredential,
      resolveRoute: (_, {temporaryJumpHostId}) => jumps,
      fingerprint: (_) async {
        await duringFingerprint();
        return 'connected';
      },
      isTrusted: (proof) => trust(proof),
      friendlyError: (error) => error.toString(),
      showTerminal: () => fail('Unexpected terminal navigation'),
      onChanged: () {},
    );
    targets = [
      for (final id in hosts.keys) review.prepare(_snippet, terminalTabId: id),
    ];
    preview = review.preview(_snippet);
  });

  Future<SshExecResult?> run(int index) => service.executeSnippet(
    _snippet,
    prepared: targets[index],
    confirmedPreview: preview,
    cancellation: cancellation,
  );

  Future<List<SnippetBatchTargetOutcome>> batch() =>
      service.executeSnippetBatch(
        snippet: _snippet,
        targets: targets,
        confirmedPreview: preview,
        cancellation: cancellation,
      );

  test(
    'concurrent tabs share the guard and retain the blocked review',
    () async {
      final pending = Completer<SshExecResult>();
      finish = () => pending.future;
      final running = run(0);
      expect(utf8.decode(input), 'sample\n');
      expect(preview.command, isNot(contains('sample')));
      expect(command, isNot(contains('sample')));
      await expectLater(run(1), throwsStateError);
      expect(dispatched, ['a']);
      pending.completeError(StateError('sample'));
      await expectLater(
        running,
        throwsA(isA<SnippetExecCompletionUnknownException>()),
      );
      expect(input, everyElement(0));
      finish = () async => const SshExecResult(
        stdout: '',
        stderr: '',
        exitCode: 0,
        exitSignal: null,
      );
      await run(1);
      expect(dispatched, ['a', 'b']);
      expect(input, everyElement(0));
    },
  );

  test('truncated output stays redacted and stops the next dispatch', () async {
    final results = await batch();
    expect(dispatched, ['a']);
    final result = results.first.result!;
    expect(result.stdout, '******|******');
    expect(result.stderr, '******');
    expect(result.outputTruncated, isTrue);
    expect(input, everyElement(0));
    expect(results.last.skipped, isTrue);
    expect(targets.last.credentialSnapshot('token'), isNull);
  });

  test(
    'a credential replaced during fingerprinting invalidates preflight',
    () async {
      duringFingerprint = () async {
        await Future<void>.value();
        sshCredential = const CredentialRecord(
          id: 'token',
          name: 'Replaced credential',
          username: 'ops',
          secret: 'different',
        );
      };
      await expectLater(batch(), throwsStateError);
      expect(dispatched, isEmpty);
      expect(targets.every((target) => !target.consume()), isTrue);
    },
  );

  test('cancelling the second trust check discards both reviews', () async {
    trust = (proof) async {
      if (proof.host == 'b.example.test') cancellation.cancel();
      return true;
    };
    final results = await batch();
    expect(dispatched, isEmpty);
    expect(results.map((outcome) => outcome.skipped), [true, true]);
    expect(
      targets.every((target) => target.credentialSnapshot('token') == null),
      isTrue,
    );
  });

  test(
    'a trusted target cannot substitute for missing jump host evidence',
    () async {
      jumps = [(host: _jump, credential: _credential)];
      var trustChecks = 0;
      trust = (_) async {
        trustChecks++;
        return true;
      };
      await expectLater(batch(), throwsStateError);
      expect(trustChecks, 0);
      expect(dispatched, isEmpty);
    },
  );

  test(
    'a jump replaced during hashing invalidates the route before dispatch',
    () async {
      jumps = [(host: _jump, credential: _credential)];
      var fingerprints = 0;
      duringFingerprint = () async {
        if (++fingerprints == 2) {
          jumps = [
            (host: _jump.copyWith(name: 'Edited'), credential: _credential),
          ];
        }
      };
      await expectLater(
        batch(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'route',
            currentL10n.jumpHostRoutingForHostnameChanged('a'),
          ),
        ),
      );
      expect(fingerprints, 2);
      expect(dispatched, isEmpty);
    },
  );

  test(
    'a cancelled dispatch clears its input and skips later targets',
    () async {
      finish = () async {
        cancellation.cancel();
        return const SshExecResult(
          stdout: 'sample',
          stderr: '',
          exitCode: null,
          exitSignal: null,
          cancelled: true,
        );
      };
      final results = await batch();
      expect(dispatched, ['a']);
      expect(results.first.result!.cancelled, isTrue);
      expect(results.first.result!.stdout, '******');
      expect(results.last.skipped, isTrue);
      expect(input, everyElement(0));
    },
  );
}
