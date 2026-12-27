import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as cryptography;

import '../api/api_client.dart';
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../storage/offline_vault_catalog.dart';
import '../storage/secure_store.dart';
import 'session_credentials.dart';
import 'session_startup.dart';

/// Persists a verified login and coordinates device key access with logout
/// and token rotation. The workspace owns the live session and its lifetime.
class RememberedSession {
  RememberedSession(this._store, this._lock, this._crypto, this._username);

  final ClientSecureStore _store;
  final SessionRefreshLock _lock;
  final VaultCrypto _crypto;
  final String? Function() _username;

  static SessionResumeHint hintFor(String username, AuthSession auth) =>
      SessionResumeHint(
        username: username,
        accountId: auth.accountId,
        deviceId: auth.deviceId,
      );

  static Future<Map<String, Object>?> keyBinding(
    InstanceInfo? info,
    AccountProfile profile,
  ) async {
    if (info == null || profile.accountId.isEmpty || profile.deviceId.isEmpty) {
      return null;
    }
    final digest = await cryptography.Sha256().hash(
      utf8.encode(canonicalJson(profile.accountKeyEnvelope)),
    );
    return {
      'instance_id': info.instanceId,
      'server_space_id': info.serverSpaceId,
      'account_id': profile.accountId,
      'device_id': profile.deviceId,
      'envelope_version': profile.accountKeyEnvelopeVersion,
      'envelope_sha256': base64Encode(digest.bytes),
    };
  }

  /// A verified entry may have become obsolete since the last vault load.
  static OfflineVaultCatalog catalog({
    required SessionResumeHint hint,
    required InstanceInfo instance,
    required List<VaultDescriptor> descriptors,
    required Map<String, CachedVault> verified,
    required String? selected,
  }) => OfflineVaultCatalog(hint, instance, {
    for (final item in descriptors)
      if (verified[item.id] case final cached? when cached.matches(item))
        item.id: cached,
  }, selected);

  Future<void> saveHint({
    required String baseUrl,
    required String username,
    required AuthSession auth,
    required bool Function() isCurrent,
  }) => _lock.run(() async {
    if (!isCurrent()) return;
    await _store.saveSessionResumeHint(baseUrl, hintFor(username, auth));
  });

  Future<void> saveKey({
    required String baseUrl,
    required AuthSession auth,
    required Map<String, Object> binding,
    required Uint8List key,
    required bool Function() isCurrent,
  }) => _lock.run(() async {
    if (!isCurrent()) return;
    final latest = await _store.readSessionCredentials(
      baseUrl,
      _username() ?? '',
      auth.deviceId,
    );
    if (latest?.refreshToken != auth.refreshToken) return;
    await _store.saveRememberedAccountKey(
      baseUrl,
      binding: binding,
      accountKey: key,
    );
  });

  /// Reads outside the lock, then validates both tokens and transfers ownership
  /// synchronously inside it. Unclaimed keys are retired on every exit path.
  Future<void> restoreKey({
    required String baseUrl,
    required AuthSession auth,
    required Map<String, Object> binding,
    required bool Function() isCurrent,
    required void Function(DeviceIdentity device, Uint8List key) install,
  }) async {
    final key = await _store.rememberedAccountKey(baseUrl, binding: binding);
    if (key == null) return;
    DeviceIdentity? device;
    var installed = false;
    try {
      if (!isCurrent()) return;
      device = await _store.loadDevice(baseUrl, _crypto);
      if (!isCurrent() || device == null || device.deviceId != auth.deviceId) {
        return;
      }
      await _lock.run(() async {
        final latest = await _store.readSessionCredentials(
          baseUrl,
          _username() ?? '',
          auth.deviceId,
        );
        if (!isCurrent() ||
            latest?.refreshToken != auth.refreshToken ||
            latest?.accessToken != auth.accessToken) {
          throw const SessionRecoveryRequiredException();
        }
        install(device!, key);
        installed = true;
      });
    } finally {
      if (!installed) {
        key.fillRange(0, key.length, 0);
        device?.dispose();
      }
    }
  }
}
