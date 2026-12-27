import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/sync/sync_cycle.dart';
import 'package:aterm_client/sync/sync_pass_scheduler.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends Fake implements SyncRepository {
  _Repository([this.vaultId = 'a']);

  @override
  final String vaultId;
  @override
  String serverGeneration = 'one';
}

SyncResult _result(String status) => SyncResult(
  pendingCount: 1,
  receivedCount: 5,
  conflictCount: 2,
  status: status,
);

ApiException _api(int status, String code) =>
    ApiException(statusCode: status, code: code, message: code);

class _Workspace {
  final events = <String>[];
  SyncRepository? repository = _Repository();
  String? vaultId = 'a';
  int generation = 1;
  int request = 2;
  bool authenticated = true;
  bool inWorkspace = true;
  bool enabled = true;
  bool databaseRecovery = false;
  bool locked = false;
  bool recovering = false;
  bool changing = false;
  bool refreshing = false;
  Future<void>? refresh;
  DateTime now = DateTime.utc(2026);
  Future<void> Function()? onReload;
  Future<void> Function()? onInvoke;

  late SyncCycle invoked;
  late final SyncPassScheduler<SyncRepository> passes = SyncPassScheduler(
    now: () => now,
    synchronize: ({required background, required suppressSuccessNotice}) async {
      invoked = cycle(background: background, suppress: suppressSuccessNotice);
      events.add(
        'invoke:${invoked.automatic}:$background:$suppressSuccessNotice',
      );
      await onInvoke?.call();
    },
  );

  SyncCycle cycle({bool background = false, bool suppress = false}) =>
      SyncCycle(
        passes: passes,
        selection: () => (
          repository: repository,
          vaultId: vaultId,
          generation: generation,
          request: request,
        ),
        access: () => (
          authenticated: authenticated,
          inWorkspace: inWorkspace,
          automaticEnabled: enabled,
          databaseRecovery: databaseRecovery,
          locked: locked,
          snapshotRecovery: recovering,
          changingMembership: changing,
          refreshingMembership: refreshing,
          refresh: refresh,
        ),
        reloadMembership: () async {
          events.add('reload:${passes.retryingMembership}');
          await onReload?.call();
        },
        notify: () => events.add('notify:${passes.retryingMembership}'),
        background: background,
        suppressSuccessNotice: suppress,
      );

  // Enter through invoke so the one-shot marker has its real synchronous scope.
  SyncCycle automaticCycle() {
    unawaited(passes.invoke(automatic: true, background: true));
    events.clear();
    return invoked;
  }

  Future<void> retry(SyncCycle cycle, SyncPass<SyncRepository> pass) =>
      cycle.retry(
        pass,
        markRevoked: () => events.add('revoked'),
        clearError: () => events.add('clear'),
      );
}

void main() {
  late _Workspace w;
  setUp(() => w = _Workspace());

  test('selection must match before joining and after each transfer', () {
    final cycle = w.cycle();
    expect(cycle.selectedRepository, same(w.repository));
    w.changing = true;
    expect(cycle.selectedRepository, isNull);
    w.changing = false;
    w.vaultId = 'b';
    expect(cycle.selectedRepository, isNull);
    w.vaultId = 'a';
    final pass = cycle.begin()!;
    expect(cycle.isCurrent(pass), isTrue);
    w.request++;
    expect(cycle.isCurrent(pass), isTrue);
    w.vaultId = 'b';
    expect(cycle.isCurrent(pass), isFalse);
    w.vaultId = 'a';
    w.repository = _Repository();
    expect(cycle.isCurrent(pass), isFalse);
    w.repository = pass.repository;
    w.generation++;
    expect(cycle.isCurrent(pass), isFalse);
  });

  test('automatic snapshot block is scoped to selection and server', () {
    w.passes.blockAutomaticSnapshot(w.generation, 'one');
    expect(w.automaticCycle().begin(), isNull);
    expect(w.passes.syncing, isFalse);
    expect(w.cycle().begin(), isNotNull);
    w = _Workspace();
    w.passes.blockAutomaticSnapshot(w.generation, 'one');
    w.repository!.serverGeneration = 'two';
    expect(w.automaticCycle().begin(), isNotNull);
  });

  test('refresh eligibility and provisional status use current access', () {
    final cycle = w.automaticCycle();
    w.passes.recordMembershipRefresh();
    expect(cycle.refreshDue, isFalse);
    w.now = w.now.add(const Duration(seconds: 45));
    expect(cycle.refreshDue, isTrue);
    w.inWorkspace = false;
    expect(cycle.refreshDue, isFalse);
    expect(cycle.afterRefresh(), SyncRefreshAction.stop);
    w.inWorkspace = true;
    w.changing = true;
    expect(cycle.afterRefresh(waited: true), SyncRefreshAction.stop);
    expect(cycle.afterRefresh(), SyncRefreshAction.proceed);
    w.changing = false;
    w.enabled = false;
    expect(cycle.afterRefresh(), SyncRefreshAction.restoreStatus);
    expect(cycle.afterRefresh(waited: true), SyncRefreshAction.stop);
    expect(w.cycle().afterRefresh(), SyncRefreshAction.proceed);
    w.passes.syncing = true;
    expect(cycle.afterRefresh(), SyncRefreshAction.stop);
    w.passes.syncing = false;
    w.generation++;
    expect(cycle.afterRefresh(), SyncRefreshAction.stop);
  });

  test(
    'wait follows a replaced refresh and re-enters without suppression',
    () async {
      final first = Completer<void>();
      final second = Completer<void>();
      w.refreshing = true;
      w.refresh = first.future;
      final done = w
          .cycle(suppress: true)
          .waitForMembership((_) => fail('failed'));
      w.refresh = second.future;
      first.complete();
      await first.future;
      expect(w.events, isEmpty);
      w.refreshing = false;
      second.complete();
      await done;
      expect(w.events, ['invoke:false:false:false']);
    },
  );

  test('automatic wait respects opt-out before re-entry', () async {
    final pending = Completer<void>();
    w.refreshing = true;
    w.refresh = pending.future;
    final done = w.automaticCycle().waitForMembership((_) => fail('failed'));
    w.refreshing = false;
    w.enabled = false;
    pending.complete();
    await done;
    expect(w.events, isEmpty);
  });

  test('wait failures respect foreground, workspace and selection', () async {
    final error = StateError('refresh');
    Future<void> wait({bool background = false, bool switchVault = false}) {
      final pending = Completer<void>();
      w.refreshing = true;
      w.refresh = pending.future;
      final done = w.cycle(background: background).waitForMembership((e) {
        expect(e, same(error));
        w.events.add('failure');
      });
      if (switchVault) w.generation++;
      pending.completeError(error);
      return done;
    }

    await expectLater(wait(), throwsA(same(error)));
    await wait(switchVault: true);
    w.authenticated = false;
    await wait(background: true);
    expect(w.events, isEmpty);
    w.authenticated = true;
    await wait(background: true);
    expect(w.events, ['failure', 'notify:false']);
  });

  test('snapshot recovery rechecks request, access and pending refresh', () {
    final cycle = w.automaticCycle();
    final pass = cycle.begin()!;
    final required = _result('resnapshot_required');
    bool allowed() => cycle.shouldRecoverSnapshot(pass, required);
    expect(allowed(), isTrue);
    expect(cycle.shouldRecoverSnapshot(pass, _result('idle')), isFalse);
    for (final set in <void Function(bool)>[
      (v) => w.authenticated = !v,
      (v) => w.databaseRecovery = v,
      (v) => w.locked = v,
      (v) => w.refreshing = v,
      (v) => w.refresh = v ? Future<void>.value() : null,
      (v) => w.changing = v,
      (v) => w.enabled = !v,
    ]) {
      set(true);
      expect(allowed(), isFalse);
      set(false);
      expect(allowed(), isTrue);
    }
    w.enabled = false;
    expect(w.cycle().shouldRecoverSnapshot(pass, required), isTrue);
    w.request++;
    expect(w.cycle().shouldRecoverSnapshot(pass, required), isFalse);
  });

  test('only visible, idle successes disclose counts', () {
    final idle = _result('idle');
    expect(
      w.cycle().successNotice(idle, 0),
      currentL10n.syncCompleteReceivedcountChangesReceived(5),
    );
    expect(
      w.cycle().successNotice(idle, 3),
      currentL10n.unavailablerecordcountEncryptedRecordSCouldNot(3),
    );
    expect(w.cycle(background: true).successNotice(idle, 1), isNull);
    expect(w.cycle(suppress: true).successNotice(idle, 0), isNull);
    expect(w.cycle().successNotice(_result('deletion_pending'), 0), isNull);
  });

  test(
    'only exact rejections and missing control-plane entries replay once',
    () {
      final cycle = w.cycle();
      for (final error in [
        _api(409, 'KEY_EPOCH_OUTDATED'),
        _api(409, 'MEMBERSHIP_VERSION_CONFLICT'),
        _api(404, 'NOT_FOUND'),
        for (final reason in SyncControlPlaneRefreshReason.values)
          SyncControlPlaneRefreshRequiredException(reason),
      ]) {
        expect(cycle.failureAction(error), SyncFailureAction.refreshMembership);
        w.passes.retryingMembership = true;
        expect(
          cycle.failureAction(error),
          error is ApiException
              ? SyncFailureAction.report
              : SyncFailureAction.missingKey,
        );
        w.passes.retryingMembership = false;
      }
      for (final error in [
        _api(404, 'KEY_EPOCH_OUTDATED'),
        _api(409, 'NOT_FOUND'),
        _api(409, 'INVALID_SIGNATURE'),
        const FormatException(),
      ]) {
        expect(cycle.failureAction(error), SyncFailureAction.report);
      }
    },
  );

  test('finish keeps the status barrier and cancels stale follow-up', () async {
    final cycle = w.cycle();
    final pass = cycle.begin()!;
    final joined = w.passes.join(
      w.repository!,
      w.generation,
      automatic: false,
    )!;
    final status = Completer<void>();
    final done = cycle.finish(pass, () => status.future);
    expect(w.passes.syncing, isTrue);
    w.request++;
    status.complete();
    await done;
    await joined;
    expect(w.events, ['notify:false']);
    expect(w.passes.syncing, isFalse);
    await w.retry(cycle, pass);
    expect(w.events, ['notify:false']);
  });

  test('follow-up honors its own trigger and current workspace', () async {
    Future<List<String>> followUp({
      required bool automatic,
      bool enabled = true,
      bool inWorkspace = true,
    }) async {
      w = _Workspace();
      final cycle = w.cycle();
      final pass = cycle.begin()!;
      final joined = w.passes.join(
        w.repository!,
        w.generation,
        automatic: automatic,
      )!;
      w.enabled = enabled;
      w.inWorkspace = inWorkspace;
      await cycle.finish(pass, () async => w.events.add('status'));
      await joined;
      return w.events;
    }

    expect(await followUp(automatic: true), [
      'status',
      'invoke:true:true:false',
      'notify:false',
    ]);
    expect(await followUp(automatic: false, enabled: false), [
      'status',
      'invoke:false:true:false',
      'notify:false',
    ]);
    expect(await followUp(automatic: true, enabled: false), [
      'status',
      'notify:false',
    ]);
    expect(await followUp(automatic: false, inWorkspace: false), [
      'status',
      'notify:false',
    ]);
  });

  test('retired pass releases only its own waiter', () async {
    final cycle = w.cycle();
    final pass = cycle.begin()!;
    final oldWaiter = w.passes.activeCompletion!;
    w.repository = _Repository('b');
    w.vaultId = 'b';
    w.generation++;
    w.passes.detach();
    final replacement = w.cycle();
    final next = replacement.begin()!;
    final newWaiter = w.passes.activeCompletion!;
    await cycle.finish(pass, () async => w.events.add('stale'));
    await oldWaiter;
    await w.retry(cycle, pass);
    expect(w.events, isEmpty);
    expect(w.passes.syncing, isTrue);
    expect(w.passes.activeCompletion, same(newWaiter));
    await replacement.finish(next, () async => w.events.add('current'));
    await newWaiter;
    expect(w.events, ['current', 'notify:false']);
  });

  test('replay can use a rebuilt repository for the same Vault only', () async {
    final cycle = w.cycle(suppress: true);
    final pass = cycle.begin()!;
    await cycle.finish(pass, () async => w.events.add('status'));
    w.onReload = () async {
      w.repository = _Repository();
      w.generation++;
      w.enabled = false;
    };
    w.onInvoke = () async => expect(w.passes.retryingMembership, isTrue);
    await w.retry(cycle, pass);
    expect(w.events, [
      'status',
      'notify:false',
      'reload:true',
      'invoke:false:false:true',
      'notify:false',
    ]);
    expect(w.passes.retryingMembership, isFalse);
  });

  test('replay never advances a different Vault or a newer request', () async {
    Future<List<String>> replay(void Function() change) async {
      w = _Workspace();
      final cycle = w.automaticCycle();
      final pass = cycle.begin()!;
      await cycle.finish(pass, () async {});
      w.events.clear();
      w.onReload = () async => change();
      await w.retry(cycle, pass);
      expect(w.passes.retryingMembership, isFalse);
      return w.events;
    }

    expect(await replay(() => w.request++), ['reload:true']);
    expect(
      await replay(() {
        w.vaultId = 'b';
        w.repository = _Repository('b');
      }),
      ['reload:true'],
    );
    expect(
      await replay(() {
        w.vaultId = null;
        w.repository = null;
      }),
      ['reload:true', 'revoked', 'clear', 'notify:true'],
    );
    expect(await replay(() => w.repository = null), [
      'reload:true',
      'revoked',
      'notify:true',
      'notify:false',
    ]);
    expect(await replay(() => w.enabled = false), [
      'reload:true',
      'notify:false',
    ]);
    expect(await replay(() {}), [
      'reload:true',
      'invoke:true:true:false',
      'notify:false',
    ]);
  });

  test(
    'replay releases retry guard on foreground and background errors',
    () async {
      final error = StateError('roster');
      final cycle = w.cycle();
      final pass = cycle.begin()!;
      await cycle.finish(pass, () async {});
      w.events.clear();
      w.onReload = () async => throw error;
      await expectLater(w.retry(cycle, pass), throwsA(same(error)));
      expect(w.events, ['reload:true', 'notify:false']);
      w.events.clear();
      await w.retry(w.cycle(background: true), pass);
      expect(w.events, ['reload:true', 'clear', 'notify:false']);
      w.events.clear();
      w.onReload = () async {
        w.request++;
        throw error;
      };
      await w.retry(cycle, pass);
      expect(w.events, ['reload:true']);
      expect(w.passes.retryingMembership, isFalse);
    },
  );
}
