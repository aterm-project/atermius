import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'codec.dart';

/// HKDF-SHA256 (RFC 5869) with extract and expand.
Uint8List remoteHkdf(List<int> ikm, List<int> salt, String info, int length) {
  final prk = Hmac(sha256, salt.isEmpty ? Uint8List(32) : salt).convert(ikm);
  final infoBytes = utf8.encode(info);
  final out = Uint8List(length);
  var previous = <int>[];
  var offset = 0;
  for (var counter = 1; offset < length; counter++) {
    final block = Hmac(
      sha256,
      prk.bytes,
    ).convert([...previous, ...infoBytes, counter]).bytes;
    final take = length - offset < block.length
        ? length - offset
        : block.length;
    out.setRange(offset, offset + take, block);
    offset += take;
    previous = block;
  }
  return out;
}

Uint8List remoteHmac(List<int> key, List<int> data) =>
    Uint8List.fromList(Hmac(sha256, key).convert(data).bytes);

Uint8List remoteSha256(List<int> data) =>
    Uint8List.fromList(sha256.convert(data).bytes);

/// Running handshake transcript (protocol §10.7): `th(n)` is the SHA-256 of
/// `u32be(len(body)) || body` over the first n messages.
final class RemoteTranscript {
  final BytesBuilder _bytes = BytesBuilder(copy: true);
  int _count = 0;

  int get length => _count;

  void add(List<int> body) {
    final header = ByteData(4)..setUint32(0, body.length);
    _bytes
      ..add(header.buffer.asUint8List())
      ..add(body);
    _count++;
  }

  /// `th(length)`.
  Uint8List hash() => remoteSha256(_bytes.toBytes());
}

/// Keys derived from one completed handshake (protocol §10.7).
final class RemoteLinkKeys {
  RemoteLinkKeys._({
    required this.masterSecret,
    required this.finishedRequesterKey,
    required this.finishedTargetKey,
    required this.keyRequesterToTarget,
    required this.ivRequesterToTarget,
    required this.keyTargetToRequester,
    required this.ivTargetToRequester,
    required this.grantSecret,
  });

  /// `ms`, `fk_*`, `k_*`, `iv_*` and `grant_secret` from [ikm] (`ss`,
  /// `ss || K_srp` or `ss || grant_secret`), `th_h` and the link id bytes.
  factory RemoteLinkKeys.derive({
    required List<int> ikm,
    required List<int> transcriptHash,
    required List<int> linkSalt,
  }) {
    final ms = remoteHkdf(ikm, transcriptHash, 'atermius-ra-v1 master', 32);
    Uint8List expand(String label, int length) =>
        remoteHkdf(ms, linkSalt, 'atermius-ra-v1 $label', length);
    return RemoteLinkKeys._(
      masterSecret: ms,
      finishedRequesterKey: expand('finished r', 32),
      finishedTargetKey: expand('finished t', 32),
      keyRequesterToTarget: expand('key r2t', 32),
      ivRequesterToTarget: expand('iv r2t', 16),
      keyTargetToRequester: expand('key t2r', 32),
      ivTargetToRequester: expand('iv t2r', 16),
      grantSecret: expand('grant', 32),
    );
  }

  final Uint8List masterSecret;
  final Uint8List finishedRequesterKey;
  final Uint8List finishedTargetKey;
  final Uint8List keyRequesterToTarget;
  final Uint8List ivRequesterToTarget;
  final Uint8List keyTargetToRequester;
  final Uint8List ivTargetToRequester;
  final Uint8List grantSecret;

  /// Requester `finished.mac = HMAC(fk_r, th_h)`.
  Uint8List requesterMac(List<int> thH) =>
      remoteHmac(finishedRequesterKey, thH);

  /// Target `finished.mac = HMAC(fk_t, th(h+1))`.
  Uint8List targetMac(List<int> thH1) => remoteHmac(finishedTargetKey, thH1);

  /// Wipes everything except what the caller copied out.
  void wipe() {
    remoteWipe(masterSecret);
    remoteWipe(finishedRequesterKey);
    remoteWipe(finishedTargetKey);
    remoteWipe(keyRequesterToTarget);
    remoteWipe(ivRequesterToTarget);
    remoteWipe(keyTargetToRequester);
    remoteWipe(ivTargetToRequester);
    remoteWipe(grantSecret);
  }

  @override
  String toString() => 'RemoteLinkKeys(<redacted>)';
}
