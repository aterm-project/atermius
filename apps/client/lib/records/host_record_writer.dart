import '../attachments/host_attachment_service.dart';
import '../cloud/host_editor_merge.dart';
import '../cloud/vault_reference_catalog.dart';
import '../crypto/jcs.dart';
import '../domain/host_references.dart' as graph;
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../storage/client_database.dart';
import '../sync/sync_repository_e2e_hook.dart';
import 'record_write_store.dart';

typedef HostCatalog = ({
  List<HostRecord> hosts,
  List<GroupRecord> groups,
  List<CredentialRecord> credentials,
});

/// A field-level edit can be replayed against a new authenticated head.
/// Only a restore may replace attachments, after probing the old objects.
class HostEdit {
  HostEdit({required this.original, required this.edited})
    : restoreVersion = false,
      restoreAttachments = false;

  HostEdit.restore({
    required this.original,
    required this.edited,
    required this.restoreAttachments,
  }) : restoreVersion = true;

  final HostRecord original;
  final HostRecord edited;
  final bool restoreVersion;
  final bool restoreAttachments;

  /// A null result means restoring would not create a distinct revision.
  HostRecord? rebase(HostRecord latest) {
    if (original.id != edited.id || latest.id != original.id) {
      throw FormatException(currentL10n.hostIdentityChangedWhileTheEditor);
    }
    var rebased = mergeHostEditorChanges(
      original: original,
      edited: edited,
      latest: latest,
      restoreVersion: restoreVersion,
    );
    if (restoreAttachments) {
      // Availability was checked against the original attachment set.
      if (!HostAttachmentService.sameAttachments(
        latest.manifest,
        original.manifest,
      )) {
        throw FormatException(
          currentL10n.theHostsLabelFieldWasAlso(currentL10n.attachments),
        );
      }
      final manifest = HostAttachmentService.withAttachmentsOf(
        latest: rebased.manifest,
        version: edited.manifest,
      );
      rebased = rebased.copyWith(
        manifest: manifest,
        clearManifest: manifest == null,
      );
    }
    if (restoreVersion &&
        canonicalJson(rebased.toJson()) == canonicalJson(latest.toJson())) {
      return null;
    }
    return rebased;
  }
}

/// Writes to a single unlocked repository. Never updates the visible catalog.
class HostRecordWriter {
  const HostRecordWriter(this.store, {required this.requireCurrent});

  final RecordWriteStore store;
  final void Function() requireCurrent;

  static const _attempts = 4;

  Future<HostRecord> save(
    HostRecord host, {
    required String? Function() currentRevision,
    String? expectedRevisionId,
    bool Function()? isCurrentContext,
  }) async {
    _validate(host);
    final snapshot = await store.snapshot();
    requireCurrent();
    _checkCatalog();
    final catalog = hostReferenceCatalog(snapshot.records);
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    _validateReferences(host, catalog);
    return _commit(
      host,
      base: expectedRevisionId ?? currentRevision(),
      expectedHead: expectedRevisionId,
      expectedHeads: snapshot.headRevisionIds,
    );
  }

  Future<HostRecord?> saveEdit(
    HostEdit edit, {
    required HostCatalog catalog,
    Future<void> Function()? beforeSave,
  }) async {
    final id = edit.original.id;
    if (edit.edited.id != id) {
      throw FormatException(currentL10n.hostIdentityChangedWhileTheEditor);
    }
    for (var attempt = 1; attempt <= _attempts; attempt++) {
      final row = await store.loadRecord(id);
      requireCurrent();
      if (store.unavailableRecordIds.contains(id)) {
        throw FormatException(currentL10n.thisHostsLocalEncryptedRecordCouldnt);
      }
      final latest = authenticatedHead(id, row);
      final revision = latest.revisionId!;
      final rebased = edit.rebase(latest);
      if (rebased == null) return null;

      // Graph changes need an atomic comparison of the entire authenticated
      // catalog. A field-only change needs just the single Host head.
      Map<String, String>? expectedHeads;
      final HostCatalog references;
      if (changesReferences(latest, rebased)) {
        final snapshot = await store.snapshot();
        requireCurrent();
        _checkCatalog();
        references = hostReferenceCatalog(snapshot.records);
        expectedHeads = snapshot.headRevisionIds;
        if (expectedHeads[id] != revision) {
          if (attempt == _attempts) throw LocalRecordHeadChangedException(id);
          continue;
        }
      } else {
        // validateHost replaces the edited host in this projection.
        references = (
          hosts: List.of(catalog.hosts),
          groups: List.of(catalog.groups),
          credentials: List.of(catalog.credentials),
        );
      }
      _validateReferences(rebased, references);
      try {
        await beforeSave?.call();
        if (latest.jumpHostId != rebased.jumpHostId) {
          await beforeHostJumpGraphCommitForE2eTesting(
            recordId: id,
            jumpHostId: rebased.jumpHostId,
            attempt: attempt,
          );
        }
        requireCurrent();
        _validate(rebased);
        _validateReferences(rebased, references);
        return await _commit(
          rebased,
          base: revision,
          expectedHead: revision,
          expectedHeads: expectedHeads,
          preserveOutboxChain: true,
        );
      } on LocalRecordHeadChangedException {
        // Reapply only the user's intent, checking collisions on each retry.
        if (attempt == _attempts) rethrow;
      }
    }
    throw StateError(currentL10n.hostChangedRepeatedlyWhileSavingReopen);
  }

  static HostRecord authenticatedHead(String id, Map<String, dynamic>? row) {
    if (row == null) {
      throw FormatException(currentL10n.thisHostNoLongerExistsOr);
    }
    if (row['type'] != 'host' ||
        (row['_record_id'] ?? row['id']) != id ||
        (row['id'] is String && row['id'] != id)) {
      throw FormatException(currentL10n.thisRecordsHostIdentityCantBe);
    }
    final revision = row['_revision_id'];
    if (revision is! String || revision.isEmpty) {
      throw FormatException(currentL10n.thisHostIsMissingAVerifiable);
    }
    return HostRecord.fromJson({...row, 'id': id, 'revision_id': revision});
  }

  static bool changesReferences(HostRecord latest, HostRecord edited) =>
      edited.jumpHostId != latest.jumpHostId ||
      edited.groupId != latest.groupId ||
      !sameEndpointCredentials(edited, latest);

  void _checkCatalog() {
    if (store.unavailableRecordIds.isNotEmpty) {
      throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified3);
    }
  }

  void _validate(HostRecord host) {
    final issue = host.validate();
    if (issue != null) throw FormatException(issue);
  }

  void _validateReferences(HostRecord host, HostCatalog catalog) {
    final issue = graph.validateHost(
      host,
      hosts: catalog.hosts,
      groups: catalog.groups,
      credentials: catalog.credentials,
    );
    if (issue != null) throw FormatException(issue);
  }

  Future<HostRecord> _commit(
    HostRecord host, {
    required String? base,
    required String? expectedHead,
    required Map<String, String>? expectedHeads,
    bool preserveOutboxChain = false,
  }) async {
    final revision = await store.save(
      recordId: host.id,
      plaintext: host.toJson(),
      baseRevisionId: base,
      expectedCachedHeadRevisionId: expectedHead,
      expectedVaultHeadRevisionIds: expectedHeads,
      preserveOutboxChain: preserveOutboxChain,
    );
    return host.canonical.copyWith(revisionId: revision);
  }
}
