import '../domain/known_host.dart';
import '../domain/models.dart';
import '../domain/open_workspace_snapshot.dart';
import '../domain/shell_history_record.dart';
import '../domain/vault_preference.dart';
import '../domain/vault_wallpaper.dart';
import '../domain/workspace_layout.dart';

/// One load's records and edit bases. Each load owns its collections, including
/// the evidence needed to distinguish unreadable groups from missing groups.
final class VaultRecordProjection {
  VaultRecordProjection.fromRows(
    Iterable<Map<String, dynamic>> rows, {
    required Set<String> pendingRecordIds,
    required int repositoryUnavailableCount,
  }) : _unavailableRecordCount = repositoryUnavailableCount {
    for (final row in rows) {
      final type = row['type'];
      final id = row['_record_id'] ?? row['id'];
      final revision = row['_revision_id'];

      // A malformed trust decision can still have an operation in the outbox.
      if (type == 'knownHost' &&
          id is String &&
          pendingRecordIds.contains(id)) {
        pendingKnownHostRecordIds.add(id);
      }

      // Legacy editors use the envelope ID and revision. Strict parsers
      // instead need both IDs to detect mismatches.
      Map<String, dynamic> editableRow() => {
        ...row,
        if (id is String) 'id': id,
        'revision_id': revision,
        // Host and snippet parsers expose a cast view of this list.
        if (row['tags'] case final List tags) 'tags': [...tags],
      };

      try {
        final String recordId;
        switch (type) {
          case 'host':
            final record = HostRecord.fromJson(editableRow());
            hosts.add(record);
            recordId = record.id;
          case 'credential':
            final record = CredentialRecord.fromJson(editableRow());
            credentials.add(record);
            recordId = record.id;
          case 'group':
            final record = GroupRecord.fromJson(row);
            groups.add(record);
            recordId = record.id;
          case 'snippet':
            final record = SnippetRecord.fromJson(editableRow());
            snippets.add(record);
            recordId = record.id;
          case 'knownHost':
            final record = KnownHostRecord.fromJson(row);
            knownHosts.add(record);
            recordId = record.id;
          case 'preference':
            // Preserve duplicate candidates in repository order for repair.
            final record = VaultPreferenceRecord.fromJson(row);
            preferences.add(record);
            recordId = record.id;
          case 'workspace':
            final record = WorkspaceRecord.fromJson(row);
            (isOpenWorkspaceRecord(record) ? openWorkspaces : savedWorkspaces)
                .add(record);
            recordId = record.id;
          case 'shellHistory':
            shellHistoryRecords.add(
              ShellHistoryRecord.fromJson({...row, if (id is String) 'id': id}),
            );
            // Completed commands have no editable base revision.
            continue;
          case VaultWallpaperRecord.recordType:
            final record = VaultWallpaperRecord.fromJson(row);
            wallpaperRecords.add(record);
            recordId = record.id;
          default:
            _unavailableRecordCount++;
            continue;
        }
        if (revision is String) revisionIds[recordId] = revision;
      } on FormatException {
        _markUnreadable(type, id);
      } on TypeError {
        _markUnreadable(type, id);
      }
    }
  }

  final hosts = <HostRecord>[];
  final credentials = <CredentialRecord>[];
  final groups = <GroupRecord>[];
  final snippets = <SnippetRecord>[];
  final knownHosts = <KnownHostRecord>[];
  final preferences = <VaultPreferenceRecord>[];
  final savedWorkspaces = <WorkspaceRecord>[];
  final openWorkspaces = <WorkspaceRecord>[];
  final shellHistoryRecords = <ShellHistoryRecord>[];
  final wallpaperRecords = <VaultWallpaperRecord>[];
  final revisionIds = <String, String>{};
  final pendingKnownHostRecordIds = <String>{};
  final unavailableGroupRecordIds = <String>{};

  int _unavailableRecordCount;
  int get unavailableRecordCount => _unavailableRecordCount;
  bool _hasUnsupportedPreferences = false;
  bool get hasUnsupportedPreferences => _hasUnsupportedPreferences;

  void _markUnreadable(Object? type, Object? id) {
    _unavailableRecordCount++;
    if (type == 'group' && id is String) unavailableGroupRecordIds.add(id);
    if (type == 'preference') _hasUnsupportedPreferences = true;
  }

  // Sort the live collections after reconciliation: other writes can arrive
  // while the caller checks for pending preference repairs.
  static int compareHosts(HostRecord a, HostRecord b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());

  static int compareCredentials(CredentialRecord a, CredentialRecord b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());

  static int compareSnippets(SnippetRecord a, SnippetRecord b) =>
      a.title.toLowerCase().compareTo(b.title.toLowerCase());

  static int compareWorkspaces(WorkspaceRecord a, WorkspaceRecord b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());

  static int compareKnownHosts(KnownHostRecord a, KnownHostRecord b) {
    final endpoint = a.endpoint.compareTo(b.endpoint);
    return endpoint != 0 ? endpoint : a.id.compareTo(b.id);
  }

  static int compareHistory(ShellHistoryRecord a, ShellHistoryRecord b) {
    final time = a.completedAtMs.compareTo(b.completedAtMs);
    return time == 0 ? a.id.compareTo(b.id) : time;
  }
}
