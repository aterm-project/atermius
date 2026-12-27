import 'dart:async';

import '../../domain/connection_source.dart';
import '../../domain/models.dart';
import '../contracts.dart';
import 'server_source_ack.dart';
import 'server_source_ack_queue.dart';
import 'source_router.dart';

/// Dialogs belong to one workspace selection. A stored acknowledgement
/// survives selection changes but belongs to one server, account and device.
typedef SourceDispatchScope = ({
  Object owner,
  int selection,
  String? vaultId,
  String? serverSpaceId,
  String? accountId,
  String? deviceId,
});

typedef ServerSourcePrompt = Future<bool> Function(HostRecord host);

/// Prepares a transport plan without opening tabs or dialing a connection.
/// A rejected source stays on its original route. A cancelled open returns
/// null, leaving any existing tab alone.
final class SourceDispatch {
  SourceDispatch({
    required this.acknowledgements,
    required this.scope,
    required this.directory,
    required this.plan,
    required this.prompt,
  });

  final ServerSourceAckQueue acknowledgements;
  final SourceDispatchScope Function() scope;
  final RemoteDirectory Function() directory;
  final RemoteSourcePlan Function(
    HostRecord host, {
    HostConnectionSource? sourceOverride,
    required bool allowServerSync,
  })
  plan;
  final ServerSourcePrompt? Function() prompt;
  final _pending = <(SourceDispatchScope, String), Future<bool>>{};

  /// Local opens and fresh device entries must stay synchronous so callers
  /// can bind work to the tab in the same turn. After an asynchronous result
  /// the caller must check [current] again before touching the tab.
  FutureOr<RemoteSourcePlan?> prepare(
    HostRecord host, {
    required bool Function() current,
    required bool userStarted,
    required bool allowServerSync,
    HostConnectionSource? sourceOverride,
  }) {
    RemoteSourcePlan route() => plan(
      host,
      sourceOverride: sourceOverride,
      allowServerSync: allowServerSync,
    );

    FutureOr<RemoteSourcePlan?> authorize(RemoteSourcePlan result) {
      if (!result.available || !result.requiresServerAck) return result;
      return _confirm(host, result, userStarted, current);
    }

    final initial = route();
    final deviceId = initial.deviceId;
    if (initial.route == RemoteSourceRoute.device && deviceId != null) {
      final devices = directory();
      final fetched = devices.fetchedAt;
      if (devices.device(deviceId) == null ||
          fetched == null ||
          DateTime.now().difference(fetched) > const Duration(seconds: 10)) {
        return _refresh(devices, current, () => authorize(route()));
      }
    }
    return authorize(initial);
  }

  Future<RemoteSourcePlan?> _refresh(
    RemoteDirectory devices,
    bool Function() current,
    FutureOr<RemoteSourcePlan?> Function() replan,
  ) async {
    try {
      await devices.refresh().timeout(const Duration(seconds: 5));
    } on Object {
      // Use what the directory knows, even on timeout.
    }
    return current() ? replan() : null;
  }

  /// Direct reconnects use the cache only and never open Server Sync.
  RemoteSourcePlan checked(
    HostRecord host, {
    HostConnectionSource? sourceOverride,
  }) {
    final result = plan(
      host,
      sourceOverride: sourceOverride,
      allowServerSync: false,
    );
    if (!result.available || !result.requiresServerAck) return result;
    final key = _ackKey(scope());
    return key != null && acknowledgements.isAcknowledgedCached(key, host.id)
        ? result
        : _unconfirmed;
  }

  static const _unconfirmed = RemoteSourcePlan(
    source: HostConnectionSource.server,
    route: RemoteSourceRoute.server,
    requiresServerAck: true,
    errorCode: RemoteErrorCode.serverSourceUnconfirmed,
  );

  Future<RemoteSourcePlan?> _confirm(
    HostRecord host,
    RemoteSourcePlan result,
    bool userStarted,
    bool Function() current,
  ) async {
    final selection = scope();
    final key = _ackKey(selection);
    if (key == null) return _unconfirmed;
    final known = await acknowledgements.isAcknowledged(key, host.id);
    if (!current() || selection != scope()) return null;
    if (known) return result;
    final ask = prompt();
    if (!userStarted || ask == null) return _unconfirmed;

    // Only the question is shared. Each retry checks its own lifetime
    // before recording consent and again before opening the connection.
    final dialog = (selection, host.id);
    final answer = _pending.putIfAbsent(
      dialog,
      () => Future.sync(() => ask(host)).whenComplete(() {
        _pending.remove(dialog);
      }),
    );
    if (!await answer || !current() || selection != scope()) return null;
    await acknowledgements.acknowledge(key, host.id);
    return result;
  }

  String? _ackKey(SourceDispatchScope selection) {
    final space = selection.serverSpaceId;
    final account = selection.accountId;
    final device = selection.deviceId;
    if (space == null || space.isEmpty || account == null || device == null) {
      return null;
    }
    return serverSourceAckScope(
      serverSpaceId: space,
      accountId: account,
      deviceId: device,
    );
  }

  Future<bool> isAcknowledged(HostRecord host) async {
    final key = _ackKey(scope());
    return key != null && await acknowledgements.isAcknowledged(key, host.id);
  }

  Future<void> acknowledge(HostRecord host) async {
    final key = _ackKey(scope());
    if (key != null) await acknowledgements.acknowledge(key, host.id);
  }

  /// Record even an empty first Vault. Later Vaults must never be seeded.
  void seed(Iterable<HostRecord> hosts) {
    final selection = scope();
    final key = _ackKey(selection);
    final vaultId = selection.vaultId;
    if (key == null || vaultId == null) return;
    acknowledgements.seed(key, vaultId, [
      for (final host in hosts)
        if (HostConnectionSource.ofHost(host) == HostConnectionSource.server)
          host.id,
    ]);
  }
}
