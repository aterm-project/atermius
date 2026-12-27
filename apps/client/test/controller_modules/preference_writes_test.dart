import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/domain/vault_wallpaper.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/sync/sync_pass_scheduler.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/workspace/preference_state.dart';
import 'package:aterm_client/workspace/preference_writes.dart';
import 'package:aterm_client/workspace/preference_writes_scope.dart';
import 'package:aterm_client/workspace/workspace_wallpaper.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/l10n_fixture.dart';

const _first = '11111111-1111-4111-8111-111111111111';
const _second = '22222222-2222-4222-8222-222222222222';
const _envelope = {
  'header': {'revision_id': _second},
};

class _Outbox extends Fake implements ClientDatabase {
  int pending = 0;
  int reads = 0;

  @override
  Future<int> countPending(
    String vaultId, {
    String? instanceId,
    String? serverSpaceId,
  }) async {
    expect(
      (vaultId, instanceId, serverSpaceId),
      ('vault', 'instance', 'space'),
    );
    reads++;
    return pending;
  }
}

class _Repository extends Fake implements SyncRepository {
  @override
  final vaultId = 'vault';
  @override
  final instanceId = 'instance';
  @override
  final serverSpaceId = 'space';
  @override
  final _Outbox database = _Outbox();
  @override
  int verifiedServerViewRevision = 2;
  @override
  bool canWrite = true;
  @override
  bool deletionPending = false;
}

VaultWallpaperValue _wallpaper(int time) => VaultWallpaperValue(
  updatedAtMs: time,
  mode: 'window',
  blur: 0,
  overlay: null,
  image: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  late _Repository repository;
  late WorkspacePreferences state;
  late Map<String, String> revisions;
  late PreferenceWrites writes;
  setUp(() {
    repository = _Repository();
    state = WorkspacePreferences();
    revisions = {};
    writes = PreferenceWrites(state, revisions);
  });

  PreferenceSelection selection({
    int generation = 1,
    bool open = true,
    bool writable = true,
    String vaultId = 'vault',
    String? loadedFor = 'vault',
  }) => PreferenceSelection(
    vault: VaultDescriptor(
      id: vaultId,
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
      canWrite: writable,
    ),
    repository: repository,
    generation: generation,
    open: open,
    loadedFor: loadedFor,
  );

  PreferenceWrite section() =>
      writes.setting(selection(), PreferenceChange.section('groups'));

  test('a new preference is only projected after a current commit', () {
    final plan = section();
    expect(plan.operation, 'create');
    expect(plan.baseRevisionId, isNull);
    expect(state.records, isEmpty);
    expect(revisions, isEmpty);
    expect(plan.applyIfCurrent(selection(), _envelope), isTrue);
    expect(state.initialSection, 'groups');
    expect(state.records.single.revisionId, _second);
    expect(revisions, {plan.recordId: _second});
  });

  test('each typed change updates only its own preference tuple', () {
    final changes = {
      WorkspaceSetting.section: PreferenceChange.section('snippets'),
      WorkspaceSetting.fontSize: PreferenceChange.fontSize(16),
      WorkspaceSetting.theme: PreferenceChange.theme(
        VaultTerminalThemeChoice.light,
      ),
      WorkspaceSetting.shortcuts: PreferenceChange.shortcuts(
        VaultPreferenceRecord.defaultTerminalShortcuts,
      ),
    };
    for (final entry in changes.entries) {
      final plan = writes.setting(selection(), entry.value);
      expect(plan.plaintext['key'], entry.key.key);
      expect(plan.applyIfCurrent(selection(), _envelope), isTrue);
    }
    expect(state.records, hasLength(changes.length));
    for (final entry in changes.entries) {
      final plan = writes.setting(selection(), entry.value);
      expect(plan.operation, 'update');
      expect(plan.recordId, state.single(entry.key)!.id);
    }
  });

  test('update identity survives a missing or superseded revision', () {
    final old = VaultPreferenceRecord.defaultWorkspaceSection(value: 'hosts');
    final other = VaultPreferenceRecord.terminalFontSize(fontSize: 16);
    state.records.addAll([other, old]);
    expect(section().operation, 'update');
    expect(section().baseRevisionId, isNull);
    state.records.last = old.copyWith(revisionId: _first);
    expect(section().baseRevisionId, _first);
    revisions[old.id] = _second;
    final plan = section();
    expect(plan.baseRevisionId, _second);
    expect(plan.recordId, old.id);
    expect(plan.plaintext, old.copyWith(value: 'groups').toJson());
    expect(plan.applyIfCurrent(selection(), _envelope), isTrue);
    expect(state.records.first, same(other));
    expect(state.records, hasLength(2));
  });

  test(
    'selection changes discard stale results before reading the envelope',
    () {
      final plan = section();
      expect(plan.applyIfCurrent(selection(generation: 2), {}), isFalse);
      expect(plan.applyIfCurrent(selection(open: false), {}), isFalse);
      expect(plan.applyIfCurrent(selection(vaultId: 'other'), {}), isFalse);
      repository = _Repository();
      expect(plan.applyIfCurrent(selection(), {}), isFalse);
      expect(state.records, isEmpty);
      expect(revisions, isEmpty);
    },
  );

  test('repair evidence and read failures block overwrites', () {
    state.conflict(WorkspaceSetting.section).requireRepair(1);
    expect(section, throwsStateError);
    state.reset();
    state.error = 'unreadable';
    expect(section, throwsStateError);
    expect(() => writes.windows(selection(), []), throwsStateError);
    expect(state.error, 'unreadable');
  });

  test('window writes preserve the saved id and reject ambiguous layouts', () {
    final old = VaultPreferenceRecord.windowCombinations(value: '[]')
        .copyWith(revisionId: _first);
    state.records.add(old);
    final plan = writes.windows(selection(), []);
    expect(plan.recordId, old.id);
    expect(plan.baseRevisionId, _first);
    expect(plan.applyIfCurrent(selection(open: false), {}), isFalse);
    expect(plan.applyIfCurrent(selection(generation: 2), _envelope), isTrue);
    expect(state.windowRecord?.revisionId, _second);
    state.records.add(VaultPreferenceRecord.windowCombinations(value: '[]'));
    expect(() => writes.windows(selection(), []), throwsStateError);
  });

  test(
    'snapshot writes require a loaded Vault, settlement may start earlier',
    () {
      SnapshotWriteTarget? target({
        String? account = 'user',
        int auth = 1,
        int token = 1,
        String? loaded = 'vault',
      }) => selection(loadedFor: loaded).snapshotTarget(
        accountId: account,
        authToken: auth,
        selectionToken: token,
      );
      expect(selection(loadedFor: null).canSettle(repository), isTrue);
      expect(target(loaded: null), isNull);
      final initial = target()!;
      expect(initial.matches(target()), isTrue);
      expect(initial.matches(target(account: null)), isFalse);
      expect(initial.matches(target(account: 'other')), isFalse);
      expect(initial.matches(target(auth: 2)), isFalse);
      expect(initial.matches(target(token: 2)), isFalse);
      repository = _Repository();
      expect(initial.matches(target()), isFalse);
      expect(selection(writable: false).canSettle(repository), isFalse);
      expect(selection(open: false).canSettle(repository), isFalse);
    },
  );

  test('repair refuses an untrusted target or a superseded sync pass', () {
    PreferenceRepairSync begin() =>
        PreferenceRepairSync(selection(), WorkspaceSetting.section);
    repository.deletionPending = true;
    expect(begin, throwsStateError);
    repository.deletionPending = false;
    repository.canWrite = false;
    expect(begin, throwsStateError);
    repository.canWrite = true;
    final repair = begin();
    final passes = SyncPassScheduler<SyncRepository>(
      synchronize: ({
        required background,
        required suppressSuccessNotice,
      }) async {},
    );
    expect(repair.pending(passes), isNull);
    passes.syncing = true;
    expect(() => repair.pending(passes), throwsStateError);
    expect(() => repair.begin(selection(), syncing: true), throwsStateError);
    expect(
      () => repair.begin(selection(generation: 2), syncing: false),
      throwsStateError,
    );
  });

  test(
    'repair waits for the running pass before sampling the verified revision',
    () async {
      final repair = PreferenceRepairSync(
        selection(),
        WorkspaceSetting.section,
      );
      final passes = SyncPassScheduler<SyncRepository>(
        synchronize: ({
          required background,
          required suppressSuccessNotice,
        }) async {},
      );
      final pass = passes.begin(repository, 1, 1);
      final pending = repair.pending(passes)!;
      await passes.finish(
        pass,
        background: false,
        isCurrent: () => true,
        refreshStatus: () async {
          repository.verifiedServerViewRevision++;
        },
        canFollowUp: (_) => false,
        onFinished: () {},
      );
      await pending;
      expect(repair.begin(selection(), syncing: passes.syncing), 3);
    },
  );

  test(
    'repair requires a fresh, idle server view and an empty scoped outbox',
    () async {
      final repair = PreferenceRepairSync(selection(), WorkspaceSetting.theme);
      final before = repair.begin(selection(), syncing: false);
      await expectLater(repair.verify(before, idle: true), throwsStateError);
      repository.verifiedServerViewRevision++;
      await expectLater(repair.verify(before, idle: false), throwsStateError);
      expect(repository.database.reads, 0);
      repository.database.pending = 1;
      await expectLater(repair.verify(before, idle: true), throwsStateError);
      repository.database.pending = 0;
      await repair.verify(before, idle: true);
      expect(repository.database.reads, 2);
    },
  );

  test('wallpaper availability protects shared and unloaded Vaults', () {
    WallpaperSyncAvailability status({
      bool personal = true,
      bool loaded = true,
    }) => WorkspaceWallpaper.availability(
      selection(loadedFor: loaded ? 'vault' : null),
      signedIn: true,
      locked: false,
      personalSoloOwner: personal,
    );
    expect(status(), WallpaperSyncAvailability.available);
    expect(status(loaded: false), WallpaperSyncAvailability.loading);
    repository.deletionPending = true;
    expect(status(loaded: false), WallpaperSyncAvailability.readOnly);
    expect(status(personal: false), WallpaperSyncAvailability.sharedVault);
  });

  test('concurrent wallpapers choose the newest then highest id and preserve peers', () {
    final peer = VaultWallpaperRecord.create(id: _first, value: _wallpaper(2));
    final winner = VaultWallpaperRecord.create(
      id: _second,
      value: _wallpaper(2),
    );
    final older = VaultWallpaperRecord.create(value: _wallpaper(1));
    final wallpaper = WorkspaceWallpaper([winner, peer, older]);
    expect(wallpaper.latest, same(winner));
    expect(WorkspaceWallpaper([older, peer, winner]).latest, same(winner));
    final plan = wallpaper.prepare(selection(), _wallpaper(3), revisions);
    expect(plan.recordId, _second);
    expect(plan.operation, 'update');
    expect(plan.applyIfCurrent(selection(vaultId: 'other'), {}), isFalse);
    expect(plan.applyIfCurrent(selection(), _envelope), isTrue);
    expect(wallpaper.records, [peer, older, wallpaper.latest]);
    expect(wallpaper.latest?.value.updatedAtMs, 3);
    expect(wallpaper.latest?.revisionId, _second);
  });
}
