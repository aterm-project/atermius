// Host connection source (Local / Server / Remote Client). Byte-identical
// copy of docs/REMOTE-ACCESS-DESIGN.md §21.3; change it only there.
import 'package:flutter/foundation.dart';

import 'models.dart';

enum HostConnectionSourceKind { local, server, device }

@immutable
final class HostConnectionSource {
  const HostConnectionSource._(this.kind, this.deviceId);

  static const local = HostConnectionSource._(
    HostConnectionSourceKind.local,
    null,
  );
  static const server = HostConnectionSource._(
    HostConnectionSourceKind.server,
    null,
  );

  factory HostConnectionSource.device(String deviceId) {
    final id = deviceId.trim().toLowerCase();
    if (!_uuid.hasMatch(id)) {
      throw const FormatException('invalid connection source device');
    }
    return HostConnectionSource._(HostConnectionSourceKind.device, id);
  }

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  static const manifestKey = 'connection_source';
  static const legacySshKey = 'ssh_connection_mode';

  final HostConnectionSourceKind kind;
  final String? deviceId;

  String get storageValue => switch (kind) {
    HostConnectionSourceKind.local => 'local',
    HostConnectionSourceKind.server => 'server',
    HostConnectionSourceKind.device => 'device:$deviceId',
  };

  /// The legacy `ssh_connection_mode` value this source projects to.
  /// `device:X` projects to 'device' so older clients connect locally and
  /// an older editor's save keeps `device:X` (§13.1, I37).
  String get legacyValue => switch (kind) {
    HostConnectionSourceKind.local => 'device',
    HostConnectionSourceKind.server => 'cloud',
    HostConnectionSourceKind.device => 'device',
  };

  static HostConnectionSource? parse(Object? value) {
    if (value is! String) return null;
    if (value == 'local') return local;
    if (value == 'server') return server;
    if (value.startsWith('device:')) {
      try {
        return HostConnectionSource.device(value.substring(7));
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static HostConnectionSource? _fromLegacy(Object? value) => switch (value) {
    'cloud' => server,
    'device' => local,
    _ => null,
  };

  /// Explicitly stored source after legacy reconciliation (§13.1). Null
  /// means unset (behaves as Local, or as the SSH account default). A
  /// legacy value that differs from the stored source's projection was
  /// written later by an older client and wins.
  static HostConnectionSource? ofHost(HostRecord host) {
    final manifest = host.manifest;
    final stored = parse(manifest?[manifestKey]);
    if (!host.supports(HostProtocol.ssh)) return stored;
    final legacy = manifest?[legacySshKey];
    if (legacy != null && legacy != stored?.legacyValue) {
      return _fromLegacy(legacy) ?? stored;
    }
    return stored;
  }

  /// Returns [host] with [source] written (null clears both keys).
  static HostRecord write(HostRecord host, HostConnectionSource? source) {
    final settings = {...?host.manifest};
    settings.remove(manifestKey);
    settings.remove(legacySshKey);
    if (source != null) {
      settings[manifestKey] = source.storageValue;
      if (host.supports(HostProtocol.ssh)) {
        settings[legacySshKey] = source.legacyValue;
      }
    }
    return host.copyWith(manifest: settings, clearManifest: settings.isEmpty);
  }

  @override
  bool operator ==(Object other) =>
      other is HostConnectionSource &&
      other.kind == kind &&
      other.deviceId == deviceId;

  @override
  int get hashCode => Object.hash(kind, deviceId);

  @override
  String toString() => storageValue;
}
