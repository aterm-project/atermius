import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sodium/sodium.dart' show SecureKey;
import 'package:uuid/uuid.dart';

import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../domain/known_host.dart';
import '../storage/local_host_repository.dart';
import '../terminal/session_log_scope.dart';
import 'icloud_sync_store.dart';

const defaultICloudContainerId = 'iCloud.com.atermius.sync';
const defaultICloudZoneName = 'AtermiusVaultZone';
const _portableSyncKeyPrefix = 'atermius-icloud-key-v1:';
const _wireFormatVersion = 1;
const _nonceLength = 24;
const _macLength = 16;
const _pushBatchSize = 200;

enum ICloudAccountState {
  available,
  syncing,
  noAccount,
  entitlementMissing,
  restricted,
  temporarilyUnavailable,
  unknown,
}

class ICloudStatusSnapshot {
  const ICloudStatusSnapshot({
    required this.state,
    required this.containerId,
    this.ubiquityPresent = false,
    this.errorMessage,
  });

  final ICloudAccountState state;
  final String containerId;
  final bool ubiquityPresent;
  final String? errorMessage;
}

class ICloudMasterKeyReadResult {
  const ICloudMasterKeyReadResult({
    required this.keyBytes,
    required this.syncedKeychain,
  });

  final Uint8List keyBytes;
  final bool syncedKeychain;
}

class ICloudRemoteRecordEnvelope {
  const ICloudRemoteRecordEnvelope({
    required this.recordName,
    required this.entityKind,
    required this.entityId,
    required this.revisionId,
    required this.updatedAtMs,
    required this.isDeleted,
    required this.keyId,
    required this.ciphertext,
  });

  final String recordName;
  final String entityKind;
  final String entityId;
  final String revisionId;
  final int updatedAtMs;
  final bool isDeleted;
  final String keyId;
  final Uint8List ciphertext;

  Map<String, Object?> toChannelMap() => {
    'recordName': recordName,
    'entityKind': entityKind,
    'entityId': entityId,
    'revisionId': revisionId,
    'updatedAtMs': updatedAtMs,
    'isDeleted': isDeleted,
    'keyId': keyId,
    'ciphertextBase64': base64Encode(ciphertext),
  };

  static ICloudRemoteRecordEnvelope? fromChannelMap(Map<Object?, Object?> raw) {
    final recordName = raw['recordName'];
    final entityKind = raw['entityKind'];
    final entityId = raw['entityId'];
    final revisionId = raw['revisionId'];
    final updatedAtMs = raw['updatedAtMs'];
    final isDeleted = raw['isDeleted'];
    final keyId = raw['keyId'];
    final ciphertextBase64 = raw['ciphertextBase64'];
    if (recordName is! String ||
        entityKind is! String ||
        entityId is! String ||
        revisionId is! String ||
        updatedAtMs is! num ||
        isDeleted is! bool ||
        keyId is! String ||
        ciphertextBase64 is! String) {
      return null;
    }
    try {
      return ICloudRemoteRecordEnvelope(
        recordName: recordName,
        entityKind: entityKind,
        entityId: entityId,
        revisionId: revisionId,
        updatedAtMs: updatedAtMs.toInt(),
        isDeleted: isDeleted,
        keyId: keyId,
        ciphertext: base64Decode(ciphertextBase64),
      );
    } on FormatException {
      return null;
    }
  }
}

class ICloudFetchDeltaResult {
  const ICloudFetchDeltaResult({
    this.records = const [],
    this.deletedRecordNames = const [],
    this.serverChangeTokenBase64,
    this.tokenExpired = false,
    this.zoneNotFound = false,
  });

  final List<ICloudRemoteRecordEnvelope> records;
  final List<String> deletedRecordNames;
  final String? serverChangeTokenBase64;
  final bool tokenExpired;
  final bool zoneNotFound;
}

abstract interface class ICloudCloudKitTransport {
  Stream<void> get onAccountChanged;

  Future<ICloudStatusSnapshot> status({String containerId});

  Future<ICloudMasterKeyReadResult?> readMasterKey();

  Future<bool> writeMasterKey(Uint8List keyBytes);

  Future<void> ensureZone({String containerId, String zoneName});

  Future<ICloudFetchDeltaResult> fetchChanges({
    String containerId,
    String zoneName,
    String? serverChangeTokenBase64,
  });

  Future<void> pushChanges({
    String containerId,
    String zoneName,
    required List<ICloudRemoteRecordEnvelope> upserts,
    List<String> deleteRecordNames,
  });

  void dispose();
}

/// Production CloudKit + Synchronizable Keychain transport over
/// `MethodChannel('atermius/icloud_sync')`.
class MethodChannelICloudTransport implements ICloudCloudKitTransport {
  MethodChannelICloudTransport({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('atermius/icloud_sync') {
    _channel.setMethodCallHandler(_handleCallback);
  }

  final MethodChannel _channel;
  final StreamController<void> _accountChanges =
      StreamController<void>.broadcast();

  Future<Object?> _handleCallback(MethodCall call) async {
    if (call.method == 'accountChanged' && !_accountChanges.isClosed) {
      _accountChanges.add(null);
    }
    return null;
  }

  @override
  Stream<void> get onAccountChanged => _accountChanges.stream;

  @override
  Future<ICloudStatusSnapshot> status({
    String containerId = defaultICloudContainerId,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('status', {
        'containerId': containerId,
      });
      if (raw == null) {
        return ICloudStatusSnapshot(
          state: ICloudAccountState.unknown,
          containerId: containerId,
        );
      }
      final mapped = switch (raw['status']) {
        'available' => ICloudAccountState.available,
        'no_account' => ICloudAccountState.noAccount,
        'entitlement_missing' => ICloudAccountState.entitlementMissing,
        'restricted' => ICloudAccountState.restricted,
        'temporarily_unavailable' => ICloudAccountState.temporarilyUnavailable,
        _ => ICloudAccountState.unknown,
      };
      return ICloudStatusSnapshot(
        state: mapped,
        containerId: (raw['containerId'] as String?) ?? containerId,
        ubiquityPresent: raw['ubiquityPresent'] == true,
        errorMessage: raw['error'] as String?,
      );
    } on MissingPluginException {
      return ICloudStatusSnapshot(
        state: ICloudAccountState.entitlementMissing,
        containerId: containerId,
      );
    } on PlatformException catch (error) {
      return ICloudStatusSnapshot(
        state: error.code == 'entitlement_missing'
            ? ICloudAccountState.entitlementMissing
            : ICloudAccountState.temporarilyUnavailable,
        containerId: containerId,
        errorMessage: error.message,
      );
    }
  }

  @override
  Future<ICloudMasterKeyReadResult?> readMasterKey() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'readMasterKey',
      );
      if (raw == null) return null;
      final keyBase64 = raw['keyBase64'];
      if (keyBase64 is! String) return null;
      final bytes = base64Decode(keyBase64);
      if (bytes.length != 32) return null;
      return ICloudMasterKeyReadResult(
        keyBytes: Uint8List.fromList(bytes),
        syncedKeychain: raw['syncedKeychain'] == true,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> writeMasterKey(Uint8List keyBytes) async {
    if (keyBytes.length != 32) {
      throw const FormatException('iCloud Master Key must be 32 bytes.');
    }
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'writeMasterKey',
        {'keyBase64': base64Encode(keyBytes)},
      );
      return raw?['syncedKeychain'] == true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> ensureZone({
    String containerId = defaultICloudContainerId,
    String zoneName = defaultICloudZoneName,
  }) async {
    await _channel.invokeMapMethod<String, Object?>('ensureZone', {
      'containerId': containerId,
      'zoneName': zoneName,
    });
  }

  @override
  Future<ICloudFetchDeltaResult> fetchChanges({
    String containerId = defaultICloudContainerId,
    String zoneName = defaultICloudZoneName,
    String? serverChangeTokenBase64,
  }) async {
    final raw = await _channel.invokeMapMethod<String, Object?>(
      'fetchChanges',
      {
        'containerId': containerId,
        'zoneName': zoneName,
        'serverChangeTokenBase64': ?serverChangeTokenBase64,
      },
    );
    if (raw == null) return const ICloudFetchDeltaResult();
    final rawRecords = raw['records'];
    final records = <ICloudRemoteRecordEnvelope>[];
    if (rawRecords is List) {
      for (final item in rawRecords) {
        if (item is Map) {
          final parsed = ICloudRemoteRecordEnvelope.fromChannelMap(item);
          if (parsed != null) records.add(parsed);
        }
      }
    }
    final rawDeleted = raw['deletedRecordNames'];
    final deleted = <String>[
      if (rawDeleted is List)
        for (final name in rawDeleted)
          if (name is String) name,
    ];
    return ICloudFetchDeltaResult(
      records: records,
      deletedRecordNames: deleted,
      serverChangeTokenBase64: raw['serverChangeTokenBase64'] as String?,
      tokenExpired: raw['tokenExpired'] == true,
      zoneNotFound: raw['zoneNotFound'] == true,
    );
  }

  @override
  Future<void> pushChanges({
    String containerId = defaultICloudContainerId,
    String zoneName = defaultICloudZoneName,
    required List<ICloudRemoteRecordEnvelope> upserts,
    List<String> deleteRecordNames = const [],
  }) async {
    await _channel.invokeMapMethod<String, Object?>('pushChanges', {
      'containerId': containerId,
      'zoneName': zoneName,
      'upserts': [for (final item in upserts) item.toChannelMap()],
      'deleteRecordNames': deleteRecordNames,
    });
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_accountChanges.close());
  }
}

/// Shared simulated CloudKit private zone + Synchronizable Keychain backend for
/// deterministic multi-device E2EE integration tests.
class SimulatedCloudKitCloud {
  SimulatedCloudKitCloud({
    this.accountState = ICloudAccountState.available,
    this.syncedKeychainEnabled = true,
    this.containerId = defaultICloudContainerId,
  });

  ICloudAccountState accountState;
  bool syncedKeychainEnabled;
  final String containerId;

  Uint8List? _synchronizedKeychainMasterKey;
  bool zoneCreated = false;
  int _changeSeq = 0;

  final Map<String, ({int seq, ICloudRemoteRecordEnvelope envelope})>
  recordsByName = {};
  final Map<String, int> deletedByName = {};

  final List<StreamController<void>> _listeners = [];
}

class InMemoryICloudTransport implements ICloudCloudKitTransport {
  InMemoryICloudTransport({required this.cloud}) {
    cloud._listeners.add(_accountChanges);
  }

  final SimulatedCloudKitCloud cloud;
  Uint8List? _localMasterKey;
  final StreamController<void> _accountChanges =
      StreamController<void>.broadcast();

  @override
  Stream<void> get onAccountChanged => _accountChanges.stream;

  @override
  Future<ICloudStatusSnapshot> status({
    String containerId = defaultICloudContainerId,
  }) async => ICloudStatusSnapshot(
    state: cloud.accountState,
    containerId: cloud.containerId,
    ubiquityPresent: cloud.accountState == ICloudAccountState.available,
  );

  @override
  Future<ICloudMasterKeyReadResult?> readMasterKey() async {
    if (cloud.syncedKeychainEnabled &&
        cloud._synchronizedKeychainMasterKey != null) {
      return ICloudMasterKeyReadResult(
        keyBytes: Uint8List.fromList(cloud._synchronizedKeychainMasterKey!),
        syncedKeychain: true,
      );
    }
    if (_localMasterKey != null) {
      return ICloudMasterKeyReadResult(
        keyBytes: Uint8List.fromList(_localMasterKey!),
        syncedKeychain: false,
      );
    }
    return null;
  }

  @override
  Future<bool> writeMasterKey(Uint8List keyBytes) async {
    if (keyBytes.length != 32) {
      throw const FormatException('Master key must be 32 bytes.');
    }
    if (cloud.syncedKeychainEnabled) {
      cloud._synchronizedKeychainMasterKey = Uint8List.fromList(keyBytes);
      return true;
    }
    _localMasterKey = Uint8List.fromList(keyBytes);
    return false;
  }

  @override
  Future<void> ensureZone({
    String containerId = defaultICloudContainerId,
    String zoneName = defaultICloudZoneName,
  }) async {
    if (cloud.accountState != ICloudAccountState.available) {
      throw PlatformException(
        code: cloud.accountState.name,
        message: 'CloudKit unavailable',
      );
    }
    cloud.zoneCreated = true;
  }

  @override
  Future<ICloudFetchDeltaResult> fetchChanges({
    String containerId = defaultICloudContainerId,
    String zoneName = defaultICloudZoneName,
    String? serverChangeTokenBase64,
  }) async {
    if (!cloud.zoneCreated) {
      return const ICloudFetchDeltaResult(zoneNotFound: true);
    }
    var sinceSeq = 0;
    if (serverChangeTokenBase64 != null && serverChangeTokenBase64.isNotEmpty) {
      final parsed = int.tryParse(
        utf8.decode(base64Decode(serverChangeTokenBase64)),
      );
      if (parsed == null || parsed > cloud._changeSeq) {
        return const ICloudFetchDeltaResult(tokenExpired: true);
      }
      sinceSeq = parsed;
    }
    final changed = <ICloudRemoteRecordEnvelope>[];
    for (final entry in cloud.recordsByName.values) {
      if (entry.seq > sinceSeq) {
        changed.add(entry.envelope);
      }
    }
    final deleted = <String>[
      for (final entry in cloud.deletedByName.entries)
        if (entry.value > sinceSeq) entry.key,
    ];
    final nextToken = base64Encode(utf8.encode('${cloud._changeSeq}'));
    return ICloudFetchDeltaResult(
      records: changed,
      deletedRecordNames: deleted,
      serverChangeTokenBase64: nextToken,
    );
  }

  @override
  Future<void> pushChanges({
    String containerId = defaultICloudContainerId,
    String zoneName = defaultICloudZoneName,
    required List<ICloudRemoteRecordEnvelope> upserts,
    List<String> deleteRecordNames = const [],
  }) async {
    if (!cloud.zoneCreated) {
      throw PlatformException(code: 'zone_not_found', message: 'No zone');
    }
    for (final item in upserts) {
      cloud._changeSeq++;
      cloud.deletedByName.remove(item.recordName);
      cloud.recordsByName[item.recordName] = (
        seq: cloud._changeSeq,
        envelope: item,
      );
    }
    for (final name in deleteRecordNames) {
      cloud._changeSeq++;
      cloud.recordsByName.remove(name);
      cloud.deletedByName[name] = cloud._changeSeq;
    }
  }

  @override
  void dispose() {
    cloud._listeners.remove(_accountChanges);
    unawaited(_accountChanges.close());
  }
}

/// Zero-knowledge AEAD record sealer (`XChaCha20-Poly1305-IETF` + `HKDF-SHA256`
/// + `RFC 8785 JCS` AAD) for CloudKit Private Database records.
class ICloudRecordCrypto {
  ICloudRecordCrypto({
    required this.vaultCrypto,
    required Uint8List masterKey,
  }) : _masterKey = Uint8List.fromList(masterKey) {
    if (_masterKey.length != 32) {
      throw const FormatException('iCloud Master Key must be exactly 32 bytes.');
    }
    final digest = sha256.convert(_masterKey).toString();
    keyId = digest.substring(0, 16);
    fingerprint = [
      digest.substring(0, 4),
      digest.substring(4, 8),
      digest.substring(8, 12),
      digest.substring(12, 16),
    ].join('-').toUpperCase();
  }

  final VaultCrypto vaultCrypto;
  final Uint8List _masterKey;
  late final String keyId;
  late final String fingerprint;

  String exportPortableKey() =>
      '$_portableSyncKeyPrefix${encodeBase64Url(_masterKey)}';

  static Uint8List parsePortableKey(String encoded) {
    final trimmed = encoded.trim();
    if (!trimmed.startsWith(_portableSyncKeyPrefix)) {
      throw const FormatException('Invalid iCloud Sync Key prefix.');
    }
    final raw = trimmed.substring(_portableSyncKeyPrefix.length).trim();
    final decoded = decodeBase64Url(raw);
    if (decoded.length != 32) {
      throw const FormatException('Invalid iCloud Sync Key length.');
    }
    return decoded;
  }

  Uint8List _aadBytes({
    required String recordName,
    required String entityKind,
    required String entityId,
    required String revisionId,
    required int updatedAtMs,
    required bool isDeleted,
  }) => Uint8List.fromList(
    utf8.encode(
      canonicalJson({
        'format': 'atermius-icloud-record-v1',
        'version': _wireFormatVersion,
        'key_id': keyId,
        'record_name': recordName,
        'entity_kind': entityKind,
        'entity_id': entityId,
        'revision_id': revisionId,
        'updated_at_ms': updatedAtMs,
        'is_deleted': isDeleted,
      }),
    ),
  );

  Future<SecureKey> _deriveRecordKey({
    required String entityKind,
    required String entityId,
  }) async {
    final masterSecure = vaultCrypto.sodium.secureCopy(_masterKey);
    try {
      final subkeyBytes = await vaultCrypto.derivePurposeKey(
        inputKey: masterSecure,
        purpose: 'icloud-record-aead-v1',
        context: {
          'key_id': keyId,
          'entity_kind': entityKind,
          'entity_id': entityId,
        },
      );
      try {
        return vaultCrypto.sodium.secureCopy(subkeyBytes);
      } finally {
        subkeyBytes.fillRange(0, subkeyBytes.length, 0);
      }
    } finally {
      masterSecure.dispose();
    }
  }

  Future<ICloudRemoteRecordEnvelope> seal({
    required String recordName,
    required String entityKind,
    required String entityId,
    required String revisionId,
    required int updatedAtMs,
    required bool isDeleted,
    required Map<String, Object?> plaintext,
  }) async {
    final aad = _aadBytes(
      recordName: recordName,
      entityKind: entityKind,
      entityId: entityId,
      revisionId: revisionId,
      updatedAtMs: updatedAtMs,
      isDeleted: isDeleted,
    );
    final message = Uint8List.fromList(utf8.encode(canonicalJson(plaintext)));
    final nonce = vaultCrypto.randomBytes(_nonceLength);
    final key = await _deriveRecordKey(
      entityKind: entityKind,
      entityId: entityId,
    );
    try {
      final sealed = vaultCrypto.sodium.crypto.aeadXChaCha20Poly1305IETF
          .encrypt(
            message: message,
            nonce: nonce,
            key: key,
            additionalData: aad,
          );
      final packed = Uint8List(1 + _nonceLength + sealed.length);
      packed[0] = _wireFormatVersion;
      packed.setRange(1, 1 + _nonceLength, nonce);
      packed.setRange(1 + _nonceLength, packed.length, sealed);
      return ICloudRemoteRecordEnvelope(
        recordName: recordName,
        entityKind: entityKind,
        entityId: entityId,
        revisionId: revisionId,
        updatedAtMs: updatedAtMs,
        isDeleted: isDeleted,
        keyId: keyId,
        ciphertext: packed,
      );
    } finally {
      message.fillRange(0, message.length, 0);
      aad.fillRange(0, aad.length, 0);
      key.dispose();
    }
  }

  Future<Map<String, Object?>> open(ICloudRemoteRecordEnvelope envelope) async {
    if (envelope.keyId != keyId) {
      throw const FormatException('iCloud record belongs to another key.');
    }
    if (envelope.ciphertext.length < 1 + _nonceLength + _macLength ||
        envelope.ciphertext[0] != _wireFormatVersion) {
      throw const FormatException('iCloud record ciphertext is malformed.');
    }
    final nonce = Uint8List.sublistView(
      envelope.ciphertext,
      1,
      1 + _nonceLength,
    );
    final body = Uint8List.sublistView(envelope.ciphertext, 1 + _nonceLength);
    final aad = _aadBytes(
      recordName: envelope.recordName,
      entityKind: envelope.entityKind,
      entityId: envelope.entityId,
      revisionId: envelope.revisionId,
      updatedAtMs: envelope.updatedAtMs,
      isDeleted: envelope.isDeleted,
    );
    final key = await _deriveRecordKey(
      entityKind: envelope.entityKind,
      entityId: envelope.entityId,
    );
    Uint8List? decrypted;
    try {
      decrypted = vaultCrypto.sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
        cipherText: body,
        nonce: nonce,
        key: key,
        additionalData: aad,
      );
      final decoded = jsonDecode(utf8.decode(decrypted));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('iCloud record plaintext is not an object.');
      }
      return Map<String, Object?>.from(decoded);
    } finally {
      decrypted?.fillRange(0, decrypted.length, 0);
      aad.fillRange(0, aad.length, 0);
      key.dispose();
    }
  }

  void dispose() {
    _masterKey.fillRange(0, _masterKey.length, 0);
  }
}

typedef ICloudImportLocalSourceLoader =
    Future<LocalVaultArchiveSnapshot?> Function();

/// Coordinates incremental E2EE synchronization between an unlocked iCloud
/// `LocalHostRepository` and Apple CloudKit's private database.
class ICloudSyncController extends ChangeNotifier {
  ICloudSyncController({
    required this.vaultCrypto,
    ICloudCloudKitTransport? transport,
    ICloudSyncCheckpointStore? checkpointStore,
    this.containerId = defaultICloudContainerId,
    this.zoneName = defaultICloudZoneName,
    this.onLoadLocalSnapshot,
    this.mutationDebounce = const Duration(milliseconds: 500),
  }) : _transport = transport ?? MethodChannelICloudTransport(),
       _checkpointStore = checkpointStore ?? createICloudSyncCheckpointStore() {
    _accountSubscription = _transport.onAccountChanged.listen((_) {
      _zoneEnsured = false;
      unawaited(synchronize());
    });
  }

  final VaultCrypto vaultCrypto;
  final ICloudCloudKitTransport _transport;
  final ICloudSyncCheckpointStore _checkpointStore;
  final String containerId;
  final String zoneName;
  final ICloudImportLocalSourceLoader? onLoadLocalSnapshot;
  final Duration mutationDebounce;

  StreamSubscription<void>? _accountSubscription;
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  bool _disposed = false;
  bool _zoneEnsured = false;
  bool _syncInFlight = false;
  bool _syncQueued = false;

  ICloudRecordCrypto? _recordCrypto;
  LocalHostRepository? _repository;
  AsyncCallback? _onRemoteApplied;

  ICloudAccountState _accountState = ICloudAccountState.unknown;
  bool _syncedKeychain = false;
  DateTime? _lastSyncedAt;
  String? _lastError;
  int _activeRecordCount = 0;
  int _knownHostCount = 0;

  ICloudAccountState get accountState =>
      _syncInFlight ? ICloudAccountState.syncing : _accountState;
  ICloudAccountState get underlyingAccountState => _accountState;
  bool get isSyncing => _syncInFlight;
  bool get syncedKeychain => _syncedKeychain;
  String? get keyFingerprint => _recordCrypto?.fingerprint;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastError => _lastError;
  int get activeRecordCount => _activeRecordCount;
  int get knownHostCount => _knownHostCount;
  bool get canImportFromLocal => onLoadLocalSnapshot != null;

  void _notifySafely() {
    if (!_disposed) notifyListeners();
  }

  Future<void> attachRepository(
    LocalHostRepository? repository, {
    AsyncCallback? onRemoteApplied,
  }) async {
    if (identical(_repository, repository)) {
      _onRemoteApplied = onRemoteApplied;
      return;
    }
    _debounceTimer?.cancel();
    _repository = repository;
    _onRemoteApplied = onRemoteApplied;
    _periodicTimer?.cancel();
    if (repository == null) {
      _notifySafely();
      return;
    }
    _periodicTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (_repository != null && !_syncInFlight) {
        unawaited(synchronize());
      }
    });
    await synchronize();
  }

  void notifyLocalMutation() {
    if (_disposed || _repository == null) return;
    _debounceTimer?.cancel();
    if (mutationDebounce == Duration.zero) {
      unawaited(synchronize());
      return;
    }
    _debounceTimer = Timer(mutationDebounce, () {
      unawaited(synchronize());
    });
  }

  Future<ICloudRecordCrypto> _ensureRecordCrypto() async {
    final existing = _recordCrypto;
    if (existing != null) return existing;
    final stored = await _transport.readMasterKey();
    if (stored != null) {
      _syncedKeychain = stored.syncedKeychain;
      final created = ICloudRecordCrypto(
        vaultCrypto: vaultCrypto,
        masterKey: stored.keyBytes,
      );
      stored.keyBytes.fillRange(0, stored.keyBytes.length, 0);
      _recordCrypto = created;
      return created;
    }
    final generated = vaultCrypto.randomBytes(32);
    try {
      _syncedKeychain = await _transport.writeMasterKey(generated);
      final created = ICloudRecordCrypto(
        vaultCrypto: vaultCrypto,
        masterKey: generated,
      );
      _recordCrypto = created;
      return created;
    } finally {
      generated.fillRange(0, generated.length, 0);
    }
  }

  Future<String> exportSyncKey() async {
    final crypto = await _ensureRecordCrypto();
    _notifySafely();
    return crypto.exportPortableKey();
  }

  Future<void> importSyncKey(String encodedKey) async {
    final parsed = ICloudRecordCrypto.parsePortableKey(encodedKey);
    try {
      final synced = await _transport.writeMasterKey(parsed);
      _recordCrypto?.dispose();
      _recordCrypto = ICloudRecordCrypto(
        vaultCrypto: vaultCrypto,
        masterKey: parsed,
      );
      _syncedKeychain = synced;
      await _checkpointStore.clear();
      _zoneEnsured = false;
      _notifySafely();
    } finally {
      parsed.fillRange(0, parsed.length, 0);
    }
    await synchronize();
  }

  /// Imports active records and trusted SSH host keys from the device's
  /// Local-Only profile into this iCloud Workspace, then triggers a sync.
  Future<int> importFromLocalWorkspace() async {
    final loader = onLoadLocalSnapshot;
    final repo = _repository;
    if (loader == null || repo == null) return 0;
    final sourceSnapshot = await loader();
    if (sourceSnapshot == null) return 0;

    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final activeRecords = <LocalProfileArchiveRecord>[];
    for (final record in sourceSnapshot.records) {
      if (record.isDeleted) continue;
      if (_isDeviceLocalPreference(record.plaintext)) continue;
      activeRecords.add(
        LocalProfileArchiveRecord(
          recordId: record.recordId,
          sourceRevisionId: record.sourceRevisionId,
          baseRevisionId: record.baseRevisionId,
          updatedAtMs: record.updatedAtMs > nowMs ? record.updatedAtMs : nowMs,
          isDeleted: false,
          plaintext: record.plaintext,
        ),
      );
    }
    if (activeRecords.isEmpty && sourceSnapshot.knownHosts.isEmpty) {
      return 0;
    }
    final applied = await repo.applyICloudRemoteBatch(
      records: activeRecords,
      knownHosts: sourceSnapshot.knownHosts,
    );
    if (applied > 0) {
      final callback = _onRemoteApplied;
      if (callback != null) await callback();
    }
    await synchronize();
    return applied;
  }

  Future<void> synchronize() async {
    if (_disposed) return;
    if (_syncInFlight) {
      _syncQueued = true;
      return;
    }
    _syncInFlight = true;
    _lastError = null;
    _notifySafely();

    try {
      final crypto = await _ensureRecordCrypto();
      var checkpoint = await _checkpointStore.read();
      if (checkpoint.keyId != null && checkpoint.keyId != crypto.keyId) {
        checkpoint = ICloudSyncCheckpoint(keyId: crypto.keyId);
        await _checkpointStore.write(checkpoint);
      }
      if (checkpoint.lastSyncedAtMs != null && _lastSyncedAt == null) {
        _lastSyncedAt = DateTime.fromMillisecondsSinceEpoch(
          checkpoint.lastSyncedAtMs!,
          isUtc: true,
        );
      }

      final statusSnapshot = await _transport.status(containerId: containerId);
      _accountState = statusSnapshot.state;
      final repo = _repository;
      if (repo == null) return;

      if (_accountState != ICloudAccountState.available) {
        final localSnapshot = await repo.exportPortableArchiveSnapshot();
        _updateCounts(localSnapshot);
        return;
      }

      if (!_zoneEnsured) {
        await _transport.ensureZone(
          containerId: containerId,
          zoneName: zoneName,
        );
        _zoneEnsured = true;
      }

      var delta = await _transport.fetchChanges(
        containerId: containerId,
        zoneName: zoneName,
        serverChangeTokenBase64: checkpoint.serverChangeTokenBase64,
      );
      if (delta.zoneNotFound) {
        _zoneEnsured = false;
        await _transport.ensureZone(
          containerId: containerId,
          zoneName: zoneName,
        );
        _zoneEnsured = true;
        checkpoint = ICloudSyncCheckpoint(keyId: crypto.keyId);
        delta = await _transport.fetchChanges(
          containerId: containerId,
          zoneName: zoneName,
        );
      } else if (delta.tokenExpired) {
        checkpoint = checkpoint.copyWith(clearServerChangeToken: true);
        delta = await _transport.fetchChanges(
          containerId: containerId,
          zoneName: zoneName,
        );
      }

      final incomingRecords = <LocalProfileArchiveRecord>[];
      final incomingKnownHosts = <KnownHostRecord>[];
      final nextPushed = Map<String, String>.of(checkpoint.pushedFingerprints);

      for (final deletedName in delta.deletedRecordNames) {
        nextPushed.remove(deletedName);
      }

      for (final remote in delta.records) {
        if (remote.keyId != crypto.keyId) continue;
        Map<String, Object?> plaintext;
        try {
          plaintext = await crypto.open(remote);
        } on Object {
          continue;
        }
        if (remote.entityKind == 'knownHost') {
          try {
            final parsed = KnownHostRecord.fromJson({
              ...plaintext,
              '_record_id': remote.entityId,
              '_revision_id': remote.revisionId,
            });
            incomingKnownHosts.add(parsed);
            nextPushed[remote.recordName] = _knownHostDigest(parsed);
          } on Object {
            continue;
          }
        } else {
          final record = LocalProfileArchiveRecord(
            recordId: remote.entityId,
            sourceRevisionId: remote.revisionId,
            baseRevisionId: remote.isDeleted ? const Uuid().v4() : null,
            updatedAtMs: remote.updatedAtMs,
            isDeleted: remote.isDeleted,
            plaintext: plaintext,
          );
          incomingRecords.add(record);
          nextPushed[remote.recordName] = _recordDigest(record);
        }
      }

      if (incomingRecords.isNotEmpty || incomingKnownHosts.isNotEmpty) {
        final applied = await repo.applyICloudRemoteBatch(
          records: incomingRecords,
          knownHosts: incomingKnownHosts,
        );
        if (applied > 0 && identical(_repository, repo)) {
          final callback = _onRemoteApplied;
          if (callback != null) await callback();
        }
      }

      final postMergeSnapshot = await repo.exportPortableArchiveSnapshot();
      _updateCounts(postMergeSnapshot);

      final dirtyEnvelopes = <ICloudRemoteRecordEnvelope>[];
      final dirtyDigests = <String, String>{};

      for (final record in postMergeSnapshot.records) {
        if (!record.isDeleted && _isDeviceLocalPreference(record.plaintext)) {
          continue;
        }
        final kind = record.plaintext['type'];
        if (kind is! String) continue;
        final recordName = 'rec_${record.recordId}';
        final digest = _recordDigest(record);
        if (nextPushed[recordName] == digest) continue;
        final sealed = await crypto.seal(
          recordName: recordName,
          entityKind: kind,
          entityId: record.recordId,
          revisionId: record.sourceRevisionId,
          updatedAtMs: record.updatedAtMs,
          isDeleted: record.isDeleted,
          plaintext: record.plaintext,
        );
        dirtyEnvelopes.add(sealed);
        dirtyDigests[recordName] = digest;
      }

      for (final knownHost in postMergeSnapshot.knownHosts) {
        final recordName = 'kh_${knownHost.id}';
        final digest = _knownHostDigest(knownHost);
        if (nextPushed[recordName] == digest) continue;
        final updatedAtMs =
            (knownHost.revokedAt ?? knownHost.approvedAt)
                .millisecondsSinceEpoch;
        final revisionId = knownHost.revisionId ?? const Uuid().v4();
        final sealed = await crypto.seal(
          recordName: recordName,
          entityKind: 'knownHost',
          entityId: knownHost.id,
          revisionId: revisionId,
          updatedAtMs: updatedAtMs > 0 ? updatedAtMs : 1,
          isDeleted: false,
          plaintext: knownHost.toJson(),
        );
        dirtyEnvelopes.add(sealed);
        dirtyDigests[recordName] = digest;
      }

      for (var i = 0; i < dirtyEnvelopes.length; i += _pushBatchSize) {
        final end = (i + _pushBatchSize < dirtyEnvelopes.length)
            ? i + _pushBatchSize
            : dirtyEnvelopes.length;
        final slice = dirtyEnvelopes.sublist(i, end);
        await _transport.pushChanges(
          containerId: containerId,
          zoneName: zoneName,
          upserts: slice,
        );
        for (final pushed in slice) {
          final digest = dirtyDigests[pushed.recordName];
          if (digest != null) nextPushed[pushed.recordName] = digest;
        }
      }

      // Refresh serverChangeToken after pushing so our own writes don't echo
      // back on the next incremental pull.
      var finalToken = delta.serverChangeTokenBase64;
      if (dirtyEnvelopes.isNotEmpty) {
        final afterPush = await _transport.fetchChanges(
          containerId: containerId,
          zoneName: zoneName,
          serverChangeTokenBase64: finalToken,
        );
        if (!afterPush.tokenExpired && !afterPush.zoneNotFound) {
          finalToken = afterPush.serverChangeTokenBase64 ?? finalToken;
        }
      }

      final syncedAt = DateTime.now().toUtc();
      _lastSyncedAt = syncedAt;
      await _checkpointStore.write(
        ICloudSyncCheckpoint(
          keyId: crypto.keyId,
          serverChangeTokenBase64: finalToken,
          lastSyncedAtMs: syncedAt.millisecondsSinceEpoch,
          pushedFingerprints: Map.unmodifiable(nextPushed),
        ),
      );
    } on PlatformException catch (error) {
      if (error.code == 'entitlement_missing') {
        _accountState = ICloudAccountState.entitlementMissing;
      } else if (error.code == 'no_account') {
        _accountState = ICloudAccountState.noAccount;
      } else {
        _accountState = ICloudAccountState.temporarilyUnavailable;
        _lastError = error.message ?? error.code;
      }
    } on Object catch (error) {
      _lastError = error.toString();
    } finally {
      _syncInFlight = false;
      _notifySafely();
      if (_syncQueued && !_disposed) {
        _syncQueued = false;
        unawaited(synchronize());
      }
    }
  }

  void _updateCounts(LocalVaultArchiveSnapshot snapshot) {
    var active = 0;
    for (final item in snapshot.records) {
      if (item.isDeleted) continue;
      if (_isDeviceLocalPreference(item.plaintext)) continue;
      active++;
    }
    _activeRecordCount = active;
    _knownHostCount = snapshot.knownHosts
        .where((item) => item.state == KnownHostState.trusted)
        .length;
  }

  static bool _isDeviceLocalPreference(Map<String, Object?> plaintext) {
    if (plaintext['type'] != 'preference') return false;
    if (plaintext['scope'] == 'terminal-history' &&
        plaintext['platform_family'] == 'all' &&
        plaintext['key'] is String &&
        (plaintext['key'] as String).startsWith('host-')) {
      return true;
    }
    if (plaintext['scope'] == localSessionLogPreferenceScope &&
        plaintext['platform_family'] == 'all') {
      return true;
    }
    return false;
  }

  static String _recordDigest(LocalProfileArchiveRecord record) =>
      sha256
          .convert(
            utf8.encode(
              canonicalJson([
                record.updatedAtMs,
                record.isDeleted,
                record.plaintext,
              ]),
            ),
          )
          .toString();

  static String _knownHostDigest(KnownHostRecord record) =>
      sha256
          .convert(
            utf8.encode(
              canonicalJson([
                record.state.wireValue,
                record.approvedAt.toIso8601String(),
                record.revokedAt?.toIso8601String(),
                record.fingerprint,
              ]),
            ),
          )
          .toString();

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    unawaited(_accountSubscription?.cancel());
    _recordCrypto?.dispose();
    _transport.dispose();
    super.dispose();
  }
}
