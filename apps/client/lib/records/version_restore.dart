import '../attachments/host_attachment_service.dart';
import '../crypto/jcs.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';
import 'host_record_writer.dart';

/// Each write goes through the normal editor path. The Host writer returns
/// false when rebasing on the authenticated head finds nothing to change.
typedef VersionWrites = ({
  Future<bool> Function(HostEdit) host,
  Future<void> Function(CredentialRecord) credential,
  Future<void> Function(GroupRecord) group,
  Future<void> Function(SnippetRecord) snippet,
});

/// Read-only preview and confirmed restore share verification, comparison
/// and attachment selection. A preview is never reused as authorization.
class VersionRestore {
  const VersionRestore({
    required this.hosts,
    required this.credentials,
    required this.groups,
    required this.snippets,
    required this.objectsAvailable,
  });

  final Iterable<HostRecord> hosts;
  final Iterable<CredentialRecord> credentials;
  final Iterable<GroupRecord> groups;
  final Iterable<SnippetRecord> snippets;
  final Future<bool> Function(HostRecord version, Set<String> alreadyReferenced)
  objectsAvailable;

  Future<RecordRestoreOutcome> run(
    String recordId,
    RecordHistoryEntry version, {
    VersionWrites? writes,
  }) async {
    final plaintext = version.plaintext;
    if (!version.verified ||
        plaintext == null ||
        version.deleted ||
        plaintext['id'] != recordId) {
      throw StateError(currentL10n.recordHistoryVersionCannotBeRestored);
    }
    final json = Map<String, dynamic>.from(plaintext);
    switch (json['type']) {
      case 'host':
        final current = hosts.where((host) => host.id == recordId).firstOrNull;
        if (current == null) {
          throw StateError(currentL10n.recordHistoryRecordNoLongerExists);
        }
        final edited = HostRecord.fromJson(json);
        final attachments = await _attachments(current, edited);
        final edit = HostEdit.restore(
          original: current,
          edited: edited,
          restoreAttachments: attachments == RecordRestoreOutcome.restored,
        );
        // The confirmed operation must compare with the latest head inside
        // the queue, even if the visible projection looks identical.
        final changed = writes == null
            ? edit.rebase(current) != null
            : await writes.host(edit);
        if (changed) return attachments;
        return attachments == RecordRestoreOutcome.keptCurrent
            ? RecordRestoreOutcome.nothingToRestoreAttachmentsGone
            : RecordRestoreOutcome.nothingToRestore;
      case 'credential':
        return _compare(
          credentials.where((item) => item.id == recordId).firstOrNull,
          CredentialRecord.fromJson(json),
          (item) => item.toJson(),
          writes?.credential,
        );
      case 'group':
        return _compare(
          groups.where((item) => item.id == recordId).firstOrNull,
          GroupRecord.fromJson(json),
          (item) => item.toJson(),
          writes?.group,
        );
      case 'snippet':
        return _compare(
          snippets.where((item) => item.id == recordId).firstOrNull,
          SnippetRecord.fromJson(json),
          (item) => item.toJson(),
          writes?.snippet,
        );
      default:
        throw StateError(currentL10n.recordHistoryVersionCannotBeRestored);
    }
  }

  Future<RecordRestoreOutcome> _compare<T extends Object>(
    T? current,
    T restored,
    Map<String, Object?> Function(T) serialize,
    Future<void> Function(T)? write,
  ) async {
    if (current == null) {
      throw StateError(currentL10n.recordHistoryRecordNoLongerExists);
    }
    if (canonicalJson(serialize(current)) ==
        canonicalJson(serialize(restored))) {
      return RecordRestoreOutcome.nothingToRestore;
    }
    if (write != null) await write(restored);
    return RecordRestoreOutcome.unchanged;
  }

  Future<RecordRestoreOutcome> _attachments(
    HostRecord current,
    HostRecord version,
  ) async {
    if (HostAttachmentService.sameAttachments(
      version.manifest,
      current.manifest,
    )) {
      return RecordRestoreOutcome.unchanged;
    }
    // An unavailable object would cause the server to reject the new
    // revision. Propagate network errors instead of guessing availability.
    final refs = current.manifest?['object_refs'];
    final available = await objectsAvailable(version, {
      if (refs is List) ...refs.whereType<String>(),
    });
    return available
        ? RecordRestoreOutcome.restored
        : RecordRestoreOutcome.keptCurrent;
  }
}
