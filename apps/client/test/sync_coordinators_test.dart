import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/storage/sync_preference_store.dart';
import 'package:aterm_client/sync/automatic_sync_preference.dart';
import 'package:aterm_client/sync/locked_receive_coordinator.dart';
import 'package:aterm_client/sync/locked_sync_receiver.dart';
import 'package:aterm_client/sync/sync_hint_client.dart';
import 'package:aterm_client/sync/sync_hint_dispatcher.dart';
import 'package:aterm_client/sync/sync_now.dart';
import 'package:aterm_client/sync/sync_pass_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sync pass scheduling', () {
    final repository = Object();
    late SyncPassScheduler<Object> scheduler;
    late List<bool> triggers;
    late Completer<void> followUp;
    late Completer<void> started;

    setUp(() {
      triggers = [];
      followUp = Completer<void>();
      started = Completer<void>();
      scheduler = SyncPassScheduler(
        synchronize: ({required background, required suppressSuccessNotice}) {
          triggers.add(scheduler.takeAutomatic());
          started.complete();
          return followUp.future;
        },
      );
    });

    Future<void> finish(SyncPass<Object> pass, {bool enabled = true}) =>
        scheduler.finish(
          pass,
          background: false,
          isCurrent: () => true,
          refreshStatus: () async {},
          canFollowUp: (automatic) => !automatic || enabled,
          onFinished: () {},
        );

    test(
      'an explicit request survives opt-out and waits for one follow-up',
      () async {
        final pass = scheduler.begin(repository, 1, 1);
        final waiting = <Future<void>>[
          for (final automatic in [true, false, true])
            scheduler.join(repository, 1, automatic: automatic)!,
        ];
        var released = false;
        final callers = Future.wait(waiting).then((_) => released = true);
        final finishing = finish(pass, enabled: false);
        await started.future;
        expect(triggers, [false]);
        expect(released, isFalse);
        followUp.complete();
        await finishing;
        await callers;
        expect(scheduler.activeCompletion, isNull);
      },
    );

    test(
      'opt-out drops a follow-up requested only by automatic triggers',
      () async {
        final pass = scheduler.begin(repository, 1, 1);
        final waiting = scheduler.join(repository, 1, automatic: true)!;
        await finish(pass, enabled: false);
        await waiting;
        expect(triggers, isEmpty);
      },
    );

    test(
      'retiring a pass during status refresh leaves its replacement intact',
      () async {
        final pass = scheduler.begin(repository, 1, 1);
        final original = scheduler.activeCompletion!;
        final refresh = Completer<void>();
        final finishing = scheduler.finish(
          pass,
          background: false,
          isCurrent: () => true,
          refreshStatus: () => refresh.future,
          canFollowUp: (_) => true,
          onFinished: () => fail('retired pass published'),
        );
        expect(scheduler.join(repository, 2, automatic: false), isNull);
        final replacement = scheduler.begin(repository, 2, 2);
        final current = scheduler.activeCompletion;
        refresh.complete();
        await finishing;
        await original;
        expect(scheduler.activeCompletion, same(current));
        expect(scheduler.syncing, isTrue);
        await finish(replacement);
        expect(scheduler.syncing, isFalse);
      },
    );

    test(
      'a failed foreground refresh frees waiters and preserves the error',
      () async {
        final pass = scheduler.begin(repository, 1, 1);
        final waiting = scheduler.activeCompletion!;
        await expectLater(
          scheduler.finish(
            pass,
            background: false,
            isCurrent: () => true,
            refreshStatus: () async => throw StateError('refresh'),
            canFollowUp: (_) => true,
            onFinished: () {},
          ),
          throwsStateError,
        );
        await waiting;
        expect(scheduler.syncing, isFalse);
      },
    );

    test('snapshot verification blocks only its original automatic scope', () {
      scheduler.blockAutomaticSnapshot(2, 'g1');
      expect(scheduler.snapshotBlocked(2, 'g1'), isTrue);
      expect(scheduler.snapshotBlocked(3, 'g1'), isFalse);
      expect(scheduler.snapshotBlocked(2, 'g2'), isFalse);
      scheduler.clearSnapshotBlock();
      expect(scheduler.snapshotBlocked(2, 'g1'), isFalse);
    });

    test(
      'migration requires a fresh revision from the same repository',
      () async {
        final result = scheduler.refreshMigrationTarget(
          () => (repository: repository, revision: 8, needsSnapshot: false),
        );
        await started.future;
        followUp.complete();
        expect(await result, isFalse);
      },
    );

    test(
      'migration can verify a rebuilt repository with a new revision sequence',
      () async {
        var current = repository;
        var revision = 8;
        final result = scheduler.refreshMigrationTarget(
          () => (repository: current, revision: revision, needsSnapshot: false),
        );
        await started.future;
        current = Object();
        revision = 1;
        followUp.complete();
        expect(await result, isTrue);
      },
    );

    test('membership refresh is due after 45 seconds or clock rollback', () {
      final start = DateTime.utc(2026);
      var now = start;
      final timed = SyncPassScheduler<Object>(
        synchronize: scheduler.synchronize,
        now: () => now,
      );
      expect(timed.membershipRefreshDue, isFalse);
      timed.recordMembershipRefresh();
      now = start.add(const Duration(seconds: 44));
      expect(timed.membershipRefreshDue, isFalse);
      now = start.add(const Duration(seconds: 45));
      expect(timed.membershipRefreshDue, isTrue);
      now = start.subtract(const Duration(seconds: 1));
      expect(timed.membershipRefreshDue, isTrue);
    });
  });

  test('a local choice supersedes a pending preference read', () async {
    final store = MemorySyncPreferenceStore(true);
    final gates = <bool>[];
    final preference = AutomaticSyncPreference(
      store: store,
      applyGate: gates.add,
      onChanged: () {},
    );
    expect(preference.active, isFalse);
    final loading = preference.load();
    final saving = preference.setEnabled(false);
    await loading;
    expect(await saving, isTrue);
    expect(gates, [false]);
    expect(await store.readAutomaticSync(), isFalse);
  });

  group('manual sync', () {
    var generation = 0;
    var calls = 0;
    late Completer<void> pending;
    late SyncNowCoordinator manual;
    setUp(() {
      calls = 0;
      pending = Completer<void>();
      manual = SyncNowCoordinator(
        readState: () => (
          scope: ('same-vault', generation),
          authenticated: true,
          locked: false,
          status: 'idle',
          unavailableCount: 0,
          pendingCount: 1,
        ),
        synchronize: () {
          calls++;
          return pending.future;
        },
        onChanged: () {},
      );
    });

    test(
      'coalesces overlapping actions and reports the pending outbox',
      () async {
        final first = manual.syncNow();
        final second = manual.syncNow();
        expect(calls, 1);
        expect(manual.running, isTrue);
        manual.recordServerResult();
        pending.complete();
        expect((await first).outcome, SyncNowOutcome.completedWithPending);
        expect(await second, same(await first));
        expect(manual.running, isFalse);
      },
    );

    test('an idle label alone does not certify a skipped pass', () async {
      final result = manual.syncNow();
      pending.complete();
      expect((await result).outcome, SyncNowOutcome.notCompleted);
    });

    test('reselecting the same Vault suppresses a stale failure', () async {
      final result = manual.syncNow();
      generation++;
      pending.completeError(StateError('old scope'));
      expect((await result).outcome, SyncNowOutcome.superseded);
      expect((await result).error, isNull);
    });
  });

  test('a rotation preserves global invalidation and waits for invitation acceptance', () async {
    var busy = true;
    Completer<void>? invitation;
    final events = <String>[];
    final dispatcher = SyncHintDispatcher(
      inWorkspace: () => true,
      isLocked: () => false,
      membershipBusy: () => busy,
      pendingInvitation: () => invitation?.future,
      requireUnlock: () => fail('unexpected lock'),
      reloadMembership: () async {
        events.add('reload');
        invitation = Completer<void>();
      },
      restartSubscriptions: () => events.add('restart'),
      requestSync: () async => events.add('sync'),
      onReplayError: (error) => fail('unexpected replay error: $error'),
    );
    await dispatcher.handle(
      const SyncHint(vaultId: null, membershipChanged: true),
    );
    await dispatcher.handle(const SyncHint(vaultId: 'later'));
    expect(events, isEmpty);
    final hint = dispatcher.takeDeferred()!;
    expect(hint.membershipChanged, isTrue);
    expect(hint.vaultId, isNull);
    expect(dispatcher.takeDeferred(), isNull);
    busy = false;
    dispatcher.replay(hint);
    await Future<void>.delayed(Duration.zero);
    expect(events, ['reload', 'restart']);
    invitation!.complete();
    invitation = null;
    await dispatcher.lastReplay;
    expect(events, ['reload', 'restart', 'sync']);
  });

  test('only the latest lock transition can resume inbox receiving', () async {
    final inbox = LockedReceiveCoordinator();
    var attempts = 0;
    Future<void> receive() => inbox.receive(
      background: true,
      isLocked: () => true,
      resolve: (_) => null,
      onNoVault: () => attempts++,
      onStart: () => fail('unexpected start'),
      onReady: () => fail('unexpected result'),
      onFailure: (error) => fail('unexpected error: $error'),
      onFinish: () => fail('unexpected finish'),
    );
    final old = inbox.stop();
    final current = inbox.stop();
    inbox.resumeIfCurrent(old);
    await receive();
    expect(attempts, 0);
    inbox.resumeIfCurrent(current);
    await receive();
    expect(attempts, 1);
    inbox.unlocking = true;
    await receive();
    expect(attempts, 1);
  });

  test('locked receive distinguishes generation loss from revocation', () {
    String status(Object error) =>
        LockedReceiveCoordinator.failureStatus(error, (_) => 'fallback');
    expect(
      status(const LockedSyncGenerationChangedException()),
      'unlock_required',
    );
    expect(
      status(
        const ApiException(
          statusCode: 403,
          code: 'DEVICE_REVOKED',
          message: '',
        ),
      ),
      'revoked',
    );
    expect(
      status(
        const ApiException(statusCode: 503, code: 'UNAVAILABLE', message: ''),
      ),
      'retry_wait',
    );
    expect(status(StateError('unexpected')), 'fallback');
  });
}
