import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart';

import '../contracts.dart';
import '../pin/pin_authority.dart';
import '../pin/replay_guard.dart';
import 'codec.dart';
import 'device_keys.dart';
import 'frame_cipher.dart';
import 'grant_book.dart';
import 'handshake_messages.dart';
import 'key_schedule.dart';
import 'peer_key_pins.dart';
import 'srp_pin.dart';

/// Randomness used by the handshake. Production uses the OS CSPRNG through
/// sodium; test vectors inject fixed values.
abstract interface class RemoteHandshakeEntropy {
  /// X25519 ephemeral secret (32 bytes).
  Uint8List ephemeralSecret();

  /// Handshake nonce (32 bytes).
  Uint8List nonce();

  /// Random bytes for an SRP private value (32 bytes).
  Uint8List srpPrivate();
}

final class SodiumHandshakeEntropy implements RemoteHandshakeEntropy {
  SodiumHandshakeEntropy(this._sodium);

  final SodiumSumo _sodium;

  @override
  Uint8List ephemeralSecret() => _sodium.randombytes.buf(32);

  @override
  Uint8List nonce() => _sodium.randombytes.buf(32);

  @override
  Uint8List srpPrivate() => _sodium.randombytes.buf(32);
}

enum RemoteSecurityEventKind {
  /// A handshake completed (target side: an inbound link authenticated).
  authenticated,

  /// A PIN proof failed (`PIN_INVALID`).
  pinFailed,

  /// A PIN proof failure started a lock or hard lock.
  pinLocked,

  /// The local user is being asked to allow a requester.
  approvalAsked,

  /// A handshake was refused for another reason (`code`).
  rejected,

  /// A preview link (view-only thumbnails, design §7.8a) authenticated.
  previewed,
}

/// Target-side handshake events for C2's activity ring and AppNotices
/// (design §19). Never carries PIN or key material.
@immutable
class RemoteSecurityEvent {
  const RemoteSecurityEvent({
    required this.kind,
    required this.deviceId,
    required this.at,
    this.code,
    this.web = false,
  });

  final RemoteSecurityEventKind kind;
  final String deviceId;
  final DateTime at;
  final String? code;
  final bool web;

  @override
  String toString() => 'RemoteSecurityEvent(${kind.name}, $deviceId, $code)';
}

/// [RemoteLinkSecurity] (protocol §10, design §7.5, §7.11-§7.13).
///
/// One instance per app process. The requester side keeps resumption
/// secrets in memory only, never stores a PIN, allows one automatic full
/// retry and stops after 5 failed PIN attempts per target in 15 min. The
/// target side checks `client_hello` in protocol order against the shared
/// replay guard and rate limits, asks the [RemoteRequesterGate], verifies
/// the PIN through [RemotePinAuthorityImpl] and issues grants in this
/// instance's [RemoteGrantBookImpl].
final class RemoteLinkSecurityImpl implements RemoteLinkSecurity {
  RemoteLinkSecurityImpl({
    required SodiumSumo sodium,
    required this._signer,
    required this._accountId,
    required RemotePeerKeyPins peerPins,
    required this._accountDevices,
    RemotePinAuthorityImpl? pinAuthority,
    RemoteReplayGuard? replayGuard,
    RemoteGrantBookImpl? grants,
    this._revocationEpoch,
    DateTime Function()? clock,
    RemoteHandshakeEntropy? entropy,
    this.handshakeTimeout = const Duration(seconds: 120),
    this.approvalTimeout = const Duration(seconds: 60),
    this.rejectGrace = const Duration(seconds: 30),
    this.directoryTimeout = const Duration(seconds: 10),
  }) : _sodium = sodium,
       _pins = peerPins,
       _authority = pinAuthority,
       _guard = replayGuard,
       _grants =
           grants ??
           RemoteGrantBookImpl(
             clock: clock,
             randomBytes: sodium.randombytes.buf,
           ),
       _clock = clock ?? DateTime.now,
       _entropy = entropy ?? SodiumHandshakeEntropy(sodium) {
    final authority = _authority;
    if (authority != null) {
      // Any PIN state change (set, change, disable, reset) moves the
      // generation and revokes every grant of this instance (§7.10).
      _pinWatch = authority.changes.listen(
        (status) => _grants.enforceBinding(pinGeneration: status.generation),
      );
    }
  }

  static const maxHellos = 3;
  static const timeSkew = Duration(seconds: 300);
  static const pinFailureWindow = Duration(minutes: 15);
  static const maxPinFailures = 5;
  static const grantTtlSeconds = 8 * 3600;
  static const idleTtlSeconds = 30 * 60;
  static const webIdleTtlSeconds = 60;

  final SodiumSumo _sodium;
  final RemoteDeviceSigner _signer;
  final String _accountId;
  final RemotePeerKeyPins _pins;
  final Future<List<Map<String, dynamic>>> Function() _accountDevices;
  final RemotePinAuthorityImpl? _authority;
  final RemoteReplayGuard? _guard;
  final RemoteGrantBookImpl _grants;
  final Future<int> Function()? _revocationEpoch;
  final DateTime Function() _clock;
  final RemoteHandshakeEntropy _entropy;
  final Duration handshakeTimeout;
  final Duration approvalTimeout;
  final Duration rejectGrace;
  final Duration directoryTimeout;

  StreamSubscription<RemotePinStatus>? _pinWatch;
  final Map<String, _Resumption> _resumptions = {};
  final Map<String, List<DateTime>> _pinFailures = {};
  final StreamController<RemoteSecurityEvent> _events =
      StreamController.broadcast();

  @override
  RemoteGrantBookImpl get grants => _grants;

  RemotePeerKeyPins get peerPins => _pins;

  /// Target-side events (see [RemoteSecurityEvent]).
  Stream<RemoteSecurityEvent> get events => _events.stream;

  @override
  void forgetResumption([String? peerDeviceId]) {
    final keys = [
      for (final entry in _resumptions.entries)
        if (peerDeviceId == null || entry.value.deviceId == peerDeviceId)
          entry.key,
    ];
    for (final key in keys) {
      remoteWipe(_resumptions.remove(key)?.secret);
    }
  }

  /// Requester side: whether a resumption secret is held for the target.
  @visibleForTesting
  bool hasResumption(String peerDeviceId, [String? peerInstanceId]) =>
      _resumptions.containsKey(_resumptionKey(peerDeviceId, peerInstanceId));

  void dispose() {
    unawaited(_pinWatch?.cancel());
    _pinWatch = null;
    forgetResumption();
    unawaited(_events.close());
  }

  // ---------------------------------------------------------------------
  // Shared helpers.

  void _event(
    RemoteSecurityEventKind kind,
    String deviceId, {
    String? code,
    bool web = false,
  }) {
    if (_events.isClosed) return;
    _events.add(
      RemoteSecurityEvent(
        kind: kind,
        deviceId: deviceId,
        at: _clock(),
        code: code,
        web: web,
      ),
    );
  }

  Uint8List _x25519Public(Uint8List secret) {
    final key = _sodium.secureCopy(secret);
    try {
      return _sodium.crypto.scalarmult.base(n: key);
    } finally {
      key.dispose();
    }
  }

  Uint8List _x25519Shared(Uint8List secret, Uint8List peerPublic) {
    final key = _sodium.secureCopy(secret);
    try {
      final shared = _sodium.crypto.scalarmult(n: key, p: peerPublic);
      try {
        final bytes = shared.extractBytes();
        if (bytes.every((b) => b == 0)) _protocolError();
        return bytes;
      } finally {
        shared.dispose();
      }
    } on RemoteAccessException {
      rethrow;
    } on Object {
      _protocolError();
    } finally {
      key.dispose();
    }
  }

  Future<List<Map<String, dynamic>>> _directory() =>
      _accountDevices().timeout(directoryTimeout);

  Future<RemoteAccountDevice?> _directoryEntry(String deviceId) async {
    try {
      return RemoteAccountDevice.find(await _directory(), deviceId);
    } on Object {
      return null;
    }
  }

  static String _resumptionKey(String deviceId, String? instanceId) =>
      '$deviceId|${instanceId ?? ''}';

  // ---------------------------------------------------------------------
  // Requester side.

  /// Pinned key of the target, trusting the directory on first use.
  Future<RemotePeerPin> _requesterPin(String peerDeviceId) async {
    final existing = await _pins.pin(peerDeviceId);
    if (existing != null) return existing;
    final entry = await _directoryEntry(peerDeviceId);
    if (entry == null || !entry.active) {
      throw RemoteAccessException(
        RemoteErrorCode.peerUnknown,
        deviceId: peerDeviceId,
      );
    }
    return _pins.pinFromDirectory(entry);
  }

  bool _pinAttemptsExhausted(String deviceId) {
    final now = _clock();
    final failures = _pinFailures[deviceId];
    if (failures == null) return false;
    failures.removeWhere((t) => now.difference(t) >= pinFailureWindow);
    if (failures.isEmpty) _pinFailures.remove(deviceId);
    return failures.length >= maxPinFailures;
  }

  void _recordPinFailure(String deviceId) =>
      (_pinFailures[deviceId] ??= []).add(_clock());

  Future<String?> _ask(
    RemotePinPrompt? prompt,
    RemotePinRequest request,
  ) async {
    if (prompt == null) return null;
    try {
      return await prompt(request);
    } on Object {
      return null;
    }
  }

  _Resumption? _liveResumption(String deviceId, String? instanceId) {
    final key = _resumptionKey(deviceId, instanceId);
    final resumption = _resumptions[key];
    if (resumption == null) return null;
    if (!resumption.expiresAt.isAfter(_clock())) {
      remoteWipe(_resumptions.remove(key)?.secret);
      return null;
    }
    return resumption;
  }

  @override
  Future<RemoteSecuredLink> requester({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemotePeerExpectation expectation,
    RemotePinPrompt? pinPrompt,
  }) async {
    final peerId = context.peerDeviceId;
    final io = _CountingTransport(transport);
    final linkSalt = RemoteCodec.uuidBytes(context.linkId);
    var pinned = await _requesterPin(peerId);
    final preview = context.preview;
    // A preview link never resumes nor leaves a grant behind (§7.8a).
    var resumption = preview
        ? null
        : _liveResumption(peerId, context.peerInstanceId);
    var autoRetryUsed = false;
    String? lastError;
    int? attemptsLeft;
    Duration? retryAfter;

    for (var hellos = 0; ; hellos++) {
      if (hellos >= maxHellos) {
        throw RemoteAccessException(
          lastError ?? RemoteErrorCode.protocolError,
          attemptsLeft: attemptsLeft,
          retryAfter: retryAfter,
          deviceId: peerId,
        );
      }
      final mode = preview
          ? RemoteHelloMode.preview
          : resumption != null
          ? RemoteHelloMode.resume
          : RemoteHelloMode.full;
      final ephSecret = _entropy.ephemeralSecret();
      try {
        final hello = RemoteClientHello(
          mode: mode,
          linkId: context.linkId,
          accountId: _accountId,
          requesterDeviceId: context.selfDeviceId,
          requesterPlatform: context.selfPlatform,
          targetDeviceId: peerId,
          eph: _x25519Public(ephSecret),
          nonce: _entropy.nonce(),
          grantId: resumption?.grantId,
          pinMethods: const [RemoteSrp.method],
          time: _clock(),
        );
        final helloBody = hello.encode(_signer.sign(hello.signingInput()));
        final transcript = RemoteTranscript()..add(helloBody);
        io.send(helloBody);

        final reply = RemoteHandshake.decode(await io.receive());
        if (reply['msg'] == 'reject') {
          final reject = RemoteHandshakeReject.parse(reply);
          if (reject.code == RemoteErrorCode.grantUnknown &&
              mode == RemoteHelloMode.resume &&
              !autoRetryUsed) {
            // The one automatic full retry (protocol §10.3).
            forgetResumption(peerId);
            resumption = null;
            autoRetryUsed = true;
            continue;
          }
          throw reject.toException(peerId);
        }
        final targetHelloBody = io.lastReceived!;
        final targetHello = RemoteTargetHello.parse(reply);
        if (targetHello.version != RemoteHandshake.version ||
            targetHello.linkId != context.linkId ||
            !remoteConstantTimeEquals(
              targetHello.ch,
              remoteSha256(helloBody),
            )) {
          _protocolError();
        }
        if (!remoteVerifySignature(
          _sodium,
          message: targetHello.signingInput(),
          signature: targetHello.signature!,
          publicKey: pinned.key,
        )) {
          final entry = await _directoryEntry(peerId);
          final directoryKey = entry == null
              ? null
              : RemoteCodec.tryB64u(entry.signingPublicKey, length: 32);
          if (directoryKey != null &&
              !remoteConstantTimeEquals(directoryKey, pinned.key)) {
            throw RemoteAccessException(
              RemoteErrorCode.peerKeyChanged,
              deviceId: peerId,
            );
          }
          throw RemoteAccessException(
            RemoteErrorCode.badSignature,
            deviceId: peerId,
          );
        }
        final expectedAuth = mode == RemoteHelloMode.preview
            ? {RemoteLinkAuth.preview}
            : mode == RemoteHelloMode.resume
            ? {RemoteLinkAuth.resume}
            : {
                RemoteLinkAuth.none,
                RemoteLinkAuth.approval,
                RemoteLinkAuth.pin,
              };
        if (!expectedAuth.contains(targetHello.auth)) _protocolError();
        transcript.add(targetHelloBody);
        final shared = _x25519Shared(ephSecret, targetHello.eph);
        Uint8List ikm;
        var confirmOnSuccess = false;
        var clearPinSeenOnSuccess = false;
        var pinVerified = false;
        try {
          switch (targetHello.auth) {
            case RemoteLinkAuth.resume:
              ikm = Uint8List.fromList([...shared, ...resumption!.secret]);
            case RemoteLinkAuth.preview:
              // View-only thumbnails: no PIN and no prompt. The target
              // decided from its own records (§7.8a); nothing is confirmed
              // or remembered here.
              ikm = Uint8List.fromList(shared);
            case RemoteLinkAuth.none:
            case RemoteLinkAuth.approval:
              // Downgrade and first-contact rules (protocol §10.2).
              final storedAdvert = pinned.parsedAdvert;
              if (expectation.advertPinRequired ||
                  (storedAdvert?.pinRequired ?? false)) {
                throw RemoteAccessException(
                  RemoteErrorCode.pinRequired,
                  deviceId: peerId,
                );
              }
              if (pinned.pinSeen) {
                final answer = await _ask(
                  pinPrompt,
                  RemotePinRequest(
                    kind: RemotePromptKind.pinTurnedOff,
                    deviceId: peerId,
                    deviceName: expectation.peerName,
                    keyFingerprint: pinned.fingerprint,
                  ),
                );
                if (answer == null) {
                  throw RemoteAccessException(
                    RemoteErrorCode.pinRequired,
                    deviceId: peerId,
                  );
                }
                clearPinSeenOnSuccess = true;
              }
              if (!pinned.confirmed) {
                final answer = await _ask(
                  pinPrompt,
                  RemotePinRequest(
                    kind: RemotePromptKind.unverifiedDevice,
                    deviceId: peerId,
                    deviceName: expectation.peerName,
                    keyFingerprint: pinned.fingerprint,
                  ),
                );
                if (answer == null) {
                  throw RemoteAccessException(
                    RemoteErrorCode.unverifiedDeclined,
                    deviceId: peerId,
                  );
                }
                confirmOnSuccess = true;
              }
              if (targetHello.auth == RemoteLinkAuth.approval) {
                if (pinPrompt != null) {
                  unawaited(
                    _ask(
                      pinPrompt,
                      RemotePinRequest(
                        kind: RemotePromptKind.awaitingApproval,
                        deviceId: peerId,
                        deviceName: expectation.peerName,
                        keyFingerprint: pinned.fingerprint,
                      ),
                    ),
                  );
                }
                final approval = RemoteHandshake.decode(await io.receive());
                if (approval['msg'] == 'reject') {
                  throw RemoteHandshakeReject.parse(approval)
                      .toException(peerId);
                }
                parseRemoteApprovalOk(approval);
                transcript.add(io.lastReceived!);
              }
              ikm = Uint8List.fromList(shared);
            case RemoteLinkAuth.pin:
              final params = targetHello.pin!;
              if (params.method != RemoteSrp.method ||
                  !RemoteSrp.argonParametersAllowed(
                    params.argonOps,
                    params.argonMem,
                  )) {
                throw RemoteAccessException(
                  RemoteErrorCode.unsupportedSuite,
                  deviceId: peerId,
                );
              }
              final publicB = RemoteSrp.decode(params.b);
              if (!RemoteSrp.validPublic(publicB)) _protocolError();
              if (_pinAttemptsExhausted(peerId)) {
                throw RemoteAccessException(
                  RemoteErrorCode.pinAttemptsExhausted,
                  deviceId: peerId,
                );
              }
              // Fresh user input for every attempt; never stored.
              final typed = await _ask(
                pinPrompt,
                RemotePinRequest(
                  kind: RemotePromptKind.pin,
                  deviceId: peerId,
                  deviceName: expectation.peerName,
                  keyFingerprint: pinned.fingerprint,
                  lastError: lastError,
                  attemptsLeft: attemptsLeft,
                  retryAfter: retryAfter,
                ),
              );
              if (typed == null) {
                throw RemoteAccessException(
                  RemoteErrorCode.pinCancelled,
                  deviceId: peerId,
                );
              }
              final proof = _srpProof(
                typed,
                params,
                publicB,
                RemoteSrp.identity(_accountId, peerId),
              );
              final proofBody = RemotePinProof(
                proof.publicA,
                proof.m1,
              ).encode();
              transcript.add(proofBody);
              io.send(proofBody);
              final answer = RemoteHandshake.decode(await io.receive());
              if (answer['msg'] == 'reject') {
                final reject = RemoteHandshakeReject.parse(answer);
                proof.wipe();
                // Every proof not answered by a verified pin_ok counts, so an
                // impostor target cannot dodge the limit by its reject code.
                _recordPinFailure(peerId);
                if (reject.code == RemoteErrorCode.pinInvalid) {
                  lastError = reject.code;
                  attemptsLeft = reject.attemptsLeft;
                  retryAfter = null;
                  continue;
                }
                if (reject.code == RemoteErrorCode.pinChanged &&
                    !autoRetryUsed) {
                  autoRetryUsed = true;
                  lastError = reject.code;
                  attemptsLeft = null;
                  retryAfter = null;
                  continue;
                }
                throw reject.toException(peerId);
              }
              final m2 = parseRemotePinOk(answer);
              if (!remoteConstantTimeEquals(m2, proof.m2)) {
                proof.wipe();
                _recordPinFailure(peerId);
                // Never retried automatically (protocol §10.3).
                throw RemoteAccessException(
                  RemoteErrorCode.targetUnverified,
                  deviceId: peerId,
                );
              }
              transcript.add(io.lastReceived!);
              ikm = Uint8List.fromList([...shared, ...proof.sessionKey]);
              proof.wipe();
              pinVerified = true;
          }
        } finally {
          remoteWipe(shared);
        }

        final thH = transcript.hash();
        final keys = RemoteLinkKeys.derive(
          ikm: ikm,
          transcriptHash: thH,
          linkSalt: linkSalt,
        );
        remoteWipe(ikm);
        try {
          final finishedBody = encodeRemoteFinished(keys.requesterMac(thH));
          transcript.add(finishedBody);
          io.send(finishedBody);
          final finished = RemoteHandshake.decode(await io.receive());
          if (finished['msg'] == 'reject') {
            throw RemoteHandshakeReject.parse(finished).toException(peerId);
          }
          final macT = parseRemoteFinished(finished);
          if (!remoteConstantTimeEquals(
            macT,
            keys.targetMac(transcript.hash()),
          )) {
            throw RemoteAccessException(
              RemoteErrorCode.badSignature,
              deviceId: peerId,
            );
          }
          // Authenticated: persist what the user confirmed or SRP proved.
          if (pinVerified) {
            await _pins.markPinSeen(peerId);
          } else {
            if (clearPinSeenOnSuccess) await _pins.clearPinSeen(peerId);
            if (confirmOnSuccess) await _pins.markConfirmed(peerId);
          }
          pinned = await _pins.pin(peerId) ?? pinned;

          final cipher = RemoteXChaChaFrameCipher(
            sodium: _sodium,
            linkId: linkSalt,
            sendKey: keys.keyRequesterToTarget,
            sendIv: keys.ivRequesterToTarget,
            receiveKey: keys.keyTargetToRequester,
            receiveIv: keys.ivTargetToRequester,
            nextSendSeq: io.sent,
            nextReceiveSeq: io.received,
          );
          final selfWeb = context.selfPlatform == 'web';
          void Function(Map<String, Object?>)? acceptGrant;
          if (targetHello.auth != RemoteLinkAuth.resume &&
              targetHello.auth != RemoteLinkAuth.preview &&
              targetHello.grantTtl > 0 &&
              !selfWeb) {
            final secret = Uint8List.fromList(keys.grantSecret);
            var used = false;
            acceptGrant = (grant) {
              if (used) return;
              used = true;
              _acceptGrant(
                peerId,
                context.peerInstanceId,
                grant,
                secret,
                maxTtl: targetHello.grantTtl,
              );
            };
          }
          return RemoteSecuredLink(
            cipher: cipher,
            auth: targetHello.auth,
            tier: targetHello.auth == RemoteLinkAuth.preview
                ? RemoteRequesterTier.preview
                : selfWeb
                ? RemoteRequesterTier.limited
                : RemoteRequesterTier.strong,
            peerPlatform: pinned.parsedAdvert?.platform ?? pinned.platform,
            grantId: targetHello.auth == RemoteLinkAuth.resume
                ? resumption!.grantId
                : null,
            grantExpiresAt: targetHello.auth == RemoteLinkAuth.resume
                ? resumption!.expiresAt
                : null,
            acceptGrant: acceptGrant,
          );
        } finally {
          keys.wipe();
        }
      } finally {
        remoteWipe(ephSecret);
      }
    }
  }

  _SrpProof _srpProof(
    String pin,
    RemoteTargetPinParams params,
    BigInt publicB,
    Uint8List identity,
  ) {
    final password = RemoteSrp.stretch(
      _sodium,
      pin: pin,
      argonSalt: params.argonSalt,
      ops: params.argonOps,
      mem: params.argonMem,
    );
    final BigInt x;
    try {
      x = RemoteSrp.x(params.srpSalt, identity, password);
    } finally {
      remoteWipe(password);
    }
    final randomA = _entropy.srpPrivate();
    final a = RemoteSrp.privateValue(randomA);
    remoteWipe(randomA);
    final publicA = RemoteSrp.publicA(a);
    final u = RemoteSrp.u(publicA, publicB);
    if (u == BigInt.zero) _protocolError();
    final s = RemoteSrp.requesterS(b: publicB, x: x, a: a, u: u);
    final m1 = RemoteSrp.m1(publicA, publicB, s);
    return _SrpProof(
      publicA: RemoteSrp.pad(publicA),
      m1: m1,
      m2: RemoteSrp.m2(publicA, m1, s),
      sessionKey: RemoteSrp.sessionKey(s),
    );
  }

  void _acceptGrant(
    String deviceId,
    String? instanceId,
    Map<String, Object?> grant,
    Uint8List secret, {
    required int maxTtl,
  }) {
    final now = _clock();
    final id = grant['grant_id'];
    final expires = RemoteCodec.tryTimestamp(grant['expires_at']);
    final idle = grant['idle_ttl'];
    final valid =
        grant['t'] == 'grant' &&
        grant.keys.every(
          (k) => const {'t', 'grant_id', 'expires_at', 'idle_ttl'}.contains(k),
        ) &&
        RemoteCodec.tryB64u(id, length: 16) != null &&
        expires != null &&
        expires.isAfter(now) &&
        !expires.isAfter(now.add(Duration(seconds: maxTtl + 300))) &&
        idle is int &&
        idle > 0;
    if (!valid) {
      remoteWipe(secret);
      return;
    }
    final key = _resumptionKey(deviceId, instanceId);
    remoteWipe(_resumptions.remove(key)?.secret);
    _resumptions[key] = _Resumption(
      deviceId: deviceId,
      grantId: id! as String,
      secret: secret,
      expiresAt: expires,
    );
  }

  // ---------------------------------------------------------------------
  // Target side.

  @override
  Future<RemoteSecuredLink> target({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemoteRequesterGate gate,
  }) async {
    final authority = _authority;
    final guard = _guard;
    if (authority == null || guard == null) {
      throw const RemoteAccessException(RemoteErrorCode.platformUnsupported);
    }
    final io = _CountingTransport(transport);
    final deadline = _clock().add(handshakeTimeout);
    final state = _TargetLinkState();
    try {
      var wait = handshakeTimeout;
      for (var hellos = 0; ; hellos++) {
        final remaining = deadline.difference(_clock());
        if (remaining <= Duration.zero) {
          throw const RemoteAccessException(RemoteErrorCode.handshakeTimeout);
        }
        final Uint8List body;
        try {
          body = await io.receive().timeout(
            wait < remaining ? wait : remaining,
          );
        } on TimeoutException {
          throw RemoteAccessException(
            hellos == 0 || wait >= remaining
                ? RemoteErrorCode.handshakeTimeout
                : (state.lastReject ?? RemoteErrorCode.handshakeTimeout),
            deviceId: context.peerDeviceId,
          );
        }
        final Map<String, Object?> message;
        try {
          message = RemoteHandshake.decode(body);
        } on RemoteAccessException {
          _sendReject(io, RemoteErrorCode.protocolError);
          rethrow;
        }
        if (message['msg'] != 'client_hello' || hellos >= maxHellos) {
          // `server_open` on a device link, or anything out of order.
          _sendReject(io, RemoteErrorCode.protocolError);
          _protocolError();
        }
        final outcome = await _targetAttempt(
          context: context,
          io: io,
          gate: gate,
          authority: authority,
          guard: guard,
          helloBody: body,
          message: message,
          state: state,
          deadline: deadline,
        );
        final link = outcome.link;
        if (link != null) return link;
        final rejection = outcome.rejection!;
        state.lastReject = rejection.code;
        _sendReject(io, rejection.code, rejection: rejection);
        if (outcome.terminal || hellos + 1 >= maxHellos) {
          throw RemoteAccessException(
            rejection.code,
            retryAfter: rejection.retryAfter,
            attemptsLeft: rejection.attemptsLeft,
            deviceId: context.peerDeviceId,
          );
        }
        wait = rejectGrace;
      }
    } finally {
      if (state.admitted) {
        try {
          await guard.release(context.linkId);
        } on Object {
          // Expires on its own after the in-flight TTL.
        }
      }
    }
  }

  void _sendReject(
    _CountingTransport io,
    String code, {
    RemoteAccessException? rejection,
  }) {
    final retry = rejection?.retryAfter;
    io.send(
      RemoteHandshakeReject(
        code,
        attemptsLeft: code == RemoteErrorCode.pinInvalid
            ? rejection?.attemptsLeft
            : null,
        retryAfter:
            (code == RemoteErrorCode.pinLocked ||
                    code == RemoteErrorCode.handshakeRateLimited) &&
                retry != null
            ? retry.inSeconds
            : null,
      ).encode(),
    );
  }

  static const _terminalCodes = {
    RemoteErrorCode.peerDenied,
    RemoteErrorCode.peerNotAllowed,
    RemoteErrorCode.helloReplayed,
    RemoteErrorCode.badSignature,
    RemoteErrorCode.accountMismatch,
    RemoteErrorCode.peerUnknown,
    RemoteErrorCode.peerKeyChanged,
    RemoteErrorCode.protocolError,
  };

  _TargetOutcome _reject(
    String code, {
    Duration? retryAfter,
    int? attemptsLeft,
  }) => _TargetOutcome.rejected(
    RemoteAccessException(
      code,
      retryAfter: retryAfter,
      attemptsLeft: attemptsLeft,
    ),
    terminal: _terminalCodes.contains(code),
  );

  Future<_TargetOutcome> _targetAttempt({
    required RemoteLinkContext context,
    required _CountingTransport io,
    required RemoteRequesterGate gate,
    required RemotePinAuthorityImpl authority,
    required RemoteReplayGuard guard,
    required Uint8List helloBody,
    required Map<String, Object?> message,
    required _TargetLinkState state,
    required DateTime deadline,
  }) async {
    final RemoteClientHello hello;
    try {
      hello = RemoteClientHello.parse(message);
    } on RemoteAccessException {
      return _reject(RemoteErrorCode.protocolError);
    }
    final requesterId = hello.requesterDeviceId;
    // 1-4: suite, link, account, target.
    if (hello.version != RemoteHandshake.version ||
        hello.suite != RemoteHandshake.suite) {
      return _reject(RemoteErrorCode.unsupportedSuite);
    }
    if (hello.linkId != context.linkId) {
      return _reject(RemoteErrorCode.helloReplayed);
    }
    if (hello.accountId != _accountId) {
      return _reject(RemoteErrorCode.accountMismatch);
    }
    if (hello.targetDeviceId != _signer.deviceId) {
      return _reject(RemoteErrorCode.helloReplayed);
    }
    // 5: the requester is the linked peer and an active account device.
    if (requesterId != context.peerDeviceId ||
        requesterId == _signer.deviceId) {
      return _reject(RemoteErrorCode.peerUnknown);
    }
    final entry = await _directoryEntry(requesterId);
    if (entry == null || !entry.active) {
      return _reject(RemoteErrorCode.peerUnknown);
    }
    // 6: signature with the pinned key (trust on first use from the
    // directory; a different directory key is PEER_KEY_CHANGED for ever).
    final RemotePeerPin pinned;
    try {
      pinned = await _pins.pinFromDirectory(entry);
    } on RemoteAccessException catch (error) {
      return _reject(error.code);
    }
    if (!remoteVerifySignature(
      _sodium,
      message: hello.signingInput(),
      signature: hello.signature!,
      publicKey: pinned.key,
    )) {
      return _reject(RemoteErrorCode.badSignature);
    }
    // 7: freshness.
    if (hello.time.difference(_clock()).abs() > timeSkew) {
      return _reject(RemoteErrorCode.helloReplayed);
    }
    // 8-10: replay guard, deny list, rate limits (shared by every window).
    final decision = await gate.decision(requesterId);
    final admitted = await guard.admit(
      requesterDeviceId: requesterId,
      nonce: RemoteCodec.b64u(hello.nonce),
      linkId: context.linkId,
      continuingLink: state.linkRecorded,
      denied: decision == RemoteRequesterDecision.denied,
      preview: hello.mode == RemoteHelloMode.preview,
    );
    if (admitted?.code != RemoteErrorCode.helloReplayed) {
      state.linkRecorded = true;
    }
    if (admitted != null) {
      _event(
        RemoteSecurityEventKind.rejected,
        requesterId,
        code: admitted.code,
      );
      return _reject(admitted.code, retryAfter: admitted.retryAfter);
    }
    state.admitted = true;

    final web =
        hello.requesterPlatform == 'web' ||
        pinned.platform == 'web' ||
        entry.platform == 'web';
    final allowRequest = RemoteAllowRequest(
      deviceId: requesterId,
      deviceName: entry.name,
      platform: web ? 'web' : hello.requesterPlatform,
      keyFingerprint: pinned.fingerprint,
    );
    try {
      await gate.remember(allowRequest);
    } on Object {
      // The Devices list is informational; the handshake goes on.
    }

    final epoch = await _currentEpoch();
    RemoteLinkAuth auth;
    RemoteRequesterTier tier;
    var pinVerified = false;
    var allowed = decision == RemoteRequesterDecision.allowed;
    RemotePinChallenge? challenge;
    BigInt? privateB;
    ({Uint8List secret, RemoteGrantView view})? resumed;
    int generation;

    if (hello.mode == RemoteHelloMode.preview) {
      // A PIN-less, view-only link for thumbnails (design §7.8a): only for
      // a native device that authenticated in full under the current
      // revocation epoch and PIN generation (or, with the PIN off, one the
      // user allowed). Never prompts on this device.
      final status = await authority.status();
      generation = status.generation;
      final trusted =
          !web &&
          ((status.state == RemotePinState.off && allowed) ||
              await gate.previewTrusted(
                requesterId,
                epoch: epoch,
                generation: generation,
              ));
      if (!trusted) {
        _event(
          RemoteSecurityEventKind.rejected,
          requesterId,
          code: RemoteErrorCode.previewNotAllowed,
          web: web,
        );
        return _reject(RemoteErrorCode.previewNotAllowed);
      }
      auth = RemoteLinkAuth.preview;
      tier = RemoteRequesterTier.preview;
    } else if (hello.mode == RemoteHelloMode.resume) {
      generation = await authority.generation();
      resumed = _grants.resume(
        grantId: hello.grantId!,
        requesterDeviceId: requesterId,
        revocationEpoch: epoch,
        pinGeneration: generation,
      );
      if (resumed == null) return _reject(RemoteErrorCode.grantUnknown);
      auth = RemoteLinkAuth.resume;
      tier = resumed.view.tier;
      pinVerified = resumed.view.pinVerified;
    } else {
      challenge = await authority.challenge(() {
        final randomB = _entropy.srpPrivate();
        final value = RemoteSrp.privateValue(randomB);
        remoteWipe(randomB);
        return privateB = value;
      });
      generation = challenge.generation;
      if (challenge.enabled) {
        if (!hello.pinMethods.contains(RemoteSrp.method)) {
          return _reject(RemoteErrorCode.unsupportedSuite);
        }
        final lock = challenge.rejection;
        if (lock != null) {
          return _reject(lock.code, retryAfter: lock.retryAfter);
        }
        auth = RemoteLinkAuth.pin;
      } else {
        auth = allowed ? RemoteLinkAuth.none : RemoteLinkAuth.approval;
      }
      tier = RemoteRequesterTier.strong;
    }

    final ephSecret = _entropy.ephemeralSecret();
    try {
      final transcript = RemoteTranscript()..add(helloBody);
      final targetHello = RemoteTargetHello(
        linkId: context.linkId,
        ch: remoteSha256(helloBody),
        eph: _x25519Public(ephSecret),
        nonce: _entropy.nonce(),
        auth: auth,
        pin: auth == RemoteLinkAuth.pin
            ? RemoteTargetPinParams(
                argonSalt: challenge!.argonSalt!,
                argonOps: challenge.argonOps,
                argonMem: challenge.argonMem,
                srpSalt: challenge.srpSalt!,
                b: challenge.publicB!,
              )
            : null,
        grantTtl: web || auth == RemoteLinkAuth.preview ? 0 : grantTtlSeconds,
        idleTtl: web ? webIdleTtlSeconds : idleTtlSeconds,
      );
      final targetHelloBody = targetHello.encode(
        _signer.sign(targetHello.signingInput()),
      );
      transcript.add(targetHelloBody);
      io.send(targetHelloBody);
      final shared = _x25519Shared(ephSecret, hello.eph);

      Uint8List ikm;
      switch (auth) {
        case RemoteLinkAuth.resume:
          ikm = Uint8List.fromList([...shared, ...resumed!.secret]);
          remoteWipe(resumed.secret);
        case RemoteLinkAuth.none:
        case RemoteLinkAuth.preview:
          ikm = Uint8List.fromList(shared);
        case RemoteLinkAuth.approval:
          _event(RemoteSecurityEventKind.approvalAsked, requesterId, web: web);
          bool? answer;
          try {
            final remaining = deadline.difference(_clock());
            answer = await gate
                .approve(allowRequest)
                .timeout(
                  remaining < approvalTimeout ? remaining : approvalTimeout,
                );
          } on Object {
            answer = null;
          }
          if (answer != true) {
            remoteWipe(shared);
            return _reject(
              answer == false
                  ? RemoteErrorCode.peerDenied
                  : RemoteErrorCode.peerNotAllowed,
            );
          }
          allowed = true;
          final approvalBody = encodeRemoteApprovalOk();
          transcript.add(approvalBody);
          io.send(approvalBody);
          ikm = Uint8List.fromList(shared);
        case RemoteLinkAuth.pin:
          final proofBody = await _receiveBefore(io, deadline);
          final RemotePinProof proof;
          try {
            proof = RemotePinProof.parse(RemoteHandshake.decode(proofBody));
          } on RemoteAccessException {
            remoteWipe(shared);
            return _reject(RemoteErrorCode.protocolError);
          }
          transcript.add(proofBody);
          final result = await authority.checkProof(
            generation: challenge!.generation,
            privateB: privateB!,
            publicB: challenge.publicB!,
            publicA: proof.a,
            m1: proof.m1,
          );
          if (!result.ok) {
            remoteWipe(shared);
            final rejection = result.rejection!;
            _event(
              rejection.code == RemoteErrorCode.pinInvalid
                  ? RemoteSecurityEventKind.pinFailed
                  : RemoteSecurityEventKind.pinLocked,
              requesterId,
              code: rejection.code,
              web: web,
            );
            return _reject(
              rejection.code,
              retryAfter: rejection.retryAfter,
              attemptsLeft: rejection.attemptsLeft,
            );
          }
          final pinOkBody = encodeRemotePinOk(result.m2!);
          transcript.add(pinOkBody);
          io.send(pinOkBody);
          ikm = Uint8List.fromList([...shared, ...result.sessionKey!]);
          remoteWipe(result.sessionKey);
          pinVerified = true;
          tier = allowed || !web
              ? RemoteRequesterTier.strong
              : RemoteRequesterTier.limited;
      }
      remoteWipe(shared);

      final linkSalt = RemoteCodec.uuidBytes(context.linkId);
      final thH = transcript.hash();
      final keys = RemoteLinkKeys.derive(
        ikm: ikm,
        transcriptHash: thH,
        linkSalt: linkSalt,
      );
      remoteWipe(ikm);
      try {
        final finishedBody = await _receiveBefore(io, deadline);
        final Uint8List macR;
        try {
          macR = parseRemoteFinished(RemoteHandshake.decode(finishedBody));
        } on RemoteAccessException {
          return _reject(RemoteErrorCode.protocolError);
        }
        if (!remoteConstantTimeEquals(macR, keys.requesterMac(thH))) {
          return _reject(RemoteErrorCode.badSignature);
        }
        transcript.add(finishedBody);
        io.send(encodeRemoteFinished(keys.targetMac(transcript.hash())));

        final RemoteGrantView grant;
        if (auth == RemoteLinkAuth.resume) {
          grant = resumed!.view;
        } else {
          final preview = auth == RemoteLinkAuth.preview;
          grant = _grants.issue(
            requesterDeviceId: requesterId,
            tier: tier,
            pinVerified: pinVerified,
            resumable: !web && !preview,
            revocationEpoch: epoch,
            pinGeneration: generation,
            // Web requesters and previews get no resumable grant, so no
            // secret is kept.
            grantSecret: web || preview ? Uint8List(0) : keys.grantSecret,
          );
        }
        _grants.linkOpened(grant.grantId);
        if (pinVerified || auth == RemoteLinkAuth.approval) {
          try {
            await _pins.markConfirmed(requesterId);
          } on Object {
            // Informational.
          }
        }
        if (!web && auth != RemoteLinkAuth.preview) {
          // Previews from this device need no PIN until the epoch or the
          // PIN changes (design §7.8a).
          try {
            await gate.trustPreview(
              requesterId,
              epoch: epoch,
              generation: generation,
            );
          } on Object {
            // Only previews depend on it.
          }
        }
        if (auth == RemoteLinkAuth.preview) {
          _event(RemoteSecurityEventKind.previewed, requesterId);
        } else {
          _event(RemoteSecurityEventKind.authenticated, requesterId, web: web);
        }
        return _TargetOutcome.ok(
          RemoteSecuredLink(
            cipher: RemoteXChaChaFrameCipher(
              sodium: _sodium,
              linkId: linkSalt,
              sendKey: keys.keyTargetToRequester,
              sendIv: keys.ivTargetToRequester,
              receiveKey: keys.keyRequesterToTarget,
              receiveIv: keys.ivRequesterToTarget,
              nextSendSeq: io.sent,
              nextReceiveSeq: io.received,
            ),
            auth: auth,
            tier: tier,
            peerPlatform: web ? 'web' : hello.requesterPlatform,
            grantId: grant.grantId,
            grantExpiresAt: grant.expiresAt,
          ),
        );
      } finally {
        keys.wipe();
      }
    } finally {
      remoteWipe(ephSecret);
    }
  }

  Future<Uint8List> _receiveBefore(_CountingTransport io, DateTime deadline) {
    final remaining = deadline.difference(_clock());
    if (remaining <= Duration.zero) {
      throw const RemoteAccessException(RemoteErrorCode.handshakeTimeout);
    }
    return io.receive().timeout(
      remaining,
      onTimeout: () =>
          throw const RemoteAccessException(RemoteErrorCode.handshakeTimeout),
    );
  }

  Future<int> _currentEpoch() async {
    final provider = _revocationEpoch;
    if (provider == null) return 0;
    return provider();
  }
}

Never _protocolError() =>
    throw const RemoteAccessException(RemoteErrorCode.protocolError);

/// Counts HELLO frames in each direction so the frame cipher starts at the
/// right `seq` (every binary frame counts, protocol §9.2).
final class _CountingTransport {
  _CountingTransport(this._inner);

  final RemoteHandshakeTransport _inner;
  int sent = 0;
  int received = 0;
  Uint8List? lastReceived;

  void send(Uint8List body) {
    _inner.sendHello(body);
    sent++;
  }

  Future<Uint8List> receive() async {
    final body = await _inner.receiveHello();
    received++;
    lastReceived = body;
    return body;
  }
}

final class _TargetLinkState {
  bool linkRecorded = false;
  bool admitted = false;
  String? lastReject;
}

final class _TargetOutcome {
  _TargetOutcome.ok(this.link) : rejection = null, terminal = false;
  _TargetOutcome.rejected(this.rejection, {required this.terminal})
    : link = null;

  final RemoteSecuredLink? link;
  final RemoteAccessException? rejection;
  final bool terminal;
}

final class _Resumption {
  _Resumption({
    required this.deviceId,
    required this.grantId,
    required this.secret,
    required this.expiresAt,
  });

  final String deviceId;
  final String grantId;
  final Uint8List secret;
  final DateTime expiresAt;
}

final class _SrpProof {
  _SrpProof({
    required this.publicA,
    required this.m1,
    required this.m2,
    required this.sessionKey,
  });

  final Uint8List publicA;
  final Uint8List m1;
  final Uint8List m2;
  final Uint8List sessionKey;

  void wipe() {
    remoteWipe(m2);
    remoteWipe(sessionKey);
  }
}
