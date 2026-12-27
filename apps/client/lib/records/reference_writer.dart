import '../cloud/vault_reference_catalog.dart';
import '../domain/host_references.dart' as graph;
import '../domain/models.dart';
import '../domain/snippet_invocation.dart';
import '../l10n/l10n.dart';
import '../storage/client_database.dart';
import 'record_write_store.dart';

typedef ReferenceCatalog = ({
  Map<String, CredentialRecord> credentialsById,
  List<HostRecord> hosts,
  List<GroupRecord> groups,
  List<SnippetRecord> snippets,
});

/// Validate against authenticated records, then use the same head set as
/// the write precondition. This also protects references from sibling tabs.
class ReferenceWriter {
  const ReferenceWriter(
    this.store, {
    required this.isCurrent,
    required this.revisionOf,
    required this.requireWritable,
    this.beforeWrite,
  });

  final RecordWriteStore store;
  final bool Function() isCurrent;
  final String? Function(String) revisionOf;
  final void Function() requireWritable;
  final Future<void> Function({
    required String recordId,
    required String operation,
  })?
  beforeWrite;

  static void validateCredential(CredentialRecord credential) {
    if (credential.name.trim().isEmpty) {
      throw FormatException(currentL10n.theCredentialNameCantBeEmpty);
    }
    if (credential.username.trim().isEmpty) {
      throw FormatException(currentL10n.theCredentialUserNameCantBe);
    }
    if (credential.kind == AuthKind.password &&
        (credential.secret ?? '').isEmpty) {
      throw FormatException(currentL10n.thePasswordCantBeEmpty);
    }
    if (credential.kind == AuthKind.privateKey &&
        (credential.privateKey ?? '').isEmpty) {
      throw FormatException(currentL10n.thePrivateKeyCantBeEmpty);
    }
  }

  Future<String> saveCredential(CredentialRecord credential) async {
    validateCredential(credential);
    return store.save(
      recordId: credential.id,
      plaintext: credential.toJson(),
      baseRevisionId: revisionOf(credential.id),
    );
  }

  static GroupRecord normalizeGroup(GroupRecord group) => GroupRecord(
    id: group.id,
    name: group.name.trim(),
    color: group.color,
    parentId: group.parentId,
    defaultCredentialId: group.defaultCredentialId,
    manifest: group.manifest,
  );

  Future<({GroupRecord normalized, String revision})> saveGroup(
    GroupRecord input,
  ) async {
    final group = normalizeGroup(input);
    final revision = await _write(
      group.id,
      RecordKind.group,
      plaintext: group.toJson(),
      validate: (catalog) {
        final issue = graph.validateGroup(
          group,
          groups: catalog.groups,
          credentialIds: catalog.credentialsById.keys.toSet(),
        );
        if (issue != null) throw FormatException(issue);
      },
    );
    return (normalized: group, revision: revision!);
  }

  static void validateSnippet(SnippetRecord snippet) {
    if (snippet.title.trim().isEmpty) {
      throw FormatException(currentL10n.theSnippetTitleCantBeEmpty);
    }
    validateSnippetDefinition(snippet);
    if (snippet.executionMode == SnippetExecutionMode.script &&
        snippet.body.trim().isEmpty) {
      throw FormatException(currentL10n.theSnippetCommandCantBeEmpty);
    }
  }

  Future<String> saveSnippet(SnippetRecord snippet) async {
    validateSnippet(snippet);
    final revision = await _write(
      snippet.id,
      RecordKind.snippet,
      plaintext: snippet.toJson(),
      validate: (catalog) {
        for (final parameter in snippet.parameters) {
          if (parameter.type != SnippetParameterType.credentialSecret) continue;
          final credential = catalog.credentialsById[parameter.credentialId];
          if (credential == null ||
              credential.kind != AuthKind.password ||
              (credential.secret ?? '').isEmpty) {
            throw FormatException(
              currentL10n.thePasswordCredentialReferencedBySnippet(
                parameter.name,
              ),
            );
          }
        }
      },
    );

    return revision!;
  }

  Future<void> deleteCredential(String id) async {
    await _write(
      id,
      RecordKind.credential,
      validate: (catalog) => checkCredentialDeletion(id, catalog),
    );
  }

  Future<void> deleteGroup(String id) async {
    await _write(
      id,
      RecordKind.group,
      validate: (catalog) => checkGroupDeletion(id, catalog),
    );
  }

  static void checkCredentialDeletion(String id, ReferenceCatalog catalog) {
    if (!catalog.credentialsById.containsKey(id)) {
      throw FormatException(currentL10n.thisSshCredentialNoLongerExists);
    }
    final groupCount = catalog.groups
        .where((group) => group.defaultCredentialId == id)
        .length;
    final hostCount = catalog.hosts
        .where(
          (host) =>
              host.endpoints.any((endpoint) => endpoint.credentialId == id),
        )
        .length;
    final snippetParameterCount = catalog.snippets
        .expand((snippet) => snippet.parameters)
        .where(
          (parameter) =>
              parameter.type == SnippetParameterType.credentialSecret &&
              parameter.credentialId == id,
        )
        .length;
    if (groupCount > 0 || hostCount > 0 || snippetParameterCount > 0) {
      throw FormatException(
        currentL10n.thisSshCredentialIsStillReferenced(
          groupCount,
          hostCount,
          snippetParameterCount,
        ),
      );
    }
  }

  static void checkGroupDeletion(String id, ReferenceCatalog catalog) {
    if (!catalog.groups.any((group) => group.id == id)) {
      throw FormatException(currentL10n.thisGroupNoLongerExistsOr);
    }
    final hostCount = catalog.hosts.where((host) => host.groupId == id).length;
    final childCount = catalog.groups
        .where((group) => group.id != id && group.parentId == id)
        .length;
    if (hostCount > 0 || childCount > 0) {
      throw FormatException(
        currentL10n.thisGroupIsStillReferencedBy(hostCount, childCount),
      );
    }
  }

  Future<String?> _write(
    String id,
    RecordKind kind, {
    required void Function(ReferenceCatalog) validate,
    Map<String, Object?>? plaintext,
  }) async {
    final deleting = plaintext == null;
    void checkScope() {
      if (!isCurrent()) {
        throw StateError(switch (kind) {
          RecordKind.credential => currentL10n.theVaultWasSwitchedReopenThe2,
          RecordKind.snippet => currentL10n.theVaultWasSwitchedReopenThe5,
          _ => currentL10n.theVaultWasSwitchedReopenThe4,
        });
      }
    }

    final snapshot = await store.snapshot();
    checkScope();
    if (store.unavailableRecordIds.isNotEmpty) {
      throw FormatException(switch (kind) {
        RecordKind.credential => currentL10n.someLocalRecordsCouldntBeVerified4,
        RecordKind.snippet => currentL10n.someLocalRecordsCouldntBeVerified2,
        _ => currentL10n.someLocalRecordsCouldntBeVerified,
      });
    }
    final base = snapshot.headRevisionIds[id];
    if (kind == RecordKind.credential && base == null) {
      throw FormatException(currentL10n.thisSshCredentialNoLongerExists);
    }
    if (base != revisionOf(id) || (deleting && base == null)) {
      throw LocalRecordHeadChangedException(id);
    }
    validate(credentialReferenceCatalog(snapshot.records));
    final operation = deleting
        ? 'delete'
        : base == null
        ? 'create'
        : 'update';
    await beforeWrite?.call(recordId: id, operation: operation);
    checkScope();
    requireWritable();
    if (plaintext == null) {
      await store.delete(
        id,
        kind,
        baseRevisionId: base,
        expectedVaultHeadRevisionIds: snapshot.headRevisionIds,
      );
      return null;
    }
    return store.save(
      recordId: id,
      plaintext: plaintext,
      baseRevisionId: base,
      expectedCachedHeadRevisionId: base,
      expectedVaultHeadRevisionIds: snapshot.headRevisionIds,
    );
  }

  Future<void> rollbackCreate(
    String id,
    RecordKind kind,
    String revision, {
    required void Function() requireScope,
  }) async {
    final snapshot = await store.snapshot();
    requireScope();
    if (store.unavailableRecordIds.isNotEmpty) {
      throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified);
    }
    if (snapshot.headRevisionIds[id] != revision ||
        revisionOf(id) != revision ||
        referencedAfterCreate(
          id,
          kind,
          credentialReferenceCatalog(snapshot.records),
        )) {
      throw LocalRecordHeadChangedException(id);
    }
    requireWritable();
    await store.delete(
      id,
      kind,
      baseRevisionId: revision,
      expectedVaultHeadRevisionIds: snapshot.headRevisionIds,
    );
  }

  /// Import rollback must fail closed on *any* new reference, including
  /// credential IDs on parameters whose type is no longer recognized.
  static bool referencedAfterCreate(
    String id,
    RecordKind kind,
    ReferenceCatalog catalog,
  ) => switch (kind) {
    RecordKind.host => catalog.hosts.any(
      (host) => host.id != id && host.jumpHostId == id,
    ),
    RecordKind.group =>
      catalog.hosts.any((host) => host.groupId == id) ||
          catalog.groups.any((group) => group.id != id && group.parentId == id),
    RecordKind.credential =>
      catalog.hosts.any(
            (host) =>
                host.endpoints.any((endpoint) => endpoint.credentialId == id),
          ) ||
          catalog.groups.any((group) => group.defaultCredentialId == id) ||
          catalog.snippets
              .expand((snippet) => snippet.parameters)
              .any((parameter) => parameter.credentialId == id),
    _ => throw ArgumentError.value(kind, 'kind'),
  };
}
