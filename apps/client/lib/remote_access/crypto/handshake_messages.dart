import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../crypto/jcs.dart';
import '../contracts.dart';
import 'codec.dart';
import 'srp_pin.dart';

/// Handshake message bodies (protocol §10). Every body is the JCS encoding
/// of a JSON object; parsing is strict (unknown or missing fields, wrong
/// types, non-canonical encodings and oversized bodies are rejected with
/// `PROTOCOL_ERROR`).
abstract final class RemoteHandshake {
  static const version = 1;
  static const suite = 'RA1-X25519-SHA256-XCHACHA20POLY1305';
  static const maxBodyBytes = 32768;
  static const clientHelloDomain = 'atermius-ra-v1 client_hello';
  static const targetHelloDomain = 'atermius-ra-v1 target_hello';

  /// Bytes signed for a HELLO: `domain || 0x00 || JCS(object without sig)`.
  static Uint8List signingInput(String domain, Map<String, Object?> unsigned) =>
      Uint8List.fromList([
        ...utf8.encode(domain),
        0,
        ...utf8.encode(canonicalJson(unsigned)),
      ]);

  static Uint8List encode(Map<String, Object?> message) =>
      Uint8List.fromList(utf8.encode(canonicalJson(message)));

  /// Decodes a HELLO body into its `msg` name and fields.
  static Map<String, Object?> decode(Uint8List body) {
    if (body.isEmpty || body.length > maxBodyBytes) _bad();
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } on FormatException {
      _bad();
    }
    if (decoded is! Map) _bad();
    final map = Map<String, Object?>.from(decoded);
    final String canonical;
    try {
      canonical = canonicalJson(map);
    } on ArgumentError {
      _bad();
    }
    if (!listEquals(utf8.encode(canonical), body)) _bad();
    if (map['msg'] is! String) _bad();
    return map;
  }
}

Never _bad() =>
    throw const RemoteAccessException(RemoteErrorCode.protocolError);

void _fields(
  Map<String, Object?> map,
  Set<String> required, [
  Set<String> optional = const {},
]) {
  for (final key in map.keys) {
    if (!required.contains(key) && !optional.contains(key)) _bad();
  }
  for (final key in required) {
    if (!map.containsKey(key)) _bad();
  }
}

String _string(Object? value) => value is String ? value : _bad();

int _int(Object? value, {int min = 0, int max = 9007199254740991}) {
  if (value is! int || value < min || value > max) _bad();
  return value;
}

String _uuid(Object? value) =>
    RemoteCodec.isUuid(value) ? value! as String : _bad();

String _platform(Object? value) {
  const platforms = {
    'windows',
    'macos',
    'linux',
    'android',
    'ios',
    'web',
    'unknown',
  };
  final text = _string(value);
  return platforms.contains(text) ? text : _bad();
}

/// `preview`: a PIN-less, view-only link (design §7.8a); sent only to
/// targets that advertise `session_preview`.
enum RemoteHelloMode { full, resume, preview }

/// `client_hello` (protocol §10.1).
@immutable
class RemoteClientHello {
  const RemoteClientHello({
    required this.mode,
    required this.linkId,
    required this.accountId,
    required this.requesterDeviceId,
    required this.requesterPlatform,
    required this.targetDeviceId,
    required this.eph,
    required this.nonce,
    required this.time,
    required this.pinMethods,
    this.grantId,
    this.signature,
    this.version = RemoteHandshake.version,
    this.suite = RemoteHandshake.suite,
  });

  final int version;
  final String suite;
  final RemoteHelloMode mode;
  final String linkId;
  final String accountId;
  final String requesterDeviceId;
  final String requesterPlatform;
  final String targetDeviceId;
  final Uint8List eph;
  final Uint8List nonce;
  final String? grantId;
  final List<String> pinMethods;
  final DateTime time;
  final Uint8List? signature;

  Map<String, Object?> unsignedJson() => {
    'msg': 'client_hello',
    'v': version,
    'suite': suite,
    'mode': mode.name,
    'link_id': linkId,
    'account_id': accountId,
    'requester_device_id': requesterDeviceId,
    'requester_platform': requesterPlatform,
    'target_device_id': targetDeviceId,
    'eph': RemoteCodec.b64u(eph),
    'nonce': RemoteCodec.b64u(nonce),
    if (grantId != null) 'grant_id': grantId,
    'pin_methods': pinMethods,
    'time': RemoteCodec.timestamp(time),
  };

  Uint8List signingInput() => RemoteHandshake.signingInput(
    RemoteHandshake.clientHelloDomain,
    unsignedJson(),
  );

  Uint8List encode(Uint8List signature) => RemoteHandshake.encode({
    ...unsignedJson(),
    'sig': RemoteCodec.b64u(signature),
  });

  /// Strict parse. `v` and `suite` are returned as sent so the target can
  /// answer `UNSUPPORTED_SUITE` for unknown values.
  static RemoteClientHello parse(Map<String, Object?> map) {
    if (map['msg'] != 'client_hello') _bad();
    _fields(
      map,
      const {
        'msg',
        'v',
        'suite',
        'mode',
        'link_id',
        'account_id',
        'requester_device_id',
        'requester_platform',
        'target_device_id',
        'eph',
        'nonce',
        'pin_methods',
        'time',
        'sig',
      },
      const {'grant_id'},
    );
    final mode = switch (map['mode']) {
      'full' => RemoteHelloMode.full,
      'resume' => RemoteHelloMode.resume,
      'preview' => RemoteHelloMode.preview,
      _ => _bad(),
    };
    final grantId = map['grant_id'];
    if ((mode == RemoteHelloMode.resume) != (grantId != null)) _bad();
    if (grantId != null) RemoteCodec.b64uField(grantId, length: 16);
    final methods = map['pin_methods'];
    if (methods is! List ||
        methods.length > 8 ||
        !methods.every((m) => m is String && m.length <= 64)) {
      _bad();
    }
    final time = RemoteCodec.tryTimestamp(map['time']) ?? _bad();
    return RemoteClientHello(
      version: _int(map['v']),
      suite: _string(map['suite']),
      mode: mode,
      linkId: _uuid(map['link_id']),
      accountId: _uuid(map['account_id']),
      requesterDeviceId: _uuid(map['requester_device_id']),
      requesterPlatform: _platform(map['requester_platform']),
      targetDeviceId: _uuid(map['target_device_id']),
      eph: RemoteCodec.b64uField(map['eph'], length: 32),
      nonce: RemoteCodec.b64uField(map['nonce'], length: 32),
      grantId: grantId as String?,
      pinMethods: methods.cast<String>(),
      time: time,
      signature: RemoteCodec.b64uField(map['sig'], length: 64),
    );
  }
}

/// `target_hello.pin` (protocol §10.2).
@immutable
class RemoteTargetPinParams {
  const RemoteTargetPinParams({
    required this.argonSalt,
    required this.argonOps,
    required this.argonMem,
    required this.srpSalt,
    required this.b,
    this.method = RemoteSrp.method,
  });

  final String method;
  final Uint8List argonSalt;
  final int argonOps;
  final int argonMem;
  final Uint8List srpSalt;

  /// `B`, 256 bytes.
  final Uint8List b;

  Map<String, Object?> toJson() => {
    'method': method,
    'argon_salt': RemoteCodec.b64u(argonSalt),
    'argon_ops': argonOps,
    'argon_mem': argonMem,
    'srp_salt': RemoteCodec.b64u(srpSalt),
    'B': RemoteCodec.b64u(b),
  };

  static RemoteTargetPinParams parse(Object? value) {
    if (value is! Map) _bad();
    final map = Map<String, Object?>.from(value);
    _fields(map, const {
      'method',
      'argon_salt',
      'argon_ops',
      'argon_mem',
      'srp_salt',
      'B',
    });
    return RemoteTargetPinParams(
      method: _string(map['method']),
      argonSalt: RemoteCodec.b64uField(
        map['argon_salt'],
        length: RemoteSrp.argonSaltBytes,
      ),
      argonOps: _int(map['argon_ops'], max: 1 << 30),
      argonMem: _int(map['argon_mem'], max: 1 << 40),
      srpSalt: RemoteCodec.b64uField(
        map['srp_salt'],
        length: RemoteSrp.srpSaltBytes,
      ),
      b: RemoteCodec.b64uField(map['B'], length: RemoteSrp.padLength),
    );
  }
}

/// `target_hello` (protocol §10.2).
@immutable
class RemoteTargetHello {
  const RemoteTargetHello({
    required this.linkId,
    required this.ch,
    required this.eph,
    required this.nonce,
    required this.auth,
    required this.grantTtl,
    required this.idleTtl,
    this.pin,
    this.signature,
    this.version = RemoteHandshake.version,
  });

  final int version;
  final String linkId;
  final Uint8List ch;
  final Uint8List eph;
  final Uint8List nonce;
  final RemoteLinkAuth auth;
  final RemoteTargetPinParams? pin;
  final int grantTtl;
  final int idleTtl;
  final Uint8List? signature;

  Map<String, Object?> unsignedJson() => {
    'msg': 'target_hello',
    'v': version,
    'link_id': linkId,
    'ch': RemoteCodec.b64u(ch),
    'eph': RemoteCodec.b64u(eph),
    'nonce': RemoteCodec.b64u(nonce),
    'auth': auth.name,
    if (pin != null) 'pin': pin!.toJson(),
    'policy': {'grant_ttl': grantTtl, 'idle_ttl': idleTtl},
  };

  Uint8List signingInput() => RemoteHandshake.signingInput(
    RemoteHandshake.targetHelloDomain,
    unsignedJson(),
  );

  Uint8List encode(Uint8List signature) => RemoteHandshake.encode({
    ...unsignedJson(),
    'sig': RemoteCodec.b64u(signature),
  });

  static RemoteTargetHello parse(Map<String, Object?> map) {
    if (map['msg'] != 'target_hello') _bad();
    _fields(
      map,
      const {
        'msg',
        'v',
        'link_id',
        'ch',
        'eph',
        'nonce',
        'auth',
        'policy',
        'sig',
      },
      const {'pin'},
    );
    final auth = switch (map['auth']) {
      'none' => RemoteLinkAuth.none,
      'approval' => RemoteLinkAuth.approval,
      'pin' => RemoteLinkAuth.pin,
      'resume' => RemoteLinkAuth.resume,
      'preview' => RemoteLinkAuth.preview,
      _ => _bad(),
    };
    if ((auth == RemoteLinkAuth.pin) != map.containsKey('pin')) _bad();
    final policy = map['policy'];
    if (policy is! Map) _bad();
    final policyMap = Map<String, Object?>.from(policy);
    _fields(policyMap, const {'grant_ttl', 'idle_ttl'});
    return RemoteTargetHello(
      version: _int(map['v']),
      linkId: _uuid(map['link_id']),
      ch: RemoteCodec.b64uField(map['ch'], length: 32),
      eph: RemoteCodec.b64uField(map['eph'], length: 32),
      nonce: RemoteCodec.b64uField(map['nonce'], length: 32),
      auth: auth,
      pin: auth == RemoteLinkAuth.pin
          ? RemoteTargetPinParams.parse(map['pin'])
          : null,
      grantTtl: _int(policyMap['grant_ttl'], max: 7 * 24 * 3600),
      idleTtl: _int(policyMap['idle_ttl'], max: 7 * 24 * 3600),
      signature: RemoteCodec.b64uField(map['sig'], length: 64),
    );
  }
}

/// `pin_proof` (protocol §10.3).
@immutable
class RemotePinProof {
  const RemotePinProof(this.a, this.m1);

  final Uint8List a;
  final Uint8List m1;

  Uint8List encode() => RemoteHandshake.encode({
    'msg': 'pin_proof',
    'A': RemoteCodec.b64u(a),
    'M1': RemoteCodec.b64u(m1),
  });

  static RemotePinProof parse(Map<String, Object?> map) {
    if (map['msg'] != 'pin_proof') _bad();
    _fields(map, const {'msg', 'A', 'M1'});
    return RemotePinProof(
      RemoteCodec.b64uField(map['A'], length: RemoteSrp.padLength),
      RemoteCodec.b64uField(map['M1'], length: 32),
    );
  }
}

/// `pin_ok` (protocol §10.3).
Uint8List encodeRemotePinOk(Uint8List m2) =>
    RemoteHandshake.encode({'msg': 'pin_ok', 'M2': RemoteCodec.b64u(m2)});

Uint8List parseRemotePinOk(Map<String, Object?> map) {
  if (map['msg'] != 'pin_ok') _bad();
  _fields(map, const {'msg', 'M2'});
  return RemoteCodec.b64uField(map['M2'], length: 32);
}

/// `approval_ok` (protocol §10.2a).
Uint8List encodeRemoteApprovalOk() =>
    RemoteHandshake.encode({'msg': 'approval_ok'});

void parseRemoteApprovalOk(Map<String, Object?> map) {
  if (map['msg'] != 'approval_ok') _bad();
  _fields(map, const {'msg'});
}

/// `finished` (protocol §10.4).
Uint8List encodeRemoteFinished(Uint8List mac) =>
    RemoteHandshake.encode({'msg': 'finished', 'mac': RemoteCodec.b64u(mac)});

Uint8List parseRemoteFinished(Map<String, Object?> map) {
  if (map['msg'] != 'finished') _bad();
  _fields(map, const {'msg', 'mac'});
  return RemoteCodec.b64uField(map['mac'], length: 32);
}

/// `reject` (protocol §10.5).
@immutable
class RemoteHandshakeReject {
  const RemoteHandshakeReject(this.code, {this.attemptsLeft, this.retryAfter});

  final String code;
  final int? attemptsLeft;

  /// Seconds.
  final int? retryAfter;

  Uint8List encode() => RemoteHandshake.encode({
    'msg': 'reject',
    'code': code,
    if (attemptsLeft != null) 'attempts_left': attemptsLeft,
    if (retryAfter != null) 'retry_after': retryAfter,
  });

  static RemoteHandshakeReject parse(Map<String, Object?> map) {
    if (map['msg'] != 'reject') _bad();
    _fields(map, const {'msg', 'code'}, const {'attempts_left', 'retry_after'});
    final code = _string(map['code']);
    if (code.isEmpty ||
        code.length > 64 ||
        !RegExp(r'^[A-Z_]+$').hasMatch(code)) {
      _bad();
    }
    return RemoteHandshakeReject(
      code,
      attemptsLeft: map.containsKey('attempts_left')
          ? _int(map['attempts_left'], max: 100)
          : null,
      retryAfter: map.containsKey('retry_after')
          ? _int(map['retry_after'], max: 7 * 24 * 3600)
          : null,
    );
  }

  RemoteAccessException toException(String deviceId) => RemoteAccessException(
    code,
    attemptsLeft: attemptsLeft,
    retryAfter: retryAfter == null ? null : Duration(seconds: retryAfter!),
    deviceId: deviceId,
  );
}
