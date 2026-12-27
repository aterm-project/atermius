import 'dart:async';

import '../api/api_client.dart';
import '../l10n/l10n.dart';

/// A Vault lease and its online device directory have distinct lifetimes.
/// Polling the member list must never implicitly renew a device's lease.
class VaultPresence {
  VaultPresence({
    required this.client,
    required this.selectedVault,
    required this.sessionScope,
    required this.canHeartbeat,
    required this.interval,
    required this.onChanged,
    required this.describeError,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ApiClient Function() client;
  final String? Function() selectedVault;
  final Object Function() sessionScope;
  final bool Function() canHeartbeat;
  final Duration interval;
  final void Function() onChanged;
  final String Function(Object) describeError;
  final DateTime Function() _now;

  List<VaultPresenceDevice> devices = [];
  bool loading = false;
  String? error;
  Timer? _timer;
  ({String vaultId, Object session, DateTime at})? _lastBeat;
  final _requests = <(String, Object), Future<void>>{};
  int _generation = 0;

  Future<void> refresh({String? vaultId, required bool renewLease}) async {
    final id = vaultId ?? selectedVault();
    if (id == null || id.isEmpty) {
      throw StateError(currentL10n.chooseAVaultFirst);
    }
    if (id != selectedVault()) return;
    final scope = sessionScope();
    final key = (id, scope);
    final pending = _requests[key];
    if (pending != null) return pending;
    final generation = ++_generation;
    final done = Completer<void>();
    // Publish the flight before notifying listeners. A rebuild can ask for
    // the same list synchronously.
    _requests[key] = done.future;
    bool current() =>
        generation == _generation &&
        selectedVault() == id &&
        sessionScope() == scope;
    try {
      if (current()) {
        loading = true;
        error = null;
        onChanged();
      }
      if (!current()) return;
      final api = client();
      if (renewLease && _claim(id)) {
        try {
          await api.heartbeatVaultPresence(id);
        } on ApiException catch (e) {
          // A recent heartbeat still has an active lease.
          if (e.statusCode != 429 ||
              e.code != 'PRESENCE_HEARTBEAT_RATE_LIMITED') {
            rethrow;
          }
        }
      }
      if (!current()) return;
      final snapshot = await api.vaultPresence(id);
      if (current()) {
        devices = snapshot.devices;
        error = null;
      }
    } catch (e) {
      if (current()) error = describeError(e);
    } finally {
      if (identical(_requests[key], done.future)) _requests.remove(key);
      done.complete();
      if (current()) {
        loading = false;
        onChanged();
      }
    }
  }

  void start() {
    _timer?.cancel();
    _timer = null;
    if (!canHeartbeat() || selectedVault() == null) return;
    _beat();
    _timer = Timer.periodic(interval, (_) => _beat(periodic: true));
  }

  void _beat({bool periodic = false}) {
    final id = selectedVault();
    if (id == null || !canHeartbeat() || !_claim(id, force: periodic)) return;
    unawaited(_send(id));
  }

  // An immediate restart for the same session within five seconds would
  // hit the server's heartbeat rate limit.
  bool _claim(String vaultId, {bool force = false}) {
    final now = _now();
    final last = _lastBeat;
    final scope = sessionScope();
    if (!force &&
        last != null &&
        last.session == scope &&
        last.vaultId == vaultId &&
        now.difference(last.at) < const Duration(seconds: 5)) {
      return false;
    }
    _lastBeat = (vaultId: vaultId, session: scope, at: now);
    return true;
  }

  Future<void> _send(String id) async {
    try {
      await client().heartbeatVaultPresence(id);
    } catch (_) {
      // The lease expires while offline and the next heartbeat renews it.
    }
  }

  void stop({bool clearState = false}) {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _requests.clear();
    loading = false;
    if (clearState) {
      devices = [];
      error = null;
    }
  }
}
