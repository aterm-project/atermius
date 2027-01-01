// An AI client deals with "Verify SSH host key" itself: ssh_run and
// host_connect say what the connection asks and take the answer in the same
// call (host_key), nobody has to click in the application, and asking again
// goes on with the tab that is already waiting instead of opening another.
import 'dart:convert';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_call_summary.dart';
import 'package:aterm_client/mcp/mcp_prompts.dart';
import 'package:aterm_client/mcp/mcp_protocol.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:flutter_test/flutter_test.dart';

// Fingerprints as Atermius writes them: SHA256: and 43 base64 characters.
const _jumpKey = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _targetKey = 'SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
const _otherKey = 'SHA256:CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC';

const _host = HostRecord(
  id: 'h1',
  name: 'web-1',
  address: 'web1.example',
  username: 'deploy',
);

/// What a host key review asks, as the shells hand it to ConnectProgress.
class _Key {
  const _Key(
    this.fingerprint, {
    this.host = 'web1.example',
    this.revoked = false,
    this.changed = false,
    this.offline = false,
  });
  final String fingerprint, host;
  final bool revoked, changed, offline;
}

class _Connection implements SshConnection {
  final commands = <String>[];

  @override
  Future<SshExecResult> executeRemoteCommand(
    String command, {
    required SshExecCancellation cancellation,
    List<int>? stdinData,
    Duration timeout = const Duration(minutes: 2),
    int maxOutputBytes = 65536,
    String bashUnavailableMarker = '__ATERMIUS_BASH_UNAVAILABLE__',
  }) async {
    commands.add(command);
    if (cancellation is SshExecWatch) {
      cancellation.onOutput(utf8.encode('ok\n'), stderr: false);
    }
    return const SshExecResult(
      stdout: 'ok\n',
      stderr: '',
      exitCode: 0,
      exitSignal: null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Tab {
  _Tab(this.id);
  final String id;
  final progress = ConnectProgress();
  String state = 'connecting';
  String? error;
  bool closed = false;
  bool dialog = false;
}

/// A workspace whose connection to web-1 asks about [keys] one after
/// another (a jump host, then the target), like the real shells do.
class _Fixture {
  _Fixture({this.keys = const [_Key(_targetKey)], this.openDelay = Duration.zero});

  final List<_Key> keys;

  /// How long opening takes to put its tab up.
  final Duration openDelay;
  final tabs = <_Tab>[];
  final connection = _Connection();
  var access = McpAccessMode.readWrite;
  var connects = 0;
  var calls = 0;

  late final workspace = McpWorkspace(
    scope: () => 'fixture',
    describe: () => const {'mode': 'fixture'},
    hosts: () => const [_host],
    sessions: () => [
      for (final tab in tabs)
        McpSession(
          id: tab.id,
          name: _host.name,
          kind: 'ssh',
          hostId: _host.id,
          state: tab.state,
          isAlive: () => !tab.closed,
          focus: () {},
          close: () async => tab.closed = true,
          input: (_) {},
          connection: tab.state == 'connected' ? connection : null,
          prompt: () => mcpConnectPrompt(tab.progress, (question, answer) {
            final request = question.request;
            return request is _Key
                ? mcpSshHostKeyPrompt(
                    question: question,
                    host: request.host,
                    port: 22,
                    algorithm: 'ssh-ed25519',
                    fingerprint: request.fingerprint,
                    previouslyRevoked: request.revoked,
                    changed: request.changed,
                    savedKeys: [
                      if (request.changed)
                        (algorithm: 'ssh-ed25519', fingerprint: _otherKey),
                    ],
                    offline: request.offline,
                    answer: answer,
                  )
                : null;
          }),
          dialogOpen: () => tab.dialog,
          error: () => tab.error,
        ),
    ],
    connect: _connect,
    openConsole: () async {},
  );

  late final protocol = McpProtocol(
    workspace: workspace,
    validateAccess: () {},
    access: (host) => host == _host.id ? access : McpAccessMode.denied,
  );

  Future<void> _connect(HostRecord host) async {
    final number = ++connects;
    if (openDelay > Duration.zero) await Future<void>.delayed(openDelay);
    final tab = _Tab('t$number');
    tabs.add(tab);
    tab.progress.begin();
    // Like a real handshake: the question comes a moment after the tab.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    for (final key in keys) {
      if (!await tab.progress.ask(key)) {
        tab
          ..state = 'failed'
          ..error = 'The SSH host key was rejected.';
        tab.progress.fail(tab.progress.attempt, tab.error!);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    tab.state = 'connected';
    tab.progress.succeed(tab.progress.attempt);
  }

  /// The structured result of a tool call, as a client receives it.
  Future<Map<String, dynamic>> call(
    String tool, [
    Map<String, Object?> args = const {},
  ]) async {
    final reply = await protocol.handle({
      'jsonrpc': '2.0',
      'id': ++calls,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': args},
    });
    final result = reply.body!['result'] as Map;
    final content = (result['structuredContent'] as Map).cast<String, dynamic>();
    // What a client that only reads text gets.
    content['#text'] = ((result['content'] as List).single as Map)['text'];
    return content;
  }

  /// What the user's click in the pane does.
  void click(bool approve) {
    final progress = tabs.last.progress;
    progress.answer(progress.question!, approve);
  }
}

void main() {
  setUp(() => McpToolRunner.connectWait = const Duration(seconds: 2));
  tearDown(() => McpToolRunner.connectWait = const Duration(seconds: 25));

  test('ssh_run says what the connection asks, then trusts and runs', () async {
    final f = _Fixture();
    final watch = Stopwatch()..start();
    final asked = await f.call('ssh_run', {'host': 'web-1', 'command': 'id', 'host_key': 'ask'});
    // At once: the question does not go away by waiting.
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(asked['error'], 'answer_required');
    expect(asked['session_id'], 't1');
    expect(asked['host_id'], 'h1');
    final prompt = asked['prompt'] as Map;
    expect(prompt['kind'], 'ssh_host_key');
    expect(prompt['fingerprint'], _targetKey);
    expect(prompt['key_status'], 'new');
    expect(prompt['dangerous'], isFalse);
    expect(prompt['answer_with'], contains('session_answer_prompt'));
    // The text alone is enough to act on: many clients show only that.
    expect(
      asked['#text'],
      allOf([
        contains('was not run'),
        contains('web1.example port 22'),
        contains('ssh-ed25519'),
        contains('host_key: "$_targetKey"'),
        contains('accept_new'),
        contains('session_id: "t1"'),
        contains('prompt_id: "${prompt['id']}"'),
        contains('nobody has to click'),
      ]),
    );
    expect(f.connection.commands, isEmpty);
    // The question is still open for the user as well.
    expect(f.tabs.single.progress.question, isNotNull);

    final result = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': _targetKey,
    });
    expect(result['exit_code'], 0);
    expect(result['output'], 'ok\n');
    expect(result['session_id'], 't1');
    expect(result['host_keys_trusted'], [
      {
        'host': 'web1.example',
        'port': 22,
        'key_type': 'ssh-ed25519',
        'fingerprint': _targetKey,
        'session_id': 't1',
      },
    ]);
    expect(f.connection.commands, ['id']);
    // The waiting tab was used: the host was not opened a second time.
    expect(f.connects, 1);
    expect(
      summarizeResult('ssh_run', result),
      'trusted new host key $_targetKey · exit 0',
    );
  });

  test('host_key accept_new connects through every new key in one call',
      () async {
    final f = _Fixture(
      keys: const [_Key(_jumpKey, host: 'jump.example'), _Key(_targetKey)],
    );
    final result = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'uptime',
      'host_key': 'accept_new',
    });
    expect(result['exit_code'], 0);
    expect(
      [for (final key in result['host_keys_trusted'] as List) (key as Map)['fingerprint']],
      [_jumpKey, _targetKey],
    );
    expect((result['host_keys_trusted'] as List).first, containsPair('host', 'jump.example'));
    expect(f.connects, 1);
    expect(f.connection.commands, ['uptime']);
    expect(
      summarizeResult('ssh_run', result),
      'trusted 2 new host keys $_jumpKey, $_targetKey · exit 0',
    );
  });

  test('a fingerprint in host_key trusts that key and no other', () async {
    final f = _Fixture();
    final asked = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': _otherKey,
    });
    expect(asked['error'], 'answer_required');
    expect(asked['#text'], contains('not one of those you passed in host_key'));
    expect((asked['prompt'] as Map)['fingerprint'], _targetKey);
    expect(f.tabs.single.progress.question, isNotNull);
    expect(f.connection.commands, isEmpty);

    // Several may be given (a jump host and the target); padding and the
    // prefix's case do not matter.
    final result = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': '$_otherKey, sha256:${_targetKey.substring(7)}=',
    });
    expect(result['exit_code'], 0);
    expect(f.connects, 1);
  });

  test('a key the user revoked before is never trusted by host_key', () async {
    for (final hostKey in ['accept_new', _targetKey]) {
      final f = _Fixture(keys: const [_Key(_targetKey, revoked: true)]);
      final asked = await f.call('ssh_run', {
        'host': 'web-1',
        'command': 'id',
        'host_key': hostKey,
      });
      expect(asked['error'], 'answer_required');
      expect((asked['prompt'] as Map)['dangerous'], isTrue);
      expect(
        asked['#text'],
        allOf(
          contains('REVOKED'),
          contains('Ask the user'),
          contains('confirm_dangerous: true'),
          isNot(contains('nobody has to click')),
        ),
      );
      expect(f.tabs.single.progress.question, isNotNull);
      expect(f.connection.commands, isEmpty);
    }
  });

  test('a changed key is asked about and never trusted by host_key', () async {
    for (final hostKey in ['accept_new', _targetKey]) {
      final f = _Fixture(keys: const [_Key(_targetKey, changed: true)]);
      final asked = await f.call('ssh_run', {
        'host': 'web-1',
        'command': 'id',
        'host_key': hostKey,
      });
      expect(asked['error'], 'answer_required');
      final prompt = asked['prompt'] as Map;
      expect(prompt['dangerous'], isTrue);
      expect(prompt['key_status'], 'changed');
      expect(prompt['known_fingerprint'], _otherKey);
      expect(
        asked['#text'],
        allOf(
          contains('HOST KEY CHANGED'),
          contains('Ask the user'),
          contains('confirm_dangerous: true'),
        ),
      );
      expect(f.tabs.single.progress.question, isNotNull);
      expect(f.connection.commands, isEmpty);
    }
  });

  test('an approval that could only be queued is left to the client', () async {
    final f = _Fixture(keys: const [_Key(_targetKey, offline: true)]);
    final asked = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': 'accept_new',
    });
    expect(asked['error'], 'answer_required');
    expect(asked['#text'], contains('queues the approval'));
    expect(f.tabs.single.progress.question, isNotNull);
  });

  test('asking again while a tab waits never opens the host twice', () async {
    final f = _Fixture();
    for (var i = 0; i < 3; i++) {
      final asked = await f.call('ssh_run', {'host': 'web-1', 'command': 'id', 'host_key': 'ask'});
      expect(asked['error'], 'answer_required');
      expect(asked['session_id'], 't1');
    }
    expect(f.connects, 1);
    expect(f.tabs, hasLength(1));
  });

  test('calls that arrive together open the host once', () async {
    final f = _Fixture(openDelay: const Duration(milliseconds: 250));
    final results = await Future.wait([
      for (final command in ['a', 'b', 'c'])
        f.call('ssh_run', {
          'host': 'web-1',
          'command': command,
          'host_key': 'accept_new',
        }),
    ]);
    expect([for (final result in results) result['exit_code']], [0, 0, 0]);
    expect(f.connects, 1);
    expect(f.connection.commands, unorderedEquals(['a', 'b', 'c']));
    // One of them answered the question; the others found it answered.
    expect(
      [
        for (final result in results)
          ...?(result['host_keys_trusted'] as List?),
      ],
      hasLength(1),
    );
  });

  test('the user may still click first; the call then just runs', () async {
    final f = _Fixture();
    final asked = await f.call('ssh_run', {'host': 'web-1', 'command': 'id', 'host_key': 'ask'});
    expect(asked['error'], 'answer_required');
    f.click(true);
    final result = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': _targetKey,
    });
    expect(result['exit_code'], 0);
    // Nothing was trusted by the call itself.
    expect(result.containsKey('host_keys_trusted'), isFalse);
    expect(f.connects, 1);
  });

  test('a rejected key ends the attempt; the next call starts a new one',
      () async {
    final f = _Fixture();
    final asked = await f.call('ssh_run', {'host': 'web-1', 'command': 'id', 'host_key': 'ask'});
    final rejected = await f.call('session_answer_prompt', {
      'session_id': asked['session_id'],
      'prompt_id': (asked['prompt'] as Map)['id'],
      'approve': false,
    });
    expect(rejected['answered'], 'rejected');
    expect((rejected['session'] as Map)['state'], 'failed');
    final result = await f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': 'accept_new',
    });
    expect(result['exit_code'], 0);
    expect(f.connects, 2);
  });

  test('a login dialog over the waiting tab is reported with its session',
      () async {
    final f = _Fixture(keys: const []);
    // The connection stops at a dialog (a password) instead of connecting.
    final tab = _Tab('t9')..dialog = true;
    f.tabs.add(tab);
    final result = await f.call('ssh_run', {'host': 'web-1', 'command': 'id', 'host_key': 'ask'});
    expect(result['error'], 'connecting');
    expect(result['session_id'], 't9');
    expect(result['#text'], contains('ui_snapshot session_id=t9'));
    expect(f.connects, 0);
  });

  test('host_key must be a policy or fingerprints; nothing is opened',
      () async {
    final f = _Fixture();
    for (final bad in ['yes', 'true', 'SHA256:short', 'accept_new $_targetKey']) {
      final result = await f.call('ssh_run', {
        'host': 'web-1',
        'command': 'id',
        'host_key': bad,
      });
      expect(result['error'], 'invalid_arguments', reason: bad);
      expect(result['#text'], contains('host_key'));
    }
    final connect = await f.call('host_connect', {
      'host_id': 'h1',
      'host_key': 'always',
    });
    expect(connect['error'], 'invalid_arguments');
    expect(f.connects, 0);
  });

  test('host_connect with host_key returns the connected session', () async {
    final f = _Fixture(
      keys: const [_Key(_jumpKey, host: 'jump.example'), _Key(_targetKey)],
    );
    final opened = await f.call('host_connect', {
      'host_id': 'h1',
      'host_key': 'accept_new',
    });
    final session = (opened['sessions'] as List).single as Map;
    expect(session['state'], 'connected');
    expect(opened['pending'], isFalse);
    expect(
      [for (final key in opened['host_keys_trusted'] as List) (key as Map)['fingerprint']],
      [_jumpKey, _targetKey],
    );
    expect(
      summarizeResult('host_connect', opened),
      'trusted 2 new host keys $_jumpKey, $_targetKey · opened',
    );
  });

  test('host_connect with a fingerprint stops at a key that differs',
      () async {
    final f = _Fixture(
      keys: const [_Key(_jumpKey, host: 'jump.example'), _Key(_targetKey)],
    );
    final opened = await f.call('host_connect', {
      'host_id': 'h1',
      'host_key': _jumpKey,
    });
    final session = (opened['sessions'] as List).single as Map;
    expect(session['state'], 'waiting');
    final prompt = session['prompt'] as Map;
    expect(prompt['fingerprint'], _targetKey);
    // The session itself says how its question is answered.
    expect(
      prompt['answer_with'],
      allOf(
        contains('session_id: "t1"'),
        contains('prompt_id: "${prompt['id']}"'),
        contains('nobody has to click'),
      ),
    );
    expect((opened['host_keys_trusted'] as List).single, containsPair('fingerprint', _jumpKey));
  });

  test('host_key ask: host_connect answers nothing', () async {
    final f = _Fixture();
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    expect(((opened['sessions'] as List).single as Map)['state'], 'waiting');
    expect(opened.containsKey('host_keys_trusted'), isFalse);
    expect(opened.containsKey('host_key_notice'), isFalse);
    expect(f.tabs.single.progress.question, isNotNull);
  });

  test('without host_key a new key is trusted and the result says so', () async {
    final f = _Fixture(
      keys: const [_Key(_jumpKey, host: 'jump.example'), _Key(_targetKey)],
    );
    final opened = await f.call('host_connect', {'host_id': 'h1'});
    expect(((opened['sessions'] as List).single as Map)['state'], 'connected');
    expect(
      [for (final key in opened['host_keys_trusted'] as List) (key as Map)['fingerprint']],
      [_jumpKey, _targetKey],
    );
    expect(
      opened['host_key_notice'],
      allOf(
        contains('Trusted 2 new SSH host keys on first connection'),
        contains('jump.example'),
        contains(_jumpKey),
        contains(_targetKey),
        contains('host_key "ask"'),
      ),
    );
    final ran = await f.call('ssh_run', {'host': 'web-1', 'command': 'id'});
    expect(ran['exit_code'], 0);
    // The keys are trusted now: nothing new to report.
    expect(ran.containsKey('host_key_notice'), isFalse);
  });

  test('without host_key ssh_run trusts a new key and runs', () async {
    final f = _Fixture();
    final result = await f.call('ssh_run', {'host': 'web-1', 'command': 'id'});
    expect(result['exit_code'], 0);
    expect((result['host_keys_trusted'] as List).single, containsPair('fingerprint', _targetKey));
    expect(result['host_key_notice'], contains('Trusted a new SSH host key'));
  });

  test('taking write access away stops the answering', () async {
    final f = _Fixture(openDelay: const Duration(milliseconds: 150));
    final pending = f.call('ssh_run', {
      'host': 'web-1',
      'command': 'id',
      'host_key': 'accept_new',
    });
    // Reduced to read_only before the question is there.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    f.access = McpAccessMode.readOnly;
    final result = await pending;
    expect(result['error'], 'access_revoked');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(f.tabs.single.progress.question, isNotNull);
    expect(f.connection.commands, isEmpty);
  });
}
