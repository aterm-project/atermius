import 'dart:async';

import 'server_source_ack.dart';

/// One workspace's writes to the device-local source acknowledgement store.
/// Seeding must observe the first Vault listed even if a later one loads
/// faster. Close stops new writes and waits for all accepted ones to finish.
class ServerSourceAckQueue {
  ServerSourceAckQueue(this.store);

  final ServerSourceAckStore store;
  Future<void>? _pending;
  bool _closed = false;

  Future<void> _enqueue(Future<void> Function() action) {
    if (_closed) return Future.value();
    final previous = _pending;
    final next = () async {
      if (previous != null) await previous;
      try {
        await action();
      } on Object {
        // A failed seed grants nothing. Explicit confirmations remain in
        // memory for this process and will be requested again on restart.
      }
    }();
    _pending = next;
    unawaited(
      next.then((_) {
        if (identical(_pending, next)) _pending = null;
      }),
    );
    return next;
  }

  void seed(String scope, String vault, Iterable<String> hosts) {
    if (_closed) return;
    final selected = hosts.toList(growable: false);
    unawaited(
      _enqueue(() async {
        await store.seed(scope, vault, selected);
      }),
    );
  }

  Future<void> acknowledge(String scope, String host) =>
      _enqueue(() => store.acknowledge(scope, host));

  bool isAcknowledgedCached(String scope, String host) =>
      !_closed && store.isAcknowledgedCached(scope, host);

  Future<bool> isAcknowledged(String scope, String host) async {
    if (_closed) return false;
    final writing = _pending;
    if (writing != null) await writing;
    if (_closed) return false;
    try {
      final result = await store.isAcknowledged(scope, host);
      return !_closed && result;
    } on Object {
      return isAcknowledgedCached(scope, host);
    }
  }

  Future<void> close() {
    _closed = true;
    return _pending ?? Future.value();
  }
}
