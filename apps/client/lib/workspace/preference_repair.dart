import 'package:flutter/foundation.dart' show VoidCallback, mapEquals;

import '../domain/vault_preference.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';
import 'preference_state.dart';

/// A single repair runs against a captured repository and selection. Sync is
/// still scheduled by the workspace, so a repair joins any active transfer.
class PreferenceRepair {
  PreferenceRepair({
    required this.repository,
    required this.preferences,
    required this.revisions,
    required this.isCurrent,
    required this.syncAndVerify,
    required this.isIdle,
    required this.onChanged,
    required this.onNotice,
  });

  final SyncRepository repository;
  final WorkspacePreferences preferences;
  final Map<String, String> revisions;
  final bool Function() isCurrent;
  final Future<void> Function() syncAndVerify;
  final bool Function() isIdle;
  final VoidCallback onChanged;
  final void Function(String) onNotice;

  void _checkScope() {
    if (!isCurrent()) {
      throw StateError(currentL10n.theVaultWasSwitchedThePreference);
    }
  }

  Future<Iterable<PendingDefaultPreferenceRepair>> _markers(
    WorkspaceSetting setting,
  ) async {
    final pending = await repository.unconfirmedPreferenceRepairs();
    _checkScope();
    return pending.where(setting.matchesMarker);
  }

  // A push can follow a pull. One extra pass lets the cursor catch up to
  // acknowledged tombstones before the remaining candidates are inspected.
  Future<void> _confirm(
    WorkspaceSetting setting, {
    required String pendingError,
  }) async {
    for (var pass = 0; pass < 2; pass++) {
      _checkScope();
      await syncAndVerify();
      _checkScope();
      final remaining = await _markers(setting);
      if (remaining.isEmpty) return;
    }
    throw StateError(pendingError);
  }

  Map<String, (String, String?)> _versions(
    Iterable<VaultPreferenceRecord> candidates,
  ) => {
    for (final item in candidates)
      item.id: (item.value, revisions[item.id] ?? item.revisionId),
  };

  Future<void> repair(WorkspaceSetting setting, String retainedId) async {
    _checkScope();
    final state = preferences.conflict(setting);
    final label = setting.label;
    if (preferences.repairing) {
      throw StateError(currentL10n.aPreferenceRepairIsInProgress);
    }
    if (!state.repairRequired) {
      throw StateError(currentL10n.thereAreNoPendingLabelPreference(label));
    }
    if (preferences.hasUnsupportedRecords) {
      throw StateError(
        currentL10n.thisVaultContainsUnsupportedPreferenceRecords,
      );
    }
    if (preferences.scanFailed || state.verificationBlocked) {
      throw StateError(currentL10n.thePreferenceRepairStateCantBe2);
    }
    final selected = state.candidates
        .where((c) => c.id == retainedId)
        .firstOrNull;
    if (selected == null) {
      throw StateError(currentL10n.chooseALabelPreferenceFromThe(label));
    }
    if (state.retainedRecordId != null &&
        state.retainedRecordId != retainedId) {
      throw StateError(currentL10n.anExistingRepairTombstoneAlreadySpecifies);
    }
    final original = _versions(state.candidates);
    state.repairBusy = true;
    state.retainedRecordId = retainedId;
    try {
      onChanged();
      _checkScope();
      final outstanding = await _markers(setting);
      if (outstanding.any((m) => m.retainedRecordId != retainedId)) {
        throw StateError(currentL10n.theRecordRetainedByAnExisting);
      }
      await _confirm(
        setting,
        pendingError: currentL10n.theRepairTombstoneHasntBeenConfirmed,
      );
      _checkScope();
      final current = preferences.matching(setting);
      if (!mapEquals(original, _versions(current))) {
        throw StateError(currentL10n.theConflictCandidatesOrVersionsChanged);
      }
      if (!current.any(
        (item) => item.id == retainedId && item.value == selected.value,
      )) {
        throw StateError(currentL10n.theSelectedRetainedRecordChangedCheck);
      }
      for (final candidate in current) {
        if (candidate.revisionId == null ||
            candidate.revisionId != revisions[candidate.id]) {
          throw StateError(currentL10n.theCandidateRecordIsMissingA);
        }
      }
      if (current.length > 1) {
        for (final candidate in current) {
          if (candidate.id == retainedId) continue;
          _checkScope();
          await repository.saveRecord(
            recordId: candidate.id,
            baseRevisionId: candidate.revisionId,
            operation: 'delete',
            plaintext: {
              'id': candidate.id,
              'type': 'preference',
              'deleted': true,
              'preference_conflict_repair': {
                'version': 1,
                'kind': 'duplicate_preference_tuple',
                'scope': VaultPreferenceRecord.workspaceScope,
                'key': setting.key,
                'platform_family': VaultPreferenceRecord.allPlatforms,
                'retained_record_id': retainedId,
              },
            },
          );
        }
        await _confirm(
          setting,
          pendingError: currentL10n.theDeletionTombstoneIsStillWaiting,
        );
        _checkScope();
        final pending = await repository.database.countPending(
          repository.vaultId,
          instanceId: repository.instanceId,
          serverSpaceId: repository.serverSpaceId,
        );
        _checkScope();
        final retained = preferences.single(setting);
        if (retained == null ||
            retained.id != retainedId ||
            retained.value != selected.value ||
            retained.revisionId == null ||
            retained.revisionId != revisions[retainedId] ||
            pending != 0 ||
            !isIdle()) {
          throw StateError(currentL10n.theServerHasntConfirmedThatOnly(label));
        }
      }
      preferences.resolved(setting);
      onNotice(
        current.length == 1
            ? currentL10n.theLabelPreferenceConflictWasConfirmed(label)
            : currentL10n.theLabelPreferenceConflictWasRepaired(label),
      );
    } catch (_) {
      if (isCurrent()) {
        state.requireRepair(repository.verifiedServerViewRevision);
        preferences.refreshError();
      }
      rethrow;
    } finally {
      state.repairBusy = false;
      if (isCurrent()) onChanged();
    }
  }
}
