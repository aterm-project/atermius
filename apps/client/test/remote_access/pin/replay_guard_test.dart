// client_hello replay guard and handshake rate limits (design §7.11,
// protocol §10.1 steps 8-10).
import 'dart:convert';

import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/crypto/codec.dart';
import 'package:aterm_client/remote_access/pin/pin_store.dart';
import 'package:aterm_client/remote_access/pin/replay_guard.dart';
import 'package:aterm_client/remote_access/storage/scope.dart';
import 'package:aterm_client/remote_access/storage/scope_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../crypto/support/harness.dart';

void main() {
  late SodiumSumo sodium;
  late TestClock clock;
  late MemoryRemoteScopeStore store;

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
  });

  setUp(() {
    clock = TestClock();
    store = MemoryRemoteScopeStore();
  });

  RemoteReplayGuard guard([String instance = 'instance-1']) =>
      RemoteReplayGuard(
        store: RemotePinStore(
          files: MemoryRemoteScopeFiles(store),
          scope: RemoteAccessScope(
            serverSpaceId: testServerSpace,
            accountId: testAccountId,
            deviceId: testTargetId,
          ),
          secrets: MemoryRemoteDeviceSecrets(),
          sodium: sodium,
        ),
        instanceId: instance,
        clock: clock.call,
      );

  var counter = 0;
  String nonce() => RemoteCodec.b64u(fill(counter++ & 0xff));
  String link() => uuidN(0x1000 + counter++);

  Future<String?> admit(
    RemoteReplayGuard g, {
    String device = testRequesterId,
    String? withNonce,
    String? linkId,
    bool continuing = false,
    bool denied = false,
    bool preview = false,
  }) async => (await g.admit(
    requesterDeviceId: device,
    nonce: withNonce ?? nonce(),
    linkId: linkId ?? link(),
    continuingLink: continuing,
    denied: denied,
    preview: preview,
  ))?.code;

  test('previews (design §7.8a) have a budget of their own: many '
      'thumbnails never use up the real handshakes of a requester', () async {
    final g = guard();
    for (var i = 0; i < RemoteReplayGuard.maxPreviewsPerRequesterPerMinute; i++) {
      final id = link();
      expect(await admit(g, linkId: id, preview: true), isNull);
      await g.release(id);
    }
    expect(
      await admit(g, preview: true),
      RemoteErrorCode.handshakeRateLimited,
    );
    for (var i = 0; i < RemoteReplayGuard.maxPerRequesterPerMinute; i++) {
      final id = link();
      expect(await admit(g, linkId: id), isNull, reason: 'real handshake $i');
      await g.release(id);
    }
    expect(await admit(g), RemoteErrorCode.handshakeRateLimited);
    // A denied requester is still refused in preview mode.
    expect(
      await admit(g, device: uuidN(0x78), preview: true, denied: true),
      RemoteErrorCode.peerDenied,
    );
  });

  test('a nonce is accepted once per requester for 15 minutes', () async {
    final g = guard();
    final n = nonce();
    expect(await admit(g, withNonce: n), isNull);
    expect(await admit(g, withNonce: n), RemoteErrorCode.helloReplayed);
    // Another instance of the device shares the guard.
    expect(
      await admit(guard('instance-2'), withNonce: n),
      RemoteErrorCode.helloReplayed,
    );
    // Another requester may use the same bytes.
    expect(await admit(g, withNonce: n, device: uuidN(0x77)), isNull);
    clock.advance(const Duration(minutes: 15));
    expect(await admit(g, withNonce: n), isNull);
  });

  test('a link id belongs to the first link that used it', () async {
    final g = guard();
    final id = link();
    expect(await admit(g, linkId: id), isNull);
    // The same link continues with a fresh nonce.
    expect(await admit(g, linkId: id, continuing: true), isNull);
    // A new link (a replayed offer) may not reuse it.
    expect(
      await admit(guard('instance-2'), linkId: id),
      RemoteErrorCode.helloReplayed,
    );
  });

  test(
    'the deny list is applied after the replay check and records it',
    () async {
      final g = guard();
      final n = nonce();
      expect(
        await admit(g, withNonce: n, denied: true),
        RemoteErrorCode.peerDenied,
      );
      expect(
        await admit(g, withNonce: n, denied: true),
        RemoteErrorCode.helloReplayed,
      );
    },
  );

  test('at most 10 handshakes in flight across instances', () async {
    final a = guard();
    final b = guard('instance-2');
    final links = <String>[];
    for (var i = 0; i < 10; i++) {
      final id = link();
      links.add(id);
      expect(
        await admit(i.isEven ? a : b, device: uuidN(0x300 + i), linkId: id),
        isNull,
      );
    }
    final refused = await a.admit(
      requesterDeviceId: uuidN(0x400),
      nonce: nonce(),
      linkId: link(),
      continuingLink: false,
      denied: false,
    );
    expect(refused!.code, RemoteErrorCode.handshakeRateLimited);
    expect(refused.retryAfter, isNotNull);
    await a.release(links[0]);
    expect(await admit(a, device: uuidN(0x401)), isNull);
    // A crashed instance's entries expire on their own.
    clock.advance(RemoteReplayGuard.inFlightTtl);
    expect(await admit(a, device: uuidN(0x402)), isNull);
  });

  test('30 handshakes per minute in total and 10 per requester', () async {
    final g = guard();
    for (var i = 0; i < 10; i++) {
      final id = link();
      expect(await admit(g, linkId: id), isNull);
      await g.release(id);
    }
    final limited = await g.admit(
      requesterDeviceId: testRequesterId,
      nonce: nonce(),
      linkId: link(),
      continuingLink: false,
      denied: false,
    );
    expect(limited!.code, RemoteErrorCode.handshakeRateLimited);
    expect(limited.retryAfter, const Duration(seconds: 60));
    for (var i = 0; i < 20; i++) {
      final id = link();
      expect(await admit(g, device: uuidN(0x500 + i), linkId: id), isNull);
      await g.release(id);
    }
    expect(
      await admit(g, device: uuidN(0x600)),
      RemoteErrorCode.handshakeRateLimited,
    );
    clock.advance(const Duration(minutes: 1));
    expect(await admit(g), isNull);
  });

  test('when 4096 entries are live, new handshakes are refused', () async {
    final expires = RemoteCodec.timestamp(
      clock.now.add(const Duration(minutes: 10)),
    );
    store.setRaw(
      RemoteScopeFile.guard,
      jsonEncode({
        'v': 1,
        'device_id': testTargetId,
        'replay': [
          for (var i = 0; i < 4096; i++)
            {'d': uuidN(i), 'n': 'n$i', 'exp': expires},
        ],
        'links': <Object?>[],
        'inflight': <Object?>[],
        'rate': <Object?>[],
      }),
    );
    final refused = await guard().admit(
      requesterDeviceId: testRequesterId,
      nonce: nonce(),
      linkId: link(),
      continuingLink: false,
      denied: false,
    );
    expect(refused!.code, RemoteErrorCode.handshakeRateLimited);
    expect(refused.retryAfter, const Duration(minutes: 10));
    // Recorded entries are never evicted to make room.
    final json = jsonDecode(store.files[RemoteScopeFile.guard]!) as Map;
    expect((json['replay'] as List), hasLength(4096));
  });

  test(
    'a guard.json of another device or a malformed one starts empty',
    () async {
      final g = guard();
      final n = nonce();
      store.setRaw(
        RemoteScopeFile.guard,
        jsonEncode({
          'v': 1,
          'device_id': uuidN(0x55),
          'replay': [
            {'d': testRequesterId, 'n': n, 'exp': '2099-01-01T00:00:00Z'},
          ],
        }),
      );
      expect(await admit(g, withNonce: n), isNull);
      store.setRaw(RemoteScopeFile.guard, '{"v":1,');
      expect(await admit(g), isNull);
    },
  );
}
