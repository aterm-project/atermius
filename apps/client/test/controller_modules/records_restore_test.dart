import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/records/recycle_bin.dart';
import 'package:aterm_client/records/version_restore.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';

const host = HostRecord(
  id: 'h',
  name: 'Build',
  address: 'build.example',
  username: 'ops',
  manifest: {
    'object_refs': ['current'],
  },
);
const groupId = '11111111-1111-4111-8111-111111111111';
const group = GroupRecord(id: groupId, name: 'Tools');
RecordHistoryEntry entry(
  Map<String, Object?> plaintext, {
  bool verified = true,
  bool deleted = false,
}) => RecordHistoryEntry(
  revisionId: 'r1',
  commitSeq: '1',
  createdAt: DateTime.utc(2025),
  verified: verified,
  deleted: deleted,
  isCurrent: false,
  plaintext: plaintext,
);

VersionRestore service({
  Future<bool> Function(HostRecord, Set<String>)? probe,
}) => VersionRestore(
  hosts: [host],
  credentials: const [],
  groups: [group],
  snippets: const [],
  objectsAvailable: probe ?? (_, _) => throw StateError('unexpected probe'),
);

void main() {
  test('invalid versions cannot reach an editor or object probe', () async {
    for (final invalid in [
      entry(host.toJson(), verified: false),
      entry(host.toJson(), deleted: true),
      entry(group.toJson()),
      entry({'id': 'h', 'type': 'unknown'}),
    ]) {
      await expectLater(service().run('h', invalid), throwsStateError);
    }
  });

  test('missing objects only block attachment changes', () async {
    final restore = service(
      probe: (version, refs) async {
        expect(refs, {'current'});
        return false;
      },
    );
    final edited = host.copyWith(
      manifest: const {
        'object_refs': ['gone'],
      },
    );
    expect(
      await restore.run('h', entry(edited.toJson())),
      RecordRestoreOutcome.nothingToRestoreAttachmentsGone,
    );
    expect(
      await restore.run('h', entry(edited.copyWith(name: 'Old').toJson())),
      RecordRestoreOutcome.keptCurrent,
    );
  });

  test('failed object probes are not treated as missing objects', () async {
    final edited = host.copyWith(clearManifest: true);
    final failure = Exception('offline');
    final restore = service(probe: (_, _) async => throw failure);
    await expectLater(
      restore.run('h', entry(edited.toJson())),
      throwsA(same(failure)),
    );
  });

  test(
    'confirmed host restore checks the durable head even after a no-op preview',
    () async {
      final restore = service();
      final history = entry(host.toJson());
      expect(
        await restore.run('h', history),
        RecordRestoreOutcome.nothingToRestore,
      );
      var checked = false;
      final result = await restore.run(
        'h',
        history,
        writes: (
          host: (edit) async {
            checked = true;
            expect(edit.restoreAttachments, isFalse);
            return edit.rebase(host) != null;
          },
          group: (_) async => fail('unexpected group write'),
          credential: (_) async => fail('unexpected credential write'),
          snippet: (_) async => fail('unexpected snippet write'),
        ),
      );
      expect(result, RecordRestoreOutcome.nothingToRestore);
      expect(checked, isTrue);
    },
  );

  test('a group writes only when a verified version differs', () async {
    final saved = <GroupRecord>[];
    final VersionWrites writes = (
      host: (_) async => fail('unexpected host write'),
      group: (value) async => saved.add(value),
      credential: (_) async => fail('unexpected credential write'),
      snippet: (_) async => fail('unexpected snippet write'),
    );
    final restore = service();
    expect(
      await restore.run(groupId, entry(group.toJson()), writes: writes),
      RecordRestoreOutcome.nothingToRestore,
    );
    expect(saved, isEmpty);
    expect(
      await restore.run(
        groupId,
        entry({...group.toJson(), 'name': 'Other'}),
        writes: writes,
      ),
      RecordRestoreOutcome.unchanged,
    );
    expect(saved.single.name, 'Other');
  });

  test('both consent and purge require an active writable owner', () {
    VaultDescriptor vault({
      String role = 'owner',
      String status = 'active',
      bool writable = true,
    }) => VaultDescriptor(
      id: 'v',
      role: role,
      status: status,
      canWrite: writable,
      activeKeyEpoch: '1',
      membershipVersion: '1',
    );
    for (final purge in [false, true]) {
      for (final denied in [
        null,
        vault(role: 'member'),
        vault(status: 'pending'),
        vault(writable: false),
      ]) {
        expect(
          () => RecycleBinPolicy.requireOwner(denied, purge: purge),
          throwsStateError,
        );
      }
      expect(RecycleBinPolicy.requireOwner(vault(), purge: purge).id, 'v');
    }
  });

  test('purge requires a known deadline and becomes due at that instant', () {
    final until = DateTime.utc(2026);
    expect(
      () => RecycleBinPolicy.requireDue(null, now: until),
      throwsStateError,
    );
    expect(
      () => RecycleBinPolicy.requireDue(
        until,
        now: until.subtract(const Duration(microseconds: 1)),
      ),
      throwsA(
        isA<ApiException>().having(
          (e) => e.code,
          'code',
          'RECORD_PURGE_NOT_DUE',
        ),
      ),
    );
    RecycleBinPolicy.requireDue(until, now: until.toLocal());
  });

  test('recycle restore validates against live references and rejects unknown types', () {
    final child = const GroupRecord(
      id: '22222222-2222-4222-8222-222222222222',
      name: 'Sub',
      parentId: groupId,
    ).toJson();
    expect(RecycleBinPolicy.validateRestoreReferences(child, []), isNotNull);
    expect(
      RecycleBinPolicy.validateRestoreReferences(child, [group.toJson()]),
      isNull,
    );
    expect(
      RecycleBinPolicy.validateRestoreReferences({'type': 'future'}, []),
      isNotNull,
    );
  });
}
