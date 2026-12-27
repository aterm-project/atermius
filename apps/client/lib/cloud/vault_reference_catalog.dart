import '../domain/models.dart';
import '../domain/vault_wallpaper.dart';
import '../l10n/l10n.dart';

/// Host editing needs the latest revision IDs. Credential deletion below
/// instead requires an exhaustive catalog and fails closed on unknown records.
({
  List<HostRecord> hosts,
  List<GroupRecord> groups,
  List<CredentialRecord> credentials,
})
hostReferenceCatalog(List<Map<String, dynamic>> rows) {
  final hosts = <HostRecord>[];
  final groups = <GroupRecord>[];
  final credentials = <CredentialRecord>[];
  for (final row in rows) {
    final id = row['_record_id'] ?? row['id'];
    if (id is! String) continue;
    switch (row['type']) {
      case 'host':
        hosts.add(
          HostRecord.fromJson({
            ...row,
            'id': id,
            'revision_id': row['_revision_id'],
          }),
        );
      case 'group':
        groups.add(GroupRecord.fromJson({...row, 'id': id}));
      case 'credential':
        credentials.add(CredentialRecord.fromJson({...row, 'id': id}));
    }
  }
  return (hosts: hosts, groups: groups, credentials: credentials);
}

({
  Map<String, CredentialRecord> credentialsById,
  List<HostRecord> hosts,
  List<GroupRecord> groups,
  List<SnippetRecord> snippets,
})
credentialReferenceCatalog(List<Map<String, dynamic>> rows) {
  final credentialsById = <String, CredentialRecord>{};
  final hosts = <HostRecord>[];
  final groups = <GroupRecord>[];
  final snippets = <SnippetRecord>[];
  for (final row in rows) {
    final id = row['_record_id'] ?? row['id'];
    if (id is! String || id.isEmpty || row['id'] != id) {
      throw FormatException(
        currentL10n.vaultReferenceRecordIdentityIsMalformed,
      );
    }
    switch (row['type']) {
      case 'credential':
        if (credentialsById.containsKey(id)) {
          throw FormatException(
            currentL10n.vaultContainsDuplicateCredentialIdentities,
          );
        }
        credentialsById[id] = CredentialRecord.fromJson({...row, 'id': id});
      case 'host':
        hosts.add(HostRecord.fromJson({...row, 'id': id}));
      case 'group':
        groups.add(GroupRecord.fromJson({...row, 'id': id}));
      case 'snippet':
        snippets.add(SnippetRecord.fromJson({...row, 'id': id}));
      case 'knownHost':
      case 'preference':
      case 'workspace':
      case 'shellHistory':
      case VaultWallpaperRecord.recordType:
        break;
      default:
        throw FormatException(
          currentL10n.vaultContainsAnUnsupportedReferenceRecord,
        );
    }
  }
  return (
    credentialsById: credentialsById,
    hosts: hosts,
    groups: groups,
    snippets: snippets,
  );
}
