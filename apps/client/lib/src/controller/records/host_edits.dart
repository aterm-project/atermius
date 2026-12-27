import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../cloud/host_writeback.dart';
import '../../../domain/connection_source.dart';
import '../../../domain/host_references.dart' as host_graph;
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../records/host_record_writer.dart';
import '../../../records/record_write_store.dart';
import '../../../records/reference_writer.dart';
import '../../../ssh/port_forward_rule_change.dart';
import '../../../sync/sync_repository.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import 'record_contracts.dart';

/// Host mutations, reviewed revision checks and credential bindings.
mixin HostEdits on WorkspaceContext implements RecordMutationQueue {
  Future<void> Function()? get beforeHostEditorSaveForTesting;
  Future<void> selectVault(String vaultId);
  @protected
  void requireRecordWriteScope(Object scope);
  @protected
  void refreshTabsForHost(String hostId);
  @protected
  ReferenceWriter referenceWriter(
    String vaultId,
    SyncRepository repository, {
    bool Function()? isCurrentContext,
  });
  Future<void> saveCredential(CredentialRecord credential);
  @protected
  Future<void> projectDeletedRecord(
    String id,
    RecordKind kind,
    String targetVaultId,
    SyncRepository repository,
  );
  Future<void> acknowledgeServerSource(HostRecord host);

  Future<void> saveHost(HostRecord host) =>
      serializeGroupMutation(() => _saveHost(host));

  /// Replays only the fields changed from the caller's Host snapshot onto the
  /// latest authenticated local cache head. This also protects card actions
  /// such as Favorite from overwriting unrelated edits made in another tab.
  ///
  Future<void> saveHostFromEditor({
    required HostRecord original,
    required HostRecord edited,
  }) async {
    await serializeGroupMutation(
      () => commitHostEditorChange(original: original, edited: edited),
    );
    // Choosing Server in this device's editor acknowledges it (I35).
    if (HostConnectionSource.ofHost(edited) == HostConnectionSource.server &&
        HostConnectionSource.ofHost(original) != HostConnectionSource.server) {
      await acknowledgeServerSource(edited);
    }
  }

  @protected
  Future<void> commitHostEditorChange({
    required HostRecord original,
    required HostRecord edited,
  }) async {
    await writeHostEdit(HostEdit(original: original, edited: edited));
  }

  @protected
  Future<bool> writeHostEdit(HostEdit edit) async {
    assertEditsAllowed(requireWritableVault: true);
    final vaultId = activeVault?.id;
    if (vaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    final writer = HostRecordWriter(
      RecordWriteStore(repository),
      requireCurrent: () => _requireHostWriteContext(vaultId, repository),
    );
    final stored = await writer.saveEdit(
      edit,
      catalog: (hosts: hosts, groups: groups, credentials: credentials),
      beforeSave: beforeHostEditorSaveForTesting,
    );
    if (stored == null) return false;
    await _projectSavedHost(stored, vaultId, repository);
    return true;
  }

  void _requireHostWriteContext(String vaultId, SyncRepository repository) {
    if (activeVault?.id != vaultId ||
        !identical(WorkspaceKeys.of(this).repository, repository)) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe);
    }
    assertEditsAllowed(requireWritableVault: true);
  }

  @override
  HostWritebackScope? get hostWritebackScope {
    final vaultId = activeVault?.id;
    final accountId = session?.accountId;
    final deviceId = identity?.deviceId;
    if (workspaceDisposed ||
        workspaceLocked ||
        vaultId == null ||
        accountId == null ||
        deviceId == null) {
      return null;
    }
    return (
      vaultId: vaultId,
      token: (
        authScopeToken,
        vaultSelectionToken,
        accountId,
        deviceId,
        lockedReceive.generation,
      ),
    );
  }

  /// Saves an edited Host only if its encrypted revision still matches the
  /// revision the caller reviewed. Bulk import and refresh previews use this
  /// to avoid applying stale decisions after another device or editor changed
  /// the Host.
  @override
  Future<void> saveHostAtRevision(
    HostRecord host, {
    required String expectedRevisionId,
    bool Function()? isCurrentContext,
  }) => serializeGroupMutation(() {
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    return _saveHost(
      host,
      expectedRevisionId: expectedRevisionId,
      isCurrentContext: isCurrentContext,
    );
  });

  /// Selects [vaultId] for an operation scoped to it. Returns the resulting
  /// [vaultSelectionToken] only if the Vault is selected by this request (or
  /// already was) and no newer selection request superseded it; else null.
  Future<Object?> selectVaultForOperation(String vaultId) async {
    final auth = authScopeToken;
    if (activeVault?.id == vaultId &&
        WorkspaceKeys.of(this).repository?.vaultId == vaultId) {
      return vaultSelectionToken;
    }
    final selecting = selectVault(vaultId);
    // selectVault claims its request generation synchronously.
    final request = selectionRequestGeneration;
    await selecting;
    if (authScopeToken != auth ||
        request != selectionRequestGeneration ||
        activeVault?.id != vaultId ||
        WorkspaceKeys.of(this).repository?.vaultId != vaultId) {
      return null;
    }
    return vaultSelectionToken;
  }

  /// Completes once no Vault membership refresh is running (a realtime
  /// membership hint may start one at any time, during which local edits are
  /// refused). Refresh failures propagate. Callers must re-verify their own
  /// scope afterwards.
  Future<void> waitForMembershipRefresh() async {
    while (membershipRefreshActive || membershipRefreshFuture != null) {
      final refresh = membershipRefreshFuture;
      if (refresh != null) {
        await refresh;
      } else {
        // The active flag is set immediately before its Future is published.
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }
  }

  /// Opaque identity of the open Vault repository. Equal (identical) values
  /// mean the same account, Vault and repository lifetime; a Vault switch,
  /// lock, sign-out or repository rebuild produces a different value.
  Object? get recordWriteScope => WorkspaceKeys.of(this).repository;

  /// Creates a NEW Host only while [scope] is still the open repository. The
  /// scope is checked inside the mutation queue (after earlier queued writes
  /// finish) and again after the write; returns the created revision.
  Future<String> createHostInScope(HostRecord host, {required Object scope}) =>
      serializeGroupMutation(() async {
        requireRecordWriteScope(scope);
        if (revisionIds.containsKey(host.id) ||
            hosts.any((candidate) => candidate.id == host.id)) {
          throw FormatException(currentL10n.thisHostChangedAfterThePreview);
        }
        await _saveHost(host, expectedWriteScope: scope);
        requireRecordWriteScope(scope);
        final revision = revisionIds[host.id];
        if (revision == null) {
          throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
        }
        return revision;
      });

  /// Creates a NEW Credential only while [scope] is still the open repository
  /// (checked inside the mutation queue and after the write).
  Future<String> createCredentialInScope(
    CredentialRecord credential, {
    required Object scope,
  }) => serializeGroupMutation(() async {
    requireRecordWriteScope(scope);
    if (revisionIds.containsKey(credential.id) ||
        credentials.any((candidate) => candidate.id == credential.id)) {
      throw FormatException(currentL10n.thisHostChangedAfterThePreview);
    }
    await saveCredential(credential);
    requireRecordWriteScope(scope);
    final revision = revisionIds[credential.id];
    if (revision == null) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    return revision;
  });

  /// Whether [recordId] has an active authenticated head in [scope]; used to
  /// prove whether a failed create reached storage. Runs inside the queue.
  Future<bool> recordExistsInScope(String recordId, {required Object scope}) =>
      serializeGroupMutation(() async {
        requireRecordWriteScope(scope);
        final row = await requireRepository().loadRecord(recordId);
        requireRecordWriteScope(scope);
        return row != null;
      });

  /// Compensating delete for a Host, Group or Credential this client just
  /// created. It runs
  /// inside the mutation queue, only in [scope], and only while the record's
  /// authenticated head is still exactly [revisionId] and nothing references
  /// it. Otherwise it throws and leaves the record untouched.
  Future<void> deleteCreatedRecordAtRevision({
    required String recordId,
    required RecordKind kind,
    required String revisionId,
    required Object scope,
  }) => serializeGroupMutation(() async {
    if (kind != RecordKind.host &&
        kind != RecordKind.group &&
        kind != RecordKind.credential) {
      throw ArgumentError.value(kind, 'kind');
    }
    requireRecordWriteScope(scope);
    final repository = requireRepository();
    final vaultId = activeVault!.id;
    await referenceWriter(vaultId, repository).rollbackCreate(
      recordId,
      kind,
      revisionId,
      requireScope: () => requireRecordWriteScope(scope),
    );
    await projectDeletedRecord(recordId, kind, vaultId, repository);
  });

  /// Simulates a Vault/repository switch in controller tests.
  @visibleForTesting
  void replaceRecordScopeForTesting({
    required SyncRepository? repository,
    required VaultDescriptor? vault,
  }) {
    WorkspaceKeys.of(this).repository = repository;
    activeVault = vault;
  }

  void _requirePortForwardScope(Object scope) {
    if (!identical(WorkspaceKeys.of(this).repository, scope) ||
        activeVault?.canWrite != true) {
      throw StateError(currentL10n.theVaultChangedReopenPortForwarding);
    }
  }

  /// Applies ONE forwarding rule change (see [applySshPortForwardRuleChange])
  /// to the Host as it is inside the mutation queue: the [scope] (a captured
  /// [recordWriteScope]) is checked there, after earlier queued writes, the
  /// rule is compared with [expected], and the write is a CAS on the Host
  /// revision read at that moment. Unrelated rules and Host fields stay as
  /// currently saved; a stale edit throws [SshPortForwardRuleConflict].
  Future<void> updateHostPortForwardRuleInScope({
    required String hostId,
    SshPortForwardProfile? expected,
    SshPortForwardProfile? replacement,
    required Object scope,
  }) async {
    await serializeGroupMutation(() async {
      _requirePortForwardScope(scope);
      // Port forwards belong to the SSH endpoint, whatever the default is.
      final host = savedHostView(hostId, HostProtocol.ssh);
      if (host == null) {
        throw StateError(currentL10n.theHostNoLongerExistsResync);
      }
      final next = applySshPortForwardRuleChange(
        host.portForwardProfiles,
        expected: expected,
        replacement: replacement,
      );
      await _saveHost(
        host.copyWith(portForwardProfiles: next),
        expectedRevisionId: revisionIds[host.id],
        expectedWriteScope: scope,
      );
    });
    // A scope switch can finish while the encrypted write is in flight.
    // Never project that old result into another workspace's live tabs.
    _requirePortForwardScope(scope);
    refreshTabsForHost(hostId);
  }

  Future<void> saveHostPortForwardProfiles({
    required String hostId,
    required List<SshPortForwardProfile> profiles,
  }) async {
    final host = savedHostView(hostId, HostProtocol.ssh);
    if (host == null) throw StateError(currentL10n.theHostNoLongerExistsResync);
    await saveHost(host.copyWith(portForwardProfiles: profiles));
    refreshTabsForHost(hostId);
  }

  /// The saved Host [hostId] as its view for [protocol] (same id; the
  /// protocol's port, username and login on top). Null when no such Host is
  /// saved in the open scope, or when it no longer offers [protocol].
  HostRecord? savedHostView(String hostId, HostProtocol protocol) => hosts
      .where((candidate) => candidate.id == hostId)
      .firstOrNull
      ?.tryForProtocol(protocol);

  /// [held] as it is saved now, for the protocol it was used with: the
  /// saved record re-projected with `tryForProtocol(held.protocol)`. Null
  /// when the Host is gone or no longer offers that protocol.
  @override
  HostRecord? savedHostFor(HostRecord held) =>
      savedHostView(held.id, held.protocol);

  Future<void> _saveHost(
    HostRecord host, {
    bool Function()? isCurrentContext,
    String? expectedRevisionId,
    Object? expectedWriteScope,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    void ensureWriteScope() {
      if (expectedWriteScope != null &&
          (!identical(WorkspaceKeys.of(this).repository, expectedWriteScope) ||
              activeVault?.canWrite != true)) {
        throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
      }
    }

    ensureWriteScope();
    if (expectedRevisionId != null &&
        (revisionIds[host.id] != expectedRevisionId ||
            !hosts.any((candidate) => candidate.id == host.id))) {
      throw FormatException(currentL10n.thisHostChangedAfterThePreview);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    final writer = HostRecordWriter(
      RecordWriteStore(repository),
      requireCurrent: () {
        ensureWriteScope();
        _requireHostWriteContext(targetVaultId, repository);
      },
    );
    final stored = await writer.save(
      host,
      currentRevision: () => revisionIds[host.id],
      expectedRevisionId: expectedRevisionId,
      isCurrentContext: isCurrentContext,
    );
    ensureWriteScope();
    await _projectSavedHost(stored, targetVaultId, repository);
  }

  Future<void> _projectSavedHost(
    HostRecord stored,
    String targetVaultId,
    SyncRepository repository,
  ) async {
    if (activeVault?.id != targetVaultId) return;
    if (!identical(WorkspaceKeys.of(this).repository, repository)) {
      await reloadRecords();
      return;
    }
    // Discard any record snapshot that started before this encrypted write;
    // its late result must not erase the newly saved Host from the UI.
    recordsLoadGeneration++;
    revisionIds[stored.id] = stored.revisionId!;
    final index = hosts.indexWhere((item) => item.id == stored.id);
    if (index < 0) {
      hosts.add(stored);
    } else {
      hosts[index] = stored;
    }
    hosts.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    rebuildJumpHostRouteIssues();
    rebuildHostGroupReferenceIssues();
    // The fast edit path updates the projection without reloadRecords().
    // Refresh the directory even if no network sync can run before restart.
    unawaited(cacheOfflineHosts());
    automaticSync.scheduleEdit();
    notifyListeners();
    try {
      await refreshSyncStatus(keepStatus: syncing || snapshotRecoveryActive);
    } catch (_) {
      // The encrypted record and outbox entry are already durable. A derived
      // status refresh must not hide the saved Host or suppress its sync.
    }
  }

  String? validateHostReferences(HostRecord host) {
    return host_graph.validateHost(
      host,
      hosts: hosts,
      groups: groups,
      credentials: credentials,
    );
  }
}
