import 'dart:async';

import 'package:aterm_client/remote_access/egress/server_source_ack.dart';
import 'package:aterm_client/remote_access/egress/server_source_ack_queue.dart';
import 'package:flutter_test/flutter_test.dart';

class _BlockedBackend extends MemoryServerSourceAckBackend {
  final entered = Completer<void>();
  final resume = Completer<void>();
  int calls = 0;
  bool failFirst = false;

  @override
  Future<void> update(
    Map<String, Object?>? Function(Map<String, Object?> current) write,
  ) async {
    calls++;
    if (calls == 1) {
      entered.complete();
      await resume.future;
      if (failFirst) throw StateError('unavailable');
    }
    await super.update(write);
  }
}

void main() {
  test(
    'closing drains the first-run marker and previously accepted choices',
    () async {
      final backend = _BlockedBackend();
      final store = ServerSourceAckStore(backend);
      final queue = ServerSourceAckQueue(store);
      final hosts = ['initial'];
      queue.seed('s', 'first', hosts);
      await backend.entered.future;
      hosts.add('arrived-later');
      queue.seed('s', 'second', ['second']);
      final confirmed = queue.acknowledge('s', 'explicit');
      var done = false;
      final drain = queue.close()..then((_) => done = true);
      queue.seed('t', 'ignored', ['closed']);
      await queue.acknowledge('s', 'closed');
      expect(done, isFalse);
      expect(backend.calls, 1);
      backend.resume.complete();
      await Future.wait([confirmed, drain]);
      expect(done, isTrue);
      expect(backend.calls, 2);
      expect(await store.isAcknowledged('s', 'initial'), isTrue);
      expect(await store.isAcknowledged('s', 'explicit'), isTrue);
      for (final host in ['closed', 'arrived-later', 'second']) {
        expect(await store.isAcknowledged('s', host), isFalse);
      }
      expect(await queue.isAcknowledged('s', 'initial'), isFalse);
      await queue.close();
    },
  );

  test(
    'a failed seed grants nothing and preserves later confirmations',
    () async {
      final backend = _BlockedBackend()..failFirst = true;
      final queue = ServerSourceAckQueue(ServerSourceAckStore(backend));
      queue.seed('s', 'first', ['unconfirmed']);
      await backend.entered.future;
      final next = queue.acknowledge('s', 'confirmed');
      backend.resume.complete();
      await next;
      expect(await queue.isAcknowledged('s', 'unconfirmed'), isFalse);
      expect(await queue.isAcknowledged('s', 'confirmed'), isTrue);
      await queue.close();
    },
  );
}
