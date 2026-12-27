import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../attachments/host_attachment_service.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/models.dart';
import '../../../domain/record_redaction.dart';
import '../../../l10n/l10n.dart';
import '../../../records/host_record_writer.dart';
import '../../../records/recycle_bin.dart';
import '../../../records/version_restore.dart';
import '../../../sync/locked_sync_receiver.dart';
import '../../../sync/sync_repository.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import 'record_contracts.dart';

/// Version restore, recycle bin and purge decisions.
mixin RevisionHistory on WorkspaceContext implements RecordMutationQueue {
  List<Map<String, dynamic>> get devices;
  List<Map<String, dynamic>> get vaultDeviceRows;
  @protected
  Future<bool> writeHostEdit(HostEdit edit);
  @protected
  HostAttachmentService createHostAttachmentService();
  @protected
  Future<void> publishClientRedactionCapability({
    required ApiClient client,
    required InstanceInfo currentInstance,
    required String currentAccountId,
    required DeviceIdentity currentIdentity,
    bool force = false,
  });
  Future<void> saveCredential(CredentialRecord credential);
  Future<void> saveGroup(
    GroupRecord group, {
    bool Function()? isCurrentContext,
  });
  Future<void> saveSnippet(SnippetRecord snippet);
  @protected
  Future<void> receiveWhileLocked({required bool background});

  Future<List<RecycleBinRecord>> loadRecycleBin() async {
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    if (repository.vaultId != targetVaultId) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    return repository.loadRecycleBin();
  }

  /// Whether records of this workspace have a server-side version history.
  bool get recordHistorySupported =>
      WorkspaceKeys.of(this).repository != null && activeVault != null;

  /// The versions the server keeps for one record, newest first. Entries the
  /// repository could not verify carry no content.
  Future<RecordHistory> loadRecordHistory(String recordId) async {
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    if (repository.vaultId != targetVaultId) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    final history = await repository.loadRecordHistory(recordId);
    await _learnRecordHistoryDeviceNames(targetVaultId, history);
    return history;
  }

  /// Names of devices seen in a record's history, kept apart from the Devices
  /// page state so opening a history never disturbs that page.
  @protected
  final Map<String, String> recordHistoryDeviceNames = {};

  /// The device lists are otherwise loaded only by the Devices page. Fetch
  /// them when a history names a device this session has not seen, so the
  /// version is attributed by name instead of by ID. Best effort: on failure
  /// the dialog falls back to the node ID.
  Future<void> _learnRecordHistoryDeviceNames(
    String vaultId,
    RecordHistory history,
  ) async {
    final unknown = history.entries
        .map((entry) => entry.deviceId)
        .whereType<String>()
        .where(
          (deviceId) =>
              deviceId != identity?.deviceId &&
              deviceDisplayName(deviceId) == null,
        )
        .toSet();
    if (unknown.isEmpty) return;
    final client = api;
    final auth = session;
    if (client == null || auth == null) return;
    void remember(List<Map<String, dynamic>> rows) {
      if (!identical(api, client) || session?.accountId != auth.accountId) {
        return;
      }
      for (final row in rows) {
        final deviceId = row['device_id'];
        final name = row['name'];
        if (deviceId is String && name is String && name.trim().isNotEmpty) {
          recordHistoryDeviceNames[deviceId] = name.trim();
        }
      }
    }

    try {
      remember(await client.devices());
      if (unknown.every(recordHistoryDeviceNames.containsKey)) return;
      remember(await client.vaultDevices(vaultId));
    } catch (_) {
      // The node ID stays visible; the history itself loaded fine.
    }
  }

  /// How many versions the server keeps per record, when it says so.
  int? get recordHistoryLimit => instance?.recordHistoryLimit;

  /// Display name of a device ("node") known from the account's device list
  /// or the current Vault's device directory; null when unknown.
  String? deviceDisplayName(String deviceId) {
    for (final device in [...devices, ...vaultDeviceRows]) {
      if (device['device_id'] != deviceId) continue;
      final activity = device['activity'];
      final activityName = activity is Map
          ? (activity['device_name'] as String?)?.trim()
          : null;
      final name = (device['name'] as String?)?.trim();
      if (name != null && name.isNotEmpty && name != 'Atermius') {
        return name;
      }
      if (activityName != null && activityName.isNotEmpty) {
        return activityName;
      }
      if (name != null && name.isNotEmpty) {
        return name;
      }
    }
    return recordHistoryDeviceNames[deviceId];
  }

  /// What restoring [version] would do, asked before the user confirms.
  /// Nothing is saved.
  Future<RecordRestoreOutcome> planRecordVersionRestore({
    required String recordId,
    required RecordHistoryEntry version,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    return _versionRestore().run(recordId, version);
  }

  VersionRestore _versionRestore() => VersionRestore(
    hosts: hosts,
    credentials: credentials,
    groups: groups,
    snippets: snippets,
    objectsAvailable: (version, alreadyReferenced) {
      final vaultId = activeVault?.id;
      if (vaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
      return createHostAttachmentService().attachmentObjectsAvailable(
        vaultId: vaultId,
        version: version,
        alreadyReferenced: alreadyReferenced,
      );
    },
  );

  /// Saves the content of an older, verified version as a new update on top
  /// of the current head, through the same save path as an edit. The restore
  /// is therefore itself a new history entry and nothing is removed.
  ///
  /// Every field the history can list as changed is restored, a Host's
  /// colour and port forwards included. A Host's attachments are restored
  /// with it when the server still has every object they reference;
  /// otherwise the fields are restored and the current attachments stay.
  /// When the result would equal the current version, nothing is written.
  /// The outcome says which happened.
  Future<RecordRestoreOutcome> restoreRecordVersion({
    required String recordId,
    required RecordHistoryEntry version,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final vaultId = activeVault?.id;
    final repository = WorkspaceKeys.of(this).repository;
    return _versionRestore().run(
      recordId,
      version,
      writes: (
        host: (edit) async {
          final changed = await serializeGroupMutation(() {
            // The attachment probe and queue may both outlive this Vault.
            if (activeVault?.id != vaultId ||
                !identical(WorkspaceKeys.of(this).repository, repository)) {
              throw StateError(currentL10n.theVaultWasSwitchedReopenThe);
            }
            return writeHostEdit(edit);
          });
          if (!changed) return false;
          final saved = hosts.where((host) => host.id == recordId).firstOrNull;
          if (edit.restoreAttachments &&
              saved != null &&
              vaultId != null &&
              activeVault?.id == vaultId &&
              identical(WorkspaceKeys.of(this).repository, repository)) {
            try {
              await createHostAttachmentService()
                  .discardTransfersDroppedByRestore(
                    vaultId: vaultId,
                    previous: edit.original,
                    restored: saved,
                  );
            } on FormatException {
              // A malformed previous manifest has no tasks to resolve.
            }
            // A transfer task may have held back the first sync attempt.
            automaticSync.scheduleEdit();
          }
          return true;
        },
        credential: saveCredential,
        group: saveGroup,
        snippet: saveSnippet,
      ),
    );
  }

  /// Changes future-purge consent for exactly the selected tombstone.
  /// Vault owners can opt in; bounded Maintenance may purge an opted-in
  /// tombstone after its restore deadline and required checks.
  Future<void> setRecycleBinRecordAutomaticPurge(
    RecycleBinRecord entry, {
    required bool enabled,
  }) => serializeGroupMutation(() async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVault = RecycleBinPolicy.requireOwner(
      activeVault,
      purge: false,
    );

    final repository = requireRepository();
    if (repository.vaultId != targetVault.id) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    final currentClient = api;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null ||
        currentClient == null) {
      throw StateError(currentL10n.signInAndUnlockTheTarget);
    }

    await repository.setRecycleBinRecordAutomaticPurge(entry, enabled: enabled);
    if (activeVault?.id != targetVault.id ||
        !identical(WorkspaceKeys.of(this).repository, repository) ||
        !identical(api, currentClient) ||
        !identical(identity, currentIdentity) ||
        account?.accountId != currentAccount.accountId ||
        !identical(instance, currentInstance)) {
      throw StateError(currentL10n.theVaultOrSignInSession);
    }
    notifyListeners();
  });

  Future<RecordRedactionProof> purgeRecycleBinRecord(
    RecycleBinRecord entry,
  ) => serializeGroupMutation(() async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVault = RecycleBinPolicy.requireOwner(activeVault, purge: true);
    RecycleBinPolicy.requireDue(entry.restoreUntil, now: DateTime.now());

    final repository = requireRepository();
    if (repository.vaultId != targetVault.id) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    final currentClient = api;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null ||
        currentClient == null) {
      throw StateError(currentL10n.signInAndUnlockTheTarget);
    }
    if (currentInstance.capabilities.contains(
      'device_redaction_capability_reports',
    )) {
      // Purge compatibility is a hard precondition. Unlike best-effort sync
      // discovery, a failed signed report publication must stop this request.
      await publishClientRedactionCapability(
        client: currentClient,
        currentInstance: currentInstance,
        currentAccountId: currentAccount.accountId,
        currentIdentity: currentIdentity,
      );
    }
    if (activeVault?.id != targetVault.id ||
        !identical(WorkspaceKeys.of(this).repository, repository) ||
        !identical(api, currentClient) ||
        !identical(identity, currentIdentity)) {
      throw StateError(currentL10n.theVaultOrSignInSession);
    }

    final proof = await repository.purgeRecycleBinRecord(entry);
    if (activeVault?.id != targetVault.id ||
        !identical(WorkspaceKeys.of(this).repository, repository)) {
      return proof;
    }
    await reloadRecords();
    if (activeVault?.id != targetVault.id ||
        !identical(WorkspaceKeys.of(this).repository, repository)) {
      return proof;
    }

    // The repository has already verified and atomically applied the proof.
    // A normal sync pulls the redaction marker and commits its cursor before
    // attempting any remaining outbox push. If catch-up is unavailable, the
    // queued sync retries under the same pull-before-push rule.
    automaticSync.scheduleEdit();
    try {
      await synchronize(suppressSuccessNotice: true);
    } catch (_) {
      showNotice(currentL10n.theRecordWasClearedFromThis);
    }
    if (activeVault?.id == targetVault.id &&
        identical(WorkspaceKeys.of(this).repository, repository)) {
      notifyListeners();
    }
    return proof;
  });

  Future<void> restoreRecycleBinRecord(RecycleBinRecord entry) =>
      serializeGroupMutation(() async {
        assertEditsAllowed(requireWritableVault: true);
        final targetVaultId = activeVault?.id;
        if (targetVaultId == null) {
          throw StateError(currentL10n.chooseAVaultFirst);
        }
        final repository = requireRepository();
        if (repository.vaultId != targetVaultId) {
          throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
        }
        await RecycleBinPolicy.restore(repository, entry);
        if (activeVault?.id != targetVaultId ||
            !identical(WorkspaceKeys.of(this).repository, repository)) {
          return;
        }
        await reloadRecords();
        if (activeVault?.id != targetVaultId ||
            !identical(WorkspaceKeys.of(this).repository, repository)) {
          return;
        }
        showNotice(currentL10n.restoreIsEncryptedLocallyAndWaiting);
        automaticSync.scheduleEdit();
        try {
          await synchronize(suppressSuccessNotice: true);
        } on ApiException catch (error) {
          if (error.code == 'RECORD_RESTORE_EXPIRED') {
            await reloadRecords();
            rethrow;
          }
          showNotice(currentL10n.restoreIsSafelyQueuedOnThis);
        } catch (_) {
          showNotice(currentL10n.restoreIsSafelyQueuedOnThis);
        }
        try {
          await refreshSyncStatus();
        } catch (_) {
          showNotice(currentL10n.restoreIsEncryptedAndQueuedOn);
        }
        if (activeVault?.id == targetVaultId &&
            identical(WorkspaceKeys.of(this).repository, repository)) {
          notifyListeners();
        }
      });

  LockedSyncReceiver? get lockedSyncReceiverForTesting =>
      lockedReceive.receiver;

  @visibleForTesting
  Future<void> receiveWhileLockedForTesting() =>
      receiveWhileLocked(background: true);
}
