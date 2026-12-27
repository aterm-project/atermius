import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../archive/portable_vault_archive.dart';
import '../../../attachments/attachment_file_saver.dart';
import '../../../l10n/l10n.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

bool _sameArchiveBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var index = 0; index < left.length; index++) {
    difference |= left[index] ^ right[index];
  }
  return difference == 0;
}

/// Stages, imports and exports portable archives within a pinned Vault.
mixin PortableArchives on WorkspaceContext {
  String? archiveProgress;

  String? archiveFailurePhase;

  void _beginArchiveOperation() {
    archiveBusy = true;
    archiveOperationDrained = Completer<void>();
  }

  void _endArchiveOperation() {
    archiveBusy = false;
    final drained = archiveOperationDrained;
    archiveOperationDrained = null;
    if (drained != null && !drained.isCompleted) drained.complete();
  }

  VaultArchiveContext _currentArchiveContext() {
    final vault = activeVault;
    final device = identity;
    final profile = account;
    final info = instance;
    if (vault == null || device == null || profile == null || info == null) {
      throw StateError(currentL10n.signInAndUnlockTheTarget);
    }
    return VaultArchiveContext(
      instanceId: info.instanceId,
      serverSpaceId: info.serverSpaceId,
      accountId: profile.accountId,
      device: device,
      vault: vault,
      epochKeysByVersion:
          WorkspaceKeys.of(this).vaults.byVersion[vault.id] ??
          const <String, Uint8List>{},
    );
  }

  PortableVaultArchiveService _portableArchiveService() =>
      PortableVaultArchiveService(
        sodium: sodium,
        api: requireApi(),
        database: database,
        crypto: crypto,
      );

  Future<bool> exportPortableVaultArchive(String exportPassword) async {
    if (archiveBusy ||
        syncing ||
        snapshotRecoveryActive ||
        membershipRefreshActive ||
        vaultMembershipChangeActive) {
      throw StateError(currentL10n.waitForTheCurrentSyncOr);
    }
    final current = pinWorkspaceScope();
    _beginArchiveOperation();
    archiveFailurePhase = null;
    archiveProgress = currentL10n.preparingExport;
    notifyListeners();
    Uint8List? bytes;
    try {
      final context = _currentArchiveContext();
      bytes = await _portableArchiveService().exportArchive(
        context: context,
        exportPassword: exportPassword,
        onProgress: (value) {
          if (!current()) return;
          archiveProgress = value;
          notifyListeners();
        },
      );
      if (!current()) return false;
      return await saveAttachmentFile(
        fileName: 'atermius-${context.vault.id}.atvlt',
        mediaType: 'application/octet-stream',
        bytes: bytes,
      );
    } catch (error) {
      if (current()) errorMessage = friendlyError(error);
      rethrow;
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
      _endArchiveOperation();
      archiveProgress = null;
      if (current()) notifyListeners();
    }
  }

  Future<StagedVaultArchive> stagePortableVaultArchive({
    required Uint8List container,
    required String exportPassword,
  }) async {
    if (archiveBusy ||
        syncing ||
        snapshotRecoveryActive ||
        membershipRefreshActive ||
        vaultMembershipChangeActive) {
      throw StateError(currentL10n.waitForTheCurrentSyncOr);
    }
    final current = pinWorkspaceScope();
    _beginArchiveOperation();
    archiveFailurePhase = null;
    archiveProgress = currentL10n.preparingVerification;
    var lastArchivePhase = archiveProgress!;
    notifyListeners();
    try {
      final staged = await _portableArchiveService().stageImport(
        container: container,
        exportPassword: exportPassword,
        target: _currentArchiveContext(),
        onProgress: (value) {
          if (!current()) return;
          lastArchivePhase = value;
          archiveProgress = value;
          notifyListeners();
        },
      );
      if (!current()) {
        staged.dispose();
        throw StateError(currentL10n.theArchiveNoLongerCorrespondsTo);
      }
      return staged;
    } catch (error) {
      if (current()) archiveFailurePhase = lastArchivePhase;
      if (current()) errorMessage = friendlyError(error);
      rethrow;
    } finally {
      _endArchiveOperation();
      archiveProgress = null;
      if (current()) notifyListeners();
    }
  }

  Future<void> applyPortableVaultArchive(StagedVaultArchive staged) async {
    final vault = activeVault;
    if (workspaceDisposed ||
        workspaceLocked ||
        vault == null ||
        staged.vaultId != vault.id ||
        staged.serverSpaceId != instance?.serverSpaceId) {
      staged.dispose();
      throw StateError(currentL10n.theArchiveNoLongerCorrespondsTo);
    }
    if (archiveBusy ||
        syncing ||
        snapshotRecoveryActive ||
        membershipRefreshActive ||
        vaultMembershipChangeActive) {
      staged.dispose();
      throw StateError(currentL10n.waitForTheCurrentSyncOr);
    }
    final keys = WorkspaceKeys.of(this).vaults.byVersion
        .putIfAbsent(vault.id, () => {});
    for (final entry in staged.epochKeysByVersion.entries) {
      final existing = keys[entry.key];
      if (existing != null && !_sameArchiveBytes(existing, entry.value)) {
        staged.dispose();
        throw StateError(currentL10n.theKeyKeyInTheArchive(entry.key));
      }
    }
    final currentLogin = pinUnlockedSession();
    final current = pinWorkspaceScope();
    _beginArchiveOperation();
    archiveProgress = currentL10n.uploadMissingEncryptedObjectsAndRestore;
    automaticSync.stop();
    try {
      final service = _portableArchiveService();
      final instanceId = requireRepository().instanceId;
      notifyListeners();
      if (!current()) {
        throw StateError(currentL10n.theArchiveNoLongerCorrespondsTo);
      }
      await service.applyStage(staged, instanceId: instanceId);
      // The transaction belongs to its Vault even after the user selects a
      // different one. Never put keys into a detached or replaced key map.
      if (!currentLogin() ||
          !identical(WorkspaceKeys.of(this).vaults.byVersion[vault.id], keys)) {
        return;
      }
      mergeArchiveEpochKeys(current: keys, imported: staged.epochKeysByVersion);
      final activeKeyName =
          '${vault.activeKeyEpoch}:${vault.membershipVersion}';
      final currentKey =
          keys[activeKeyName] ??
          keys.entries
              .where(
                (entry) => entry.key.startsWith('${vault.activeKeyEpoch}:'),
              )
              .map((entry) => entry.value)
              .firstOrNull;
      if (currentKey != null) {
        WorkspaceKeys.of(this).vaults.active
            .putIfAbsent(vault.id, () => Uint8List.fromList(currentKey));
      }
      if (!current()) return;
      await buildRepository();
      if (!current()) return;
      await reloadRecords();
      if (!current()) return;
      await refreshSyncStatus();
      if (!current()) return;
      showNotice(currentL10n.theArchiveWasVerifiedAndRestored);
    } catch (error) {
      if (current()) errorMessage = friendlyError(error);
      rethrow;
    } finally {
      staged.dispose();
      _endArchiveOperation();
      archiveProgress = null;
      // Polling is owned by the login, independently of the selected Vault.
      if (currentLogin()) {
        automaticSync.start();
        notifyListeners();
      }
    }
  }
}
