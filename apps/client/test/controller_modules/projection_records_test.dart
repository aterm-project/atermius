import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/open_workspace_snapshot.dart';
import 'package:aterm_client/domain/shell_history_record.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/domain/workspace_layout.dart';
import 'package:aterm_client/records/record_projection.dart';
import 'package:flutter_test/flutter_test.dart';

const _a = '11111111-1111-4111-8111-111111111111';
const _b = '22222222-2222-4222-8222-222222222222';
const _c = '33333333-3333-4333-8333-333333333333';
const _d = '44444444-4444-4444-8444-444444444444';
const _revision = '55555555-5555-4555-8555-555555555555';

VaultRecordProjection _project(
  List<Map<String, dynamic>> rows, {
  Set<String> pending = const {},
  int unavailable = 0,
}) => VaultRecordProjection.fromRows(
  rows,
  pendingRecordIds: pending,
  repositoryUnavailableCount: unavailable,
);

Map<String, dynamic> _knownHost(String id, String host) => {
  'type': 'knownHost',
  'id': id,
  'host': host,
  'port': 22,
  'algorithm': 'ssh-ed25519',
  'fingerprint': 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
  'state': 'trusted',
  'approval_source': 'interactive_confirmation',
  'approved_by_device_id': _d,
  'approved_at': '2026-09-27T12:34:56.789Z',
  'revoked_by_device_id': null,
  'revoked_at': null,
  '_revision_id': _revision,
};

Map<String, dynamic> _history(String id, int end) => {
  ...ShellHistoryRecord(
    id: id,
    hostRecordId: _d,
    command: 'pwd',
    exitStatus: 0,
    startedAtMs: 1,
    completedAtMs: end,
    sourceDeviceId: _d,
  ).toJson(),
  '_revision_id': _revision,
};

void main() {
  test('legacy rows use header IDs and only header edit bases', () {
    const rows = [
      {
        'type': 'host',
        'name': 'A',
        'id': 'payload',
        '_record_id': _a,
        'revision_id': 'stale',
        '_revision_id': _revision,
        '_manifest': {'future': 1},
      },
      {
        'type': 'credential',
        '_record_id': _b,
        '_revision_id': _revision,
        'certificate': 'cert',
      },
      {
        'type': 'snippet',
        'title': 'Inspect',
        '_record_id': _c,
        '_revision_id': _revision,
        'tags': ['demo'],
      },
      {'type': 'host', 'id': _d, 'name': 'B', 'revision_id': 'stale'},
    ];
    final result = _project(rows);
    expect(result.unavailableRecordCount, 0);
    expect(result.hosts.first.id, _a);
    expect(result.hosts.first.revisionId, _revision);
    expect(result.hosts.first.manifest, {'future': 1});
    expect(result.hosts.last.revisionId, isNull);
    expect(result.credentials.single.id, _b);
    expect(result.credentials.single.certificate, 'cert');
    expect(result.snippets.single.id, _c);
    expect(result.snippets.single.tags, ['demo']);
    expect(result.revisionIds, {_a: _revision, _b: _revision, _c: _revision});
    expect(rows.first['id'], 'payload');
    expect(rows.first['revision_id'], 'stale');
  });

  test('sorting and editing one load leaves a second load intact', () {
    final tags = ['initial'];
    final rows = <Map<String, dynamic>>[
      for (final name in ['Zebra', 'alpha']) ...[
        {'type': 'host', 'id': 'h$name', 'name': name, 'tags': tags},
        {'type': 'credential', 'id': 'c$name', 'name': name},
        {'type': 'snippet', 'id': 's$name', 'title': name, 'tags': tags},
        WorkspaceRecord.fromHostIds(
          name: name,
          id: name == 'Zebra' ? _a : _b,
          hostIds: [_d],
          paneIds: [_c],
        ).toJson(),
      ],
    ];
    final first = _project(rows);
    final second = _project(rows);
    first.hosts.sort(VaultRecordProjection.compareHosts);
    first.credentials.sort(VaultRecordProjection.compareCredentials);
    first.snippets.sort(VaultRecordProjection.compareSnippets);
    first.savedWorkspaces.sort(VaultRecordProjection.compareWorkspaces);
    expect(first.hosts.first.name, 'alpha');
    expect(first.credentials.first.name, 'alpha');
    expect(first.snippets.first.title, 'alpha');
    expect(first.savedWorkspaces.first.name, 'alpha');
    first.hosts.first.tags.add('edited');
    first.snippets.first.tags.clear();
    expect(second.hosts.first.name, 'Zebra');
    expect(second.hosts.last.tags, ['initial']);
    expect(second.snippets.last.tags, ['initial']);
    expect(tags, ['initial']);
  });

  test('bad rows add to unreadable heads without granting edit bases', () {
    final group = const GroupRecord(id: _a, name: 'Servers').toJson();
    final result = _project([
      {...group, '_record_id': _b, '_revision_id': _revision},
      {...group, 'id': _c, '_revision_id': 2},
      {'type': 'group', 'id': 3},
      {'type': 'host', 'name': 3, 'id': 'bad', '_revision_id': _revision},
      {'type': 'credential', 'id': 'bad', '_manifest': 0},
      {'type': 'snippet', 'id': 'bad', 'execution_mode': 'future'},
      {'type': 'future', 'id': 'unknown', '_revision_id': _revision},
      {'type': null},
      {...group, '_record_id': _a, '_revision_id': _revision},
    ], unavailable: 2);
    expect(result.unavailableRecordCount, 10);
    expect(result.unavailableGroupRecordIds, {_b, _c});
    expect(result.groups.single.id, _a);
    expect(result.hosts, isEmpty);
    expect(result.credentials, isEmpty);
    expect(result.snippets, isEmpty);
    expect(result.hasUnsupportedPreferences, isFalse);
    expect(result.revisionIds, {_a: _revision});
  });

  test('pending trust decisions survive rejection and remain scoped', () {
    final pending = {_a, _d, 'absent'};
    final result = _project([
      _knownHost(_c, 'z.test'),
      _knownHost(_b, 'a.test'),
      _knownHost(_a, 'a.test'),
      {..._knownHost(_b, 'b.test'), '_record_id': _d},
      {'type': 'credential', 'id': 'absent'},
    ], pending: pending);
    pending.clear();
    expect(result.pendingKnownHostRecordIds, {_a, _d});
    expect(result.unavailableRecordCount, 1);
    expect(result.revisionIds, {_a: _revision, _b: _revision, _c: _revision});
    result.knownHosts.sort(VaultRecordProjection.compareKnownHosts);
    expect(result.knownHosts.map((h) => h.id), [_a, _b, _c]);
    final next = _project([]);
    expect(next.knownHosts, isEmpty);
    expect(next.pendingKnownHostRecordIds, isEmpty);
    expect(next.revisionIds, isEmpty);
    expect(next.unavailableRecordCount, 0);
    expect(result.knownHosts, hasLength(3));
  });

  test(
    'preserves duplicate preference candidates and unsupported evidence',
    () {
      final section = VaultPreferenceRecord.defaultWorkspaceSection(
        id: _b,
        value: 'groups',
      ).toJson();
      final result = _project([
        {...section, '_revision_id': _revision},
        {...section, 'id': _c, 'key': 'future', '_revision_id': _revision},
        {...section, 'id': _a, 'value': 'hosts', '_revision_id': _revision},
        {...section, '_record_id': _d, '_revision_id': _revision},
      ]);
      expect(result.preferences.map((p) => p.id), [_b, _a]);
      expect(result.preferences.map((p) => p.value), ['groups', 'hosts']);
      expect(result.revisionIds, {_a: _revision, _b: _revision});
      expect(result.hasUnsupportedPreferences, isTrue);
      expect(result.unavailableRecordCount, 2);
      expect(_project([section]).hasUnsupportedPreferences, isFalse);
    },
  );

  test('routes open snapshots by manifest and rejects future layouts', () {
    final workspace = WorkspaceRecord.fromHostIds(
      id: _a,
      name: 'Saved',
      hostIds: [_d],
      paneIds: [_c],
    ).toJson();
    final result = _project([
      {...workspace, '_revision_id': _revision},
      {
        ...workspace,
        'id': _b,
        '_revision_id': _revision,
        '_manifest': {openWorkspaceManifestKey: 'unreadable snapshot'},
      },
      {...workspace, 'id': _c, 'schema_version': 99, '_revision_id': _revision},
    ]);
    expect(result.savedWorkspaces.single.id, _a);
    expect(result.openWorkspaces.single.id, _b);
    expect(result.revisionIds, {_a: _revision, _b: _revision});
    expect(result.unavailableRecordCount, 1);
  });

  test('history follows envelope IDs, has no edit bases and sorts ties', () {
    final result = _project([
      _history(_c, 3),
      _history(_b, 2),
      {..._history(_d, 2), '_record_id': _a},
      {..._history(_d, 4), 'version': 2},
      {..._history(_d, 4), '_manifest': {}},
    ]);
    result.shellHistoryRecords.sort(VaultRecordProjection.compareHistory);
    expect(result.shellHistoryRecords.map((row) => row.id), [_a, _b, _c]);
    expect(result.revisionIds, isEmpty);
    expect(result.unavailableRecordCount, 2);
  });

  test('wallpaper validates version and reserved object references', () {
    const wallpaper = {
      'type': 'wallpaper',
      'id': _a,
      'v': 1,
      'updated_at': 3,
      'mode': 'window',
      'blur': 0,
      '_revision_id': _revision,
    };
    final result = _project([
      wallpaper,
      {...wallpaper, 'id': _b, 'v': 2},
      {
        ...wallpaper,
        'id': _c,
        '_manifest': {
          'object_refs': ['unexpected'],
        },
      },
    ]);
    expect(result.wallpaperRecords.single.revisionId, _revision);
    expect(result.revisionIds, {_a: _revision});
    expect(result.unavailableRecordCount, 2);
  });
}
