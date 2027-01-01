// spawn.session target handler (protocol §14.8, design §7.7a): checks and
// refusals, the attachment in control mode, the state/prompt relay, answers,
// retries and reattach. The app side is a fake.
import 'package:aterm_client/remote_access/attach/spawn_session.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_handler.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/crypto/advert_signer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/attach_fakes.dart';

const _vault = '11111111-1111-4111-8111-111111111111';

class _Spawned extends ChangeNotifier implements RemoteSpawnedSession {
  _Spawned(this.requester);

  final String requester;
  @override
  RemoteSpawnedState state = RemoteSpawnedState.connecting;
  @override
  String? error;
  @override
  String? reason;
  @override
  RemoteSpawnPrompt? prompt;
  final answers = <(String, bool, bool, List<String>?)>[];
  int retries = 0;

  void set({
    RemoteSpawnedState? state,
    RemoteSpawnPrompt? prompt,
    bool clearPrompt = false,
    String? error,
  }) {
    if (state != null) this.state = state;
    if (prompt != null || clearPrompt) this.prompt = prompt;
    this.error = error;
    notifyListeners();
  }

  @override
  bool answer(
    String id, {
    bool approve = false,
    bool confirmDangerous = false,
    List<String>? responses,
  }) {
    final open = prompt;
    if (open == null || open.id != id) return false;
    if (approve && open.dangerous && !confirmDangerous) return false;
    answers.add((id, approve, confirmDangerous, responses));
    set(clearPrompt: true);
    return true;
  }

  @override
  void retry() => retries++;
}

class _SpawnHost implements RemoteSessionSpawnHost {
  _SpawnHost(this.attach);

  final FakeAttachHost attach;
  final requests = <RemoteHostSpawnRequest>[];
  final sessions = <String, _Spawned>{};
  Object? error;
  int _next = 0;

  @override
  Future<String> openSpawnedHost(RemoteHostSpawnRequest request) async {
    requests.add(request);
    final failure = error;
    if (failure != null) throw failure;
    final id = 'tab-${_next++}';
    attach.add(FakeSession(id, protocol: request.protocol));
    sessions[id] = _Spawned(request.spawnedBy);
    return id;
  }

  @override
  RemoteSpawnedSession? spawnedSession(String sessionId, String requester) {
    final session = sessions[sessionId];
    if (session == null || session.requester != requester) return null;
    if (attach.terminal(sessionId) == null) return null;
    return session;
  }

  @override
  int openedCount(String requester) => sessions.entries
      .where(
        (e) => e.value.requester == requester && attach.terminal(e.key) != null,
      )
      .length;
}

Map<String, Object?> _open({
  String vaultId = _vault,
  String hostId = 'host-1',
  String protocol = 'ssh',
  String? sessionId,
  Object? columns = 100,
  Object? rows = 30,
}) => {
  'kind': RemoteChannelKind.spawnSession,
  'vault_id': vaultId,
  'host_id': hostId,
  'protocol': protocol,
  'columns': columns,
  'rows': rows,
  'session_id': ?sessionId,
  'window': 262144,
};

Matcher _code(String code) =>
    throwsA(isA<RemoteAccessException>().having((e) => e.code, 'code', code));

void main() {
  late FakeAttachHost host;
  late RemoteTerminalAttachments attachments;
  late _SpawnHost spawns;
  late SpawnSessionHandler handler;

  setUp(() {
    host = FakeAttachHost();
    attachments = RemoteTerminalAttachments(host: host);
    spawns = _SpawnHost(host);
    handler = SpawnSessionHandler(attachments, spawns, maxOpen: 2);
  });

  tearDown(() => attachments.dispose());

  test('kind and feature', () {
    expect(handler.kind, 'spawn.session');
    expect(RemoteFeature.spawnSession, 'spawn_session');
    expect(
      RemoteAdvert.knownFeatures.contains(RemoteFeature.spawnSession),
      isTrue,
    );
  });

  group('refusals', () {
    test('never on a server-terminated link', () {
      expect(
        handler.accept(inboundOpen(_open(), serverTerminated: true)),
        _code(RemoteErrorCode.unsupportedKind),
      );
    });

    test('never for a limited (Web) grant', () {
      expect(
        handler.accept(inboundOpen(_open(), tier: RemoteRequesterTier.limited)),
        _code(RemoteErrorCode.featureOff),
      );
      expect(spawns.requests, isEmpty);
    });

    for (final (name, open) in [
      ('a vault id that is no UUID', _open(vaultId: 'vault')),
      ('no host id', _open(hostId: '')),
      ('another protocol', _open(protocol: 'rdp')),
      ('a bad size', _open(columns: 0)),
      ('a bad session id', _open(sessionId: '')),
    ]) {
      test('PROTOCOL_ERROR for $name', () {
        expect(
          handler.accept(inboundOpen(open)),
          _code(RemoteErrorCode.protocolError),
        );
        expect(spawns.requests, isEmpty);
      });
    }

    test('the app\'s HOST_NOT_FOUND / HOST_UNAVAILABLE go into the REJECT', () {
      spawns.error = const RemoteAccessException(RemoteErrorCode.hostNotFound);
      expect(
        handler.accept(inboundOpen(_open())),
        _code(RemoteErrorCode.hostNotFound),
      );
      spawns.error = const RemoteAccessException(
        RemoteErrorCode.hostUnavailable,
      );
      expect(
        handler.accept(inboundOpen(_open())),
        _code(RemoteErrorCode.hostUnavailable),
      );
    });

    test('CHANNEL_LIMIT once a requester has its open tabs; another '
        'requester is not counted', () async {
      await handler.accept(inboundOpen(_open()));
      await handler.accept(inboundOpen(_open()));
      expect(
        handler.accept(inboundOpen(_open())),
        _code(RemoteErrorCode.channelLimit),
      );
      await handler.accept(inboundOpen(_open(), requester: 'dev-d'));
      // A's user closes one: there is room again.
      await host.closeSession('tab-0');
      await handler.accept(inboundOpen(_open()));
    });
  });

  test('opens the Host with the request, attaches in control mode with the '
      'requested size and reports the state', () async {
    final channel = await loopOpen(handler, _open(), requester: 'dev-c');
    final request = spawns.requests.single;
    expect(request.spawnedBy, 'dev-c');
    expect(request.vaultId, _vault);
    expect(request.hostId, 'host-1');
    expect(request.protocol, RemoteSessionProtocol.ssh);
    expect((request.columns, request.rows), (100, 30));
    expect(channel.info['session_id'], 'tab-0');
    expect(channel.info['state'], 'connecting');
    expect(channel.info['reattached'], isFalse);
    expect(channel.info['controller'], 'you');
    expect(host.sessions['tab-0']!.resizes.last, (100, 30));
    // Never marked as a spawned session: the tab is the target's own.
    expect(attachments.spawnedBy('tab-0'), isNull);
    expect(attachments.viewerDevices('tab-0'), {'dev-c'});
    await channel.close(RemoteAttachCloseCode.detached);
  });

  test('state and prompts travel to the requester; answers and retries '
      'come back; a prompt answered there is closed here', () async {
    final channel = await loopOpen(handler, _open(), requester: 'dev-c');
    final received = Received(channel);
    final session = spawns.sessions['tab-0']!;
    await pumpEventQueue();
    session.set(
      prompt: RemoteSpawnPrompt.hostKey(
        id: 'p1',
        host: 'alpha.example.test',
        port: 22,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:abc',
        revoked: false,
      ),
    );
    await pumpEventQueue();
    final prompt = received.controls.lastWhere((m) => m['t'] == 'prompt');
    expect(prompt, {
      't': 'prompt',
      'id': 'p1',
      'kind': 'ssh_host_key',
      'host': 'alpha.example.test',
      'port': 22,
      'key_type': 'ssh-ed25519',
      'fingerprint': 'SHA256:abc',
      'key_status': 'new',
    });
    await channel.sendControl(remoteSpawnAnswer('p1', approve: true));
    await pumpEventQueue();
    expect(session.answers.single, ('p1', true, false, null));
    expect(received.controls.last, {'t': 'prompt.closed', 'id': 'p1'});

    session.set(state: RemoteSpawnedState.failed, error: 'Auth failed');
    await pumpEventQueue();
    expect(received.controls.last, {
      't': 'state',
      'state': 'failed',
      'error': 'Auth failed',
    });
    await channel.sendControl(const {'t': 'retry'});
    await pumpEventQueue();
    expect(session.retries, 1);
    // The state is sent again so the requester does not stay "connecting".
    expect(received.controls.last['state'], 'failed');
    await channel.close(RemoteAttachCloseCode.detached);
    await received.cancel();
  });

  test('a revoked key needs confirm_dangerous; keyboard-interactive answers '
      'carry the responses', () async {
    final channel = await loopOpen(handler, _open(), requester: 'dev-c');
    final session = spawns.sessions['tab-0']!;
    session.set(
      prompt: RemoteSpawnPrompt.hostKey(
        id: 'p1',
        host: 'alpha.example.test',
        port: 22,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:abc',
        revoked: true,
      ),
    );
    await pumpEventQueue();
    await channel.sendControl(remoteSpawnAnswer('p1', approve: true));
    await pumpEventQueue();
    expect(session.answers, isEmpty, reason: 'not confirmed');
    await channel.sendControl(
      remoteSpawnAnswer('p1', approve: true, confirmDangerous: true),
    );
    await pumpEventQueue();
    expect(session.answers.single, ('p1', true, true, null));

    session.set(
      prompt: RemoteSpawnPrompt.userInfo(
        id: 'p2',
        name: '',
        instruction: 'One-time code',
        prompts: const [(text: 'Password: ', echo: false)],
      ),
    );
    await pumpEventQueue();
    await channel.sendControl(
      remoteSpawnAnswer('p2', userInfo: true, responses: const ['secret']),
    );
    await pumpEventQueue();
    final (id, _, _, responses) = session.answers.last;
    expect(id, 'p2');
    expect(responses, ['secret']);
    await channel.close(RemoteAttachCloseCode.detached);
  });

  test('closing on the requester only detaches: the tab stays; a reattach '
      'finds it again, from that requester only', () async {
    final first = await loopOpen(handler, _open(), requester: 'dev-c');
    await first.close(RemoteAttachCloseCode.detached);
    await pumpEventQueue();
    expect(host.closedSessions, isEmpty);
    expect(host.sessions, contains('tab-0'));

    final again = await loopOpen(
      handler,
      _open(sessionId: 'tab-0'),
      requester: 'dev-c',
    );
    expect(again.info['session_id'], 'tab-0');
    expect(again.info['reattached'], isTrue);
    expect(spawns.requests, hasLength(1), reason: 'nothing opened again');
    await again.close(RemoteAttachCloseCode.detached);

    // Another device cannot reattach to it through spawn.session.
    final other = await loopOpen(
      handler,
      _open(sessionId: 'tab-0'),
      requester: 'dev-d',
    );
    expect(other.info['session_id'], 'tab-1');
    expect(other.info['reattached'], isFalse);
    await other.close(RemoteAttachCloseCode.detached);

    // Gone on the target: a reattach opens the Host again.
    await host.closeSession('tab-0');
    final reopened = await loopOpen(
      handler,
      _open(sessionId: 'tab-0'),
      requester: 'dev-c',
    );
    expect(reopened.info['session_id'], 'tab-2');
    await reopened.close(RemoteAttachCloseCode.detached);
  });

  test('the target closing its tab ends the viewer with ended', () async {
    final channel = await loopOpen(handler, _open(), requester: 'dev-c');
    await host.closeSession('tab-0');
    expect(await channel.done, RemoteAttachCloseCode.ended);
  });

  group('prompt wire format', () {
    test('host key round trip, legacy algorithms and offline', () {
      final prompt = RemoteSpawnPrompt.hostKey(
        id: 'p9',
        host: 'h.example.test',
        port: 2222,
        algorithm: 'ssh-rsa',
        fingerprint: 'SHA256:x',
        revoked: true,
        legacyAlgorithms: const ['ssh-rsa'],
        offline: true,
      );
      final parsed = RemoteSpawnPrompt.parse(prompt.toMessage())!;
      expect(parsed.kind, RemoteSpawnPromptKind.sshHostKey);
      expect(parsed.dangerous, isTrue);
      expect(parsed.port, 2222);
      expect(parsed.legacyAlgorithms, ['ssh-rsa']);
      expect(parsed.offline, isTrue);
    });

    test('a changed key carries the saved ones and needs confirmation', () {
      final message = RemoteSpawnPrompt.hostKey(
        id: 'p9',
        host: 'h.example.test',
        port: 22,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:new',
        revoked: false,
        changed: true,
        savedKeys: const [(algorithm: 'ssh-rsa', fingerprint: 'SHA256:old')],
      ).toMessage();
      expect(message['key_status'], 'changed');
      final parsed = RemoteSpawnPrompt.parse(message)!;
      expect(parsed.changed, isTrue);
      expect(parsed.revoked, isFalse);
      expect(parsed.dangerous, isTrue);
      expect(parsed.savedKeys, [
        (algorithm: 'ssh-rsa', fingerprint: 'SHA256:old'),
      ]);
      expect(
        RemoteSpawnPrompt.parse({
          ...message,
          'known_keys': ['SHA256:old'],
        }),
        isNull,
      );
    });

    test('unknown kinds read as other; malformed prompts are dropped', () {
      expect(
        RemoteSpawnPrompt.parse({'t': 'prompt', 'id': 'x', 'kind': 'new'})!
            .kind,
        RemoteSpawnPromptKind.other,
      );
      expect(
        RemoteSpawnPrompt.parse({
          't': 'prompt',
          'id': 'x',
          'kind': 'ssh_host_key',
          'host': 'h',
          'port': 0,
          'key_type': 'k',
          'fingerprint': 'f',
          'key_status': 'new',
        }),
        isNull,
      );
      expect(
        RemoteSpawnPrompt.parse({
          't': 'prompt',
          'id': 'x',
          'kind': 'ssh_user_info',
          'name': '',
          'instruction': '',
          'prompts': [
            for (var i = 0; i < 9; i++) {'text': 'p', 'echo': false},
          ],
        }),
        isNull,
      );
    });

    test('answers fit the limits', () {
      expect(remoteSpawnResponsesFit(const ['a']), isTrue);
      expect(remoteSpawnResponsesFit(['a' * 1025]), isFalse);
      expect(remoteSpawnResponsesFit(List.filled(9, 'a')), isFalse);
    });
  });
}
