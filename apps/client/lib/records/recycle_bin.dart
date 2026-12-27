import '../api/api_client.dart';
import '../domain/host_references.dart' as graph;
import '../domain/known_host.dart';
import '../domain/models.dart';
import '../domain/shell_history_record.dart';
import '../domain/vault_preference.dart';
import '../domain/vault_wallpaper.dart';
import '../domain/workspace_layout.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';

/// Validate permissions before attempting a signed capability publication
/// or any permanent deletion. Consent alone has no deadline requirement.
abstract final class RecycleBinPolicy {
  static VaultDescriptor requireOwner(
    VaultDescriptor? vault, {
    required bool purge,
  }) {
    if (vault == null) throw StateError(currentL10n.chooseAVaultFirst);
    if (vault.role != 'owner') {
      throw StateError(
        purge
            ? currentL10n.onlyTheCurrentVaultOwnerCan2
            : currentL10n.onlyTheCurrentVaultOwnerCan,
      );
    }
    if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(
        purge
            ? currentL10n.theCurrentVaultIsReadOnly5
            : currentL10n.theCurrentVaultIsReadOnly4,
      );
    }
    return vault;
  }

  static void requireDue(DateTime? restoreUntil, {required DateTime now}) {
    if (restoreUntil == null) {
      throw StateError(currentL10n.theServerDidntProvideAVerifiable);
    }
    if (now.toUtc().isBefore(restoreUntil.toUtc())) {
      throw ApiException(
        statusCode: 409,
        code: 'RECORD_PURGE_NOT_DUE',
        message: currentL10n.theServerRestorePeriodHasNot,
        details: {'restore_until': restoreUntil.toUtc().toIso8601String()},
      );
    }
  }

  static Future<void> restore(
    SyncRepository repository,
    RecycleBinRecord entry,
  ) async {
    await repository.restoreRecycleBinRecord(
      recordId: entry.recordId,
      expectedTombstoneRevisionId: entry.tombstoneRevisionId,
      expectedPreviousRevisionId:
          entry.previousRevisionId ??
          (throw StateError(currentL10n.thisRecordHasNoHistoricalVersion)),
      validateReferences: validateRestoreReferences,
    );
  }

  static String? validateRestoreReferences(
    Map<String, Object?> candidate,
    List<Map<String, dynamic>> currentRecords,
  ) {
    final type = candidate['type'];
    final hosts = currentRecords
        .where((record) => record['type'] == RecordKind.host.name)
        .map((record) => HostRecord.fromJson(record))
        .toList(growable: false);
    final groups = currentRecords
        .where((record) => record['type'] == RecordKind.group.name)
        .map((record) => GroupRecord.fromJson(record))
        .toList(growable: false);
    final credentials = currentRecords
        .where((record) => record['type'] == RecordKind.credential.name)
        .map((record) => CredentialRecord.fromJson(record))
        .toList(growable: false);
    switch (type) {
      case 'host':
        final host = HostRecord.fromJson(Map<String, dynamic>.from(candidate));
        return host.validate() ??
            graph.validateHost(
              host,
              hosts: hosts,
              groups: groups,
              credentials: credentials,
            );
      case 'group':
        final group = GroupRecord.fromJson(
          Map<String, dynamic>.from(candidate),
        );
        return graph.validateGroup(
          group,
          groups: groups,
          credentialIds: credentials.map((item) => item.id).toSet(),
        );
      case 'snippet':
        final snippet = SnippetRecord.fromJson(
          Map<String, dynamic>.from(candidate),
        );
        final credentialIds = credentials.map((item) => item.id).toSet();
        if (snippet.parameters.any(
          (parameter) =>
              parameter.credentialId != null &&
              !credentialIds.contains(parameter.credentialId),
        )) {
          return currentL10n.thisSnippetReferencesACredentialThat;
        }
        return null;
      case 'workspace':
        final workspace = WorkspaceRecord.fromJson(
          Map<String, dynamic>.from(candidate),
        );
        final hostIds = hosts.map((host) => host.id).toSet();
        if (workspace.hostRefs.any((hostId) => !hostIds.contains(hostId))) {
          return currentL10n.thisWorkspaceReferencesAHostThat;
        }
        return null;
      case 'credential':
        CredentialRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case 'knownHost':
        KnownHostRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case 'preference':
        VaultPreferenceRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case 'shellHistory':
        ShellHistoryRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case VaultWallpaperRecord.recordType:
        VaultWallpaperRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      default:
        return currentL10n.thisRecordTypeCannotBeRestored;
    }
  }
}
