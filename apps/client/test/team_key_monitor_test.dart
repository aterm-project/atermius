// The team key monitor with a fake backend and hand-fired timers.
import 'dart:async';

import 'package:aterm_client/cloud/team_key_monitor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _Timer implements Timer {
  _Timer(this.after, this.callback);
  final Duration after;
  final void Function() callback;
  bool cancelled = false;
  bool fired = false;
  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled && !fired;
  @override
  int get tick => fired ? 1 : 0;
}

class _Backend implements TeamKeyBackend {
  @override
  Object? scope = 'alice';
  Map<String, dynamic> status = {
    'in_organization': true,
    'pending_deliveries': 0,
    'owner_actions': <Object>[],
  };
  Completer<void>? hold;
  Object? acceptError;
  int statusCalls = 0, published = 0, accepts = 0, refreshes = 0;

  @override
  Future<Map<String, dynamic>> keyStatus() async {
    statusCalls++;
    final answer = Map<String, dynamic>.of(status);
    await hold?.future;
    return answer;
  }

  @override
  Future<void> publishDeviceCard() async => published++;
  @override
  Future<int> acceptDeliveries() async {
    accepts++;
    if (acceptError != null) throw acceptError!;
    return 1;
  }

  @override
  Future<void> refreshVaultOrganizations() async => refreshes++;
}

void main() {
  late _Backend backend;
  late ValueNotifier<int> changes;
  late List<_Timer> timers;
  late List<int> received;
  late List<String> waiting;
  late Set<String> announced;
  late DateTime clock;

  List<_Timer> active() => timers.where((t) => t.isActive).toList();

  TeamKeyMonitor monitor() => TeamKeyMonitor(
    backend: backend,
    changes: changes,
    onReceived: received.add,
    onWaiting: (vault, count) {
      waiting.add('$vault $count');
      return true;
    },
    createTimer: (after, callback) {
      final timer = _Timer(after, callback);
      timers.add(timer);
      return timer;
    },
    now: () => clock,
    announced: announced,
  )..start();

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  Future<void> fire() async {
    final timer = active().single..fired = true;
    timer.callback();
    await settle();
  }

  void change(Object? scope) {
    backend.scope = scope;
    changes.value++;
  }

  setUp(() {
    backend = _Backend();
    changes = ValueNotifier(0);
    timers = [];
    received = [];
    waiting = [];
    announced = {};
    clock = DateTime(2026);
  });

  test('checks shortly after sign-in, then every five minutes', () async {
    monitor();
    expect(active().single.after, TeamKeyMonitor.initialDelay);
    await fire();
    expect(backend.statusCalls, 1);
    expect(active().single.after, TeamKeyMonitor.interval);
    await fire();
    expect(backend.statusCalls, 2);
  });

  test('never runs two checks at once', () async {
    final m = monitor();
    backend.hold = Completer();
    final first = m.check();
    final second = m.check();
    m.resumed();
    expect(backend.statusCalls, 1);
    backend.hold!.complete();
    await Future.wait([first, second]);
    expect(active(), hasLength(1));
  });

  test('checks on resume, but not on every focus', () async {
    final m = monitor();
    await fire();
    m.resumed();
    await settle();
    expect(backend.statusCalls, 1);
    clock = clock.add(TeamKeyMonitor.resumeGap);
    m.resumed();
    await settle();
    expect(backend.statusCalls, 2);
  });

  test('stops on lock, sign-out and dispose', () async {
    final m = monitor();
    change(null);
    expect(active(), isEmpty);
    m.resumed();
    await m.check();
    expect(backend.statusCalls, 0);
    change('alice');
    expect(active().single.after, TeamKeyMonitor.initialDelay);
    m.dispose();
    expect(active(), isEmpty);
    m.resumed();
    await m.check();
    change('bob');
    expect(backend.statusCalls, 0);
    expect(active(), isEmpty);
  });

  test('a late answer of an old account is ignored', () async {
    final m = monitor();
    backend.status['pending_deliveries'] = 1;
    backend.hold = Completer();
    final check = m.check();
    change('bob');
    backend.hold!.complete();
    await check;
    expect(backend.published, 0);
    expect(backend.accepts, 0);
    expect(active().single.after, TeamKeyMonitor.initialDelay);
  });

  test('publishes the card once, and again for another account', () async {
    monitor();
    await fire();
    await fire();
    change(null);
    change('alice');
    await fire();
    expect(backend.published, 1);
    change('bob');
    await fire();
    expect(backend.published, 2);
  });

  test('publishes no card outside an organization', () async {
    backend.status['in_organization'] = false;
    monitor();
    await fire();
    expect(backend.published, 0);
  });

  test('accepts pending deliveries and reports them', () async {
    backend.status['pending_deliveries'] = 1;
    monitor();
    await fire();
    expect(backend.accepts, 1);
    expect(backend.refreshes, 1);
    expect(received, [1]);
  });

  test('a failing delivery waits for the next interval', () async {
    backend.status['pending_deliveries'] = 1;
    backend.acceptError = StateError('refused');
    monitor();
    await fire();
    expect(received, isEmpty);
    expect(backend.accepts, 1);
    expect(active().single.after, TeamKeyMonitor.interval);
  });

  test('tells an owner once per Vault and count', () async {
    Map<String, Object> action(int count) => {
      'vault_id': 'v1',
      'waiting_for_owner': count,
      'pending_removals': 0,
    };
    backend.status['owner_actions'] = [action(2)];
    monitor();
    await fire();
    await fire();
    expect(waiting, ['v1 2']);
    backend.status['owner_actions'] = [action(3)];
    await fire();
    backend.status['owner_actions'] = [action(0)];
    await fire();
    expect(waiting, ['v1 2', 'v1 3']);
    expect(backend.accepts, 0);
  });

  test('is idle without the capability', () async {
    // The app backend has no scope on a server without organizations_v2.
    backend.scope = null;
    final m = monitor();
    changes.value++;
    m.resumed();
    await m.check();
    expect(timers, isEmpty);
    expect(backend.statusCalls, 0);
  });
}
