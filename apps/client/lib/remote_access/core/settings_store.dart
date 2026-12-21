// Device-local remote-access settings (design §16, I15). Pure Dart: no
// Flutter imports, so a plain `dart` process can share the same files in
// the two-process tests.
import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';

import 'settings_store_web.dart'
    if (dart.library.io) 'settings_store_native.dart'
    as platform;

/// `<app support>/remote-access-v1/<scope>/`: the first 32 hex characters of
/// SHA-256("atermius-ra-v1|" + server space + "|" + account + "|" + device).
String remoteAccessScopeName({
  required String serverSpaceId,
  required String accountId,
  required String deviceId,
}) => sha256
    .convert(utf8.encode('atermius-ra-v1|$serverSpaceId|$accountId|$deviceId'))
    .toString()
    .substring(0, 32);

/// Directory under the app-support directory (contracts:
/// RemoteAccessProtocol.storageDirectory).
const remoteAccessStorageDirectory = 'remote-access-v1';

/// Persisted requester decision states (`settings.json.requesters`).
abstract final class RemoteRequesterStateName {
  static const known = 'known';
  static const allowed = 'allowed';
  static const denied = 'denied';
}

class RemoteRequesterRecord {
  const RemoteRequesterRecord({
    required this.state,
    this.name = '',
    this.platform = 'unknown',
    this.keyFingerprint = '',
    this.decidedAt,
    this.previewEpoch,
    this.previewGeneration,
  });

  final String state;
  final String name;
  final String platform;
  final String keyFingerprint;

  /// RFC 3339 UTC, set when the user allowed or denied the device.
  final String? decidedAt;

  /// The revocation epoch and PIN generation of the device's last full
  /// authentication (PIN, approval or allowed): while both are current it
  /// may preview without the PIN (design §7.8a).
  final int? previewEpoch;
  final int? previewGeneration;

  /// Whether a preview is allowed under [epoch] and PIN [generation].
  bool previewTrusted(int epoch, int generation) =>
      state != RemoteRequesterStateName.denied &&
      previewEpoch == epoch &&
      previewGeneration == generation;

  RemoteRequesterRecord copyWith({
    String? state,
    String? name,
    String? platform,
    String? keyFingerprint,
    String? decidedAt,
    int? previewEpoch,
    int? previewGeneration,
  }) => RemoteRequesterRecord(
    state: state ?? this.state,
    name: name ?? this.name,
    platform: platform ?? this.platform,
    keyFingerprint: keyFingerprint ?? this.keyFingerprint,
    decidedAt: decidedAt ?? this.decidedAt,
    previewEpoch: previewEpoch ?? this.previewEpoch,
    previewGeneration: previewGeneration ?? this.previewGeneration,
  );

  Map<String, Object?> toJson() => {
    'state': state,
    'name': name,
    'platform': platform,
    'key_fingerprint': keyFingerprint,
    'decided_at': decidedAt,
    if (previewEpoch != null && previewGeneration != null)
      'preview': {'epoch': previewEpoch, 'generation': previewGeneration},
  };

  static RemoteRequesterRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final state = json['state'];
    if (state != RemoteRequesterStateName.known &&
        state != RemoteRequesterStateName.allowed &&
        state != RemoteRequesterStateName.denied) {
      return null;
    }
    String text(Object? value, int max) =>
        value is String && value.length <= max ? value : '';
    final decided = json['decided_at'];
    final preview = json['preview'];
    int? counter(Object? value) =>
        value is int && value >= 0 && value < 1 << 53 ? value : null;
    final previewEpoch = preview is Map ? counter(preview['epoch']) : null;
    final previewGeneration = preview is Map
        ? counter(preview['generation'])
        : null;
    final previewValid = previewEpoch != null && previewGeneration != null;
    return RemoteRequesterRecord(
      state: state as String,
      name: text(json['name'], 120),
      platform: text(json['platform'], 16).isEmpty
          ? 'unknown'
          : text(json['platform'], 16),
      keyFingerprint: text(json['key_fingerprint'], 80),
      decidedAt: decided is String && decided.length <= 40 ? decided : null,
      previewEpoch: previewValid ? previewEpoch : null,
      previewGeneration: previewValid ? previewGeneration : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RemoteRequesterRecord &&
      other.state == state &&
      other.name == name &&
      other.platform == platform &&
      other.keyFingerprint == keyFingerprint &&
      other.decidedAt == decidedAt &&
      other.previewEpoch == previewEpoch &&
      other.previewGeneration == previewGeneration;

  @override
  int get hashCode => Object.hash(
    state,
    name,
    platform,
    keyFingerprint,
    decidedAt,
    previewEpoch,
    previewGeneration,
  );
}

/// A Disconnect that the owning instance enforces even when the server does
/// not cooperate (§7.12). Kept for 10 minutes.
class RemoteCloseLinkEntry {
  const RemoteCloseLinkEntry(this.linkId, this.until);

  final String linkId;
  final DateTime until;

  Map<String, Object?> toJson() => {
    'link_id': linkId,
    'until': until.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is RemoteCloseLinkEntry &&
      other.linkId == linkId &&
      other.until == until;

  @override
  int get hashCode => Object.hash(linkId, until);
}

/// `settings.json` (design §16). Defaults are the fail-closed fresh-install
/// state: everything off.
class RemoteSettingsData {
  const RemoteSettingsData({
    required this.deviceId,
    this.remoteAccess = false,
    this.sessionSync = false,
    this.deviceName,
    this.advertSeq = 0,
    this.revocationEpoch = 0,
    this.requesters = const {},
    this.closeLinks = const [],
  });

  static const version = 1;
  static const maxRequesters = 512;
  static const maxCloseLinks = 256;
  static const closeLinkTtl = Duration(minutes: 10);

  final String deviceId;
  final bool remoteAccess;
  final bool sessionSync;

  /// Null keeps the platform default name.
  final String? deviceName;
  final int advertSeq;
  final int revocationEpoch;
  final Map<String, RemoteRequesterRecord> requesters;
  final List<RemoteCloseLinkEntry> closeLinks;

  RemoteSettingsData copyWith({
    bool? remoteAccess,
    bool? sessionSync,
    String? deviceName,
    bool clearDeviceName = false,
    int? advertSeq,
    int? revocationEpoch,
    Map<String, RemoteRequesterRecord>? requesters,
    List<RemoteCloseLinkEntry>? closeLinks,
  }) {
    final access = remoteAccess ?? this.remoteAccess;
    return RemoteSettingsData(
      deviceId: deviceId,
      remoteAccess: access,
      // Session Sync can never be on while Remote Access is off (I8).
      sessionSync: access && (sessionSync ?? this.sessionSync),
      deviceName: clearDeviceName ? null : deviceName ?? this.deviceName,
      advertSeq: advertSeq ?? this.advertSeq,
      revocationEpoch: revocationEpoch ?? this.revocationEpoch,
      requesters: requesters ?? this.requesters,
      closeLinks: closeLinks ?? this.closeLinks,
    );
  }

  /// Drops expired close-link entries.
  RemoteSettingsData prune(DateTime now) {
    final live = closeLinks.where((entry) => entry.until.isAfter(now)).toList();
    if (live.length == closeLinks.length) return this;
    return copyWith(closeLinks: live);
  }

  Map<String, Object?> toJson() => {
    'v': version,
    'device_id': deviceId,
    'remote_access': remoteAccess,
    'session_sync': sessionSync,
    'device_name': deviceName,
    'advert_seq': advertSeq,
    'revocation_epoch': revocationEpoch,
    'requesters': {
      for (final entry in requesters.entries) entry.key: entry.value.toJson(),
    },
    'close_links': [for (final entry in closeLinks) entry.toJson()],
  };

  /// Parses a stored file. A file of another device (restored from a
  /// backup) or a malformed one reads as the defaults, so a restore can never
  /// switch Remote Access on (§16).
  static RemoteSettingsData parse(String? text, {required String deviceId}) {
    final defaults = RemoteSettingsData(deviceId: deviceId);
    if (text == null || text.isEmpty || text.length > 1 << 20) {
      return defaults;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return defaults;
    }
    if (decoded is! Map ||
        decoded['v'] != version ||
        decoded['device_id'] != deviceId) {
      return defaults;
    }
    int counter(Object? value) =>
        value is int && value >= 0 && value < 1 << 53 ? value : 0;
    final requesters = <String, RemoteRequesterRecord>{};
    final rawRequesters = decoded['requesters'];
    if (rawRequesters is Map) {
      for (final entry in rawRequesters.entries) {
        if (requesters.length >= maxRequesters) break;
        final key = entry.key;
        final record = RemoteRequesterRecord.fromJson(entry.value);
        if (key is String && key.length <= 64 && record != null) {
          requesters[key] = record;
        }
      }
    }
    final closeLinks = <RemoteCloseLinkEntry>[];
    final rawClose = decoded['close_links'];
    if (rawClose is List) {
      for (final item in rawClose) {
        if (closeLinks.length >= maxCloseLinks) break;
        if (item is! Map) continue;
        final id = item['link_id'];
        final until = item['until'];
        final parsed = until is String ? DateTime.tryParse(until) : null;
        if (id is String && id.length <= 64 && parsed != null) {
          closeLinks.add(RemoteCloseLinkEntry(id, parsed.toUtc()));
        }
      }
    }
    final name = decoded['device_name'];
    final access = decoded['remote_access'] == true;
    return RemoteSettingsData(
      deviceId: deviceId,
      remoteAccess: access,
      sessionSync: access && decoded['session_sync'] == true,
      deviceName: name is String && name.isNotEmpty && name.length <= 64
          ? name
          : null,
      advertSeq: counter(decoded['advert_seq']),
      revocationEpoch: counter(decoded['revocation_epoch']),
      requesters: requesters,
      closeLinks: closeLinks,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RemoteSettingsData &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// Files of one scope directory: `settings.json` under the `settings` lock and
/// `instances/<instance_id>.json`. The native implementation polls, so every
/// instance sees changes of every other instance within the poll interval.
abstract class RemoteScopeStore {
  /// Absolute scope directory, or null for the in-memory store.
  String? get directoryPath;
  String get deviceId;

  Future<RemoteSettingsData> readSettings();

  /// Read-modify-write under the settings lock. Returns the stored value.
  Future<RemoteSettingsData> updateSettings(
    RemoteSettingsData Function(RemoteSettingsData current) change,
  );

  /// Emits the parsed settings whenever the stored file changes, including
  /// changes made by this process.
  Stream<RemoteSettingsData> watchSettings();

  Future<void> writeInstance(String instanceId, Map<String, Object?> record);
  Future<void> touchInstance(String instanceId);
  Future<void> deleteInstance(String instanceId);

  /// Instance records that were touched within [staleAfter], other than
  /// [excludeInstanceId]. Records of another device are ignored.
  Future<List<Map<String, Object?>>> readInstances({
    required Duration staleAfter,
    String? excludeInstanceId,
  });

  Future<void> close();
}

/// Opens the scope store under [rootPath]/remote-access-v1/[scopeName] on
/// native platforms, or an in-memory store when [rootPath] is null (Web and
/// tests).
Future<RemoteScopeStore> openRemoteScopeStore({
  required String? rootPath,
  required String scopeName,
  required String deviceId,
  Duration pollInterval = const Duration(milliseconds: 500),
}) async {
  if (rootPath == null) {
    return MemoryRemoteScopeStore.shared(scopeName, deviceId);
  }
  return platform.openNativeScopeStore(
    rootPath: rootPath,
    scopeName: scopeName,
    deviceId: deviceId,
    pollInterval: pollInterval,
  );
}

bool isValidInstanceId(String value) =>
    RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(value);

/// In-memory scope store. Instances created with the same scope name in one
/// process share the data (it models several windows in tests); [shared]
/// keys them by scope and device.
class MemoryRemoteScopeStore extends RemoteScopeStore {
  MemoryRemoteScopeStore._(this._shared, this.deviceId);

  factory MemoryRemoteScopeStore.shared(String scopeName, String deviceId) =>
      MemoryRemoteScopeStore._(
        _registry.putIfAbsent('$scopeName|$deviceId', _MemoryScope.new),
        deviceId,
      );

  /// Forgets every shared in-memory scope (tests).
  static void resetAll() => _registry.clear();

  static final Map<String, _MemoryScope> _registry = {};

  final _MemoryScope _shared;
  @override
  final String deviceId;

  @override
  String? get directoryPath => null;

  @override
  Future<RemoteSettingsData> readSettings() async =>
      RemoteSettingsData.parse(_shared.settings, deviceId: deviceId);

  @override
  Future<RemoteSettingsData> updateSettings(
    RemoteSettingsData Function(RemoteSettingsData current) change,
  ) async {
    final current = RemoteSettingsData.parse(
      _shared.settings,
      deviceId: deviceId,
    );
    final next = change(current);
    final text = jsonEncode(next.toJson());
    if (text != _shared.settings) {
      _shared.settings = text;
      _shared.changes.add(next);
    }
    return next;
  }

  @override
  Stream<RemoteSettingsData> watchSettings() => _shared.changes.stream;

  @override
  Future<void> writeInstance(
    String instanceId,
    Map<String, Object?> record,
  ) async {
    _shared.instances[instanceId] = (
      record: jsonDecode(jsonEncode(record)) as Map<String, Object?>,
      touched: clock.now(),
    );
  }

  @override
  Future<void> touchInstance(String instanceId) async {
    final current = _shared.instances[instanceId];
    if (current == null) return;
    _shared.instances[instanceId] = (
      record: current.record,
      touched: clock.now(),
    );
  }

  @override
  Future<void> deleteInstance(String instanceId) async {
    _shared.instances.remove(instanceId);
  }

  @override
  Future<List<Map<String, Object?>>> readInstances({
    required Duration staleAfter,
    String? excludeInstanceId,
  }) async {
    final now = clock.now();
    return [
      for (final entry in _shared.instances.entries)
        if (entry.key != excludeInstanceId &&
            now.difference(entry.value.touched) <= staleAfter &&
            entry.value.record['device_id'] == deviceId)
          entry.value.record,
    ];
  }

  @override
  Future<void> close() async {}
}

class _MemoryScope {
  String? settings;
  final changes = StreamController<RemoteSettingsData>.broadcast();
  final Map<String, ({Map<String, Object?> record, DateTime touched})>
  instances = {};
}
