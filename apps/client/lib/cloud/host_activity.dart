// Who is using a Host, and maintenance marks (`host_activity_v1`, design
// §4.2).
//
// Only a Host record id, how it is reached and when it connected leave this
// client, and only for Vaults with more than one active member.
import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../api/api_client.dart';

const hostActivityCapability = 'host_activity_v1';

/// One open connection of this session.
@immutable
class HostActivityConnection {
  const HostActivityConnection({
    required this.tabKey,
    required this.vaultId,
    required this.hostId,
    required this.via,
  });

  /// Stays the same while this connection is up (a tab and its attempt).
  final String tabKey;
  final String vaultId;
  final String hostId;

  /// `direct`, `server` or `device`.
  final String via;
}

/// What the service may do right now, read from the app on every change.
@immutable
class HostActivityScope {
  const HostActivityScope({
    required this.key,
    this.active = true,
    this.selfUserId = '',
    this.selfUsername = '',
    this.currentVaultId,
    this.sharedVaults = const {},
    this.connections = const [],
  });

  /// Signed out, local mode, or a server without the capability.
  static const none = HostActivityScope(key: null, active: false);

  /// Server, account and device; a change forgets everything.
  final String? key;

  /// False while the workspace is locked.
  final bool active;
  final String selfUserId;
  final String selfUsername;
  final String? currentVaultId;

  /// Vaults with more than one active member.
  final Set<String> sharedVaults;
  final List<HostActivityConnection> connections;
}

/// Another member connected to a Host.
@immutable
class HostUsePerson {
  const HostUsePerson({
    required this.userId,
    required this.username,
    required this.since,
    this.devices = const [],
  });

  final String userId;
  final String username;
  final DateTime since;
  final List<String> devices;
}

@immutable
class HostMaintenance {
  const HostMaintenance({
    required this.hostId,
    required this.setBy,
    required this.until,
    this.note,
  });

  final String hostId;
  final String setBy;
  final DateTime until;

  /// Null without a note, or when this client cannot open it.
  final String? note;
}

abstract class HostActivityBackend {
  Future<Map<String, dynamic>> get(String vaultId);
  Future<Map<String, dynamic>> put(
    String vaultId,
    List<Map<String, Object?>> connections,
  );
  Future<Map<String, dynamic>> setMaintenance(
    String vaultId,
    String hostId,
    DateTime until,
    String? noteEnvelope,
  );
  Future<Map<String, dynamic>> clearMaintenance(String vaultId, String hostId);
  Future<String> sealNote(String vaultId, String hostId, String note);
  Future<String?> openNote(String vaultId, String hostId, String envelope);
}

/// The HTTP routes. [api] is read at each call, so a token refresh or another
/// sign-in is followed; the note functions use the Vault keys held then.
class HostActivityHttpBackend implements HostActivityBackend {
  HostActivityHttpBackend({
    required this.api,
    required this.seal,
    required this.open,
    String? clientId,
  }) : clientId = clientId ?? const Uuid().v4();

  final ApiClient? Function() api;

  /// This window. Windows share one login session, and each replaces only its
  /// own report.
  final String clientId;
  final Future<String> Function(String vaultId, String hostId, String note) seal;
  final Future<String?> Function(
    String vaultId,
    String hostId,
    String envelope,
  )
  open;

  ApiClient get _api => api() ?? (throw StateError('Signed out.'));
  static String _vault(String vaultId) =>
      '/api/v1/vaults/${Uri.encodeComponent(vaultId)}';
  static String _maintenance(String vaultId, String hostId) =>
      '${_vault(vaultId)}/hosts/${Uri.encodeComponent(hostId)}/maintenance';

  @override
  Future<Map<String, dynamic>> get(String vaultId) =>
      _api.get('${_vault(vaultId)}/host-activity');
  @override
  Future<Map<String, dynamic>> put(
    String vaultId,
    List<Map<String, Object?>> connections,
  ) => _api.put('${_vault(vaultId)}/host-activity', {
    'client_id': clientId,
    'connections': connections,
  });
  @override
  Future<Map<String, dynamic>> setMaintenance(
    String vaultId,
    String hostId,
    DateTime until,
    String? noteEnvelope,
  ) => _api.put(_maintenance(vaultId, hostId), {
    'until': until.toUtc().toIso8601String(),
    'note_envelope': noteEnvelope,
  });
  @override
  Future<Map<String, dynamic>> clearMaintenance(
    String vaultId,
    String hostId,
  ) => _api.delete(_maintenance(vaultId, hostId));
  @override
  Future<String> sealNote(String vaultId, String hostId, String note) =>
      seal(vaultId, hostId, note);
  @override
  Future<String?> openNote(String vaultId, String hostId, String envelope) =>
      open(vaultId, hostId, envelope);
}

class _Usage {
  const _Usage(this.hostId, this.userId, this.username, this.device, this.since);
  final String hostId, userId, username, device;
  final DateTime since;
}

class _Snapshot {
  _Snapshot(this.usage, this.maintenance, this.receivedAt, this.ttl);
  final List<_Usage> usage;
  final Map<String, HostMaintenance> maintenance;
  final DateTime receivedAt;
  final Duration ttl;
}

/// What the server holds for one Vault because of this window.
class _Report {
  /// Signature of the last accepted report.
  String sent = '';

  /// The server may still list a connection of this window.
  bool held = false;
  bool inFlight = false;
  bool gone = false;
  DateTime? lastPut;
  DateTime? retryAt;
  Timer? timer;
}

class HostActivityService extends ChangeNotifier {
  HostActivityService({
    required this.scope,
    required this.backend,
    String Function()? newId,
  }) : _newId = newId ?? const Uuid().v4;

  static const minPutInterval = Duration(seconds: 5);
  static const renewal = Duration(seconds: 30);
  static const pollInterval = Duration(seconds: 30);

  final HostActivityScope Function() scope;
  final HostActivityBackend backend;
  final String Function() _newId;

  HostActivityScope _scope = HostActivityScope.none;
  String? _key;
  int _generation = 0;
  bool _disabled = false;
  bool _stopped = false;
  bool _disposed = false;
  int _watchers = 0;
  Timer? _poll;
  String? _pollVault;
  final Map<String, _Report> _reports = {};
  final Map<String, _Snapshot> _snapshots = {};
  final Map<String, int> _snapshotSerial = {};
  final Set<String> _fetching = {};

  /// Tab key → its connection id and when it was first seen up.
  final Map<String, ({String id, DateTime since})> _connections = {};

  /// Whether the current Vault is shared and the server has the feature:
  /// nothing of this is shown otherwise.
  bool get available =>
      !_disabled &&
      _scope.active &&
      _scope.sharedVaults.contains(_scope.currentVaultId) &&
      _reports[_scope.currentVaultId]?.gone != true;

  /// Other people connected to [hostId] of the current Vault, longest first.
  List<HostUsePerson> othersOn(String hostId) {
    if (!available) return const [];
    final snapshot = _snapshots[_scope.currentVaultId];
    if (snapshot == null ||
        clock.now().difference(snapshot.receivedAt) > snapshot.ttl) {
      return const [];
    }
    final people = <String, HostUsePerson>{};
    for (final usage in snapshot.usage) {
      if (usage.hostId != hostId || usage.userId == _scope.selfUserId) continue;
      final known = people[usage.userId];
      people[usage.userId] = HostUsePerson(
        userId: usage.userId,
        username: usage.username,
        since: known == null || usage.since.isBefore(known.since)
            ? usage.since
            : known.since,
        devices: [
          ...?known?.devices,
          if (usage.device.isNotEmpty &&
              known?.devices.contains(usage.device) != true)
            usage.device,
        ],
      );
    }
    return people.values.toList()..sort((a, b) => a.since.compareTo(b.since));
  }

  /// The mark on [hostId] of the current Vault; null once it ran out.
  HostMaintenance? maintenanceOn(String hostId) {
    if (!available) return null;
    final mark = _snapshots[_scope.currentVaultId]?.maintenance[hostId];
    if (mark == null || !mark.until.isAfter(clock.now())) return null;
    return mark;
  }

  bool setBySelf(HostMaintenance mark) =>
      mark.setBy.toLowerCase() == _scope.selfUsername.toLowerCase();

  /// Somebody else's maintenance on [hostId], asked for again first when what
  /// is known is old. A server that does not answer in time holds nothing up.
  Future<HostMaintenance?> maintenanceBeforeConnecting(
    String hostId, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    sync();
    if (!available) return null;
    final vaultId = _scope.currentVaultId!;
    final seen = _snapshots[vaultId]?.receivedAt;
    if (seen == null || clock.now().difference(seen) >= pollInterval) {
      await refresh(vaultId).timeout(timeout, onTimeout: () {});
    }
    if (_disposed || _scope.currentVaultId != vaultId) return null;
    final mark = maintenanceOn(hostId);
    return mark == null || setBySelf(mark) ? null : mark;
  }

  /// Keeps the current Vault polled while something shows it. Call the
  /// returned function once when it leaves the screen.
  VoidCallback watch() {
    _watchers++;
    _schedulePoll();
    var done = false;
    return () {
      if (done) return;
      done = true;
      _watchers--;
      _schedulePoll();
    };
  }

  /// Follows the app: called after every change.
  void sync() {
    if (_disposed) return;
    var next = scope();
    if (next.key != _key) {
      _forget();
      _key = next.key;
    }
    final wasActive = _scope.active, previousVault = _scope.currentVaultId;
    final wasAvailable = available;
    _scope = next;
    if (!next.active) {
      // Signing out clears the stop set by [shutdown].
      _stopped = false;
      if (wasActive) {
        _snapshots.clear();
        _generation++;
      }
    } else if (!wasActive) {
      for (final report in _reports.values) {
        report.gone = false;
        report.retryAt = null;
      }
      _disabled = false;
    }
    if (_key == null) {
      _schedulePoll();
      return;
    }
    final live = {for (final c in next.connections) c.tabKey};
    _connections.removeWhere((key, _) => !live.contains(key));
    for (final connection in next.connections) {
      _connections.putIfAbsent(
        connection.tabKey,
        () => (id: _newId(), since: clock.now().toUtc()),
      );
    }
    for (final vaultId in {
      ..._reports.keys,
      for (final c in next.connections) c.vaultId,
    }) {
      _evaluate(vaultId);
    }
    _schedulePoll();
    if (wasAvailable != available || previousVault != next.currentVaultId) {
      notifyListeners();
    }
  }

  List<HostActivityConnection> _desired(String vaultId) {
    if (!_scope.active || !_scope.sharedVaults.contains(vaultId)) {
      return const [];
    }
    return [
      for (final c in _scope.connections)
        if (c.vaultId == vaultId) c,
    ].take(64).toList();
  }

  void _evaluate(String vaultId) {
    final desired = _desired(vaultId);
    var report = _reports[vaultId];
    if (report == null) {
      if (desired.isEmpty) return;
      report = _reports[vaultId] = _Report();
    }
    report.timer?.cancel();
    report.timer = null;
    if (_disposed || _stopped || _disabled || report.gone || report.inFlight) {
      return;
    }
    if (desired.isEmpty && !report.held) return;
    final ids = [for (final c in desired) _connections[c.tabKey]!.id]..sort();
    final signature = ids.join(',');
    final now = clock.now();
    final last = report.lastPut;
    DateTime at;
    if (desired.isEmpty) {
      // Clearing is never held back.
      at = now;
    } else if (signature != report.sent) {
      at = last == null ? now : last.add(minPutInterval);
    } else {
      at = last!.add(renewal);
    }
    final retry = report.retryAt;
    if (retry != null && retry.isAfter(at)) at = retry;
    if (at.isAfter(now)) {
      report.timer = Timer(at.difference(now), () => _evaluate(vaultId));
      return;
    }
    unawaited(_send(vaultId, report, desired, signature));
  }

  Map<String, Object?> _wire(HostActivityConnection c) {
    final known = _connections[c.tabKey]!;
    return {
      'connection_id': known.id,
      'host_id': c.hostId,
      'via': c.via,
      'started_at': known.since.toIso8601String(),
    };
  }

  Future<void> _send(
    String vaultId,
    _Report report,
    List<HostActivityConnection> desired,
    String signature,
  ) async {
    final generation = _generation, key = _key;
    report
      ..inFlight = true
      ..lastPut = clock.now();
    if (desired.isNotEmpty) report.held = true;
    bool current() => !_disposed && _key == key && _reports[vaultId] == report;
    try {
      final body = await backend.put(vaultId, [
        for (final c in desired) _wire(c),
      ]);
      if (!current()) return;
      report
        ..sent = signature
        ..retryAt = null
        ..held = desired.isNotEmpty;
      if (generation == _generation) await _apply(vaultId, body);
    } catch (error) {
      if (current()) _failed(report, error);
    } finally {
      report.inFlight = false;
      if (current() && _scope.key == key) _evaluate(vaultId);
    }
  }

  /// 404 (no access) and 503 (switched off) stop; anything else waits.
  void _failed(_Report report, Object error) {
    final status = error is ApiException ? error.statusCode : null;
    if (status == 404) {
      report
        ..gone = true
        ..held = false;
      notifyListeners();
    } else if (status == 503) {
      _disable();
    } else {
      final asked = error is ApiException ? error.retryAfterSeconds : null;
      report.retryAt = clock.now().add(
        status == 429
            ? Duration(seconds: asked == null || asked < 5 ? 5 : asked)
            : renewal,
      );
    }
  }

  void _disable() {
    _disabled = true;
    for (final report in _reports.values) {
      report.timer?.cancel();
      report
        ..timer = null
        ..held = false;
    }
    _schedulePoll();
    notifyListeners();
  }

  void _schedulePoll() {
    final vault = !_disposed && _watchers > 0 && available
        ? _scope.currentVaultId
        : null;
    if (vault == _pollVault) return;
    _poll?.cancel();
    _poll = null;
    _pollVault = vault;
    if (vault == null) return;
    _poll = Timer.periodic(pollInterval, (_) => unawaited(refresh(vault)));
    final seen = _snapshots[vault]?.receivedAt;
    if (seen == null || clock.now().difference(seen) >= pollInterval) {
      unawaited(refresh(vault));
    }
  }

  /// Reads the Vault's activity now.
  Future<void> refresh(String vaultId) async {
    if (_disposed || _disabled || !_scope.active || !_fetching.add(vaultId)) {
      return;
    }
    final generation = _generation, key = _key;
    try {
      final body = await backend.get(vaultId);
      if (!_disposed && _key == key && generation == _generation) {
        await _apply(vaultId, body);
      }
    } catch (error) {
      if (_disposed || _key != key || generation != _generation) return;
      final status = error is ApiException ? error.statusCode : null;
      if (status == 404) {
        (_reports[vaultId] ??= _Report()).gone = true;
        _snapshots.remove(vaultId);
        _schedulePoll();
        notifyListeners();
      } else if (status == 503) {
        _disable();
      }
      // Anything else: the next poll.
    } finally {
      _fetching.remove(vaultId);
    }
  }

  Future<void> _apply(String vaultId, Map<String, dynamic> body) async {
    final serial = (_snapshotSerial[vaultId] ?? 0) + 1;
    _snapshotSerial[vaultId] = serial;
    final generation = _generation;
    final usage = <_Usage>[];
    final maintenance = <String, HostMaintenance>{};
    final rawUsage = body['usage'], rawMarks = body['maintenance'];
    for (final item in rawUsage is List ? rawUsage : const []) {
      if (item is! Map) continue;
      final host = item['host_id'], user = item['user_id'];
      final since = DateTime.tryParse('${item['started_at']}');
      if (host is! String || user is! String || since == null) continue;
      usage.add(
        _Usage(
          host,
          user,
          item['username'] is String ? item['username'] as String : '',
          item['device_name'] is String ? item['device_name'] as String : '',
          since,
        ),
      );
    }
    for (final item in rawMarks is List ? rawMarks : const []) {
      if (item is! Map) continue;
      final host = item['host_id'], envelope = item['note_envelope'];
      final until = DateTime.tryParse('${item['until']}');
      if (host is! String || until == null) continue;
      String? note;
      if (envelope is String) {
        try {
          note = await backend.openNote(vaultId, host, envelope);
        } catch (_) {
          note = null;
        }
      }
      maintenance[host] = HostMaintenance(
        hostId: host,
        setBy: item['set_by'] is String ? item['set_by'] as String : '',
        until: until,
        note: note,
      );
    }
    // A later answer, a lock or another sign-in while notes were opened wins.
    if (_disposed ||
        generation != _generation ||
        _snapshotSerial[vaultId] != serial) {
      return;
    }
    final ttl = body['ttl_seconds'];
    _snapshots[vaultId] = _Snapshot(
      usage,
      maintenance,
      clock.now(),
      Duration(seconds: ttl is int && ttl > 0 ? ttl : 90),
    );
    notifyListeners();
  }

  Future<void> setMaintenance(
    String hostId,
    DateTime until, {
    String note = '',
  }) async {
    final vaultId = _scope.currentVaultId!, key = _key;
    final envelope = note.trim().isEmpty
        ? null
        : await backend.sealNote(vaultId, hostId, note.trim());
    final body = await backend.setMaintenance(vaultId, hostId, until, envelope);
    if (!_disposed && _key == key && _scope.active) {
      await _apply(vaultId, body);
    }
  }

  Future<void> clearMaintenance(String hostId) async {
    final vaultId = _scope.currentVaultId!, key = _key;
    final body = await backend.clearMaintenance(vaultId, hostId);
    if (!_disposed && _key == key && _scope.active) {
      await _apply(vaultId, body);
    }
  }

  /// Sign-out and app close: take back what was reported, while the session
  /// still can. Reports nothing more until the next sign-in.
  Future<void> shutdown() async {
    _stopped = true;
    final clearing = <Future<void>>[];
    for (final entry in _reports.entries) {
      entry.value.timer?.cancel();
      entry.value.timer = null;
      if (!entry.value.held || _disabled) continue;
      entry.value.held = false;
      entry.value.sent = '';
      clearing.add(
        Future.sync(
          () => backend.put(entry.key, const []),
        ).then<void>((_) {}, onError: (Object _) {}),
      );
    }
    _poll?.cancel();
    _poll = null;
    _pollVault = null;
    await Future.wait(clearing);
  }

  void _forget() {
    for (final report in _reports.values) {
      report.timer?.cancel();
    }
    _reports.clear();
    _snapshots.clear();
    _connections.clear();
    _disabled = false;
    _stopped = false;
    _generation++;
    _poll?.cancel();
    _poll = null;
    _pollVault = null;
    _scope = HostActivityScope.none;
  }

  @override
  void dispose() {
    if (_disposed) return;
    unawaited(shutdown());
    _disposed = true;
    _forget();
    super.dispose();
  }
}
