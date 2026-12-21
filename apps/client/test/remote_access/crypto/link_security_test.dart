// Handshake engine tests (protocol §10, design §7.5, §7.11-§7.13),
// including the hostile-transport cases of slice C1.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/crypto/advert_signer.dart';
import 'package:aterm_client/remote_access/crypto/codec.dart';
import 'package:aterm_client/remote_access/crypto/fingerprint.dart';
import 'package:aterm_client/remote_access/crypto/frame_cipher.dart';
import 'package:aterm_client/remote_access/crypto/handshake_messages.dart';
import 'package:aterm_client/remote_access/crypto/key_schedule.dart';
import 'package:aterm_client/remote_access/crypto/link_security.dart';
import 'package:aterm_client/remote_access/crypto/peer_key_pins.dart';
import 'package:aterm_client/remote_access/crypto/srp_pin.dart';
import 'package:aterm_client/remote_access/pin/pin_store.dart';
import 'package:aterm_client/remote_access/storage/scope.dart';
import 'package:aterm_client/remote_access/storage/scope_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/harness.dart';

const _pin = '246810';
const _wrongPin = '135790';

void main() {
  late SodiumSumo sodium;

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
  });

  late TestClock clock;
  late TestDirectory directory;
  late TestDevice requester;
  late TestDevice target;
  late TestGate gate;
  final created = <TestDevice>[];

  TestDevice device(
    String id,
    int seedStart, {
    String platform = 'linux',
    TestClock? ownClock,
    String accountId = testAccountId,
    MemoryRemoteScopeStore? store,
    MemoryRemoteDeviceSecrets? secrets,
    QueueEntropy? entropy,
    String instanceId = 'instance-1',
    Duration approvalTimeout = const Duration(seconds: 60),
  }) {
    final made = TestDevice(
      sodium: sodium,
      deviceId: id,
      seed: fill(seedStart),
      clock: ownClock ?? clock,
      directory: directory,
      platform: platform,
      accountId: accountId,
      store: store,
      secrets: secrets,
      entropy: entropy,
      instanceId: instanceId,
      approvalTimeout: approvalTimeout,
    );
    created.add(made);
    return made;
  }

  setUp(() {
    clock = TestClock();
    directory = TestDirectory();
    gate = TestGate();
    target = device(testTargetId, 0x00, platform: 'windows');
    requester = device(testRequesterId, 0x20);
  });

  tearDown(() {
    for (final made in created) {
      made.dispose();
    }
    created.clear();
  });

  Future<LinkResult> link({
    TestDevice? from,
    TestDevice? to,
    TestPrompt? prompt,
    bool advertPinRequired = false,
    HelloPipe? pipe,
    String? linkId,
    bool preview = false,
  }) => runLink(
    requester: from ?? requester,
    target: to ?? target,
    gate: gate,
    prompt: prompt,
    advertPinRequired: advertPinRequired,
    pipe: pipe,
    linkId: linkId,
    preview: preview,
  );

  int clientHellos(LinkResult result) =>
      result.pipe.messages.where((m) => m == 'R:client_hello').length;

  void expectCiphersMatch(LinkResult result) {
    final r = result.requester.link!.cipher;
    final t = result.target.link!.cipher;
    final sentR = result.pipe.log.where((e) => e.fromRequester).length;
    final sentT = result.pipe.log.where((e) => !e.fromRequester).length;
    final h1 = remoteFrameHeader(
      type: RemoteFrameType.data,
      channelId: 1,
      seq: sentR,
    );
    final body1 = r.seal(h1, Uint8List.fromList(utf8.encode('ping r2t')));
    expect(utf8.decode(t.open(h1, body1)), 'ping r2t');
    final h2 = remoteFrameHeader(
      type: RemoteFrameType.ctrl,
      channelId: 0,
      seq: sentT,
    );
    final body2 = t.seal(h2, Uint8List.fromList(utf8.encode('pong t2r')));
    expect(utf8.decode(r.open(h2, body2)), 'pong t2r');
  }

  group('full handshakes', () {
    test('PIN handshake authenticates both sides, pins the target as PIN-seen and issues a grant', () async {
      await target.authority.setPin(_pin);
      final prompt = TestPrompt(pins: [_pin]);
      final result = await link(prompt: prompt);
      expect(result.requester.error, isNull);
      expect(result.target.error, isNull);
      expect(result.pipe.messages, [
        'R:client_hello',
        'T:target_hello',
        'R:pin_proof',
        'T:pin_ok',
        'R:finished',
        'T:finished',
      ]);
      expect(prompt.kinds, [RemotePromptKind.pin]);
      final r = result.requester.link!;
      final t = result.target.link!;
      expect(r.auth, RemoteLinkAuth.pin);
      expect(t.auth, RemoteLinkAuth.pin);
      expect(t.tier, RemoteRequesterTier.strong);
      expect(t.peerPlatform, 'linux');
      expect(r.peerPlatform, 'windows');
      expect(t.grantId, isNotNull);
      expect(r.grantId, isNull);
      expect(r.acceptGrant, isNotNull);
      expectCiphersMatch(result);

      final pinned = (await requester.pins.pin(testTargetId))!;
      expect(pinned.pinSeen, isTrue);
      expect(pinned.confirmed, isTrue);
      expect((await target.pins.pin(testRequesterId))!.confirmed, isTrue);
      final grant = target.grants.grant(t.grantId!)!;
      expect(grant.pinVerified, isTrue);
      expect(grant.resumable, isTrue);
      expect(gate.remembered.single.deviceId, testRequesterId);
      expect(gate.asked, isEmpty);
    });

    test('resume reuses the grant without a prompt', () async {
      await target.authority.setPin(_pin);
      final first = await link(prompt: TestPrompt(pins: [_pin]));
      deliverGrant(first);
      expect(requester.security.hasResumption(testTargetId), isTrue);
      final prompt = TestPrompt();
      final second = await link(prompt: prompt);
      expect(second.requester.error, isNull);
      expect(second.pipe.messages, [
        'R:client_hello',
        'T:target_hello',
        'R:finished',
        'T:finished',
      ]);
      expect(prompt.requests, isEmpty);
      expect(second.requester.link!.auth, RemoteLinkAuth.resume);
      expect(second.target.link!.grantId, first.target.link!.grantId);
      expect(second.requester.link!.grantId, first.target.link!.grantId);
      expect(second.requester.link!.acceptGrant, isNull);
      expectCiphersMatch(second);
    });

    test(
      'GRANT_UNKNOWN drops the secret and retries one full handshake',
      () async {
        await target.authority.setPin(_pin);
        deliverGrant(await link(prompt: TestPrompt(pins: [_pin])));
        target.grants.revokeAll();
        final prompt = TestPrompt(pins: [_pin]);
        final result = await link(prompt: prompt);
        expect(result.requester.error, isNull);
        expect(result.pipe.messages.take(3), [
          'R:client_hello',
          'T:reject',
          'R:client_hello',
        ]);
        expect(result.requester.link!.auth, RemoteLinkAuth.pin);
        expect(prompt.kinds, [RemotePromptKind.pin]);
      },
    );

    test('a PIN change revokes every grant of the instance', () async {
      await target.authority.setPin(_pin);
      final first = await link(prompt: TestPrompt(pins: [_pin]));
      deliverGrant(first);
      expect(target.grants.active, hasLength(1));
      await target.authority.setPin('975310');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(target.grants.active, isEmpty);
      final result = await link(prompt: TestPrompt(pins: ['975310']));
      expect(result.requester.error, isNull);
      expect(result.pipe.messages[1], 'T:reject');
    });

    test(
      'PIN off: an unknown requester is approved by the local user',
      () async {
        final prompt = TestPrompt();
        final result = await link(prompt: prompt);
        expect(result.requester.error, isNull);
        expect(result.pipe.messages, [
          'R:client_hello',
          'T:target_hello',
          'T:approval_ok',
          'R:finished',
          'T:finished',
        ]);
        expect(result.requester.link!.auth, RemoteLinkAuth.approval);
        expect(result.target.link!.tier, RemoteRequesterTier.strong);
        expect(
          gate.asked.single.keyFingerprint,
          remoteKeyFingerprint(requester.signer.publicKey),
        );
        expect(
          gate.decisions[testRequesterId],
          RemoteRequesterDecision.allowed,
        );
        // First contact with a directory key asks before trusting it.
        expect(prompt.kinds, [
          RemotePromptKind.unverifiedDevice,
          RemotePromptKind.awaitingApproval,
        ]);
        expect((await requester.pins.pin(testTargetId))!.confirmed, isTrue);
        expect((await target.pins.pin(testRequesterId))!.confirmed, isTrue);

        // Allowed now: auth none, nobody asked again.
        requester.security.forgetResumption();
        final again = TestPrompt();
        final second = await link(prompt: again);
        expect(second.requester.link!.auth, RemoteLinkAuth.none);
        expect(gate.asked, hasLength(1));
        expect(again.requests, isEmpty);
      },
    );

    test('approval denied is PEER_DENIED and persists the denial', () async {
      gate.answer = false;
      final result = await link(prompt: TestPrompt());
      expect(result.target.code, RemoteErrorCode.peerDenied);
      expect(result.requester.code, RemoteErrorCode.peerDenied);
      expect(gate.decisions[testRequesterId], RemoteRequesterDecision.denied);
      // Denied requesters are refused before anyone is asked.
      final again = await link(prompt: TestPrompt());
      expect(again.target.code, RemoteErrorCode.peerDenied);
      expect(gate.asked, hasLength(1));
    });

    test(
      'no answer or a slow answer is PEER_NOT_ALLOWED and nothing persists',
      () async {
        gate.answer = null;
        final result = await link(prompt: TestPrompt());
        expect(result.requester.code, RemoteErrorCode.peerNotAllowed);
        expect(gate.decisions, isEmpty);

        final slowTarget = device(
          uuidN(0x22),
          0x90,
          approvalTimeout: const Duration(milliseconds: 100),
        );
        gate.hold = Completer<bool?>();
        final slow = await link(to: slowTarget, prompt: TestPrompt());
        expect(slow.requester.code, RemoteErrorCode.peerNotAllowed);
        expect(slow.target.code, RemoteErrorCode.peerNotAllowed);
        gate.hold!.complete(true);
      },
    );

    test(
      'a Web requester verified by PIN is limited and gets no resumable grant',
      () async {
        final web = device(uuidN(0x31), 0x40, platform: 'web');
        await target.authority.setPin(_pin);
        final result = await link(
          from: web,
          prompt: TestPrompt(pins: [_pin]),
        );
        expect(result.requester.error, isNull);
        final t = result.target.link!;
        expect(t.tier, RemoteRequesterTier.limited);
        expect(t.peerPlatform, 'web');
        expect(target.grants.grant(t.grantId!)!.resumable, isFalse);
        expect(result.requester.link!.acceptGrant, isNull);
        expect(result.requester.link!.tier, RemoteRequesterTier.limited);
        final hello = helloJson(result.pipe.log[1].body);
        expect(hello['policy'], {'grant_ttl': 0, 'idle_ttl': 60});
      },
    );

    test('the directory platform makes a requester Web even if it claims otherwise', () async {
      final sneaky = device(uuidN(0x32), 0x50);
      directory.put(sneaky.deviceId, sneaky.signer.publicKey, platform: 'web');
      await target.authority.setPin(_pin);
      final result = await link(
        from: sneaky,
        prompt: TestPrompt(pins: [_pin]),
      );
      expect(result.target.link!.tier, RemoteRequesterTier.limited);
      expect(result.target.link!.peerPlatform, 'web');
    });

    test('an allowed Web requester is strong', () async {
      final web = device(uuidN(0x33), 0x60, platform: 'web');
      gate.decisions[web.deviceId] = RemoteRequesterDecision.allowed;
      await target.authority.setPin(_pin);
      final result = await link(
        from: web,
        prompt: TestPrompt(pins: [_pin]),
      );
      expect(result.target.link!.tier, RemoteRequesterTier.strong);
      expect(
        target.grants.grant(result.target.link!.grantId!)!.resumable,
        isFalse,
      );
    });

    test('a locked PIN refuses before SRP and before any prompt', () async {
      await target.authority.setPin(_pin);
      for (var i = 0; i < 5; i++) {
        expect(await target.authority.verify(_wrongPin), isFalse);
      }
      final prompt = TestPrompt(pins: [_pin]);
      final result = await link(prompt: prompt);
      expect(result.requester.code, RemoteErrorCode.pinLocked);
      expect(
        result.requester.exception.retryAfter,
        const Duration(seconds: 30),
      );
      expect(prompt.requests, isEmpty);
      final reject = helloJson(result.pipe.log[1].body);
      expect(reject, {
        'msg': 'reject',
        'code': 'PIN_LOCKED',
        'retry_after': 30,
      });
    });

    test('a PIN change between target_hello and pin_proof is PIN_CHANGED and retried once', () async {
      await target.authority.setPin(_pin);
      final prompt = TestPrompt(pins: [_pin, '975310']);
      var changed = false;
      prompt.beforePin = (request) async {
        if (changed) return;
        changed = true;
        await target.authority.setPin('975310');
      };
      final result = await link(prompt: prompt);
      expect(result.requester.error, isNull);
      expect(result.pipe.messages.take(5), [
        'R:client_hello',
        'T:target_hello',
        'R:pin_proof',
        'T:reject',
        'R:client_hello',
      ]);
      expect(helloJson(result.pipe.log[3].body)['code'], 'PIN_CHANGED');
      expect(prompt.requests[1].lastError, RemoteErrorCode.pinChanged);
      // PIN_CHANGED is not counted by the target's lockout.
      final status = await target.authority.status();
      expect(status.consecutiveFailures, 0);
    });

    test(
      'a wrong PIN is re-prompted on the same link, at most 3 hellos',
      () async {
        await target.authority.setPin(_pin);
        final prompt = TestPrompt(
          pins: [_wrongPin, _wrongPin, _wrongPin, _pin],
        );
        final result = await link(prompt: prompt);
        expect(result.requester.code, RemoteErrorCode.pinInvalid);
        expect(result.target.code, RemoteErrorCode.pinInvalid);
        expect(clientHellos(result), 3);
        expect(prompt.requests.map((r) => r.attemptsLeft), [null, 4, 3]);
        expect(prompt.requests.map((r) => r.lastError), [
          null,
          RemoteErrorCode.pinInvalid,
          RemoteErrorCode.pinInvalid,
        ]);
        final again = await link(prompt: TestPrompt(pins: [_wrongPin, _pin]));
        expect(again.requester.error, isNull);
      },
    );

    test('a cancelled PIN prompt ends with PIN_CANCELLED', () async {
      await target.authority.setPin(_pin);
      final result = await link(prompt: TestPrompt(pins: [null]));
      expect(result.requester.code, RemoteErrorCode.pinCancelled);
      expect((await target.authority.status()).consecutiveFailures, 0);
    });

    test(
      'target_hello and cipher sequence numbers continue the HELLO counts',
      () async {
        gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
        await requester.pins.seedFromEnrollment(
          testTargetId,
          RemoteCodec.b64u(target.signer.publicKey),
          'windows',
        );
        final result = await link(prompt: TestPrompt());
        expect(result.pipe.messages, [
          'R:client_hello',
          'T:target_hello',
          'R:finished',
          'T:finished',
        ]);
        final r = result.requester.link!.cipher as RemoteXChaChaFrameCipher;
        expect(r.nextSendSeq, 2);
        expect(r.nextReceiveSeq, 2);
      },
    );
  });

  group('preview handshakes (design §7.8a)', () {
    test(
      'a device that never authenticated in full is PREVIEW_NOT_ALLOWED, without a prompt',
      () async {
        await target.authority.setPin(_pin);
        final prompt = TestPrompt();
        final result = await link(prompt: prompt, preview: true);
        expect(
          (result.requester.error as RemoteAccessException?)?.code,
          RemoteErrorCode.previewNotAllowed,
        );
        expect(result.pipe.messages, ['R:client_hello', 'T:reject']);
        expect(prompt.requests, isEmpty);
        expect(gate.asked, isEmpty);
        expect(target.grants.active, isEmpty);
      },
    );

    test(
      'after one PIN handshake a preview needs no PIN, is view-only and leaves no grant to resume',
      () async {
        await target.authority.setPin(_pin);
        final first = await link(prompt: TestPrompt(pins: [_pin]));
        expect(first.requester.error, isNull);
        expect(gate.previewTrust[testRequesterId], isNotNull);
        final prompt = TestPrompt();
        final result = await link(prompt: prompt, preview: true);
        expect(result.requester.error, isNull);
        expect(result.target.error, isNull);
        expect(result.pipe.messages, [
          'R:client_hello',
          'T:target_hello',
          'R:finished',
          'T:finished',
        ]);
        expect(prompt.requests, isEmpty);
        expect(result.requester.link!.auth, RemoteLinkAuth.preview);
        expect(result.requester.link!.tier, RemoteRequesterTier.preview);
        expect(result.requester.link!.acceptGrant, isNull);
        final t = result.target.link!;
        expect(t.auth, RemoteLinkAuth.preview);
        expect(t.tier, RemoteRequesterTier.preview);
        final grant = target.grants.grant(t.grantId!)!;
        expect(grant.tier, RemoteRequesterTier.preview);
        expect(grant.resumable, isFalse);
        expect(grant.pinVerified, isFalse);
        expectCiphersMatch(result);
      },
    );

    test('a PIN change ends preview trust until the next full handshake', () async {
      await target.authority.setPin(_pin);
      await link(prompt: TestPrompt(pins: [_pin]));
      await target.authority.setPin('975310');
      final refused = await link(preview: true);
      expect(
        (refused.requester.error as RemoteAccessException?)?.code,
        RemoteErrorCode.previewNotAllowed,
      );
      await link(prompt: TestPrompt(pins: ['975310']));
      final allowed = await link(preview: true);
      expect(allowed.requester.error, isNull);
    });

    test('a new revocation epoch ends preview trust', () async {
      await target.authority.setPin(_pin);
      await link(prompt: TestPrompt(pins: [_pin]));
      target.epoch++;
      final refused = await link(preview: true);
      expect(
        (refused.requester.error as RemoteAccessException?)?.code,
        RemoteErrorCode.previewNotAllowed,
      );
    });

    test('PIN off: an allowed device previews, an unknown one is refused', () async {
      final unknown = await link(preview: true);
      expect(
        (unknown.requester.error as RemoteAccessException?)?.code,
        RemoteErrorCode.previewNotAllowed,
      );
      expect(gate.asked, isEmpty);
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      final allowed = await link(preview: true);
      expect(allowed.requester.error, isNull);
      expect(allowed.target.link!.tier, RemoteRequesterTier.preview);
    });

    test('a denied device never previews', () async {
      await target.authority.setPin(_pin);
      await link(prompt: TestPrompt(pins: [_pin]));
      gate.decisions[testRequesterId] = RemoteRequesterDecision.denied;
      final result = await link(preview: true);
      expect(result.requester.error, isA<RemoteAccessException>());
      expect(result.target.link, isNull);
    });

    test('a Web requester never previews', () async {
      final web = device(uuidN(0x34), 0x70, platform: 'web');
      gate.decisions[web.deviceId] = RemoteRequesterDecision.allowed;
      final result = await link(from: web, preview: true);
      expect(
        (result.requester.error as RemoteAccessException?)?.code,
        RemoteErrorCode.previewNotAllowed,
      );
    });
  });

  group('hostile transport', () {
    test(
      'a client_hello whose signed fields were changed is BAD_SIGNATURE',
      () async {
        gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
        final pipe = HelloPipe()
          ..intercept = (body, fromRequester, index) {
            if (index != 0) return body;
            final json = helloJson(body);
            json['nonce'] = RemoteCodec.b64u(fill(0xee));
            return helloBytes(json);
          };
        final result = await link(pipe: pipe, prompt: TestPrompt());
        expect(result.target.code, RemoteErrorCode.badSignature);
        expect(result.requester.code, RemoteErrorCode.badSignature);
        // Terminal: the target closes at once instead of waiting for a retry.
        expect(result.pipe.messages, ['R:client_hello', 'T:reject']);
      },
    );

    test('a client_hello signed with another key is BAD_SIGNATURE', () async {
      final impostor = device(testRequesterId, 0x70);
      // The directory still lists the real key.
      directory.put(testRequesterId, requester.signer.publicKey);
      final result = await link(from: impostor, prompt: TestPrompt());
      expect(result.target.code, RemoteErrorCode.badSignature);
    });

    test(
      'a target_hello whose signed fields were changed is BAD_SIGNATURE',
      () async {
        gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
        final pipe = HelloPipe()
          ..intercept = (body, fromRequester, index) {
            if (fromRequester || helloJson(body)['msg'] != 'target_hello') {
              return body;
            }
            final json = helloJson(body);
            json['policy'] = {'grant_ttl': 99999, 'idle_ttl': 1800};
            return helloBytes(json);
          };
        final result = await link(pipe: pipe, prompt: TestPrompt());
        expect(result.requester.code, RemoteErrorCode.badSignature);
        expect(result.requester.link, isNull);
      },
    );

    group('a scripted target', () {
      // Plays a target that signs with the real key but deviates from the
      // protocol; the requester must refuse.
      Future<SideResult> scripted(
        Map<String, Object?> Function(Uint8List clientHello) reply, {
        TestPrompt? prompt,
      }) async {
        await requester.pins.seedFromEnrollment(
          testTargetId,
          RemoteCodec.b64u(target.signer.publicKey),
          'windows',
        );
        final pipe = HelloPipe();
        final run = requester.security.requester(
          context: const RemoteLinkContext(
            linkId: '00000000-0000-4000-8000-00000000d001',
            accountId: testAccountId,
            selfDeviceId: testRequesterId,
            selfPlatform: 'linux',
            peerDeviceId: testTargetId,
          ),
          transport: pipe.requester,
          expectation: const RemotePeerExpectation(
            peerName: 'Target',
            advertPinRequired: false,
          ),
          pinPrompt: prompt?.call,
        );
        final hello = await pipe.target.receiveHello();
        final unsigned = reply(hello);
        final sig = target.signer.sign(
          RemoteHandshake.signingInput(
            RemoteHandshake.targetHelloDomain,
            unsigned,
          ),
        );
        pipe.target.sendHello(
          helloBytes({...unsigned, 'sig': RemoteCodec.b64u(sig)}),
        );
        try {
          return SideResult(await run, null);
        } on Object catch (error) {
          return SideResult(null, error);
        } finally {
          pipe.close();
        }
      }

      RemoteTargetHello targetHello(
        Uint8List clientHello, {
        Uint8List? ch,
        RemoteLinkAuth auth = RemoteLinkAuth.none,
        RemoteTargetPinParams? pin,
        String linkId = '00000000-0000-4000-8000-00000000d001',
      }) => RemoteTargetHello(
        linkId: linkId,
        ch: ch ?? remoteSha256(clientHello),
        eph: sodium.crypto.scalarmult.base(n: sodium.secureCopy(fill(0x77))),
        nonce: fill(0x78),
        auth: auth,
        pin: pin,
        grantTtl: 28800,
        idleTtl: 1800,
      );

      test('a wrong ch is PROTOCOL_ERROR', () async {
        final result = await scripted(
          (hello) => targetHello(hello, ch: fill(0x01)).unsignedJson(),
        );
        expect(result.code, RemoteErrorCode.protocolError);
      });

      test('another link id is PROTOCOL_ERROR', () async {
        final result = await scripted(
          (hello) => targetHello(
            hello,
            linkId: '00000000-0000-4000-8000-00000000d002',
          ).unsignedJson(),
        );
        expect(result.code, RemoteErrorCode.protocolError);
      });

      test('auth resume to a full hello is PROTOCOL_ERROR', () async {
        final result = await scripted(
          (hello) =>
              targetHello(hello, auth: RemoteLinkAuth.resume).unsignedJson(),
        );
        expect(result.code, RemoteErrorCode.protocolError);
      });

      test('Argon2 parameters out of bounds are refused', () async {
        for (final (ops, mem) in [
          (2, RemoteSrp.argonMem),
          (11, RemoteSrp.argonMem),
          (3, 32 * 1024 * 1024),
          (3, 512 * 1024 * 1024),
        ]) {
          final prompt = TestPrompt(pins: [_pin]);
          final result = await scripted(
            (hello) => targetHello(
              hello,
              auth: RemoteLinkAuth.pin,
              pin: RemoteTargetPinParams(
                argonSalt: fill(0x01, 16),
                argonOps: ops,
                argonMem: mem,
                srpSalt: fill(0x02),
                b: RemoteSrp.pad(RemoteSrp.g),
              ),
            ).unsignedJson(),
            prompt: prompt,
          );
          expect(result.code, RemoteErrorCode.unsupportedSuite);
          expect(prompt.requests, isEmpty);
        }
      });

      test('B = 0 mod N is refused before the prompt', () async {
        final prompt = TestPrompt(pins: [_pin]);
        final result = await scripted(
          (hello) => targetHello(
            hello,
            auth: RemoteLinkAuth.pin,
            pin: RemoteTargetPinParams(
              argonSalt: fill(0x01, 16),
              argonOps: 3,
              argonMem: RemoteSrp.argonMem,
              srpSalt: fill(0x02),
              b: RemoteSrp.pad(RemoteSrp.n),
            ),
          ).unsignedJson(),
          prompt: prompt,
        );
        expect(result.code, RemoteErrorCode.protocolError);
        expect(prompt.requests, isEmpty);
      });

      test('an all-zero shared secret is PROTOCOL_ERROR', () async {
        final result = await scripted((hello) {
          final json = targetHello(hello).unsignedJson();
          json['eph'] = RemoteCodec.b64u(Uint8List(32));
          return json;
        });
        expect(result.code, RemoteErrorCode.protocolError);
      });
    });

    test('a requester of another account is ACCOUNT_MISMATCH', () async {
      final other = device(
        uuidN(0x41),
        0x80,
        accountId: '00000000-0000-4000-8000-0000000000ff',
      );
      final result = await link(from: other, prompt: TestPrompt());
      expect(result.target.code, RemoteErrorCode.accountMismatch);
      expect(result.requester.code, RemoteErrorCode.accountMismatch);
    });

    test('a revoked or unknown requester is PEER_UNKNOWN', () async {
      directory.put(
        testRequesterId,
        requester.signer.publicKey,
        status: 'revoked',
      );
      final result = await link(prompt: TestPrompt());
      expect(result.target.code, RemoteErrorCode.peerUnknown);

      directory.entries.remove(testRequesterId);
      final gone = await link(prompt: TestPrompt());
      expect(gone.target.code, RemoteErrorCode.peerUnknown);
    });

    test(
      'a client_hello from a device other than the linked peer is PEER_UNKNOWN',
      () async {
        final pipe = HelloPipe();
        final third = device(uuidN(0x42), 0x88);
        final run = target.security.target(
          context: const RemoteLinkContext(
            linkId: '00000000-0000-4000-8000-00000000a001',
            accountId: testAccountId,
            selfDeviceId: testTargetId,
            selfPlatform: 'windows',
            peerDeviceId: testRequesterId,
          ),
          transport: pipe.target,
          gate: gate,
        );
        final requesterRun = third.security.requester(
          context: const RemoteLinkContext(
            linkId: '00000000-0000-4000-8000-00000000a001',
            accountId: testAccountId,
            selfDeviceId: '00000000-0000-4000-8000-000000000042',
            selfPlatform: 'linux',
            peerDeviceId: testTargetId,
          ),
          transport: pipe.requester,
          expectation: const RemotePeerExpectation(
            peerName: 'Target',
            advertPinRequired: false,
          ),
        );
        await expectLater(
          run,
          throwsA(
            isA<RemoteAccessException>().having(
              (e) => e.code,
              'code',
              RemoteErrorCode.peerUnknown,
            ),
          ),
        );
        await expectLater(
          requesterRun,
          throwsA(
            isA<RemoteAccessException>().having(
              (e) => e.code,
              'code',
              RemoteErrorCode.peerUnknown,
            ),
          ),
        );
      },
    );

    test('a changed target key is PEER_KEY_CHANGED and stays pinned', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      final first = await link(prompt: TestPrompt());
      expect(first.requester.error, isNull);
      final original = (await requester.pins.pin(testTargetId))!.key;

      // The server (or a re-enrolled device) now presents another key.
      final replaced = device(testTargetId, 0xa0, platform: 'windows');
      requester.security.forgetResumption();
      final result = await link(to: replaced, prompt: TestPrompt());
      expect(result.requester.code, RemoteErrorCode.peerKeyChanged);
      expect((await requester.pins.pin(testTargetId))!.key, original);
    });

    test('a changed requester key is PEER_KEY_CHANGED on the target', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      expect((await link(prompt: TestPrompt())).target.error, isNull);
      final replaced = device(testRequesterId, 0xb0);
      final result = await link(from: replaced, prompt: TestPrompt());
      expect(result.target.code, RemoteErrorCode.peerKeyChanged);
      expect(result.requester.code, RemoteErrorCode.peerKeyChanged);
      expect(
        (await target.pins.pin(testRequesterId))!.key,
        requester.signer.publicKey,
      );
    });

    test(
      'auth none while the advert says pin_required is PIN_REQUIRED',
      () async {
        gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
        await requester.pins.seedFromEnrollment(
          testTargetId,
          RemoteCodec.b64u(target.signer.publicKey),
          'windows',
        );
        final result = await link(
          prompt: TestPrompt(),
          advertPinRequired: true,
        );
        expect(result.requester.code, RemoteErrorCode.pinRequired);
        expect(result.requester.link, isNull);
      },
    );

    test('a stored advert with pin_required forces PIN_REQUIRED and a lower seq cannot roll it back', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      await requester.pins.seedFromEnrollment(
        testTargetId,
        RemoteCodec.b64u(target.signer.publicKey),
        'windows',
      );
      RemoteSignedAdvert advert(int seq, bool pinRequired) =>
          RemoteAdvertSigner.sign(
            RemoteAdvert(
              accountId: testAccountId,
              deviceId: testTargetId,
              seq: seq,
              issuedAt: clock.now,
              remoteAccess: true,
              locked: false,
              sessionSync: false,
              pinRequired: pinRequired,
              pinLocked: false,
              features: const {'egress'},
              deviceName: 'Office PC',
              platform: 'windows',
              appVersion: '1.0.6+7',
            ),
            target.signer,
          );
      final high = advert(17, true);
      await requester.pins.recordAdvert(
        testTargetId,
        high.json,
        high.signature,
      );
      final stale = advert(16, false);
      final kept = await requester.pins.recordAdvert(
        testTargetId,
        stale.json,
        stale.signature,
      );
      expect(kept!.seq, 17);
      expect(kept.pinRequired, isTrue);

      final result = await link(prompt: TestPrompt());
      expect(result.requester.code, RemoteErrorCode.pinRequired);

      final newer = advert(18, false);
      await requester.pins.recordAdvert(
        testTargetId,
        newer.json,
        newer.signature,
      );
      final ok = await link(prompt: TestPrompt());
      expect(ok.requester.error, isNull);
    });

    test(
      'auth none after a PIN handshake needs confirmation, else PIN_REQUIRED',
      () async {
        await requester.pins.seedFromEnrollment(
          testTargetId,
          RemoteCodec.b64u(target.signer.publicKey),
          'windows',
        );
        await requester.pins.markPinSeen(testTargetId);
        gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;

        final declined = TestPrompt(confirm: false);
        final result = await link(prompt: declined);
        expect(result.requester.code, RemoteErrorCode.pinRequired);
        expect(declined.kinds, [RemotePromptKind.pinTurnedOff]);
        expect((await requester.pins.pin(testTargetId))!.pinSeen, isTrue);

        // Without a prompt there is nobody to confirm.
        final silent = await link();
        expect(silent.requester.code, RemoteErrorCode.pinRequired);

        final confirmed = TestPrompt();
        final ok = await link(prompt: confirmed);
        expect(ok.requester.error, isNull);
        expect(confirmed.kinds, [RemotePromptKind.pinTurnedOff]);
        expect((await requester.pins.pin(testTargetId))!.pinSeen, isFalse);
      },
    );

    test('an unconfirmed first contact prompts unverifiedDevice', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      final declined = TestPrompt(confirm: false);
      final result = await link(prompt: declined);
      expect(result.requester.code, RemoteErrorCode.unverifiedDeclined);
      expect(declined.requests.single.kind, RemotePromptKind.unverifiedDevice);
      final pinned = (await requester.pins.pin(testTargetId))!;
      expect(declined.requests.single.keyFingerprint, pinned.fingerprint);
      expect(pinned.confirmed, isFalse);
      expect(pinned.source, RemotePeerPin.sourceDirectory);

      final accepted = TestPrompt();
      expect((await link(prompt: accepted)).requester.error, isNull);
      expect((await requester.pins.pin(testTargetId))!.confirmed, isTrue);
      requester.security.forgetResumption();
      final later = TestPrompt();
      expect((await link(prompt: later)).requester.error, isNull);
      expect(later.requests, isEmpty);
    });

    test(
      'a replayed client_hello on a reused link id is HELLO_REPLAYED',
      () async {
        gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
        const linkId = '00000000-0000-4000-8000-00000000b001';
        final first = await link(prompt: TestPrompt(), linkId: linkId);
        expect(first.requester.error, isNull);
        final recorded = first.pipe.log.first.body;

        // Another instance of the same target device shares guard.json.
        final sibling = device(
          testTargetId,
          0x00,
          platform: 'windows',
          store: target.store,
          secrets: target.secrets,
          instanceId: 'instance-2',
        );
        for (final instance in [target, sibling]) {
          final pipe = HelloPipe();
          final run = instance.security.target(
            context: const RemoteLinkContext(
              linkId: linkId,
              accountId: testAccountId,
              selfDeviceId: testTargetId,
              selfPlatform: 'windows',
              peerDeviceId: testRequesterId,
            ),
            transport: pipe.target,
            gate: gate,
          );
          pipe.requester.sendHello(recorded);
          await expectLater(
            run,
            throwsA(
              isA<RemoteAccessException>().having(
                (e) => e.code,
                'code',
                RemoteErrorCode.helloReplayed,
              ),
            ),
          );
          expect(helloJson(pipe.log.last.body)['code'], 'HELLO_REPLAYED');
        }
      },
    );

    test('a reused nonce on a new link is HELLO_REPLAYED', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      final repeating = device(
        testRequesterId,
        0x20,
        entropy: QueueEntropy(nonces: [fill(0x99), fill(0x99)]),
      );
      final first = await link(from: repeating, prompt: TestPrompt());
      expect(first.requester.error, isNull);
      final second = await link(from: repeating, prompt: TestPrompt());
      expect(second.target.code, RemoteErrorCode.helloReplayed);
      expect(second.requester.code, RemoteErrorCode.helloReplayed);
    });

    test('a client_hello more than 300 s off is refused', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      final skewed = device(
        testRequesterId,
        0x20,
        ownClock: TestClock(clock.now.add(const Duration(seconds: 301))),
      );
      final result = await link(from: skewed, prompt: TestPrompt());
      expect(result.target.code, RemoteErrorCode.helloReplayed);
      expect(result.requester.link, isNull);

      final behind = device(
        testRequesterId,
        0x20,
        ownClock: TestClock(clock.now.subtract(const Duration(seconds: 301))),
      );
      expect(
        (await link(from: behind, prompt: TestPrompt())).target.code,
        RemoteErrorCode.helloReplayed,
      );

      final close = device(
        testRequesterId,
        0x20,
        ownClock: TestClock(clock.now.add(const Duration(seconds: 299))),
      );
      expect(
        (await link(from: close, prompt: TestPrompt())).target.error,
        isNull,
      );
    });

    test(
      'a pin_ok whose M2 does not verify is TARGET_UNVERIFIED with no retry',
      () async {
        await target.authority.setPin(_pin);
        final pipe = HelloPipe()
          ..intercept = (body, fromRequester, index) {
            final json = helloJson(body);
            if (json['msg'] != 'pin_ok') return body;
            json['M2'] = RemoteCodec.b64u(fill(0x44));
            return helloBytes(json);
          };
        final prompt = TestPrompt(pins: [_pin, _pin]);
        final result = await link(pipe: pipe, prompt: prompt);
        expect(result.requester.code, RemoteErrorCode.targetUnverified);
        expect(clientHellos(result), 1);
        expect(prompt.requests, hasLength(1));
        expect((await requester.pins.pin(testTargetId))!.pinSeen, isFalse);
      },
    );

    test(
      'the 6th failed PIN attempt within 15 min is PIN_ATTEMPTS_EXHAUSTED',
      () async {
        await target.authority.setPin(_pin);
        final prompt = TestPrompt(
          pins: List.filled(10, _wrongPin, growable: true),
        );
        final first = await link(prompt: prompt);
        expect(first.requester.code, RemoteErrorCode.pinInvalid); // 3 tries
        final second = await link(prompt: prompt);
        // Tries 4 and 5; the 5th locks the target for 30 s.
        expect(second.requester.code, RemoteErrorCode.pinLocked);
        expect(prompt.requests, hasLength(5));

        clock.advance(const Duration(seconds: 31));
        final third = await link(prompt: prompt);
        expect(third.requester.code, RemoteErrorCode.pinAttemptsExhausted);
        expect(prompt.requests, hasLength(5), reason: 'no 6th prompt');
        expect((await target.authority.status()).consecutiveFailures, 5);

        // The window is per target and lasts 15 minutes.
        clock.advance(const Duration(minutes: 15));
        prompt.pins = [_pin];
        final later = await link(prompt: TestPrompt(pins: [_pin]));
        expect(later.requester.error, isNull);
      },
    );

    test('the PIN is never retained by the requester', () async {
      await target.authority.setPin(_pin);
      final first = TestPrompt(pins: [_pin]);
      expect((await link(prompt: first)).requester.error, isNull);
      // A new full handshake asks again: nothing cached.
      requester.security.forgetResumption();
      final second = TestPrompt(pins: [_pin]);
      expect((await link(prompt: second)).requester.error, isNull);
      expect(second.kinds, [RemotePromptKind.pin]);
      final stored = requester.store.files.values.join('\n');
      expect(stored, isNot(contains(_pin)));
      expect(stored, isNot(contains(RemoteCodec.b64u(utf8.encode(_pin)))));
      expect(requester.secrets.values, isEmpty);
      expect('${requester.security}', isNot(contains(_pin)));
    });

    test('server_open on a device link is PROTOCOL_ERROR', () async {
      final pipe = HelloPipe();
      final run = target.security.target(
        context: const RemoteLinkContext(
          linkId: '00000000-0000-4000-8000-00000000c001',
          accountId: testAccountId,
          selfDeviceId: testTargetId,
          selfPlatform: 'windows',
          peerDeviceId: testRequesterId,
        ),
        transport: pipe.target,
        gate: gate,
      );
      pipe.requester.sendHello(
        helloBytes({
          'msg': 'server_open',
          'v': 1,
          'link_id': '00000000-0000-4000-8000-00000000c001',
          'token': 'x' * 43,
          'on_behalf_of': testRequesterId,
          'protocol': 'rdp',
        }),
      );
      await expectLater(
        run,
        throwsA(
          isA<RemoteAccessException>().having(
            (e) => e.code,
            'code',
            RemoteErrorCode.protocolError,
          ),
        ),
      );
      expect(helloJson(pipe.log.last.body), {
        'msg': 'reject',
        'code': 'PROTOCOL_ERROR',
      });
    });

    test('a non-canonical or oversized body is PROTOCOL_ERROR', () async {
      for (final body in [
        Uint8List.fromList(utf8.encode('{"v":1, "msg":"client_hello"}')),
        Uint8List.fromList(utf8.encode('[1,2]')),
        Uint8List(40000),
      ]) {
        final pipe = HelloPipe();
        final run = target.security.target(
          context: const RemoteLinkContext(
            linkId: '00000000-0000-4000-8000-00000000c002',
            accountId: testAccountId,
            selfDeviceId: testTargetId,
            selfPlatform: 'windows',
            peerDeviceId: testRequesterId,
          ),
          transport: pipe.target,
          gate: gate,
        );
        pipe.requester.sendHello(body);
        await expectLater(
          run,
          throwsA(
            isA<RemoteAccessException>().having(
              (e) => e.code,
              'code',
              RemoteErrorCode.protocolError,
            ),
          ),
        );
      }
    });

    test('a forged finished MAC is refused by the target', () async {
      gate.decisions[testRequesterId] = RemoteRequesterDecision.allowed;
      await requester.pins.seedFromEnrollment(
        testTargetId,
        RemoteCodec.b64u(target.signer.publicKey),
        'windows',
      );
      final pipe = HelloPipe()
        ..intercept = (body, fromRequester, index) {
          final json = helloJson(body);
          if (!fromRequester || json['msg'] != 'finished') return body;
          json['mac'] = RemoteCodec.b64u(fill(0x10));
          return helloBytes(json);
        };
      final result = await link(pipe: pipe, prompt: TestPrompt());
      expect(result.target.link, isNull);
      expect(result.requester.link, isNull);
      expect(target.grants.active, isEmpty);
    });

    test('security events never carry PIN material', () async {
      await target.authority.setPin(_pin);
      final events = <RemoteSecurityEvent>[];
      final sub = target.security.events.listen(events.add);
      await link(prompt: TestPrompt(pins: [_wrongPin, _pin]));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(events.map((e) => e.kind), [
        RemoteSecurityEventKind.pinFailed,
        RemoteSecurityEventKind.authenticated,
      ]);
      expect(events.join(), isNot(contains(_pin)));
      expect(events.join(), isNot(contains(_wrongPin)));
    });
  });

  test('scope keys are stable and distinct per account and device', () {
    final a = RemoteAccessScope(
      serverSpaceId: 's',
      accountId: testAccountId,
      deviceId: testTargetId,
    );
    final b = RemoteAccessScope(
      serverSpaceId: 's',
      accountId: testAccountId,
      deviceId: testRequesterId,
    );
    expect(a.hash, hasLength(32));
    expect(a.hash, isNot(b.hash));
    expect(a.pinStoreKeyName, 'remote_pin_store_v1.${a.hash}');
  });
}
