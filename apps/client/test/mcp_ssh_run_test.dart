import 'dart:async';
import 'dart:convert';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_protocol.dart';
import 'package:aterm_client/mcp/mcp_runs.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

int _nextId = 1;

Map<String, Object?> _call(
  String tool, [
  Map<String, Object?> args = const {},
  Object? id,
]) => {
  'jsonrpc': '2.0',
  'id': id ?? _nextId++,
  'method': 'tools/call',
  'params': {'name': tool, 'arguments': args},
};

Map<String, dynamic> _content(McpReply reply) =>
    ((reply.body!['result'] as Map)['structuredContent'] as Map)
        .cast<String, dynamic>();

/// Commands starting with `slow` print `step 1`, then run until
/// [finish] or cancellation; everything else ends at once.
class _Connection implements SshConnection {
  final commands = <String>[];
  final watches = <String, SshExecWatch>{};
  final _gates = <String, Completer<SshExecResult>>{};
  List<int>? stdin;
  Duration? timeout;
  String printed = 'out\n';

  void emit(String command, String text, {bool stderr = false}) =>
      watches[command]!.onOutput(utf8.encode(text), stderr: stderr);

  void finish(String command, {int exitCode = 0}) => _gates[command]!.complete(
    SshExecResult(
      stdout: '',
      stderr: '',
      exitCode: exitCode,
      exitSignal: null,
    ),
  );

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
    stdin = stdinData;
    this.timeout = timeout;
    final watch = cancellation is SshExecWatch ? cancellation : null;
    if (command.startsWith('slow')) {
      watches[command] = watch!;
      watch.onOutput(utf8.encode('step 1\n'), stderr: false);
      final gate = _gates[command] = Completer<SshExecResult>();
      unawaited(
        cancellation.whenCancelled.then((_) {
          if (!gate.isCompleted) {
            gate.complete(
              const SshExecResult(
                stdout: '',
                stderr: '',
                exitCode: null,
                exitSignal: null,
                cancelled: true,
              ),
            );
          }
        }),
      );
      return gate.future;
    }
    watch?.onOutput(utf8.encode(printed), stderr: false);
    if (command == 'false') {
      watch?.onOutput(utf8.encode('oops\n'), stderr: true);
    }
    return SshExecResult(
      stdout: printed,
      stderr: command == 'false' ? 'oops\n' : '',
      exitCode: command == 'false' ? 1 : 0,
      exitSignal: null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  final access = <String, McpAccessMode>{
    'web': McpAccessMode.readWrite,
    'db': McpAccessMode.readWrite,
    'db2': McpAccessMode.readWrite,
    'desk': McpAccessMode.readWrite,
    'ro': McpAccessMode.readOnly,
  };
  final terminal = Terminal(maxLines: 4000);
  final connection = _Connection();
  final input = <String>[];
  final connects = <String>[];

  /// Sessions by host id; `web` is connected from the start.
  late final sessions = <String, McpSession>{'web': _session('web')};

  /// What opening a host does: by default nothing.
  void Function(HostRecord host)? onConnect;

  McpSession _session(String host, {String state = 'connected'}) => McpSession(
    id: 's-$host',
    name: host,
    kind: 'ssh',
    hostId: host,
    state: state,
    isAlive: () => true,
    focus: () {},
    close: () async {},
    input: input.add,
    terminal: host == 'web' ? terminal : Terminal(),
    connection: state == 'connected' ? connection : null,
  );

  late final workspace = McpWorkspace(
    scope: () => 'fixture:one',
    describe: () => {'mode': 'fixture'},
    hosts: () => const [
      HostRecord(
        id: 'web',
        name: 'Web-1',
        address: '10.0.0.5',
        username: 'root',
      ),
      HostRecord(id: 'db', name: 'db', address: '10.0.0.6', port: 2222),
      HostRecord(id: 'db2', name: 'DB', address: '10.0.0.7'),
      HostRecord(
        id: 'desk',
        name: 'desk',
        address: '10.0.0.8',
        protocol: HostProtocol.rdp,
      ),
      HostRecord(id: 'ro', name: 'readonly', address: '10.0.0.9'),
      HostRecord(id: 'hidden', name: 'hidden', address: '10.0.0.10'),
    ],
    sessions: () => sessions.values.toList(),
    connect: (host) async {
      connects.add(host.id);
      onConnect?.call(host);
    },
    openConsole: () async {},
  );
  late final protocol = McpProtocol(
    workspace: workspace,
    validateAccess: () {},
    access: (host) => access[host] ?? McpAccessMode.denied,
  );

  Future<Map<String, dynamic>> call(
    String tool, [
    Map<String, Object?> args = const {},
  ]) async => _content(await protocol.handle(_call(tool, args)));

  List<String> get screen => [
    for (var i = 0; i < terminal.buffer.lines.length; i++)
      terminal.buffer.lines[i].getText().trimRight(),
  ].where((line) => line.isNotEmpty).toList();
}

void main() {
  setUp(() => McpToolRunner.connectWait = const Duration(milliseconds: 400));
  tearDown(
    () => McpToolRunner.connectWait = const Duration(seconds: 25),
  );

  test('batch preserves order, checks permissions and handles aliases once', () async {
    final h = _Harness();
    h.sessions['db'] = h._session('db');
    final result = await h.call('ssh_run_many', {
      'hosts': ['web', 'hidden', 'ro', '10.0.0.5', 'db'],
      'command': 'false',
    });
    final rows = (result['results'] as List).cast<Map>();
    expect(rows.map((row) => row['error']),
        [null, 'host_unavailable', 'read_only', 'duplicate_host', null]);
    expect(rows.first['exit_code'], 1);
    expect(rows.last['stderr'], 'oops\n');
    expect(h.connection.commands, ['false', 'false']);
  });

  test('runs a command on a host named like `ssh host command`', () async {
    final h = _Harness();
    h.terminal.write(r'root@web:~# ');
    final result = await h.call('ssh_run', {
      'host': 'web-1',
      'command': 'false',
      'stdin': 'input',
    });
    expect(result['running'], false);
    expect(result['exit_code'], 1);
    expect(result['stdout'], 'out\n');
    expect(result['stderr'], 'oops\n');
    // Standard output and standard error together, in arrival order.
    expect(result['output'], 'out\noops\n');
    expect(result['session_id'], 's-web');
    expect(result['host_id'], 'web');
    expect(result, isNot(contains('truncated')));
    expect(h.connection.commands, ['false']);
    expect(utf8.decode(h.connection.stdin!), 'input');
    expect(h.connection.timeout, const Duration(seconds: 120));
    // The open connection was used; nothing was opened or typed.
    expect(h.connects, isEmpty);
    expect(h.input, isEmpty);
    // Shown as the shell would have shown it.
    expect(h.screen, [r'root@web:~# false', 'out', 'oops', r'root@web:~#']);
  });

  test('a host is found by id, name, address, user@address or address:port',
      () async {
    final h = _Harness();
    for (final host in ['web', 'WEB-1', '10.0.0.5', 'root@10.0.0.5']) {
      expect((await h.call('ssh_run', {'host': host, 'command': 'true'}))
          ['exit_code'], 0, reason: host);
    }
    h.sessions['db'] = h._session('db');
    expect(
      (await h.call('ssh_run', {'host': '10.0.0.6:2222', 'command': 'true'}))
          ['host_id'],
      'db',
    );
    // An open session works too.
    expect(
      (await h.call('ssh_run', {'session_id': 's-db', 'command': 'true'}))
          ['host_id'],
      'db',
    );
  });

  test('says what is wrong with the host instead of guessing', () async {
    final h = _Harness();
    Future<Map<String, dynamic>> run(Map<String, Object?> args) =>
        h.call('ssh_run', {'command': 'true', ...args});

    final ambiguous = await run({'host': 'Db'});
    expect(ambiguous['error'], 'ambiguous_host');
    expect(ambiguous['message'], allOf(contains('db ('), contains('db2 (')));
    expect((await run({'host': 'nowhere'}))['error'], 'host_unavailable');
    // A machine the policy hides does not exist.
    expect((await run({'host': 'hidden'}))['error'], 'host_unavailable');
    expect((await run({'host': 'desk'}))['error'], 'ssh_required');
    expect((await run({'host': 'readonly'}))['error'], 'read_only');
    expect((await run({}))['error'], 'invalid_arguments');
    expect(
      (await run({'host': 'web', 'session_id': 's-web'}))['error'],
      'invalid_arguments',
    );
    expect(h.connection.commands, isEmpty);
    expect(h.connects, isEmpty);
  });

  test('opens the host first when it is not connected', () async {
    final h = _Harness();
    h.onConnect = (host) {
      h.sessions[host.id] = h._session(host.id, state: 'connecting');
      Timer(const Duration(milliseconds: 150), () {
        h.sessions[host.id] = h._session(host.id);
      });
    };
    final result = await h.call('ssh_run', {'host': 'db2', 'command': 'true'});
    expect(h.connects, ['db2']);
    expect(result['exit_code'], 0);
    expect(result['session_id'], 's-db2');
  });

  test('a host that does not connect in time is reported; nothing runs',
      () async {
    final h = _Harness();
    h.onConnect = (host) =>
        h.sessions[host.id] = h._session(host.id, state: 'connecting');
    final waiting = await h.call('ssh_run', {'host': 'db2', 'command': 'true'});
    expect(waiting['error'], 'connecting');
    expect(waiting['message'], contains('s-db2'));

    h.sessions.remove('db2');
    h.onConnect = (host) =>
        h.sessions[host.id] = h._session(host.id, state: 'failed');
    final failed = await h.call('ssh_run', {'host': 'db2', 'command': 'true'});
    expect(failed['error'], 'connection_not_opened');
    expect(failed['message'], contains('failed'));

    h.sessions.remove('db2');
    h.onConnect = null;
    final none = await h.call('ssh_run', {'host': 'db2', 'command': 'true'});
    expect(none['error'], 'connection_not_opened');
    expect(h.connection.commands, isEmpty);
  });

  test('a host that asks a question is reported at once, with how to answer',
      () async {
    McpToolRunner.connectWait = const Duration(seconds: 20);
    final h = _Harness();
    final answers = <bool>[];
    McpSessionPrompt? open;
    h.onConnect = (host) {
      open = McpSessionPrompt(
        id: 'q1',
        kind: 'ssh_host_key',
        details: const {'fingerprint': 'SHA256:abc'},
        answer: (approve) async {
          answers.add(approve);
          open = null;
          h.sessions[host.id] = h._session(host.id);
          return true;
        },
      );
      h.sessions[host.id] = McpSession(
        id: 's-${host.id}',
        name: host.id,
        kind: 'ssh',
        hostId: host.id,
        state: 'connecting',
        isAlive: () => true,
        focus: () {},
        close: () async {},
        input: (_) {},
        prompt: () => open,
      );
    };
    final clock = Stopwatch()..start();
    final asked = await h.call('ssh_run', {'host': 'db2', 'command': 'true'});
    // Not after the whole connection wait: the question will not go away.
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    expect(asked['error'], 'answer_required');
    expect(asked['session_id'], 's-db2');
    expect((asked['prompt'] as Map)['id'], 'q1');
    expect(
      asked['message'],
      allOf(
        contains('s-db2'),
        contains('SHA256:abc'),
        contains('prompt_id: "q1"'),
        contains('session_answer_prompt'),
      ),
    );
    expect(h.connection.commands, isEmpty);

    // Answered through MCP, the same call then runs.
    final answered = await h.call('session_answer_prompt', {
      'session_id': 's-db2',
      'prompt_id': 'q1',
      'approve': true,
    });
    expect(answered['answered'], 'approved');
    expect(answers, [true]);
    final result = await h.call('ssh_run', {'host': 'db2', 'command': 'true'});
    expect(result['exit_code'], 0);
    expect(h.connects, ['db2']);
  });

  test('a long command returns, is read on and ends', () async {
    final h = _Harness();
    h.terminal.write(r'# ');
    final started = await h.call('ssh_run', {
      'host': 'web',
      'command': 'slow build',
      'wait_seconds': 0,
    });
    expect(started['running'], true);
    expect(started['output'], 'step 1\n');
    expect(started, isNot(contains('exit_code')));
    final id = started['run_id'] as String;
    // Not in the terminal before it is complete.
    expect(h.screen, ['#']);

    h.connection.emit('slow build', 'step 2\n');
    h.connection.emit('slow build', 'warning\n', stderr: true);
    final more = await h.call('ssh_run_output', {
      'run_id': id,
      'wait_seconds': 0,
    });
    expect(more['running'], true);
    // Only what is new.
    expect(more['output'], 'step 2\nwarning\n');

    // A read that waits returns as soon as the command ends.
    final waiting = h.call('ssh_run_output', {'run_id': id, 'wait_seconds': 30});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    h.connection.emit('slow build', 'done\n');
    h.connection.finish('slow build', exitCode: 3);
    final ended = await waiting.timeout(const Duration(seconds: 5));
    expect(ended['running'], false);
    expect(ended['exit_code'], 3);
    expect(ended['output'], 'done\n');
    expect(h.screen, [
      '# slow build',
      'step 1',
      'step 2',
      'warning',
      'done',
      '#',
    ]);
    // Still readable afterwards, with nothing new.
    final again = await h.call('ssh_run_output', {'run_id': id});
    expect(again['output'], '');
    expect(again['exit_code'], 3);
  });

  test('a running command can be stopped', () async {
    final h = _Harness();
    final started = await h.call('ssh_run', {
      'host': 'web',
      'command': 'slow tail',
      'wait_seconds': 0,
    });
    final stopped = await h.call('ssh_run_kill', {'run_id': started['run_id']});
    expect(stopped['stopped'], true);
    expect(stopped['running'], false);
    expect(stopped['cancelled'], true);
    expect(
      (await h.call('ssh_run_kill', {'run_id': 'nope'}))['error'],
      'run_unavailable',
    );
    expect(
      (await h.call('ssh_run_output', {'run_id': 'nope'}))['error'],
      'run_unavailable',
    );
  });

  test('commands run side by side and hold nothing else up', () async {
    final h = _Harness();
    h.sessions['db2'] = h._session('db2');
    final results = await Future.wait([
      h.call('ssh_run', {'host': 'web', 'command': 'slow a', 'wait_seconds': 0}),
      h.call('ssh_run', {'host': 'web', 'command': 'slow b', 'wait_seconds': 0}),
      h.call('ssh_run', {'host': 'db2', 'command': 'slow c', 'wait_seconds': 0}),
    ]);
    expect(results.map((r) => r['running']), everyElement(true));
    expect(h.protocol.runs.running, 3);
    // Typing into the terminal of the same host is not "busy".
    expect(
      (await h.call('terminal_write', {'session_id': 's-web', 'text': 'x'}))
          ['sent'],
      true,
    );
    h.protocol.close();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.protocol.runs.running, 0);
  });

  test('taking access away stops the command', () async {
    final h = _Harness();
    final started = await h.call('ssh_run', {
      'host': 'web',
      'command': 'slow job',
      'wait_seconds': 0,
    });
    h.access['web'] = McpAccessMode.readOnly;
    h.protocol.revalidate();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final after = await h.call('ssh_run_output', {'run_id': started['run_id']});
    expect(after['running'], false);
    expect(after['cancelled'], true);
    // Stopping needs read_write; a hidden machine's command does not exist.
    expect(
      (await h.call('ssh_run_kill', {'run_id': started['run_id']}))['error'],
      'read_only',
    );
    h.access['web'] = McpAccessMode.denied;
    expect(
      (await h.call('ssh_run_output', {'run_id': started['run_id']}))['error'],
      'run_unavailable',
    );
  });

  test('a client that cancels the first call takes the command along',
      () async {
    final h = _Harness();
    final pending = h.protocol.handle(
      _call('ssh_run', {'host': 'web', 'command': 'slow x'}, 'call-1'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.protocol.runs.running, 1);
    await h.protocol.handle({
      'jsonrpc': '2.0',
      'method': 'notifications/cancelled',
      'params': {'requestId': 'call-1'},
    });
    expect(_content(await pending)['error'], 'cancelled');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.protocol.runs.running, 0);
  });

  test('long output keeps its start and its end', () async {
    final h = _Harness();
    h.connection.printed = [for (var i = 0; i < 2000; i++) 'line $i'].join('\n');
    final result = await h.call('ssh_run', {
      'host': 'web',
      'command': 'seq',
      'max_output_chars': 1000,
    });
    final output = result['output'] as String;
    expect(result['truncated'], true);
    expect(result['omitted_chars'], h.connection.printed.length - 1000);
    expect(output, startsWith('line 0\nline 1\n'));
    expect(output, endsWith('line 1999'));
    expect(output, contains('characters omitted'));
  });

  test('unread output is bounded and says what was lost', () {
    final output = McpRunOutput();
    final chunk = 'x' * 1000;
    for (var i = 0; i < 1200; i++) {
      output.add(chunk);
    }
    expect(output.end, 1200 * 1000);
    expect(output.end - output.first, lessThanOrEqualTo(McpRunOutput.retained));
    final piece = output.since(0);
    expect(piece.missed, output.first);
    expect(piece.text.length, output.end - output.first);
    expect(output.since(output.end - 10).text, 'x' * 10);
    expect(mcpElide('abcdef', 10).omitted, 0);
  });
}
