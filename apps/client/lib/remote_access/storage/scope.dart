import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../contracts.dart';

/// Device-local remote-access storage scope (design §16).
///
/// `scope = first 32 hex chars of SHA-256(UTF-8("atermius-ra-v1|" +
/// server_space_id + "|" + account_id + "|" + device_id))`. Every file under
/// `<app support>/remote-access-v1/<scope>/` also carries `device_id`; a file
/// whose `device_id` differs from the running device is ignored as absent.
@immutable
class RemoteAccessScope {
  RemoteAccessScope({
    required this.serverSpaceId,
    required this.accountId,
    required this.deviceId,
  }) : hash = scopeHash(
         serverSpaceId: serverSpaceId,
         accountId: accountId,
         deviceId: deviceId,
       );

  final String serverSpaceId;
  final String accountId;
  final String deviceId;

  /// 32 lowercase hex characters.
  final String hash;

  static String scopeHash({
    required String serverSpaceId,
    required String accountId,
    required String deviceId,
  }) {
    final digest = sha256.convert(
      utf8.encode('atermius-ra-v1|$serverSpaceId|$accountId|$deviceId'),
    );
    return digest.toString().substring(0, 32);
  }

  /// `<root>/remote-access-v1/<scope>`, where [appSupportPath] is the
  /// absolute app-support directory (or a test override).
  String directory(String appSupportPath) =>
      p.join(rootDirectory(appSupportPath), hash);

  /// `<root>/remote-access-v1`; the directory C8 excludes from backups.
  static String rootDirectory(String appSupportPath) =>
      p.join(appSupportPath, RemoteAccessProtocol.storageDirectory);

  /// Secure-store name of K_pin_store for this scope (design §16).
  String get pinStoreKeyName => 'remote_pin_store_v1.$hash';

  /// Browser storage key prefix (Web keeps only peers.json, design §16).
  String get browserKeyPrefix => 'atermius.remote-access-v1.$hash.';

  @override
  bool operator ==(Object other) =>
      other is RemoteAccessScope && other.hash == hash;

  @override
  int get hashCode => hash.hashCode;

  @override
  String toString() => 'RemoteAccessScope($hash)';
}

/// File names inside a scope directory (design §16).
abstract final class RemoteScopeFile {
  static const settings = 'settings.json';
  static const pin = 'pin.json';
  static const guard = 'guard.json';
  static const peers = 'peers.json';
  static const instancesDirectory = 'instances';
  static const ownerLock = 'owner.lock';
}
