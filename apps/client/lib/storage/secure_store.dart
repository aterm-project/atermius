import 'local_resume_revocation_native.dart'
    if (dart.library.js_interop) 'local_resume_revocation_web.dart'
    as revocation;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../auth/session_credentials.dart';
import '../auth/session_startup.dart';
import '../crypto/vault_crypto.dart';
import 'offline_host_directory.dart';
import 'offline_vault_catalog.dart';

/// Returns a stable namespace for credentials belonging to one server base URL.
/// Path prefixes matter because one origin can reverse-proxy multiple tenants.
String secureStorageNamespace(String baseUrl) {
  final uri = Uri.parse(baseUrl);
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final defaultPort = scheme == 'https' ? 443 : 80;
  final port = uri.port == defaultPort ? '' : ':${uri.port}';
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return '$scheme://$host$port${Uri.encodeComponent(path)}';
}

/// The server this device last connected to, with the device-local,
/// development-only "allow insecure connection" choice made for it.
///
/// Both travel in the single `last_server` value so the choice can never be
/// separated from, or outlive, the address it was given for. It is stored on
/// this device only: never synchronised and never part of a Vault.
@immutable
class SavedServerSelection {
  const SavedServerSelection({
    required this.baseUrl,
    this.allowInsecure = false,
  });

  final String baseUrl;
  final bool allowInsecure;

  /// A plain URL when the option is off (the format every earlier version
  /// wrote and reads), a small JSON object only when it is on.
  String encode() => allowInsecure
      ? jsonEncode({'url': baseUrl, 'allow_insecure': true})
      : baseUrl;

  /// Null for a missing or unreadable value. Anything that is not exactly the
  /// JSON shape written by [encode] is treated as a plain address with the
  /// option off.
  static SavedServerSelection? decode(String? stored) {
    if (stored == null || stored.isEmpty) return null;
    if (!stored.startsWith('{')) return SavedServerSelection(baseUrl: stored);
    try {
      final json = jsonDecode(stored);
      if (json is! Map) return null;
      final url = json['url'];
      if (url is! String || url.isEmpty) return null;
      return SavedServerSelection(
        baseUrl: url,
        allowInsecure: json['allow_insecure'] == true,
      );
    } on FormatException {
      return null;
    }
  }
}

class ServerIdentityPin {
  const ServerIdentityPin({
    required this.instanceId,
    required this.serverSpaceId,
    required this.signingPublicKey,
  });

  final String instanceId;
  final String serverSpaceId;
  final String signingPublicKey;

  Map<String, String> toJson() => {
    'instance_id': instanceId,
    'server_space_id': serverSpaceId,
    'signing_public_key': signingPublicKey,
  };

  static ServerIdentityPin? fromStorage(String? value) {
    if (value == null) return null;
    final decoded = jsonDecode(value);
    if (decoded is! Map<String, dynamic> ||
        decoded['instance_id'] is! String ||
        decoded['server_space_id'] is! String ||
        decoded['signing_public_key'] is! String) {
      throw const FormatException('Stored server identity pin is invalid.');
    }
    return ServerIdentityPin(
      instanceId: decoded['instance_id'] as String,
      serverSpaceId: decoded['server_space_id'] as String,
      signingPublicKey: decoded['signing_public_key'] as String,
    );
  }
}

class PendingAccountRecoveryStorageData {
  const PendingAccountRecoveryStorageData({
    required this.request,
    required this.device,
    required this.challengeExpiresAt,
    required this.completionAttempted,
  });

  final Map<String, dynamic> request;
  final Map<String, dynamic> device;
  final DateTime challengeExpiresAt;
  final bool completionAttempted;
}

class RedactionCapabilityReportState {
  const RedactionCapabilityReportState({
    required this.highestRevision,
    this.pendingRevision,
    this.pendingSyncRedactionVersion,
  });

  final int highestRevision;
  final int? pendingRevision;
  final int? pendingSyncRedactionVersion;

  bool get hasPending => pendingRevision != null;

  Map<String, Object?> toJson() => {
    'format': 'atermius-redaction-capability-report-state-v1',
    'highest_revision': highestRevision,
    'pending_revision': pendingRevision,
    'pending_sync_redaction_version': pendingSyncRedactionVersion,
  };

  static RedactionCapabilityReportState fromStorage(String? value) {
    if (value == null) {
      return const RedactionCapabilityReportState(highestRevision: 0);
    }
    final decoded = jsonDecode(value);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'atermius-redaction-capability-report-state-v1' ||
        decoded['highest_revision'] is! int) {
      throw const FormatException(
        'Stored redaction capability report state is invalid.',
      );
    }
    final highest = decoded['highest_revision'] as int;
    final pending = decoded['pending_revision'];
    final version = decoded['pending_sync_redaction_version'];
    if (highest < 0 ||
        highest > 9007199254740991 ||
        (pending != null && pending is! int) ||
        (version != null && version is! int) ||
        (pending == null) != (version == null) ||
        (pending is int && (pending < 1 || pending > highest)) ||
        (version is int && version < 1)) {
      throw const FormatException(
        'Stored redaction capability report state is invalid.',
      );
    }
    return RedactionCapabilityReportState(
      highestRevision: highest,
      pendingRevision: pending as int?,
      pendingSyncRedactionVersion: version as int?,
    );
  }
}

class ClientSecureStore {
  ClientSecureStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  String _key(String baseUrl, String kind) {
    final origin = secureStorageNamespace(baseUrl);
    return 'atermius.v1.${Uri.encodeComponent(origin)}.$kind';
  }

  /// Retains the account key in the platform's encrypted credential store.
  /// Explicit lock and logout revoke it before another workspace can resume.
  Future<void> saveRememberedAccountKey(
    String baseUrl, {
    required Map<String, Object> binding,
    required Uint8List accountKey,
  }) async {
    if (accountKey.length != 32) {
      throw const FormatException('Invalid account key.');
    }
    await _storage.write(
      key: _key(baseUrl, 'remembered-account-key.v1'),
      value: jsonEncode({
        'version': 1,
        'binding': binding,
        'directory_id': const Uuid().v4(),
        'key': base64Encode(accountKey),
      }),
    );
    await revocation.setRevoked(
      _rememberedKeyRevocationScope(
        baseUrl,
        binding['account_id'] as String,
        binding['device_id'] as String,
      ),
      false,
    );
  }

  Future<Uint8List?> rememberedAccountKey(
    String baseUrl, {
    required Map<String, Object> binding,
  }) async {
    if (await revocation.isRevoked(
      _rememberedKeyRevocationScope(
        baseUrl,
        binding['account_id'] as String,
        binding['device_id'] as String,
      ),
    )) {
      return null;
    }
    final value = await _storage.read(
      key: _key(baseUrl, 'remembered-account-key.v1'),
    );
    if (value == null || value.length > 8192) return null;
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map ||
          decoded['version'] != 1 ||
          decoded['binding'] is! Map ||
          !mapEquals(
            Map<Object?, Object?>.from(decoded['binding'] as Map),
            binding,
          ) ||
          decoded['key'] is! String) {
        return null;
      }
      final key = base64Decode(decoded['key'] as String);
      if (key.length == 32) return key;
      key.fillRange(0, key.length, 0);
    } on FormatException {
      return null;
    }
    return null;
  }

  String _rememberedKeyRevocationScope(
    String baseUrl,
    String accountId,
    String deviceId,
  ) => _key(
    baseUrl,
    'remembered-account-key.v1.${Uri.encodeComponent(accountId)}.${Uri.encodeComponent(deviceId)}',
  );

  // A new manual unlock gets a new directory ID, even for the same device.
  // Older remembered keys have no ID until their next manual unlock.
  Future<Map<String, Object>?> _directoryScope(
    String baseUrl,
    String accountId,
    String deviceId,
  ) async {
    if (kIsWeb && Uri.base.scheme != 'https') return null;
    if (await revocation.isRevoked(
      _rememberedKeyRevocationScope(baseUrl, accountId, deviceId),
    )) {
      return null;
    }
    final pin = await readServerIdentityPin(baseUrl);
    if (pin == null) return null;
    final value = await _storage.read(
      key: _key(baseUrl, 'remembered-account-key.v1'),
    );
    if (value == null || value.length > 8192) return null;
    final record = jsonDecode(value) as Map;
    final binding = record['binding'] as Map;
    if (record['version'] != 1 ||
        binding['instance_id'] != pin.instanceId ||
        binding['server_space_id'] != pin.serverSpaceId ||
        binding['account_id'] != accountId ||
        binding['device_id'] != deviceId ||
        record['key'] is! String) {
      return null;
    }
    // Check the encoded form only. No account or Vault key is unwrapped.
    if (!RegExp(r'^[A-Za-z0-9+/]{43}=$').hasMatch(record['key'] as String)) {
      return null;
    }
    return {
      ...pin.toJson(),
      'account_id': accountId,
      'device_id': deviceId,
      'envelope_version': binding['envelope_version'] as int,
      'envelope_sha256': binding['envelope_sha256'] as String,
      'directory_id': record['directory_id'] as String? ?? 'legacy',
    };
  }

  // Separate from the display directory. A Vault with no Hosts can still
  // have credentials, snippets and other encrypted records.
  Future<void> saveOfflineVaults(
    String baseUrl, {
    required Map<String, Object> binding,
    required OfflineVaultCatalog catalog,
  }) async {
    final hint = catalog.hint;
    final scope = await _directoryScope(baseUrl, hint.accountId, hint.deviceId);
    if (scope == null ||
        scope['signing_public_key'] != catalog.instance.signingPublicKey ||
        binding.entries.any((e) => scope[e.key] != e.value)) {
      return;
    }
    final data = jsonEncode({'scope': scope, 'catalog': catalog.encode()});
    if (catalog.vaults.isEmpty || data.length > _maxCatalogLength) {
      await clearOfflineVaults(baseUrl);
      return;
    }
    await _storage.write(key: _key(baseUrl, 'offline-vaults.v1'), value: data);
  }

  static const _maxCatalogLength = 2 * 1024 * 1024;

  Future<void> clearOfflineVaults(String baseUrl) =>
      _storage.delete(key: _key(baseUrl, 'offline-vaults.v1'));

  /// Recheck the grant under the session lock after opening encrypted
  /// records and before handing the workspace to the UI.
  Future<({OfflineVaultCatalog catalog, String grant})?> offlineVaults(
    String baseUrl,
  ) async {
    final hint = await sessionResumeHint(baseUrl);
    if (hint == null) return null;
    final owner = await deviceAccountId(baseUrl);
    if (owner != null && owner != hint.accountId) return null;
    final snapshot = await readSessionSnapshot(
      baseUrl,
      hint.username,
      hint.deviceId,
    );
    if (snapshot.credentials?.accountId != hint.accountId ||
        snapshot.credentials?.deviceId != hint.deviceId ||
        (snapshot.status != SessionSnapshotStatus.ready &&
            snapshot.rotationSecret == null)) {
      return null;
    }
    final value = await _storage.read(key: _key(baseUrl, 'offline-vaults.v1'));
    if (value == null || value.length > _maxCatalogLength) return null;
    final stored = jsonDecode(value) as Map;
    final scope = await _directoryScope(baseUrl, hint.accountId, hint.deviceId);
    if (scope == null ||
        !mapEquals(scope, (stored['scope'] as Map).cast<String, Object>())) {
      return null;
    }
    return (
      catalog: OfflineVaultCatalog.decode(
        stored['catalog'] as String,
        hint,
        scope,
      ),
      grant: value,
    );
  }

  Future<void> saveOfflineHosts(
    String baseUrl, {
    required Map<String, Object> binding,
    required String signingPublicKey,
    required String directory,
  }) async {
    final scope = await _directoryScope(
      baseUrl,
      binding['account_id'] as String,
      binding['device_id'] as String,
    );
    if (scope == null ||
        scope['signing_public_key'] != signingPublicKey ||
        binding.entries.any((e) => scope[e.key] != e.value)) {
      return;
    }
    final key = _key(baseUrl, 'offline-hosts.v1');
    // Keep large imports from exhausting secure storage or the browser quota.
    if (directory.length > 512 * 1024) {
      await _storage.delete(key: key);
      return;
    }
    await _storage.write(
      key: key,
      value: jsonEncode({'scope': scope, 'directory': directory}),
    );
  }

  Future<OfflineHostDirectory?> offlineHosts(String baseUrl) async {
    final hint = await sessionResumeHint(baseUrl);
    if (hint == null) return null;
    final owner = await deviceAccountId(baseUrl);
    if (owner != null && owner != hint.accountId) return null;
    final snapshot = await readSessionSnapshot(
      baseUrl,
      hint.username,
      hint.deviceId,
    );
    if (snapshot.credentials?.accountId != hint.accountId ||
        snapshot.credentials?.deviceId != hint.deviceId) {
      return null;
    }
    final value = await _storage.read(key: _key(baseUrl, 'offline-hosts.v1'));
    if (value == null || value.length > 2 * 1024 * 1024) return null;
    final stored = jsonDecode(value) as Map;
    final scope = await _directoryScope(baseUrl, hint.accountId, hint.deviceId);
    if (scope == null ||
        !mapEquals(scope, (stored['scope'] as Map).cast<String, Object>())) {
      return null;
    }
    return OfflineHostDirectory.decode(stored['directory'] as String);
  }

  Future<void> clearOfflineHosts(String baseUrl) =>
      _storage.delete(key: _key(baseUrl, 'offline-hosts.v1'));

  Future<void> clearRememberedAccountKey(
    String baseUrl, {
    String? accountId,
    String? deviceId,
  }) async {
    final storageKey = _key(baseUrl, 'remembered-account-key.v1');
    String? value;
    try {
      value = await _storage.read(key: storageKey);
      if (value == null) return;
    } catch (_) {
      // Without a readable record, do not delete a possibly newer account's
      // key. A scoped durable veto is sufficient to revoke this identity.
      if (accountId != null && deviceId != null) {
        await revocation.setRevoked(
          _rememberedKeyRevocationScope(baseUrl, accountId, deviceId),
          true,
        );
        return;
      }
      rethrow;
    }
    Map? binding;
    try {
      if (value.length <= 8192) {
        final decoded = jsonDecode(value);
        if (decoded is Map && decoded['binding'] is Map)
          binding = decoded['binding'] as Map;
      }
    } on FormatException {
      // Invalid records cannot authorize auto-unlock.
    }
    if (accountId != null || deviceId != null) {
      if (binding == null) return;
      if (accountId != null && binding['account_id'] != accountId) return;
      if (deviceId != null && binding['device_id'] != deviceId) return;
    }
    final scopedAccount = accountId ?? binding?['account_id'];
    final scopedDevice = deviceId ?? binding?['device_id'];
    var vetoWritten = false;
    if (scopedAccount is String && scopedDevice is String) {
      try {
        await revocation.setRevoked(
          _rememberedKeyRevocationScope(baseUrl, scopedAccount, scopedDevice),
          true,
        );
        vetoWritten = true;
      } catch (_) {
        // Secure deletion is independent of the support-directory marker.
      }
    }
    try {
      await _storage.delete(key: storageKey);
    } catch (_) {
      if (!vetoWritten) {
        throw StateError('Unable to revoke remembered account key.');
      }
    }
    try {
      await Future.wait([clearOfflineVaults(baseUrl), clearOfflineHosts(baseUrl)]);
    } catch (_) {
      // Revocation or removal of the remembered record already denies access.
    }
  }

  Future<void> saveDevice(String baseUrl, DeviceIdentity identity) async =>
      _storage.write(
        key: _key(baseUrl, 'device'),
        value: jsonEncode(identity.toStorageJson()),
      );

  String _terminalHistorySyncKey({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required String vaultId,
  }) {
    if (accountId.isEmpty || deviceId.isEmpty || vaultId.isEmpty) {
      throw ArgumentError('Terminal history sync scope must not be empty.');
    }
    return _key(
      baseUrl,
      'terminal-history-sync.${Uri.encodeComponent(accountId)}.${Uri.encodeComponent(deviceId)}.${Uri.encodeComponent(vaultId)}',
    );
  }

  String _redactionCapabilityReportStateKey({
    required String baseUrl,
    required String instanceId,
    required String serverSpaceId,
    required String accountId,
    required String deviceId,
  }) {
    if ([
      instanceId,
      serverSpaceId,
      accountId,
      deviceId,
    ].any((value) => value.isEmpty)) {
      throw ArgumentError(
        'Redaction capability report scope must not be empty.',
      );
    }
    return _key(
      baseUrl,
      'redaction-capability-report.${Uri.encodeComponent(instanceId)}.'
      '${Uri.encodeComponent(serverSpaceId)}.'
      '${Uri.encodeComponent(accountId)}.'
      '${Uri.encodeComponent(deviceId)}',
    );
  }

  /// Stores the local high-water mark before a report is sent. The pending
  /// revision is retained across process restarts so an ambiguous network
  /// failure can retry the exact same signed report.
  Future<RedactionCapabilityReportState> redactionCapabilityReportState({
    required String baseUrl,
    required String instanceId,
    required String serverSpaceId,
    required String accountId,
    required String deviceId,
  }) async => RedactionCapabilityReportState.fromStorage(
    await _storage.read(
      key: _redactionCapabilityReportStateKey(
        baseUrl: baseUrl,
        instanceId: instanceId,
        serverSpaceId: serverSpaceId,
        accountId: accountId,
        deviceId: deviceId,
      ),
    ),
  );

  Future<RedactionCapabilityReportState> reserveRedactionCapabilityReport({
    required String baseUrl,
    required String instanceId,
    required String serverSpaceId,
    required String accountId,
    required String deviceId,
    required int syncRedactionVersion,
  }) async {
    if (syncRedactionVersion < 1) {
      throw ArgumentError.value(syncRedactionVersion, 'syncRedactionVersion');
    }
    final key = _redactionCapabilityReportStateKey(
      baseUrl: baseUrl,
      instanceId: instanceId,
      serverSpaceId: serverSpaceId,
      accountId: accountId,
      deviceId: deviceId,
    );
    final current = RedactionCapabilityReportState.fromStorage(
      await _storage.read(key: key),
    );
    if (current.hasPending) return current;
    if (current.highestRevision >= 9007199254740991) {
      throw StateError('Redaction capability report revision is exhausted.');
    }
    final revision = current.highestRevision + 1;
    final reserved = RedactionCapabilityReportState(
      highestRevision: revision,
      pendingRevision: revision,
      pendingSyncRedactionVersion: syncRedactionVersion,
    );
    await _storage.write(key: key, value: jsonEncode(reserved.toJson()));
    return reserved;
  }

  /// A conflict proves that the server retained a higher revision (commonly
  /// after this installation's local marker was lost). Advance durably before
  /// retrying; the server deliberately does not disclose its stored revision.
  Future<RedactionCapabilityReportState>
  advanceRedactionCapabilityReportAfterConflict({
    required String baseUrl,
    required String instanceId,
    required String serverSpaceId,
    required String accountId,
    required String deviceId,
    required int rejectedRevision,
    required int syncRedactionVersion,
  }) async {
    final key = _redactionCapabilityReportStateKey(
      baseUrl: baseUrl,
      instanceId: instanceId,
      serverSpaceId: serverSpaceId,
      accountId: accountId,
      deviceId: deviceId,
    );
    final current = RedactionCapabilityReportState.fromStorage(
      await _storage.read(key: key),
    );
    final base = current.highestRevision > rejectedRevision
        ? current.highestRevision
        : rejectedRevision;
    if (base >= 9007199254740991) {
      throw StateError('Redaction capability report revision is exhausted.');
    }
    final revision = base + 1;
    final advanced = RedactionCapabilityReportState(
      highestRevision: revision,
      pendingRevision: revision,
      pendingSyncRedactionVersion: syncRedactionVersion,
    );
    await _storage.write(key: key, value: jsonEncode(advanced.toJson()));
    return advanced;
  }

  Future<void> completeRedactionCapabilityReport({
    required String baseUrl,
    required String instanceId,
    required String serverSpaceId,
    required String accountId,
    required String deviceId,
    required int acceptedRevision,
  }) async {
    final key = _redactionCapabilityReportStateKey(
      baseUrl: baseUrl,
      instanceId: instanceId,
      serverSpaceId: serverSpaceId,
      accountId: accountId,
      deviceId: deviceId,
    );
    final current = RedactionCapabilityReportState.fromStorage(
      await _storage.read(key: key),
    );
    final completed = RedactionCapabilityReportState(
      highestRevision: current.highestRevision > acceptedRevision
          ? current.highestRevision
          : acceptedRevision,
      pendingRevision: current.pendingRevision == acceptedRevision
          ? null
          : current.pendingRevision,
      pendingSyncRedactionVersion: current.pendingRevision == acceptedRevision
          ? null
          : current.pendingSyncRedactionVersion,
    );
    await _storage.write(key: key, value: jsonEncode(completed.toJson()));
  }

  /// Reads the device-local opt-in for creating encrypted Vault history
  /// records. Missing or malformed values fail closed to disabled. This is a
  /// per-device control and is deliberately not a Vault record itself.
  Future<bool> terminalHistorySyncEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required String vaultId,
  }) async {
    final value = await _storage.read(
      key: _terminalHistorySyncKey(
        baseUrl: baseUrl,
        accountId: accountId,
        deviceId: deviceId,
        vaultId: vaultId,
      ),
    );
    return value == 'true';
  }

  Future<void> setTerminalHistorySyncEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required String vaultId,
    required bool enabled,
  }) => _storage.write(
    key: _terminalHistorySyncKey(
      baseUrl: baseUrl,
      accountId: accountId,
      deviceId: deviceId,
      vaultId: vaultId,
    ),
    value: enabled ? 'true' : 'false',
  );

  /// The newest Vault succession this device has shown, as its membership
  /// version. Kept here only: every device tells its own user once.
  Future<int> seenVaultSuccession(
    String baseUrl,
    String accountId,
    String vaultId,
  ) async =>
      int.tryParse(
        await _storage.read(
              key: _key(baseUrl, 'vault-succession.v1.$accountId.$vaultId'),
            ) ??
            '',
      ) ??
      0;

  Future<void> saveSeenVaultSuccession(
    String baseUrl,
    String accountId,
    String vaultId,
    int membershipVersion,
  ) => _storage.write(
    key: _key(baseUrl, 'vault-succession.v1.$accountId.$vaultId'),
    value: '$membershipVersion',
  );

  Future<bool> prefersCloudSsh(String baseUrl, String accountId) async =>
      await _storage.read(
        key: _key(baseUrl, 'cloud-ssh-default.v1.$accountId'),
      ) ==
      'true';

  Future<void> setPrefersCloudSsh(
    String baseUrl,
    String accountId,
    bool enabled,
  ) => _storage.write(
    key: _key(baseUrl, 'cloud-ssh-default.v1.$accountId'),
    value: enabled ? 'true' : 'false',
  );

  String _mobilePushOptInKey({
    required String baseUrl,
    required String accountId,
    required String deviceId,
  }) {
    if (accountId.isEmpty || deviceId.isEmpty) {
      throw ArgumentError('Mobile push scope must not be empty.');
    }
    return _key(
      baseUrl,
      'mobile-push-opt-in.${Uri.encodeComponent(accountId)}.${Uri.encodeComponent(deviceId)}',
    );
  }

  /// Stores only the user's opt-in bit. The provider token is never written
  /// into app storage; it remains owned by Firebase and is sent to the server
  /// only when needed for registration or token refresh.
  Future<bool> mobilePushEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
  }) async =>
      await _storage.read(
        key: _mobilePushOptInKey(
          baseUrl: baseUrl,
          accountId: accountId,
          deviceId: deviceId,
        ),
      ) ==
      'true';

  Future<void> setMobilePushEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required bool enabled,
  }) => _storage.write(
    key: _mobilePushOptInKey(
      baseUrl: baseUrl,
      accountId: accountId,
      deviceId: deviceId,
    ),
    value: enabled ? 'true' : 'false',
  );

  Future<void> clearMobilePushEnabled({
    required String baseUrl,
    required String accountId,
    required String deviceId,
  }) => _storage.delete(
    key: _mobilePushOptInKey(
      baseUrl: baseUrl,
      accountId: accountId,
      deviceId: deviceId,
    ),
  );

  String _mobilePushCleanupPendingKey({
    required String baseUrl,
    required String accountId,
    required String deviceId,
  }) {
    if (accountId.isEmpty || deviceId.isEmpty) {
      throw ArgumentError('Mobile push scope must not be empty.');
    }
    return _key(
      baseUrl,
      'mobile-push-cleanup-pending.${Uri.encodeComponent(accountId)}.${Uri.encodeComponent(deviceId)}',
    );
  }

  /// Tracks only whether endpoint deletion should be retried. Provider tokens
  /// and endpoint credentials are never stored in this marker.
  Future<bool> mobilePushCleanupPending({
    required String baseUrl,
    required String accountId,
    required String deviceId,
  }) async =>
      await _storage.read(
        key: _mobilePushCleanupPendingKey(
          baseUrl: baseUrl,
          accountId: accountId,
          deviceId: deviceId,
        ),
      ) ==
      'true';

  Future<void> setMobilePushCleanupPending({
    required String baseUrl,
    required String accountId,
    required String deviceId,
    required bool pending,
  }) => _storage.write(
    key: _mobilePushCleanupPendingKey(
      baseUrl: baseUrl,
      accountId: accountId,
      deviceId: deviceId,
    ),
    value: pending ? 'true' : 'false',
  );

  /// Persists the exact signed full-recovery request and the enrolled device
  /// key needed to retry it after a process restart. This record is scoped to
  /// one normalized server URL. Its `completion_attempted` bit is written
  /// before POST so a restart can distinguish an unsubmitted preparation
  /// (which must be discarded because its one-time code was not persisted)
  /// from a request whose server outcome may be uncertain. As with the other
  /// values stored through FlutterSecureStorage, the default Web implementation
  /// does not protect against same-origin script access or XSS.
  Future<void> savePendingFullAccountRecovery({
    required String baseUrl,
    required Map<String, Object?> request,
    required DeviceIdentity device,
    required DateTime challengeExpiresAt,
    required bool completionAttempted,
  }) => _storage.write(
    key: _key(baseUrl, 'pending-full-account-recovery'),
    value: jsonEncode({
      'version': 1,
      'request': request,
      'device': device.toStorageJson(),
      'challenge_expires_at': challengeExpiresAt.toUtc().toIso8601String(),
      'completion_attempted': completionAttempted,
    }),
  );

  Future<PendingAccountRecoveryStorageData?> loadPendingFullAccountRecovery(
    String baseUrl,
  ) async {
    final value = await _storage.read(
      key: _key(baseUrl, 'pending-full-account-recovery'),
    );
    if (value == null) return null;
    final decoded = jsonDecode(value);
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != 1 ||
        decoded['request'] is! Map ||
        decoded['device'] is! Map ||
        decoded['challenge_expires_at'] is! String ||
        decoded['completion_attempted'] is! bool) {
      throw const FormatException(
        'Stored full account recovery request is invalid.',
      );
    }
    final expiresAt = DateTime.tryParse(
      decoded['challenge_expires_at'] as String,
    );
    if (expiresAt == null) {
      throw const FormatException(
        'Stored full account recovery expiry is invalid.',
      );
    }
    return PendingAccountRecoveryStorageData(
      request: Map<String, dynamic>.from(decoded['request'] as Map),
      device: Map<String, dynamic>.from(decoded['device'] as Map),
      challengeExpiresAt: expiresAt.toUtc(),
      completionAttempted: decoded['completion_attempted'] as bool,
    );
  }

  Future<void> clearPendingFullAccountRecovery(String baseUrl) =>
      _storage.delete(key: _key(baseUrl, 'pending-full-account-recovery'));

  Future<void> savePendingDevice(
    String baseUrl,
    DeviceIdentity identity, {
    required String accountId,
  }) async {
    await _storage.write(
      key: _key(baseUrl, 'pending-device'),
      value: jsonEncode(identity.toStorageJson()),
    );
    await _storage.write(
      key: _key(baseUrl, 'pending-account'),
      value: accountId,
    );
  }

  Future<DeviceIdentity?> loadPendingDevice(
    String baseUrl,
    VaultCrypto crypto,
  ) async {
    final stored = await _storage.read(key: _key(baseUrl, 'pending-device'));
    if (stored == null) return null;
    final decoded = jsonDecode(stored);
    if (decoded is! Map<String, dynamic>) return null;
    return DeviceIdentity.fromStorage(crypto.sodium, decoded);
  }

  Future<String?> pendingAccountId(String baseUrl) =>
      _storage.read(key: _key(baseUrl, 'pending-account'));

  Future<void> savePendingDeviceApproval(String baseUrl, String approvalJson) =>
      _storage.write(
        key: _key(baseUrl, 'pending-device-approval'),
        value: approvalJson,
      );

  Future<String?> pendingDeviceApproval(String baseUrl) =>
      _storage.read(key: _key(baseUrl, 'pending-device-approval'));

  Future<void> clearPendingDeviceApproval(String baseUrl) =>
      _storage.delete(key: _key(baseUrl, 'pending-device-approval'));

  /// Account that enrolled the stored device identity. The device slot is
  /// scoped to the server address, not to an account, so sign-in uses this to
  /// tell "my device" from one left behind by a different account.
  Future<String?> deviceAccountId(String baseUrl) =>
      _storage.read(key: _key(baseUrl, 'device-account'));

  Future<void> saveDeviceAccountId(String baseUrl, String accountId) =>
      _storage.write(key: _key(baseUrl, 'device-account'), value: accountId);

  /// Drops every sign-in artifact kept for [baseUrl]: the device identity,
  /// pending enrollment and recovery state, resume hint and session
  /// credentials. Used when the server at this address was replaced by a new
  /// instance, where none of them can authenticate anything anymore. The
  /// identity pin, SSH host trust and device preferences are left alone.
  Future<void> forgetServerSignInState(String baseUrl) async {
    final prefix = _key(baseUrl, '');
    const exactKinds = {
      'device',
      'device-account',
      'pending-device',
      'pending-account',
      'pending-device-approval',
      'pending-full-account-recovery',
      'session-resume.v1',
      'offline-hosts.v1',
    };
    final entries = await _storage.readAll();
    final usernames = <String>{};
    for (final key in entries.keys) {
      if (!key.startsWith(prefix)) continue;
      final kind = key.substring(prefix.length);
      if (kind.startsWith('refresh.')) {
        usernames.add(Uri.decodeComponent(kind.substring('refresh.'.length)));
      } else if (kind.startsWith('session.')) {
        final rest = kind.substring('session.'.length);
        // Usernames contain dots; the trailing segment is the device UUID.
        final end = rest.lastIndexOf('.');
        if (end > 0) usernames.add(Uri.decodeComponent(rest.substring(0, end)));
      }
    }
    // Reuses the per-account cleanup so remembered account keys tied to the
    // dropped sessions are revoked with them.
    for (final username in usernames) {
      await deleteRefreshToken(baseUrl, username);
    }
    for (final kind in exactKinds) {
      await _storage.delete(key: _key(baseUrl, kind));
    }
  }

  Future<void> clearPendingDevice(String baseUrl) async {
    await _storage.delete(key: _key(baseUrl, 'pending-device'));
    await _storage.delete(key: _key(baseUrl, 'pending-account'));
  }

  Future<DeviceIdentity?> loadDevice(String baseUrl, VaultCrypto crypto) async {
    final stored = await _storage.read(key: _key(baseUrl, 'device'));
    if (stored == null) return null;
    final decoded = jsonDecode(stored);
    if (decoded is! Map<String, dynamic>) return null;
    return DeviceIdentity.fromStorage(crypto.sodium, decoded);
  }

  Future<void> saveSessionResumeHint(String baseUrl, SessionResumeHint hint) =>
      _storage.write(
        key: _key(baseUrl, 'session-resume.v1'),
        value: hint.encode(),
      );

  Future<SessionResumeHint?> sessionResumeHint(String baseUrl) async =>
      SessionResumeHint.decode(
        await _storage.read(key: _key(baseUrl, 'session-resume.v1')),
      );

  /// Call under the session coordination lock when a live scope is supplied.
  Future<void> clearSessionResumeHint(
    String baseUrl, {
    String? accountId,
    String? deviceId,
  }) async {
    final current = await sessionResumeHint(baseUrl);
    if (accountId != null && current?.accountId != accountId) return;
    if (deviceId != null && current?.deviceId != deviceId) return;
    await _storage.delete(key: _key(baseUrl, 'session-resume.v1'));
  }

  Future<void> saveRefreshToken(
    String baseUrl,
    String username,
    String token,
  ) async => _storage.write(
    key: _key(
      baseUrl,
      'refresh.${Uri.encodeComponent(username.toLowerCase())}',
    ),
    value: token,
  );

  String _sessionSnapshotKey(
    String baseUrl,
    String username,
    String deviceId,
  ) => _key(
    baseUrl,
    'session.${Uri.encodeComponent(username.toLowerCase())}.${Uri.encodeComponent(deviceId)}',
  );

  /// Persists a complete current session snapshot through FlutterSecureStorage
  /// so same-origin Web tabs can adopt a rotated access token. The update
  /// notification carries no bearer material. The default Web plugin stores
  /// its AES key beside encrypted values in same-origin localStorage, so this
  /// API is not an at-rest or same-origin XSS confidentiality boundary.
  Future<void> saveSessionSnapshot(
    String baseUrl,
    String username,
    SessionCredentials credentials,
  ) => _writeSession(baseUrl, username, credentials, null);

  Future<void> savePendingRotation(
    String baseUrl,
    String username,
    SessionCredentials credentials,
    String secret,
  ) => _writeSession(baseUrl, username, credentials, secret);

  Future<void> _writeSession(
    String baseUrl,
    String username,
    SessionCredentials credentials,
    String? secret,
  ) async {
    await _storage.write(
      key: _sessionSnapshotKey(baseUrl, username, credentials.deviceId),
      value: jsonEncode({
        'state': secret == null ? 'ready' : 'rotation_pending',
        'rotation_secret': ?secret,
        'account_id': credentials.accountId,
        'device_id': credentials.deviceId,
        'access_token': credentials.accessToken,
        'refresh_token': credentials.refreshToken,
        'access_expires_at_ms': credentials.accessExpiresAt
            .toUtc()
            .millisecondsSinceEpoch,
      }),
    );
  }

  /// Persists a same-key interruption marker before a single-use refresh call.
  /// Writing this key replaces the prior ready value atomically from the view
  /// of tabs sharing FlutterSecureStorage. If the request or following ready
  /// snapshot write is interrupted, no tab can replay the old refresh token.
  Future<void> markSessionRotationPending(
    String baseUrl,
    String username,
    SessionScope scope,
  ) async {
    await _storage.write(
      key: _sessionSnapshotKey(baseUrl, username, scope.deviceId),
      value: jsonEncode({
        'state': 'rotation_pending',
        'account_id': scope.accountId,
        'device_id': scope.deviceId,
      }),
    );
  }

  /// Persists a ready snapshot and the legacy refresh-token key used by older
  /// local flows. Coordinated refreshes write the authoritative snapshot first.
  Future<void> saveSessionCredentials(
    String baseUrl,
    String username,
    SessionCredentials credentials,
  ) async {
    // The legacy key is not authoritative for new builds, but older tabs may
    // still use it. Refresh it before publishing this session as ready so an
    // interrupted migration cannot expose the already-consumed old token.
    await saveRefreshToken(baseUrl, username, credentials.refreshToken);
    await saveSessionSnapshot(baseUrl, username, credentials);
  }

  Future<SessionCredentials?> readSessionCredentials(
    String baseUrl,
    String username,
    String deviceId,
  ) async {
    final snapshot = await readSessionSnapshot(baseUrl, username, deviceId);
    return snapshot.status == SessionSnapshotStatus.ready
        ? snapshot.credentials
        : null;
  }

  /// Reads a snapshot without conflating absent, corrupt, and interrupted
  /// rotation states. A caller must not use an in-memory refresh token when
  /// this does not return [SessionSnapshotStatus.ready].
  Future<SessionSnapshotRead> readSessionSnapshot(
    String baseUrl,
    String username,
    String deviceId,
  ) async {
    final value = await _storage.read(
      key: _sessionSnapshotKey(baseUrl, username, deviceId),
    );
    if (value == null) return const SessionSnapshotRead.missing();
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map<String, dynamic> ||
          decoded['account_id'] is! String ||
          (decoded['account_id'] as String).isEmpty ||
          decoded['device_id'] is! String ||
          decoded['device_id'] != deviceId) {
        return const SessionSnapshotRead.invalid();
      }
      final state = decoded['state'];
      final pending = state == 'rotation_pending';
      final secret = decoded['rotation_secret'];
      if (pending &&
          (secret is! String ||
              !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(secret))) {
        return const SessionSnapshotRead.rotationPending();
      }
      if (!pending && state != null && state != 'ready') {
        return const SessionSnapshotRead.invalid();
      }
      if (decoded['access_token'] is! String ||
          (decoded['access_token'] as String).isEmpty ||
          decoded['refresh_token'] is! String ||
          (decoded['refresh_token'] as String).isEmpty ||
          decoded['access_expires_at_ms'] is! int) {
        return const SessionSnapshotRead.invalid();
      }
      final credentials = SessionCredentials(
        accountId: decoded['account_id'] as String,
        deviceId: decoded['device_id'] as String,
        accessToken: decoded['access_token'] as String,
        refreshToken: decoded['refresh_token'] as String,
        accessExpiresAt: DateTime.fromMillisecondsSinceEpoch(
          decoded['access_expires_at_ms'] as int,
          isUtc: true,
        ),
      );
      return pending
          ? SessionSnapshotRead.retry(credentials, secret as String)
          : SessionSnapshotRead.ready(credentials);
    } on FormatException {
      return const SessionSnapshotRead.invalid();
    }
  }

  /// Removes this tab's snapshot only if it is still current. A delayed logout
  /// must not erase credentials written by a newer login in another tab.
  Future<bool> deleteSessionCredentialsIfCurrent(
    String baseUrl,
    String username, {
    required String deviceId,
    required String expectedRefreshToken,
  }) async {
    final latest = await readSessionCredentials(baseUrl, username, deviceId);
    final refreshToken =
        latest?.refreshToken ?? await readRefreshToken(baseUrl, username);
    if (refreshToken != expectedRefreshToken) return false;
    await clearRememberedAccountKey(
      baseUrl,
      accountId: latest?.accountId,
      deviceId: deviceId,
    );
    await _storage.delete(
      key: _sessionSnapshotKey(baseUrl, username, deviceId),
    );
    await _storage.delete(
      key: _key(
        baseUrl,
        'refresh.${Uri.encodeComponent(username.toLowerCase())}',
      ),
    );
    return true;
  }

  Future<String?> readRefreshToken(String baseUrl, String username) =>
      _storage.read(
        key: _key(
          baseUrl,
          'refresh.${Uri.encodeComponent(username.toLowerCase())}',
        ),
      );

  Future<void> deleteRefreshToken(String baseUrl, String username) async {
    await _storage.delete(
      key: _key(
        baseUrl,
        'refresh.${Uri.encodeComponent(username.toLowerCase())}',
      ),
    );
    final sessionPrefix = _key(
      baseUrl,
      'session.${Uri.encodeComponent(username.toLowerCase())}.',
    );
    final entries = await _storage.readAll();
    final sessionKeys = entries.keys
        .where((key) => key.startsWith(sessionPrefix))
        .toList(growable: false);
    for (final key in sessionKeys) {
      final value = entries[key];
      if (value != null) {
        try {
          final snapshot = jsonDecode(value);
          if (snapshot is Map &&
              snapshot['account_id'] is String &&
              snapshot['device_id'] is String) {
            await clearRememberedAccountKey(
              baseUrl,
              accountId: snapshot['account_id'] as String,
              deviceId: snapshot['device_id'] as String,
            );
          }
        } on FormatException {
          // Corrupt snapshots cannot authenticate a remembered key.
        }
      }
      await _storage.delete(key: key);
    }
  }

  Future<String?> readKnownHost(String baseUrl, String endpoint) =>
      _storage.read(
        key: _key(
          baseUrl,
          'known-host.${Uri.encodeComponent(endpoint.toLowerCase())}',
        ),
      );

  Future<void> saveKnownHost(
    String baseUrl,
    String endpoint,
    String fingerprint,
  ) => _storage.write(
    key: _key(
      baseUrl,
      'known-host.${Uri.encodeComponent(endpoint.toLowerCase())}',
    ),
    value: fingerprint,
  );

  Future<ServerIdentityPin?> readServerIdentityPin(String baseUrl) async =>
      ServerIdentityPin.fromStorage(
        await _storage.read(key: _key(baseUrl, 'instance-identity')),
      );

  Future<void> saveServerIdentityPin(String baseUrl, ServerIdentityPin pin) =>
      _storage.write(
        key: _key(baseUrl, 'instance-identity'),
        value: jsonEncode(pin.toJson()),
      );

  Future<void> saveLastServer(String baseUrl) =>
      _storage.write(key: 'atermius.v1.last_server', value: baseUrl);

  Future<String?> lastServer() => _storage.read(key: 'atermius.v1.last_server');

  /// Saves the server address together with the device-local insecure-option
  /// choice for exactly that address. Saving any server without the option
  /// therefore also forgets a choice made for a previous one.
  Future<void> saveLastServerSelection(SavedServerSelection selection) =>
      saveLastServer(selection.encode());

  Future<SavedServerSelection?> lastServerSelection() async =>
      SavedServerSelection.decode(await lastServer());

  /// Keychain items that never migrate to another device or a backup and
  /// stay readable after the first unlock (auto start in the background).
  static const _deviceSecretIos = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );
  static const _deviceSecretMac = MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );

  static String _deviceSecretKey(String name) {
    if (!RegExp(r'^[A-Za-z0-9._-]{1,128}$').hasMatch(name)) {
      throw ArgumentError.value(name, 'name');
    }
    return 'atermius.v1.device-secret.$name';
  }

  /// A generic device-local secret, such as the remote-access PIN-store key
  /// `remote_pin_store_v1.<scope>` (remote access design §16). Names are
  /// scoped by their callers; this-device-only on iOS and macOS.
  Future<String?> readDeviceSecret(String name) => _storage.read(
    key: _deviceSecretKey(name),
    iOptions: _deviceSecretIos,
    mOptions: _deviceSecretMac,
  );

  Future<void> writeDeviceSecret(String name, String value) => _storage.write(
    key: _deviceSecretKey(name),
    value: value,
    iOptions: _deviceSecretIos,
    mOptions: _deviceSecretMac,
  );
}
