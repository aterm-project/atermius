import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../auth/session_credentials.dart';
import '../auth/session_startup.dart';
import '../domain/models.dart';
import 'offline_host_directory.dart';
import 'offline_vault_catalog.dart';
import 'secure_store.dart';

/// Coordinates the display directory and signed Vault catalog. Neither cache
/// holds decrypted keys. Writes share the lock used by session changes.
class OfflineHostDirectoryCache {
  OfflineHostDirectoryCache(this._store, this._lock);

  final ClientSecureStore _store;
  final SessionRefreshLock _lock;
  int _read = 0;
  int _write = 0;
  Object? _lastWrite;
  Object? _lastCatalog;
  OfflineHostDirectory? _visible;
  OfflineHostDirectory? get visible => _visible;

  void hide() {
    ++_read;
    _visible = null;
  }

  /// Retire pending operations on lock or account change. Durable revocation
  /// belongs to the secure store and is coordinated with the session lock.
  void invalidate() {
    hide();
    ++_write;
    _lastWrite = null;
    _lastCatalog = null;
  }

  Future<void> read(String? baseUrl, void Function() onLoaded) async {
    hide();
    if (baseUrl == null) return;
    final read = _read;
    OfflineHostDirectory? directory;
    try {
      directory = await _store.offlineHosts(baseUrl);
    } on Object {
      // A missing or damaged cache never prevents online verification.
    }
    if (read != _read) return;
    _visible = directory;
    onLoaded();
  }

  /// A failed restore may only remove the rejected login's directory. Another
  /// window can change the active account while leaving its old snapshot.
  Future<void> discard(
    String baseUrl,
    SessionResumeHint hint,
    String? expectedRefreshToken, {
    required bool Function() isCurrent,
  }) async {
    if (expectedRefreshToken == null || !isCurrent()) return;
    invalidate();
    final write = _write;
    try {
      await _lock.run(() async {
        final owner = await _store.sessionResumeHint(baseUrl);
        if (owner?.accountId != hint.accountId ||
            owner?.deviceId != hint.deviceId) {
          return;
        }
        final latest = await _store.readSessionSnapshot(
          baseUrl,
          hint.username,
          hint.deviceId,
        );
        if (write == _write &&
            isCurrent() &&
            latest.credentials?.accountId == hint.accountId &&
            latest.credentials?.deviceId == hint.deviceId &&
            latest.credentials?.refreshToken == expectedRefreshToken) {
          await Future.wait([
            _store.clearOfflineVaults(baseUrl),
            _store.clearOfflineHosts(baseUrl),
          ]);
        }
      });
    } on Object {
      // Cache cleanup must not interfere with signing in again.
    }
  }

  Future<void> write({
    required String baseUrl,
    required SessionResumeHint hint,
    required String refreshToken,
    required String signingPublicKey,
    required Object scope,
    required String vaultName,
    required List<HostRecord> hosts,
    required Future<Map<String, Object>?> Function() binding,
    required bool Function() isCurrent,
    OfflineVaultCatalog? catalog,
    bool force = false,
  }) async {
    final write = ++_write;
    bool current() => write == _write && isCurrent();
    try {
      final directory = hosts.isEmpty
          ? null
          : OfflineHostDirectory.capture(vaultName, hosts).encode();
      final digest = directory == null
          ? null
          : base64Encode((await Sha256().hash(utf8.encode(directory))).bytes);
      final marker = (baseUrl, hint.accountId, hint.deviceId, scope, digest);
      final saveCatalog = catalog != null && (force || _lastCatalog != scope);
      if (!current() || (!force && !saveCatalog && marker == _lastWrite)) {
        return;
      }
      final keyBinding = await binding();
      if (keyBinding == null || !current()) return;
      await _lock.run(() async {
        if (!current()) return;
        // A new login can replace the device while the old credential
        // snapshot remains readable. Older installations may lack an owner.
        final owner = await _store.deviceAccountId(baseUrl);
        if (owner != null && owner != hint.accountId) return;
        final latest = await _store.readSessionCredentials(
          baseUrl,
          hint.username,
          hint.deviceId,
        );
        if (!current() ||
            latest?.accountId != hint.accountId ||
            latest?.deviceId != hint.deviceId ||
            latest?.refreshToken != refreshToken) {
          return;
        }
        if (saveCatalog) {
          _lastCatalog = null;
          try {
            await _store.saveOfflineVaults(
              baseUrl,
              binding: keyBinding,
              catalog: catalog,
            );
            if (current()) _lastCatalog = scope;
          } catch (_) {
            // Keep the lightweight directory available if the catalog cannot
            // be persisted, but do not offer an obsolete set of Vaults.
            try {
              await _store.clearOfflineVaults(baseUrl);
            } catch (_) {}
          }
          if (!current()) return;
        }
        // A newer edit can restore the previous contents during storage I/O.
        // It must not deduplicate against the value being overwritten.
        _lastWrite = null;
        if (directory == null) {
          await _store.clearOfflineHosts(baseUrl);
        } else {
          await _store.saveOfflineHosts(
            baseUrl,
            binding: keyBinding,
            signingPublicKey: signingPublicKey,
            directory: directory,
          );
        }
        if (current()) _lastWrite = marker;
      });
    } on Object {
      // This optional projection cannot prevent edits, unlock or sync.
    }
  }
}
