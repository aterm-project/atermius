import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';

import '../../../l10n/l10n.dart';

/// Only used by this installation for a specific ADB endpoint. Never part of
/// a Host, shared credential, session report, planner message or Vault export.
final class AdbIdentity {
  AdbIdentity._(this._private);

  final RSAPrivateKey _private;
  static const _storage = FlutterSecureStorage();
  static final _opening = <String, Future<AdbIdentity>>{};

  static Future<AdbIdentity> load(String scope) {
    final key = 'adb.v1.${crypto.sha256.convert(utf8.encode(scope))}';
    return _opening.putIfAbsent(
      key,
      () => _load(key).whenComplete(() {
        // Map.remove returns this very Future. Returning it from the callback
        // would make both the first connection and all retries wait forever.
        _opening.remove(key);
      }),
    );
  }

  static Future<AdbIdentity> _load(String key) async {
    try {
      // The app's HTTP compatibility storage can be plaintext.
      if (kIsWeb && Uri.base.scheme != 'https') throw const FormatException();
      var saved = await _storage.read(key: key);
      if (saved == null) {
        saved = await compute<void, String>(generate, null);
        await _storage.write(key: key, value: saved);
      }
      return decode(saved);
    } catch (_) {
      throw StateError(currentL10n.adbIdentityFailed);
    }
  }

  @visibleForTesting
  static String generate(void _) {
    final random = Random.secure();
    final entropy = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final rng = FortunaRandom()..seed(KeyParameter(entropy));
    entropy.fillRange(0, entropy.length, 0);
    final generator = RSAKeyGenerator()
      ..init(
        ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          rng,
        ),
      );
    final key = generator.generateKeyPair().privateKey;
    return jsonEncode([
      for (final v in [key.p!, key.q!, key.privateExponent!])
        v.toRadixString(16),
    ]);
  }

  @visibleForTesting
  static AdbIdentity decode(String stored) {
    if (stored.length > 2048) throw const FormatException();
    final fields = (jsonDecode(stored) as List).cast<String>();
    if (fields.length != 3 ||
        fields.any((s) => !RegExp(r'^[0-9a-f]{1,512}$').hasMatch(s))) {
      throw const FormatException();
    }
    final p = BigInt.parse(fields[0], radix: 16);
    final q = BigInt.parse(fields[1], radix: 16);
    final key = RSAPrivateKey(p * q, BigInt.parse(fields[2], radix: 16), p, q);
    if (key.modulus!.bitLength != 2048 ||
        key.publicExponent != BigInt.from(65537)) {
      throw const FormatException();
    }
    return AdbIdentity._(key);
  }

  /// Android libcrypto_utils android_pubkey format (little-endian words).
  Uint8List get publicBytes {
    final n = _private.modulus!;
    final data = ByteData(524);
    final word = BigInt.one << 32;
    data.setUint32(0, 64, Endian.little);
    data.setUint32(4, (word - n.modInverse(word)).toInt(), Endian.little);
    void put(int offset, BigInt value) {
      for (var i = 0; i < 256; i++) {
        data.setUint8(offset + i, (value & BigInt.from(255)).toInt());
        value >>= 8;
      }
    }

    put(8, n);
    put(264, (BigInt.one << 4096) % n);
    data.setUint32(520, 65537, Endian.little);
    return data.buffer.asUint8List();
  }

  // Android shows this legacy display fingerprint in the confirmation UI.
  String get fingerprint => crypto.md5
      .convert(publicBytes)
      .bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(':');

  Uint8List signToken(Uint8List token) {
    if (token.length != 20) throw const FormatException('Invalid ADB token');
    // AUTH TOKEN is already a SHA-1 digest. Prefix its DER DigestInfo as
    // required by adbd, and let PointyCastle apply the PKCS#1 v1.5 padding.
    final signer = PKCS1Encoding(RSAEngine())
      ..init(true, PrivateKeyParameter<RSAPrivateKey>(_private));
    return signer.process(
      Uint8List.fromList([
        0x30,
        0x21,
        0x30,
        9,
        6,
        5,
        0x2b,
        0x0e,
        3,
        2,
        0x1a,
        5,
        0,
        4,
        20,
        ...token,
      ]),
    );
  }
}
