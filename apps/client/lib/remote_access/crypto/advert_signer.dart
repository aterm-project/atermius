import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium.dart';

import '../../crypto/jcs.dart';
import '../contracts.dart';
import 'codec.dart';
import 'device_keys.dart';

/// Signed advert (protocol §7).
@immutable
class RemoteAdvert {
  const RemoteAdvert({
    required this.accountId,
    required this.deviceId,
    required this.seq,
    required this.issuedAt,
    required this.remoteAccess,
    required this.locked,
    required this.sessionSync,
    required this.pinRequired,
    required this.pinLocked,
    required this.features,
    required this.deviceName,
    required this.platform,
    required this.appVersion,
  });

  static const format = 'atermius-remote-advert-v1';
  static const maxJcsBytes = 4096;
  static const knownFeatures = <String>{
    RemoteFeature.attachDesktop,
    RemoteFeature.attachTerminal,
    RemoteFeature.console,
    RemoteFeature.egress,
    RemoteFeature.serial,
    RemoteFeature.serverDesktop,
    RemoteFeature.sessionPreview,
    RemoteFeature.spawnSession,
  };
  static const platforms = <String>{
    'windows',
    'macos',
    'linux',
    'android',
    'ios',
    'web',
    'unknown',
  };
  static const _fields = <String>{
    'format',
    'account_id',
    'device_id',
    'seq',
    'issued_at',
    'remote_access',
    'locked',
    'session_sync',
    'pin_required',
    'pin_locked',
    'features',
    'device_name',
    'platform',
    'app_version',
  };

  final String accountId;
  final String deviceId;
  final int seq;
  final DateTime issuedAt;
  final bool remoteAccess;
  final bool locked;
  final bool sessionSync;
  final bool pinRequired;
  final bool pinLocked;

  /// Known features only (unknown values are dropped when parsing).
  final Set<String> features;
  final String deviceName;
  final String platform;
  final String appVersion;

  Map<String, Object?> toJson() {
    final sorted = features.where(knownFeatures.contains).toList()..sort();
    return {
      'format': format,
      'account_id': accountId,
      'device_id': deviceId,
      'seq': seq,
      'issued_at': RemoteCodec.timestamp(issuedAt),
      'remote_access': remoteAccess,
      'locked': locked,
      'session_sync': sessionSync,
      'pin_required': pinRequired,
      'pin_locked': pinLocked,
      'features': sorted,
      'device_name': deviceName,
      'platform': platform,
      'app_version': appVersion,
    };
  }

  /// Validates the field rules of protocol §7. Throws [FormatException].
  void validate() {
    if (!RemoteCodec.isUuid(accountId) || !RemoteCodec.isUuid(deviceId)) {
      throw const FormatException('advert ids');
    }
    if (seq < 1 || seq > 9007199254740991) {
      throw const FormatException('advert seq');
    }
    if (!validDeviceName(deviceName)) {
      throw const FormatException('advert device_name');
    }
    if (!platforms.contains(platform)) {
      throw const FormatException('advert platform');
    }
    if (appVersion.isEmpty ||
        appVersion.length > 64 ||
        _hasControl(appVersion)) {
      throw const FormatException('advert app_version');
    }
    if (!remoteAccess && sessionSync) {
      throw const FormatException('advert session_sync without remote_access');
    }
    if (utf8.encode(canonicalJson(toJson())).length > maxJcsBytes) {
      throw const FormatException('advert too large');
    }
  }

  static bool validDeviceName(String name) {
    final length = name.runes.length;
    return length >= 1 && length <= 64 && !_hasControl(name);
  }

  static bool _hasControl(String text) =>
      text.runes.any((rune) => rune < 0x20 || (rune >= 0x7f && rune < 0xa0));

  /// Strict parse (unknown fields rejected). Returns null when invalid.
  static RemoteAdvert? tryParse(Object? json) {
    if (json is! Map) return null;
    final map = Map<String, Object?>.from(json);
    if (!map.keys.every(_fields.contains) || map.length != _fields.length) {
      return null;
    }
    if (map['format'] != format) return null;
    final seq = map['seq'];
    final issuedAt = RemoteCodec.tryTimestamp(map['issued_at']);
    final features = map['features'];
    bool? flag(String key) => map[key] is bool ? map[key]! as bool : null;
    final remoteAccess = flag('remote_access');
    final locked = flag('locked');
    final sessionSync = flag('session_sync');
    final pinRequired = flag('pin_required');
    final pinLocked = flag('pin_locked');
    if (seq is! int ||
        issuedAt == null ||
        features is! List ||
        !features.every((f) => f is String) ||
        remoteAccess == null ||
        locked == null ||
        sessionSync == null ||
        pinRequired == null ||
        pinLocked == null ||
        map['account_id'] is! String ||
        map['device_id'] is! String ||
        map['device_name'] is! String ||
        map['platform'] is! String ||
        map['app_version'] is! String) {
      return null;
    }
    final advert = RemoteAdvert(
      accountId: map['account_id']! as String,
      deviceId: map['device_id']! as String,
      seq: seq,
      issuedAt: issuedAt,
      remoteAccess: remoteAccess,
      locked: locked,
      sessionSync: sessionSync,
      pinRequired: pinRequired,
      pinLocked: pinLocked,
      features: features.cast<String>().where(knownFeatures.contains).toSet(),
      deviceName: map['device_name']! as String,
      platform: map['platform']! as String,
      appVersion: map['app_version']! as String,
    );
    try {
      advert.validate();
    } on FormatException {
      return null;
    }
    return advert;
  }
}

/// Signed advert ready for the control socket.
@immutable
class RemoteSignedAdvert {
  const RemoteSignedAdvert(this.advert, this.json, this.signature);

  final RemoteAdvert advert;

  /// The object that was signed (send this as `advert`).
  final Map<String, Object?> json;

  /// b64u(64).
  final String signature;
}

/// Signs and verifies adverts (protocol §7):
/// `Ed25519(sk, "atermius-remote-advert-v1\x00" || JCS(advert))`.
abstract final class RemoteAdvertSigner {
  static Uint8List signingInput(Map<String, Object?> advert) =>
      Uint8List.fromList([
        ...utf8.encode(RemoteAdvert.format),
        0,
        ...utf8.encode(canonicalJson(advert)),
      ]);

  static RemoteSignedAdvert sign(
    RemoteAdvert advert,
    RemoteDeviceSigner signer,
  ) {
    advert.validate();
    if (signer.deviceId != advert.deviceId) {
      throw const FormatException('advert device_id is not the signer');
    }
    final json = advert.toJson();
    final signature = signer.sign(signingInput(json));
    return RemoteSignedAdvert(advert, json, RemoteCodec.b64u(signature));
  }

  /// Verifies [signature] over [json] with [publicKey] and parses the advert.
  /// Returns null on any failure.
  static RemoteAdvert? verify(
    Sodium sodium, {
    required Object? json,
    required String signature,
    required Uint8List publicKey,
  }) {
    final advert = RemoteAdvert.tryParse(json);
    final sig = RemoteCodec.tryB64u(signature, length: 64);
    if (advert == null || sig == null) return null;
    final ok = remoteVerifySignature(
      sodium,
      message: signingInput(Map<String, Object?>.from(json! as Map)),
      signature: sig,
      publicKey: publicKey,
    );
    return ok ? advert : null;
  }
}
