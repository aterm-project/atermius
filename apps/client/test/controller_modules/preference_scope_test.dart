import 'dart:async';

import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/workspace/open_workspace_sync.dart';
import 'package:aterm_client/workspace/preference_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/l10n_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  late WorkspacePreferences state;
  final section = VaultPreferenceRecord.defaultWorkspaceSection(
    value: 'groups',
  );
  final other = VaultPreferenceRecord.defaultWorkspaceSection(value: 'hosts');
  final font = VaultPreferenceRecord.terminalFontSize(fontSize: 16);
  const key = WorkspaceSetting.section;
  setUp(() => state = WorkspacePreferences());

  Future<void> project(
    int revision, {
    Future<int> Function()? pending,
    bool Function()? current,
    List<PendingDefaultPreferenceRepair> markers = const [],
    bool scanFailed = false,
  }) => state.reconcile(
    serverRevision: revision,
    markers: markers,
    scanFailed: scanFailed,
    unsupported: null,
    isCurrent: current ?? () => true,
    isIdle: () => true,
    countPending: pending ?? () async => 0,
  );

  test('a superseded pending count cannot clear a conflict', () async {
    state.records.addAll([section, other]);
    await project(1);
    state.records.remove(other);
    final count = Completer<int>();
    var live = true;
    final first = project(2, pending: () => count.future, current: () => live);
    live = false;
    count.complete(0);
    await first;
    expect(state.conflict(key).repairRequired, isTrue);
    expect(state.initialSection, isNull);
    await project(3);
    expect(state.initialSection, 'groups');
  });

  test('one pending count covers independently verified settings', () async {
    final smaller = VaultPreferenceRecord.terminalFontSize(fontSize: 12);
    state.records.addAll([section, other, font, smaller]);
    await project(1);
    expect(state.fontSize, VaultPreferenceRecord.defaultTerminalFontSize);
    state.records.removeWhere((item) => item == other || item == smaller);
    var calls = 0;
    await project(
      2,
      pending: () async {
        calls++;
        return 0;
      },
    );
    expect(calls, 1);
    expect(state.initialSection, 'groups');
    expect(state.fontSize, 16);
  });

  test(
    'conflicting durable markers stay blocked across a singleton read',
    () async {
      state.records.add(section);
      await project(
        1,
        markers: [
          for (final record in [section, other])
            PendingDefaultPreferenceRepair(
              deletedRecordId: 'row',
              retainedRecordId: record.id,
            ),
        ],
      );
      await project(2);
      expect(state.conflict(key).verificationBlocked, isTrue);
      expect(state.conflict(key).retainedRecordId, isNull);
      expect(state.initialSection, isNull);
      state.reset();
      expect(state.records, isEmpty);
      expect(state.error, isNull);
      expect(state.conflict(key).repairRequired, isFalse);
    },
  );

  test('closed and failed snapshot conflicts can be retried', () async {
    final sync = OpenWorkspaceSync();
    final repository = _Resolutions();
    var writable = false;
    var edits = 0;
    Future<void> settle() => sync.settle(
      repository,
      local: const ['one'],
      feed: const [],
      isCurrent: () => writable,
      onSaved: () => edits++,
    );
    await settle();
    expect(repository.calls, 0);
    writable = true;
    final running = settle();
    await settle();
    expect(repository.calls, 1);
    repository.release.completeError(StateError('failed'));
    await running;
    expect(edits, 0);
    await settle();
    expect(repository.calls, 2);
    expect(edits, 1);
  });
}

class _Resolutions extends Fake implements SyncRepository {
  final release = Completer<void>();
  int calls = 0;

  @override
  Future<void> resolveConflictBranch({
    required String conflictId,
    required bool keepLocal,
  }) async {
    expect(keepLocal, isFalse);
    if (++calls == 1) await release.future;
  }
}
