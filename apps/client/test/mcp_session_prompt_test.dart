// Session prompts over MCP: a tab's pending question (SSH host key, RDP
// certificate) is described in the session JSON, answered with
// session_answer_prompt, and never holds host_connect until somebody clicks.
import 'dart:async';

import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_call_summary.dart';
import 'package:aterm_client/mcp/mcp_prompts.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(
  id: 'h1',
  name: 'web-1',
  address: 'web1.example',
  username: 'deploy',
);
const _other = HostRecord(id: 'h2', name: 'db', address: 'db.example');

/// What a host key review asks, as the shells hand it to ConnectProgress.
class _KeyRequest {
  const _KeyRequest(this.fingerprint, {this.revoked = false});
  final String fingerprint;
  final bool revoked;
}

class _Tab {
  _Tab(this.id, this.host);
  final String id;
  final HostRecord host;
  final progress = ConnectProgress();
  String state = 'connecting';
  String? error;
  bool closed = false;
  bool dialog = false;
  DesktopSession? desktop;
}

/// A workspace whose connections ask the questions given in [keys], one
/// after another (a jump host and its target), like the real shells do.
class _Fixture {
  _Fixture({this.keys = const [_KeyRequest('SHA256:first')]});

  final List<_KeyRequest> keys;
  final tabs = <_Tab>[];
  var access = <String, McpAccessMode>{
    'h1': McpAccessMode.readWrite,
    'h2': McpAccessMode.readWrite,
  };
  var connects = 0;

  late final workspace = McpWorkspace(
    scope: () => 'fixture',
    describe: () => const {'mode': 'fixture'},
    hosts: () => const [_host, _other],
    sessions: () => [
      for (final tab in tabs)
        McpSession(
          id: tab.id,
          name: tab.host.name,
          kind: tab.desktop == null ? 'ssh' : 'rdp',
          hostId: tab.host.id,
          state: tab.desktop?.state ?? tab.state,
          isAlive: () => !tab.closed,
          focus: () {},
          close: () async => tab.closed = true,
          input: (_) {},
          prompt: () =>
              mcpConnectPrompt(tab.progress, (question, answer) {
                final request = question.request;
                return request is _KeyRequest
                    ? mcpSshHostKeyPrompt(
                        question: question,
                        host: tab.host.address,
                        port: tab.host.port,
                        algorithm: 'ssh-ed25519',
                        fingerprint: request.fingerprint,
                        previouslyRevoked: request.revoked,
                        answer: answer,
                      )
                    : null;
              }) ??
              mcpRdpCertificatePrompt(tab.desktop),
          dialogOpen: () => tab.dialog,
          error: () => tab.error,
        ),
    ],
    connect: _connect,
    openConsole: () async {},
  );

  Future<void> _connect(HostRecord host) async {
    final tab = _Tab('t${++connects}', host);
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

  Future<Map<String, Object?>> call(
    String name, [
    Map<String, dynamic> args = const {},
  ]) {
    mcpTools.firstWhere((t) => t.name == name).validate(args);
    return McpToolRunner(
      workspace,
      access: (id) => id == null
          ? McpAccessMode.denied
          : access[id] ?? McpAccessMode.denied,
    ).call(name, args, McpCallContext(() {}));
  }
}

Future<String> _code(Future<Object?> call) async {
  try {
    await call;
  } on McpToolException catch (error) {
    return error.code;
  }
  return 'ok';
}

Map<String, Object?> _session(Map<String, Object?> result) =>
    ((result['sessions'] as List?)?.single ?? result['session']) as Map<String, Object?>;

void main() {
  test('host_connect returns a waiting session instead of blocking', () async {
    final f = _Fixture();
    final watch = Stopwatch()..start();
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    // Nobody answered: without this the call would run into its deadline.
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    final session = _session(opened);
    expect(session['state'], 'waiting');
    expect(opened['pending'], isFalse);
    final prompt = session['prompt'] as Map;
    expect(prompt['kind'], 'ssh_host_key');
    expect(prompt['host'], 'web1.example');
    expect(prompt['port'], 22);
    expect(prompt['key_type'], 'ssh-ed25519');
    expect(prompt['fingerprint'], 'SHA256:first');
    expect(prompt['key_status'], 'new');
    expect(prompt['changed'], isFalse);
    expect(prompt['dangerous'], isFalse);
    expect(prompt.containsKey('warning'), isFalse);
    expect(prompt['id'], isNotEmpty);

    // The same facts through the read tools.
    final listed = await f.call('sessions_list');
    expect(((listed['items'] as List).single as Map)['prompt'], prompt);
    final waited = await f.call('session_wait', {'session_id': 't1'});
    expect(waited['timed_out'], isFalse);
    expect(_session(waited)['state'], 'waiting');

    final answered = await f.call('session_answer_prompt', {
      'session_id': 't1',
      'prompt_id': prompt['id'],
      'approve': true,
    });
    expect(answered['answered'], 'approved');
    expect((answered['prompt'] as Map)['fingerprint'], 'SHA256:first');
    expect(_session(answered)['state'], 'connected');
    expect(_session(answered).containsKey('prompt'), isFalse);
    expect(answered['timed_out'], isFalse);
    expect(
      summarizeResult('session_answer_prompt', answered),
      'approved host key SHA256:first (new)',
    );
  });

  test('wait_seconds bounds host_connect; session_wait picks it up', () async {
    final f = _Fixture(keys: const []);
    // A connection that takes longer than the caller waits.
    final slow = Completer<void>();
    final workspace = McpWorkspace(
      scope: f.workspace.scope,
      describe: f.workspace.describe,
      hosts: f.workspace.hosts,
      sessions: f.workspace.sessions,
      connect: (host) async {
        final tab = _Tab('slow', host);
        f.tabs.add(tab);
        await slow.future;
        tab.state = 'connected';
      },
      openConsole: () async {},
    );
    Future<Map<String, Object?>> call(String name, Map<String, dynamic> args) =>
        McpToolRunner(
          workspace,
          access: (id) => McpAccessMode.readWrite,
        ).call(name, args, McpCallContext(() {}));

    final opened = await call('host_connect', {'host_id': 'h1', 'wait_seconds': 0, 'host_key': 'ask'});
    expect(opened['pending'], isTrue);
    expect(_session(opened)['state'], 'connecting');
    expect(summarizeResult('host_connect', opened), 'connecting');

    final early = await call('session_wait', {'session_id': 'slow', 'wait_seconds': 0});
    expect(early['timed_out'], isTrue);

    // The wait ends as soon as the tab is connected, not at its limit.
    final waiting = call('session_wait', {'session_id': 'slow', 'wait_seconds': 30});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    slow.complete();
    final done = await waiting;
    expect(done['timed_out'], isFalse);
    expect(_session(done)['state'], 'connected');
    expect(done['waited_ms'], lessThan(5000));
  });

  test('an answer may arrive while host_connect is still waiting', () async {
    final f = _Fixture();
    final connecting = f.call('host_connect', {'host_id': 'h1', 'wait_seconds': 30, 'host_key': 'ask'});
    // The first call returns at the question; a client that had not waited
    // for it could answer just the same.
    final opened = await connecting;
    final id = ((_session(opened)['prompt']) as Map)['id'];
    final waiter = f.call('session_wait', {'session_id': 't1', 'wait_seconds': 30});
    final answered = f.call('session_answer_prompt', {
      'session_id': 't1',
      'prompt_id': id,
      'approve': true,
    });
    expect(_session(await answered)['state'], 'connected');
    expect((await waiter)['timed_out'], isFalse);
  });

  test('rejecting ends the attempt; the reason is reported', () async {
    final f = _Fixture();
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    final id = (_session(opened)['prompt'] as Map)['id'];
    final answered = await f.call('session_answer_prompt', {
      'session_id': 't1',
      'prompt_id': id,
      'approve': false,
    });
    expect(answered['answered'], 'rejected');
    final session = _session(answered);
    expect(session['state'], 'failed');
    expect(session['error'], 'The SSH host key was rejected.');
    expect(
      summarizeResult('session_answer_prompt', answered),
      'rejected host key SHA256:first (new)',
    );
  });

  test('a stale answer never reaches a newer question', () async {
    final f = _Fixture(
      keys: const [_KeyRequest('SHA256:jump'), _KeyRequest('SHA256:target')],
    );
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    final first = (_session(opened)['prompt'] as Map)['id'] as String;

    // The jump host's key is approved; the target's key is asked next.
    final next = await f.call('session_answer_prompt', {
      'session_id': 't1',
      'prompt_id': first,
      'approve': true,
    });
    final second = _session(next)['prompt'] as Map;
    expect(_session(next)['state'], 'waiting');
    expect(second['fingerprint'], 'SHA256:target');
    expect(second['id'], isNot(first));

    // The old ID answers nothing: the target key is still being asked.
    expect(
      await _code(
        f.call('session_answer_prompt', {
          'session_id': 't1',
          'prompt_id': first,
          'approve': true,
        }),
      ),
      'prompt_changed',
    );
    expect(f.tabs.single.progress.question, isNotNull);
    expect(f.tabs.single.state, 'connecting');

    await f.call('session_answer_prompt', {
      'session_id': 't1',
      'prompt_id': second['id'],
      'approve': true,
    });
    expect(f.tabs.single.state, 'connected');
    // Nothing left to answer.
    expect(
      await _code(
        f.call('session_answer_prompt', {
          'session_id': 't1',
          'prompt_id': second['id'],
          'approve': true,
        }),
      ),
      'no_prompt',
    );
  });

  test('a question the user answered first is not answered again', () async {
    final f = _Fixture();
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    final id = (_session(opened)['prompt'] as Map)['id'];
    // The user clicks Reject in the pane.
    final tab = f.tabs.single;
    tab.progress.answer(tab.progress.question!, false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      await _code(
        f.call('session_answer_prompt', {
          'session_id': 't1',
          'prompt_id': id,
          'approve': true,
        }),
      ),
      'no_prompt',
    );
    expect(tab.state, 'failed');
  });

  test('answering needs read_write; seeing the prompt needs read', () async {
    final f = _Fixture();
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    final id = (_session(opened)['prompt'] as Map)['id'];

    f.access = {'h1': McpAccessMode.readOnly};
    final listed = await f.call('sessions_list');
    expect(((listed['items'] as List).single as Map)['state'], 'waiting');
    expect(
      (await f.call('session_wait', {'session_id': 't1'}))['timed_out'],
      isFalse,
    );
    expect(
      await _code(
        f.call('session_answer_prompt', {
          'session_id': 't1',
          'prompt_id': id,
          'approve': true,
        }),
      ),
      'read_only',
    );
    expect(f.tabs.single.progress.question, isNotNull);

    f.access = {'h1': McpAccessMode.denied};
    expect((await f.call('sessions_list'))['items'], isEmpty);
    for (final tool in ['session_wait', 'session_answer_prompt']) {
      expect(
        await _code(
          f.call(tool, {
            'session_id': 't1',
            if (tool == 'session_answer_prompt') ...{
              'prompt_id': id,
              'approve': true,
            },
          }),
        ),
        'session_unavailable',
        reason: tool,
      );
    }
    expect(f.tabs.single.progress.question, isNotNull);
    // Opening a tab on a read-only or denied machine is refused as before.
    f.access = {'h1': McpAccessMode.readOnly};
    expect(await _code(f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'})), 'read_only');
    f.access = {};
    expect(
      await _code(f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'})),
      'host_unavailable',
    );
  });

  test('a revoked key is dangerous and needs an explicit confirmation', () async {
    final f = _Fixture(keys: const [_KeyRequest('SHA256:old', revoked: true)]);
    final opened = await f.call('host_connect', {'host_id': 'h1', 'host_key': 'ask'});
    final prompt = _session(opened)['prompt'] as Map;
    expect(prompt['key_status'], 'revoked');
    expect(prompt['dangerous'], isTrue);
    expect(prompt['warning'], contains('REVOKED'));

    Future<Map<String, Object?>> approve({bool confirm = false}) =>
        f.call('session_answer_prompt', {
          'session_id': 't1',
          'prompt_id': prompt['id'],
          'approve': true,
          if (confirm) 'confirm_dangerous': true,
        });
    try {
      await approve();
      fail('approved without confirmation');
    } on McpToolException catch (error) {
      expect(error.code, 'confirmation_required');
      expect(error.message, contains('REVOKED'));
      expect(error.message, contains('confirm_dangerous'));
    }
    expect(f.tabs.single.progress.question, isNotNull);

    final answered = await approve(confirm: true);
    expect(_session(answered)['state'], 'connected');
    expect(
      summarizeResult('session_answer_prompt', answered),
      'approved host key SHA256:old (REVOKED BEFORE)',
    );
  });

  test('a changed RDP certificate says so unmistakably', () async {
    final f = _Fixture();
    final desktop = DesktopSession();
    addTearDown(desktop.dispose);
    const host = HostRecord(
      id: 'h2',
      name: 'desk',
      address: 'desk.example',
      port: 3389,
      protocol: HostProtocol.rdp,
      rdpCertificateSha256: 'aa:old',
    );
    final request = RdpCertificateRequest(host: host, sha256: 'bb:new');
    desktop
      ..certificateRequest = request
      ..state = 'certificate';
    f.tabs.add(_Tab('rdp', host)..desktop = desktop);

    final listed = await f.call('sessions_list');
    final session = (listed['items'] as List).single as Map;
    expect(session['state'], 'waiting');
    final prompt = session['prompt'] as Map;
    expect(prompt['kind'], 'rdp_certificate');
    expect(prompt['key_status'], 'changed');
    expect(prompt['changed'], isTrue);
    expect(prompt['fingerprint'], 'bb:new');
    expect(prompt['known_fingerprint'], 'aa:old');
    expect(prompt['dangerous'], isTrue);
    expect(prompt['warning'], contains('CERTIFICATE CHANGED'));

    expect(
      await _code(
        f.call('session_answer_prompt', {
          'session_id': 'rdp',
          'prompt_id': prompt['id'],
          'approve': true,
        }),
      ),
      'confirmation_required',
    );
    // This fixture cannot save certificates: the answer fails and the
    // question stays open.
    expect(
      await _code(
        f.call('session_answer_prompt', {
          'session_id': 'rdp',
          'prompt_id': prompt['id'],
          'approve': true,
          'confirm_dangerous': true,
        }),
      ),
      'prompt_failed',
    );
    expect(desktop.certificateRequest, same(request));

    final rejected = await f.call('session_answer_prompt', {
      'session_id': 'rdp',
      'prompt_id': prompt['id'],
      'approve': false,
      'wait_seconds': 0,
    });
    expect(rejected['answered'], 'rejected');
    expect(desktop.certificateRequest, isNull);
    expect(
      summarizeResult('session_answer_prompt', rejected),
      'rejected RDP certificate bb:new (CHANGED)',
    );

    // A first-seen certificate is an ordinary question.
    final fresh = DesktopSession();
    addTearDown(fresh.dispose);
    fresh.certificateRequest = RdpCertificateRequest(
      host: const HostRecord(
        id: 'h2',
        name: 'desk',
        address: 'desk.example',
        protocol: HostProtocol.rdp,
      ),
      sha256: 'cc:first',
    );
    final first = mcpRdpCertificatePrompt(fresh)!.toJson();
    expect(first['key_status'], 'new');
    expect(first['changed'], isFalse);
    expect(first['dangerous'], isFalse);
  });

  test('a request type nobody describes is still reported and answerable', () async {
    final f = _Fixture();
    final tab = _Tab('t9', _host);
    f.tabs.add(tab);
    final answer = tab.progress.ask(Object());
    final listed = await f.call('sessions_list');
    final prompt = ((listed['items'] as List).single as Map)['prompt'] as Map;
    expect(prompt['kind'], 'other');
    await f.call('session_answer_prompt', {
      'session_id': 't9',
      'prompt_id': prompt['id'],
      'approve': false,
      'wait_seconds': 0,
    });
    expect(await answer, isFalse);
  });

  test('a dialog over the pane ends the wait and is reported', () async {
    final f = _Fixture(keys: const []);
    final tab = _Tab('t1', _host);
    f.tabs.add(tab);
    final waiting = f.call('session_wait', {'session_id': 't1', 'wait_seconds': 30});
    await Future<void>.delayed(const Duration(milliseconds: 80));
    tab.dialog = true;
    final result = await waiting;
    expect(result['timed_out'], isFalse);
    expect(_session(result)['state'], 'connecting');
    expect(_session(result)['dialog_open'], isTrue);
  });

  test('a session that closes ends the wait with session_unavailable', () async {
    final f = _Fixture(keys: const []);
    final tab = _Tab('t1', _host);
    f.tabs.add(tab);
    final waiting = _code(
      f.call('session_wait', {'session_id': 't1', 'wait_seconds': 30}),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    tab.closed = true;
    expect(await waiting, 'session_unavailable');
  });

  test('no tab and no error is still connection_not_opened', () async {
    final workspace = McpWorkspace(
      scope: () => 'fixture',
      describe: () => const {},
      hosts: () => const [_host],
      sessions: () => const [],
      connect: (_) async {},
      openConsole: () async {},
    );
    expect(
      await _code(
        McpToolRunner(
          workspace,
          access: (_) => McpAccessMode.readWrite,
        ).call('host_connect', {'host_id': 'h1'}, McpCallContext(() {})),
      ),
      'connection_not_opened',
    );
  });

  test('prompt IDs are stable per question and never reused', () {
    final a = Object(), b = Object();
    expect(McpPromptIds.of(a), McpPromptIds.of(a));
    expect(McpPromptIds.of(a), isNot(McpPromptIds.of(b)));
  });
}
