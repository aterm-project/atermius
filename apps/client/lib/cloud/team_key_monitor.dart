// Team Vault keys arrive on their own: while an account is signed in and
// unlocked, this device asks the server what waits for it (deliveries to
// accept) and for this account as a Vault owner (people without a key).
// Owners are only told; delivering a key stays their confirmed action.
import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../l10n/l10n.dart';
import '../ui/app_notice.dart';
import '../ui/cloud_access/team_vaults.dart';
import 'cloud_access_service.dart';

/// What [TeamKeyMonitor] needs from the app.
abstract class TeamKeyBackend {
  /// Equal values mean the same signed-in, unlocked account on the same
  /// server. Null when there is nothing to check: signed out, locked, or a
  /// server without `organizations_v2`.
  Object? get scope;
  Future<Map<String, dynamic>> keyStatus();
  Future<void> publishDeviceCard();
  Future<int> acceptDeliveries();
  Future<void> refreshVaultOrganizations();
}

class AppTeamKeyBackend implements TeamKeyBackend {
  AppTeamKeyBackend(this.service);
  final CloudAccessService service;
  AppController get app => service.app;

  @override
  Object? get scope {
    final account = app.account;
    final identity = app.identity;
    final instance = app.instance;
    if (!app.authenticated ||
        app.workspaceLocked ||
        account == null ||
        identity == null ||
        instance == null ||
        !service.organizationsV2Available) {
      return null;
    }
    return (
      app.authScopeToken,
      account.accountId,
      identity.deviceId,
      instance.instanceId,
    );
  }

  @override
  Future<Map<String, dynamic>> keyStatus() => service.api.keyStatus();
  @override
  Future<void> publishDeviceCard() => service.publishDeviceCard();
  @override
  Future<int> acceptDeliveries() => service.acceptDeliveries();
  @override
  Future<void> refreshVaultOrganizations() => app.refreshVaultOrganizations();
}

/// Checks shortly after sign-in or unlock, on [resumed] and every
/// [interval], one check at a time. Failures are silent; the next check
/// tries again.
class TeamKeyMonitor {
  TeamKeyMonitor({
    required this.backend,
    required this.changes,
    required this.onReceived,
    required this.onWaiting,
    this.createTimer = Timer.new,
    this.now = DateTime.now,
    Set<String>? announced,
  }) : _announced = announced ?? _announcedThisRun;

  static const initialDelay = Duration(seconds: 3);
  static const interval = Duration(minutes: 5);

  /// A desktop window "resumes" on every focus.
  static const resumeGap = Duration(seconds: 30);

  /// Owner notices already shown, for as long as the app runs.
  static final _announcedThisRun = <String>{};

  final TeamKeyBackend backend;

  /// Notifies when [TeamKeyBackend.scope] may have changed.
  final Listenable changes;

  /// This many team Vaults arrived on this device.
  final void Function(int count) onReceived;

  /// [count] people wait for a key of the caller's Vault [vaultId]; false
  /// when it could not be shown, so that it is said later.
  final bool Function(String vaultId, int count) onWaiting;

  final Timer Function(Duration, void Function()) createTimer;
  final DateTime Function() now;
  final Set<String> _announced;

  Object? _scope;
  Object? _cardPublishedFor;

  /// A new value per scope change; answers of an older one are dropped.
  int _generation = 0;
  Timer? _timer;
  Future<void>? _running;
  DateTime? _lastCheckAt;
  bool _started = false;
  bool _disposed = false;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    changes.addListener(_sync);
    _sync();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _timer?.cancel();
    if (_started) changes.removeListener(_sync);
  }

  /// The app came back to the foreground.
  void resumed() {
    if (!_started || _disposed) return;
    _sync();
    if (_scope == null || _running != null) return;
    final last = _lastCheckAt;
    if (last != null && now().difference(last) < resumeGap) return;
    unawaited(check());
  }

  void _sync() {
    if (_disposed) return;
    final scope = backend.scope;
    if (scope == _scope) return;
    _scope = scope;
    _generation++;
    _lastCheckAt = null;
    _timer?.cancel();
    if (scope != null) _schedule(initialDelay);
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = createTimer(after, () => unawaited(check()));
  }

  /// Runs one check, or returns the one already running.
  Future<void> check() {
    _sync();
    if (_disposed || _scope == null) return Future.value();
    final running = _running;
    if (running != null) return running;
    _timer?.cancel();
    final generation = _generation;
    _lastCheckAt = now();
    final done = Completer<void>();
    _running = done.future;
    unawaited(
      _check(generation).catchError((Object _) {}).whenComplete(() {
        _running = null;
        if (!_disposed && _scope != null) {
          _schedule(generation == _generation ? interval : initialDelay);
        }
        done.complete();
      }),
    );
    return done.future;
  }

  bool _current(int generation) {
    if (_disposed) return false;
    _sync();
    return generation == _generation;
  }

  Future<void> _check(int generation) async {
    final status = await backend.keyStatus();
    if (!_current(generation)) return;
    if (status['in_organization'] == true && _cardPublishedFor != _scope) {
      try {
        await backend.publishDeviceCard();
        if (!_current(generation)) return;
        _cardPublishedFor = _scope;
      } catch (_) {
        if (!_current(generation)) return;
      }
    }
    if (((status['pending_deliveries'] as num?) ?? 0) > 0) {
      try {
        final count = await backend.acceptDeliveries();
        if (!_current(generation)) return;
        await backend.refreshVaultOrganizations();
        if (!_current(generation)) return;
        if (count > 0) onReceived(count);
      } catch (_) {
        if (!_current(generation)) return;
      }
    }
    for (final raw in status['owner_actions'] as List? ?? const []) {
      final action = raw as Map;
      final vaultId = action['vault_id'];
      final count = (action['waiting_for_owner'] as num?)?.toInt() ?? 0;
      if (vaultId is! String || count <= 0) continue;
      final key = '$vaultId|$count';
      if (!_announced.contains(key) && onWaiting(vaultId, count)) {
        _announced.add(key);
      }
    }
  }
}

/// The monitor of one window, with its notices.
class TeamKeyNotices {
  TeamKeyNotices(AppController app, {required this.context})
    : service = CloudAccessService(app);

  final CloudAccessService service;

  /// The window's context, or null once it is gone.
  final BuildContext? Function() context;

  late final _monitor = TeamKeyMonitor(
    backend: AppTeamKeyBackend(service),
    changes: service.app,
    onReceived: _received,
    onWaiting: _waiting,
  );
  AppLifecycleListener? _lifecycle;

  void start() {
    _lifecycle = AppLifecycleListener(onResume: _monitor.resumed);
    _monitor.start();
  }

  void dispose() {
    _lifecycle?.dispose();
    _monitor.dispose();
  }

  void _received(int count) {
    final target = context();
    if (target == null) return;
    AppNotices.maybeOf(
      target,
    )?.show(target.l10n.teamVaultReceived('$count'), icon: Icons.key_outlined);
  }

  bool _waiting(String vaultId, int count) {
    final target = context();
    if (target == null) return false;
    final notices = AppNotices.maybeOf(target);
    if (notices == null) return false;
    notices.show(
      target.l10n.teamKeyWaiting(service.app.vaultNameFor(vaultId), '$count'),
      key: ValueKey('team-key-waiting-$vaultId'),
      icon: Icons.group_outlined,
      duration: const Duration(seconds: 8),
      action: AppNoticeAction(
        label: target.l10n.teamKeyReview,
        onPressed: () {
          final current = context();
          if (current == null || service.app.api == null) return;
          unawaited(
            showVaultAccessDialog(
              current,
              service: service,
              vaultId: vaultId,
            ),
          );
        },
      ),
    );
    return true;
  }
}
