// Target dispatcher: the server-terminated invariant (protocol §10.6), the
// device-link checks, tiers and requester authorization (design §7.13).
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/core/inbound_dispatcher.dart';
import 'package:aterm_client/remote_access/core/link_connection.dart';
import 'package:aterm_client/remote_access/core/link_frames.dart';
import 'package:aterm_client/remote_access/core/requester_policy.dart';
import 'package:aterm_client/remote_access/core/server_grant_book.dart';
import 'package:aterm_client/remote_access/core/settings_store.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_pin_file.dart';
import 'support/fakes.dart';

class _Policy implements RemoteDispatchPolicy {
  @override
  bool accepting = true;
  @override
  bool sessionSync = true;
  @override
  Set<String> features = {
    RemoteFeature.egress,
    RemoteFeature.console,
    RemoteFeature.serial,
    RemoteFeature.attachTerminal,
    RemoteFeature.attachDesktop,
  };
  final denied = <String>{};
  @override
  int deviceChannelCount = 0;

  @override
  bool isDenied(String deviceId) => denied.contains(deviceId);

  @override
  RemoteRequesterDescription describe(String deviceId) =>
      (name: deviceId, platform: 'linux', keyFingerprint: 'SHA256:x');
}

/// The test side of one target link: plays the server endpoint or a
/// scripted requester device.
class _Peer {
  late MemorySocket socket;
  late RemoteLinkConnection connection;
  late String linkId;
  int _seq = 0;
  FakeCipher? cipher;
  final frames = <LinkFrame>[];
  final _arrivals = StreamController<LinkFrame>.broadcast();

  static Future<_Peer> open({
    required String terminator,
    String requester = 'dev-b',
  }) async {
    final peer = _Peer()..linkId = fakeUuid();
    var first = true;
    final connecting = RemoteLinkConnection.connect(
      connector: (uri, {insecure}) async {
        final (client, server) = MemorySocket.pair('link');
        peer.socket = server;
        server.stream.listen((message) {
          if (first) {
            first = false;
            return;
          }
          final frame = decodeLinkFrame(message! as List<int>);
          peer.frames.add(frame);
          peer._arrivals.add(frame);
        });
        return client;
      },
      uri: Uri.parse('wss://server.test/remote/v1/link'),
      insecure: null,
      ticket: fakeTicket(),
      role: RemoteLinkRole.target,
      linkId: peer.linkId,
      expectedPeerDeviceId: requester,
      expectedTerminator: terminator,
    );
    await pump();
    peer.socket.sendText(
      jsonEncode({
        'type': 'linked',
        'link_id': peer.linkId,
        'role': 'target',
        'terminator': terminator,
        'peer': {
          'device_id': requester,
          'instance_id': null,
          'kind': terminator == 'server' ? 'server' : 'device',
        },
        'max_frame_body': LinkLimits.maxBody,
      }),
    );
    peer.connection = await connecting;
    return peer;
  }

  void send(int type, int channel, List<int> body) {
    final header = encodeLinkHeader(type, channel, _seq++);
    final sealed = cipher != null && type != LinkFrameType.hello
        ? cipher!.seal(header, Uint8List.fromList(body))
        : body;
    socket.sendBytes(Uint8List.fromList([...header, ...sealed]));
  }

  void sendJson(int type, int channel, Map<String, Object?> body) =>
      send(type, channel, encodeJsonBody(body));

  void hello(Map<String, Object?> body) =>
      sendJson(LinkFrameType.hello, 0, body);

  Map<String, Object?> body(LinkFrame frame) {
    final bytes = cipher != null && frame.type != LinkFrameType.hello
        ? cipher!.open(frame.header, frame.body)
        : frame.body;
    return decodeJsonBody(bytes);
  }

  Future<LinkFrame> next(bool Function(LinkFrame frame) where) async {
    for (final frame in frames) {
      if (where(frame)) return frame;
    }
    return _arrivals.stream
        .firstWhere(where)
        .timeout(const Duration(seconds: 5));
  }

  Future<Map<String, Object?>> nextOf(int type, {int? channel}) async => body(
    await next(
      (frame) =>
          frame.type == type && (channel == null || frame.channel == channel),
    ),
  );

  Future<int?> get closed =>
      socket.whenClosed.timeout(const Duration(seconds: 5));

  /// Runs the fake requester handshake (support/fakes.dart).
  Future<Map<String, Object?>> handshake({
    String platform = 'linux',
    String? pin,
    String requester = 'dev-b',
    bool preview = false,
  }) async {
    hello({
      'msg': 'client_hello',
      'device_id': requester,
      'platform': platform,
      'link_id': linkId,
      if (preview) 'preview': true,
    });
    final targetHello = await nextOf(LinkFrameType.hello);
    if (targetHello['msg'] == 'reject') return targetHello;
    if (targetHello['auth'] == 'pin') {
      hello({'msg': 'pin_proof', 'pin': pin});
    }
    final second =
        targetHello['auth'] == 'none' || targetHello['auth'] == 'preview'
        ? targetHello
        : body(
            await next(
              (f) =>
                  f.type == LinkFrameType.hello &&
                  body(f)['msg'] != 'target_hello',
            ),
          );
    if (second['msg'] == 'reject') return second;
    hello({'msg': 'finished'});
    await next(
      (f) => f.type == LinkFrameType.hello && body(f)['msg'] == 'finished',
    );
    cipher = FakeCipher(linkId, requester: true);
    return targetHello;
  }
}

class _Rig {
  _Rig() {
    store = MemoryRemoteScopeStore.shared('scope-${fakeUuid()}', 'dev-a');
    suite = FakeSecuritySuite(fakeSecurityContext(), FakePinStore.memory());
    policyGate = RemoteRequesterPolicy(
      read: store.readSettings,
      update: store.updateSettings,
      prompt: (request) async {
        prompts.add(request);
        final handler = answer;
        return handler == null ? null : handler(request);
      },
    );
    dispatcher = RemoteInboundDispatcher(
      policy: policy,
      serverGrants: serverGrants,
      accountId: 'acc-1',
      selfDeviceId: 'dev-a',
      selfPlatform: 'linux',
    );
    suite.linkSecurity.grants.revoked.listen((id) {
      serverGrants.revokeGrant(id);
      dispatcher.grantEnded(id);
    });
  }

  late final MemoryRemoteScopeStore store;
  late final FakeSecuritySuite suite;
  late final RemoteRequesterPolicy policyGate;
  late final RemoteInboundDispatcher dispatcher;
  final policy = _Policy();
  final serverGrants = RemoteServerGrantBook();
  final prompts = <RemoteAllowRequest>[];
  Future<bool?> Function(RemoteAllowRequest request)? answer;

  Future<_Peer> link({
    String terminator = 'device',
    String requester = 'dev-b',
  }) async {
    final peer = await _Peer.open(terminator: terminator, requester: requester);
    unawaited(
      dispatcher.serve(
        peer.connection,
        security: suite.linkSecurity,
        gate: policyGate,
      ),
    );
    return peer;
  }

  /// A token issued for a Web requester's limited grant.
  ({String token, String grantId}) token({
    String requester = 'dev-b',
    String protocol = 'rdp',
  }) {
    final grantId = suite.linkSecurity.grants.issue(
      requester,
      RemoteRequesterTier.limited,
      web: true,
    );
    final issued = serverGrants.issue(
      grantId: grantId,
      requesterDeviceId: requester,
      protocol: protocol,
      host: '10.0.0.5',
      port: 3389,
    );
    return (token: issued.token, grantId: grantId);
  }

  Future<_Peer> serverLink({String? token, String requester = 'dev-b'}) async {
    final peer = await link(terminator: 'server', requester: requester);
    peer.hello({
      'msg': 'server_open',
      'v': 1,
      'link_id': peer.linkId,
      'token': token ?? fakeTicket(),
      'on_behalf_of': requester,
      'protocol': 'rdp',
    });
    return peer;
  }
}

Matcher _code(String code) =>
    isA<Map<String, Object?>>().having((body) => body['code'], 'code', code);

void main() {
  late _Rig rig;
  late EchoHandler egress;

  setUp(() {
    MemoryRemoteScopeStore.resetAll();
    rig = _Rig();
    egress = EchoHandler(RemoteChannelKind.egressTcp);
    rig.dispatcher.registerHandler(egress);
    for (final kind in [
      RemoteChannelKind.spawnConsole,
      RemoteChannelKind.attachTerminal,
      RemoteChannelKind.listSerialPorts,
      RemoteChannelKind.sessionEnd,
      RemoteChannelKind.attachFilesReserved,
    ]) {
      rig.dispatcher.registerHandler(EchoHandler(kind));
    }
  });

  group('server-terminated links', () {
    Future<_Peer> accepted() async {
      final issued = rig.token();
      final peer = await rig.serverLink(token: issued.token);
      final ok = await peer.nextOf(LinkFrameType.hello);
      expect(ok['msg'], 'server_ok');
      return peer;
    }

    test('server_open with a valid token, then one egress.tcp on '
        'channel 1 whose target comes from the token', () async {
      final issued = rig.token();
      final peer = await rig.serverLink(token: issued.token);
      expect((await peer.nextOf(LinkFrameType.hello))['msg'], 'server_ok');
      peer.sendJson(LinkFrameType.open, 1, {
        'kind': 'egress.tcp',
        'window': 65536,
        'host': '169.254.169.254',
        'port': 80,
      });
      final accept = await peer.nextOf(LinkFrameType.accept, channel: 1);
      expect(accept['window'], 65536);
      final open = egress.opens.single;
      expect(open.serverTerminated, isTrue);
      expect(open.grantId, issued.grantId);
      expect(open.serverGrant!.host, '10.0.0.5');
      expect(open.serverGrant!.port, 3389);
      expect(open.requesterPlatform, 'web');
      final grants = rig.suite.linkSecurity.grants;
      expect(grants.openLinks[issued.grantId], 1, reason: 'bridge counted');
      peer.sendJson(LinkFrameType.close, 1, {'code': 'eof'});
      await peer.closed;
      await pump();
      expect(grants.openLinks[issued.grantId], 0, reason: 'released');
    });

    for (final kind in [
      RemoteChannelKind.spawnConsole,
      RemoteChannelKind.attachTerminal,
      RemoteChannelKind.listSerialPorts,
      RemoteChannelKind.sessionEnd,
    ]) {
      test('$kind is rejected and the link closes', () async {
        final peer = await accepted();
        peer.sendJson(LinkFrameType.open, 1, {'kind': kind, 'window': 65536});
        expect(
          await peer.nextOf(LinkFrameType.reject, channel: 1),
          _code(RemoteErrorCode.unsupportedKind),
        );
        expect(
          await peer.nextOf(LinkFrameType.linkClose),
          _code(RemoteErrorCode.protocolError),
        );
        expect(await peer.closed, 4400);
      });
    }

    test('a second OPEN is rejected and closes the link', () async {
      final peer = await accepted();
      peer.sendJson(LinkFrameType.open, 1, {
        'kind': 'egress.tcp',
        'window': 65536,
      });
      await peer.nextOf(LinkFrameType.accept, channel: 1);
      peer.sendJson(LinkFrameType.open, 3, {
        'kind': 'egress.tcp',
        'window': 65536,
      });
      expect(
        await peer.nextOf(LinkFrameType.reject, channel: 3),
        _code(RemoteErrorCode.unsupportedKind),
      );
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.protocolError),
      );
      expect(await peer.closed, 4400);
      expect(egress.opens, hasLength(1));
    });

    test('a channel-0 server_grant.request closes the link', () async {
      final peer = await accepted();
      peer.sendJson(LinkFrameType.ctrl, 0, {
        't': 'server_grant.request',
        'protocol': 'rdp',
        'host': 'x',
        'port': 1,
      });
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.protocolError),
      );
      expect(await peer.closed, 4400);
      expect(rig.serverGrants.outstanding, 0);
    });

    test('a client_hello after server_ok closes the link', () async {
      final peer = await accepted();
      peer.hello({'msg': 'client_hello', 'device_id': 'dev-b'});
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.protocolError),
      );
      expect(await peer.closed, 4400);
    });

    test('a second server_open after server_ok closes the link', () async {
      final peer = await accepted();
      peer.hello({'msg': 'server_open', 'v': 1});
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.protocolError),
      );
      expect(await peer.closed, 4400);
    });

    test('a client_hello first is refused', () async {
      final peer = await rig.link(terminator: 'server');
      peer.hello({
        'msg': 'client_hello',
        'device_id': 'dev-b',
        'platform': 'web',
        'link_id': peer.linkId,
      });
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.protocolError),
      );
      expect(await peer.closed, 4400);
    });

    test(
      'unknown, reused, foreign or wrong-protocol tokens are refused',
      () async {
        final unknown = await rig.serverLink(token: fakeTicket());
        expect(
          await unknown.nextOf(LinkFrameType.hello),
          _code(RemoteErrorCode.serverGrantInvalid),
        );
        expect(await unknown.closed, 4403);

        final issued = rig.token();
        final first = await rig.serverLink(token: issued.token);
        expect((await first.nextOf(LinkFrameType.hello))['msg'], 'server_ok');
        final replay = await rig.serverLink(token: issued.token);
        expect(
          await replay.nextOf(LinkFrameType.hello),
          _code(RemoteErrorCode.serverGrantInvalid),
        );

        final other = rig.token(requester: 'dev-c');
        final foreign = await rig.serverLink(token: other.token);
        expect(
          await foreign.nextOf(LinkFrameType.hello),
          _code(RemoteErrorCode.serverGrantInvalid),
        );

        final vnc = rig.token(protocol: 'vnc');
        final wrong = await rig.serverLink(token: vnc.token);
        expect(
          await wrong.nextOf(LinkFrameType.hello),
          _code(RemoteErrorCode.serverGrantInvalid),
        );
      },
    );

    test('revoking the token grant closes the bound link', () async {
      final issued = rig.token();
      final peer = await rig.serverLink(token: issued.token);
      expect((await peer.nextOf(LinkFrameType.hello))['msg'], 'server_ok');
      peer.sendJson(LinkFrameType.open, 1, {
        'kind': 'egress.tcp',
        'window': 65536,
      });
      await peer.nextOf(LinkFrameType.accept, channel: 1);
      rig.suite.linkSecurity.grants.revoke(issued.grantId);
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.grantRevoked),
      );
      expect(await peer.closed, 4403);
    });

    test('a denied requester cannot use an issued token', () async {
      final issued = rig.token();
      rig.policy.denied.add('dev-b');
      final peer = await rig.serverLink(token: issued.token);
      expect(
        await peer.nextOf(LinkFrameType.hello),
        _code(RemoteErrorCode.serverGrantInvalid),
      );
    });
  });

  group('device links', () {
    test('server_open on a device link is refused', () async {
      final peer = await rig.link();
      peer.hello({
        'msg': 'server_open',
        'v': 1,
        'link_id': peer.linkId,
        'token': fakeTicket(),
        'on_behalf_of': 'dev-b',
        'protocol': 'rdp',
      });
      expect(
        await peer.nextOf(LinkFrameType.hello),
        _code(RemoteErrorCode.protocolError),
      );
      expect(await peer.closed, 4400);
    });

    test('PIN off: an unknown (server-injected) device gets '
        'PEER_NOT_ALLOWED when no UI answers, and nothing is stored', () async {
      final peer = await rig.link(requester: 'dev-evil');
      final result = await peer.handshake(requester: 'dev-evil');
      expect(result, _code(RemoteErrorCode.peerNotAllowed));
      expect(await peer.closed, 4403);
      expect(rig.prompts, hasLength(1));
      final record = (await rig.store.readSettings()).requesters['dev-evil'];
      expect(record?.state, isNot(RemoteRequesterStateName.allowed));
      expect(record?.state, isNot(RemoteRequesterStateName.denied));
    });

    test('PIN off: an unanswered prompt times out after 60 s '
        '(fake clock) with PEER_NOT_ALLOWED', () {
      fakeAsync((async) {
        final store = MemoryRemoteScopeStore.shared('fa-${fakeUuid()}', 'a');
        final gate = RemoteRequesterPolicy(
          read: store.readSettings,
          update: store.updateSettings,
          prompt: (_) => Completer<bool?>().future,
        );
        bool? answer = true;
        var done = false;
        gate
            .approve(
              const RemoteAllowRequest(
                deviceId: 'dev-evil',
                deviceName: 'x',
                platform: 'linux',
                keyFingerprint: 'SHA256:x',
              ),
            )
            .then((value) {
              answer = value;
              done = true;
            });
        async.elapse(const Duration(seconds: 59));
        expect(done, isFalse);
        async.elapse(const Duration(seconds: 2));
        expect(done, isTrue);
        expect(answer, isNull);
        late RemoteSettingsData settings;
        store.readSettings().then((value) => settings = value);
        async.flushMicrotasks();
        expect(settings.requesters, isEmpty);
      });
    });

    test('Allow persists; the next handshake gets auth none', () async {
      rig.answer = (_) async => true;
      final first = await rig.link();
      final hello = await first.handshake();
      expect(hello['auth'], 'approval');
      expect(
        (await rig.store.readSettings()).requesters['dev-b']?.state,
        RemoteRequesterStateName.allowed,
      );
      rig.answer = null;
      final second = await rig.link();
      final again = await second.handshake();
      expect(again['auth'], 'none');
      expect(rig.prompts, hasLength(1));
    });

    test('a denied device reconnecting gets PEER_DENIED before any '
        'prompt', () async {
      await rig.store.updateSettings(
        (s) => s.copyWith(
          requesters: {
            'dev-b': const RemoteRequesterRecord(
              state: RemoteRequesterStateName.denied,
            ),
          },
        ),
      );
      rig.policy.denied.add('dev-b');
      final peer = await rig.link();
      peer.hello({
        'msg': 'client_hello',
        'device_id': 'dev-b',
        'platform': 'linux',
        'link_id': peer.linkId,
      });
      expect(
        await peer.nextOf(LinkFrameType.hello),
        _code(RemoteErrorCode.peerDenied),
      );
      expect(await peer.closed, 4403);
      expect(rig.prompts, isEmpty);
    });

    test('a denied device that the gate would allow still fails at '
        'auth none (gate decision)', () async {
      await rig.store.updateSettings(
        (s) => s.copyWith(
          requesters: {
            'dev-b': const RemoteRequesterRecord(
              state: RemoteRequesterStateName.denied,
            ),
          },
        ),
      );
      final peer = await rig.link();
      final result = await peer.handshake();
      expect(result, _code(RemoteErrorCode.peerDenied));
    });

    test('one approval prompt per requester; others share it', () async {
      final release = Completer<bool?>();
      rig.answer = (_) => release.future;
      final a = await rig.link();
      final b = await rig.link();
      final first = a.handshake();
      final second = b.handshake();
      await pump(50);
      expect(rig.prompts, hasLength(1));
      release.complete(true);
      expect((await first)['auth'], 'approval');
      expect((await second)['auth'], 'approval');
    });

    group('limited (Web) grants', () {
      Future<_Peer> webLink() async {
        await rig.suite.pinStore.update(
          (r) => r.copyWith(enabled: true, pin: '123456'),
        );
        final peer = await rig.link();
        final hello = await peer.handshake(platform: 'web', pin: '123456');
        expect(hello['tier'], 'limited');
        return peer;
      }

      test('cannot open spawn.console or session.end', () async {
        final peer = await webLink();
        peer.sendJson(LinkFrameType.open, 1, {
          'kind': 'spawn.console',
          'window': 65536,
        });
        expect(
          await peer.nextOf(LinkFrameType.reject, channel: 1),
          _code(RemoteErrorCode.featureOff),
        );
        peer.sendJson(LinkFrameType.open, 3, {
          'kind': 'session.end',
          'window': 65536,
          'session_id': fakeUuid(),
        });
        expect(
          await peer.nextOf(LinkFrameType.reject, channel: 3),
          _code(RemoteErrorCode.featureOff),
        );
      });

      test('cannot attach in control mode or take control', () async {
        final peer = await webLink();
        peer.sendJson(LinkFrameType.open, 1, {
          'kind': 'attach.terminal',
          'window': 65536,
          'mode': 'control',
        });
        expect(
          await peer.nextOf(LinkFrameType.reject, channel: 1),
          _code(RemoteErrorCode.featureOff),
        );
        peer.sendJson(LinkFrameType.open, 3, {
          'kind': 'attach.terminal',
          'window': 65536,
          'mode': 'view',
        });
        await peer.nextOf(LinkFrameType.accept, channel: 3);
        peer.sendJson(LinkFrameType.ctrl, 3, {
          't': 'control',
          'action': 'request',
        });
        final answer = await peer.nextOf(LinkFrameType.ctrl, channel: 3);
        expect(answer['state'], 'denied');
        expect(answer['code'], RemoteErrorCode.featureOff);
      });

      test('no CTRL grant is sent to a Web requester', () async {
        final peer = await webLink();
        await pump();
        expect(
          peer.frames.where(
            (f) => f.type == LinkFrameType.ctrl && f.channel == 0,
          ),
          isEmpty,
        );
      });

      test('server_grant.request issues a one-use token', () async {
        final peer = await webLink();
        peer.sendJson(LinkFrameType.ctrl, 0, {
          't': 'server_grant.request',
          'protocol': 'rdp',
          'host': '10.0.0.9',
          'port': 3389,
        });
        final grant = await peer.nextOf(LinkFrameType.ctrl, channel: 0);
        expect(grant['t'], 'server_grant');
        expect(isRemoteTicketForTest(grant['token']), isTrue);
        peer.sendJson(LinkFrameType.ctrl, 0, {
          't': 'server_grant.request',
          'protocol': 'rdp',
          'host': '169.254.169.254',
          'port': 80,
        });
        final denied = await peer.next(
          (f) =>
              f.type == LinkFrameType.ctrl &&
              peer.body(f)['t'] == 'server_grant.denied',
        );
        expect(peer.body(denied)['code'], RemoteErrorCode.targetForbidden);
      });
    });

    group('preview links (design §7.8a)', () {
      Future<_Peer> previewLink() async {
        await rig.suite.pinStore.update(
          (r) => r.copyWith(enabled: true, pin: '123456'),
        );
        final full = await rig.link();
        expect((await full.handshake(pin: '123456'))['tier'], 'strong');
        final peer = await rig.link();
        final hello = await peer.handshake(preview: true);
        expect(hello['tier'], 'preview');
        return peer;
      }

      test('need one full handshake first and never ask on this device', () async {
        await rig.suite.pinStore.update(
          (r) => r.copyWith(enabled: true, pin: '123456'),
        );
        final peer = await rig.link();
        expect(
          await peer.handshake(preview: true),
          _code(RemoteErrorCode.previewNotAllowed),
        );
        expect(rig.prompts, isEmpty);
      });

      test('only attach in view mode and never take control', () async {
        final peer = await previewLink();
        await pump();
        // No resumable grant is offered.
        expect(
          peer.frames.where(
            (f) => f.type == LinkFrameType.ctrl && f.channel == 0,
          ),
          isEmpty,
        );
        for (final (channel, open) in [
          (1, {'kind': 'spawn.console', 'window': 65536}),
          (3, {'kind': 'egress.tcp', 'window': 65536, 'host': 'h', 'port': 22}),
          (5, {'kind': 'attach.terminal', 'window': 65536, 'mode': 'control'}),
          (
            7,
            {'kind': 'session.end', 'window': 65536, 'session_id': fakeUuid()},
          ),
        ]) {
          peer.sendJson(LinkFrameType.open, channel, open);
          expect(
            await peer.nextOf(LinkFrameType.reject, channel: channel),
            _code(RemoteErrorCode.featureOff),
          );
        }
        peer.sendJson(LinkFrameType.open, 9, {
          'kind': 'attach.terminal',
          'window': 65536,
          'mode': 'view',
        });
        await peer.nextOf(LinkFrameType.accept, channel: 9);
        peer.sendJson(LinkFrameType.ctrl, 9, {
          't': 'control',
          'action': 'request',
        });
        final answer = await peer.nextOf(LinkFrameType.ctrl, channel: 9);
        expect(answer['state'], 'denied');
        expect(answer['code'], RemoteErrorCode.featureOff);
      });
    });

    test('a strong (native, PIN) grant gets a CTRL grant; a native '
        'requester may not ask for server grants', () async {
      await rig.suite.pinStore.update(
        (r) => r.copyWith(enabled: true, pin: '123456'),
      );
      final peer = await rig.link();
      final hello = await peer.handshake(pin: '123456');
      expect(hello['tier'], 'strong');
      final grant = await peer.nextOf(LinkFrameType.ctrl, channel: 0);
      expect(grant['t'], 'grant');
      expect(grant['idle_ttl'], 1800);
      peer.sendJson(LinkFrameType.ctrl, 0, {
        't': 'server_grant.request',
        'protocol': 'rdp',
        'host': '10.0.0.9',
        'port': 3389,
      });
      final denied = await peer.next(
        (f) =>
            f.type == LinkFrameType.ctrl &&
            peer.body(f)['t'] == 'server_grant.denied',
      );
      expect(peer.body(denied)['code'], RemoteErrorCode.featureOff);
    });

    test('unregistered and reserved kinds get UNSUPPORTED_KIND', () async {
      rig.answer = (_) async => true;
      final peer = await rig.link();
      await peer.handshake();
      peer.sendJson(LinkFrameType.open, 1, {
        'kind': 'attach.files',
        'window': 65536,
      });
      expect(
        await peer.nextOf(LinkFrameType.reject, channel: 1),
        _code(RemoteErrorCode.unsupportedKind),
      );
      peer.sendJson(LinkFrameType.open, 3, {
        'kind': 'future.kind',
        'window': 65536,
      });
      expect(
        await peer.nextOf(LinkFrameType.reject, channel: 3),
        _code(RemoteErrorCode.unsupportedKind),
      );
    });

    test('Remote Access off at OPEN time rejects; Session Sync off '
        'rejects attach; the device channel cap applies', () async {
      rig.answer = (_) async => true;
      final peer = await rig.link();
      await peer.handshake();
      rig.policy.sessionSync = false;
      peer.sendJson(LinkFrameType.open, 1, {
        'kind': 'attach.terminal',
        'window': 65536,
        'mode': 'view',
      });
      expect(
        await peer.nextOf(LinkFrameType.reject, channel: 1),
        _code(RemoteErrorCode.featureOff),
      );
      rig.policy.deviceChannelCount = 64;
      peer.sendJson(LinkFrameType.open, 3, {
        'kind': 'egress.tcp',
        'window': 65536,
      });
      expect(
        await peer.nextOf(LinkFrameType.reject, channel: 3),
        _code(RemoteErrorCode.channelLimit),
      );
      rig.policy
        ..deviceChannelCount = 0
        ..accepting = false;
      peer.sendJson(LinkFrameType.open, 5, {
        'kind': 'egress.tcp',
        'window': 65536,
      });
      expect(
        await peer.nextOf(LinkFrameType.reject, channel: 5),
        _code(RemoteErrorCode.remoteAccessOff),
      );
    });

    test('every OPEN carries the link grant id', () async {
      rig.answer = (_) async => true;
      final peer = await rig.link();
      await peer.handshake();
      peer.sendJson(LinkFrameType.open, 1, {
        'kind': 'egress.tcp',
        'window': 65536,
        'host': 'h',
        'port': 22,
      });
      await peer.nextOf(LinkFrameType.accept, channel: 1);
      final open = egress.opens.single;
      expect(open.grantId, isNotEmpty);
      final grants = rig.suite.linkSecurity.grants;
      expect(grants.openLinks[open.grantId], 1);
      rig.dispatcher.disconnect(peer.linkId);
      await peer.closed;
      await pump();
      expect(grants.openLinks[open.grantId], 0, reason: 'linkClosed called');
      expect(
        rig.suite.linkSecurity.grants.isValid(open.grantId, 'dev-b'),
        true,
      );
      expect(open.serverTerminated, isFalse);
    });

    test('closeAll sends CTRL revoked and LINK_CLOSE', () async {
      rig.answer = (_) async => true;
      final peer = await rig.link();
      await peer.handshake();
      rig.dispatcher.closeAll(RemoteErrorCode.remoteAccessOff);
      final revoked = await peer.next(
        (f) => f.type == LinkFrameType.ctrl && peer.body(f)['t'] == 'revoked',
      );
      expect(peer.body(revoked)['code'], RemoteErrorCode.remoteAccessOff);
      expect(
        await peer.nextOf(LinkFrameType.linkClose),
        _code(RemoteErrorCode.remoteAccessOff),
      );
      expect(await peer.closed, 4403);
    });
  });
}

bool isRemoteTicketForTest(Object? value) =>
    value is String && RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value);
