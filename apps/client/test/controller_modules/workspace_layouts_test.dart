import 'dart:async';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/workspace_layout.dart';
import 'package:aterm_client/workspace/workspace_catalog.dart';
import 'package:aterm_client/workspace/workspace_layouts.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/l10n_fixture.dart';

const _host = HostRecord(
  id: '11111111-1111-4111-8111-111111111111',
  name: 'test',
  address: 'example.invalid',
);
const _missing = '22222222-2222-4222-8222-222222222222';
const _revision = '33333333-3333-4333-8333-333333333333';

void main() {
  useAppLocaleFixture('en');

  late WorkspaceCatalog catalog;
  late WorkspaceLayouts layouts;
  late String vault;
  late bool current;
  late List<String> effects;
  late Completer<void>? gate;
  late Map<String, Object?> payload;
  late String? base;

  setUp(() {
    vault = 'original';
    current = true;
    effects = [];
    gate = null;
    catalog = WorkspaceCatalog(
      vaultId: () => vault,
      host: (id) => id == _host.id ? _host : null,
    );
    layouts = WorkspaceLayouts(
      catalog: catalog,
      beginWrite: (id) => (
        baseRevisionId: null,
        isCurrent: () => current,
        saveRecord:
            ({
              required recordId,
              required plaintext,
              required baseRevisionId,
              required operation,
            }) async {
              expect(recordId, id);
              effects.add(operation);
              base = baseRevisionId;
              payload = plaintext;
              await gate?.future;
              return {
                'header': {'revision_id': _revision},
              };
            },
      ),
      applyRevision: (id, revision) => effects.add(revision ?? 'removed'),
      reloadRecords: () async => effects.add('reload'),
      scheduleSync: () => effects.add('sync'),
      refreshSyncStatus: () async => effects.add('status'),
      notice: (_) => effects.add('notice'),
      changed: () => effects.add('changed'),
    );
  });

  test(
    'tab order, active pane and deletion preserve the revision chain',
    () async {
      await layouts.saveCurrent('tabs', [_host.id, _host.id], 1);
      final saved = catalog.records.single;
      expect(saved.activeIndex, 1);
      expect(saved.hostIds, [_host.id, _host.id]);
      expect(payload, saved.toJson());
      expect(base, isNull);
      expect(effects, [
        'create',
        _revision,
        'notice',
        'sync',
        'status',
        'changed',
      ]);
      effects.clear();
      await layouts.delete(saved.id);
      expect(base, _revision);
      expect(payload, {'id': saved.id, 'type': 'workspace', 'deleted': true});
      expect(catalog.records, isEmpty);
      expect(effects, [
        'delete',
        'removed',
        'notice',
        'sync',
        'status',
        'changed',
      ]);
    },
  );

  test('missing references can be inherited but never added', () async {
    final old = WorkspaceRecord.fromHostIds(name: 'old', hostIds: [_missing]);
    await expectLater(layouts.save(old), throwsStateError);
    expect(effects, isEmpty);
    catalog.records.add(old);
    await layouts.duplicateWorkspace(old.id, 'copy');
    expect(catalog.records.last.hostIds, [_missing]);
    expect(catalog.records.last.id, isNot(old.id));
  });

  test('a committed descriptor stays committed after a Vault change', () async {
    final record = WorkspaceRecord.fromHostIds(
      name: 'tabs',
      hostIds: [_host.id],
    );
    final descriptor = WorkspaceSessionDescriptor.createForPane(
      paneId: record.activePaneId,
      hostId: _host.id,
    );
    gate = Completer<void>();
    final pending = layouts.save(
      record.withSessionDescriptor(descriptor),
      onLocalCommit: () => effects.add('committed'),
    );
    vault = 'other';
    gate!.complete();
    await pending;
    expect(effects, ['create', 'committed']);
    expect(catalog.records, isEmpty);
  });

  test('same-Vault repository replacement reloads instead of projecting stale records', () async {
    gate = Completer<void>();
    final pending = layouts.saveCurrent('tabs', [_host.id], -1);
    current = false;
    gate!.complete();
    await pending;
    expect(effects, ['create', 'reload']);
    expect(catalog.records, isEmpty);
  });
}
