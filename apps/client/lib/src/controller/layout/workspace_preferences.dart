import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../crypto/host_attachment_crypto.dart';
import '../../../domain/open_workspace_snapshot.dart';
import '../../../domain/vault_preference.dart';
import '../../../domain/vault_wallpaper.dart';
import '../../../domain/window_combination.dart';
import '../../../l10n/l10n.dart';
import '../../../platform/server_hosted.dart';
import '../../../sync/sync_repository.dart';
import '../../../workspace/preference_repair.dart';
import '../../../workspace/preference_state.dart';
import '../../../workspace/preference_writes.dart';
import '../../../workspace/preference_writes_scope.dart';
import '../../../workspace/workspace_wallpaper.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Workspace preference updates, wallpaper, conflict repair and snapshots.
mixin WorkspaceSettings on WorkspaceContext {
  Future<int> refreshPendingCountForVault(String vaultId);

  PreferenceConflict get _defaultSectionConflictState =>
      preferenceState.conflict(WorkspaceSetting.section);

  List<VaultPreferenceRecord> get defaultSectionConflictCandidates =>
      _defaultSectionConflictState.candidates;

  PreferenceConflict get _terminalFontSizeConflictState =>
      preferenceState.conflict(WorkspaceSetting.fontSize);

  List<VaultPreferenceRecord> get terminalFontSizeConflictCandidates =>
      _terminalFontSizeConflictState.candidates;

  PreferenceConflict get _terminalThemeConflictState =>
      preferenceState.conflict(WorkspaceSetting.theme);

  List<VaultPreferenceRecord> get terminalThemeConflictCandidates =>
      _terminalThemeConflictState.candidates;

  PreferenceConflict get _terminalShortcutsConflictState =>
      preferenceState.conflict(WorkspaceSetting.shortcuts);

  List<VaultPreferenceRecord> get terminalShortcutsConflictCandidates =>
      _terminalShortcutsConflictState.candidates;

  bool get hasDefaultSectionPreferenceConflict =>
      _defaultSectionConflictState.repairRequired;

  bool get defaultSectionConflictRepairBusy =>
      _defaultSectionConflictState.repairBusy;

  String? get defaultSectionConflictRetainedRecordId =>
      _defaultSectionConflictState.retainedRecordId;

  bool get hasTerminalFontSizePreferenceConflict =>
      _terminalFontSizeConflictState.repairRequired;

  bool get terminalFontSizeConflictRepairBusy =>
      _terminalFontSizeConflictState.repairBusy;

  String? get terminalFontSizeConflictRetainedRecordId =>
      _terminalFontSizeConflictState.retainedRecordId;

  bool get hasTerminalThemePreferenceConflict =>
      _terminalThemeConflictState.repairRequired;

  bool get terminalThemeConflictRepairBusy =>
      _terminalThemeConflictState.repairBusy;

  String? get terminalThemeConflictRetainedRecordId =>
      _terminalThemeConflictState.retainedRecordId;

  bool get hasTerminalShortcutsPreferenceConflict =>
      _terminalShortcutsConflictState.repairRequired;

  bool get terminalShortcutsConflictRepairBusy =>
      _terminalShortcutsConflictState.repairBusy;

  String? get terminalShortcutsConflictRetainedRecordId =>
      _terminalShortcutsConflictState.retainedRecordId;

  int get terminalFontSize => preferenceState.fontSize;

  VaultTerminalThemeChoice get terminalTheme => preferenceState.theme;

  TerminalShortcutBindings get terminalShortcutBindings =>
      preferenceState.shortcuts;

  String get defaultWorkspaceSection =>
      preferenceState.single(WorkspaceSetting.section)?.value ?? 'hosts';

  @protected
  WorkspacePage workspacePageForPreference(String section) => switch (section) {
    'hosts' => WorkspacePage.hosts,
    'groups' => WorkspacePage.groups,
    'credentials' => WorkspacePage.credentials,
    'snippets' => WorkspacePage.snippets,
    _ => WorkspacePage.hosts,
  };

  late final _writes = PreferenceWrites(preferenceState, revisionIds);
  late final _wallpaper = WorkspaceWallpaper(wallpaperRecords);

  PreferenceSelection get _selection => PreferenceSelection(
    vault: activeVault,
    repository: WorkspaceKeys.of(this).repository,
    generation: selectionGenerationCounter,
    open: !workspaceDisposed && !workspaceLocked,
    loadedFor: vaultRecordsLoadedFor,
  );

  Future<WorkspacePreferenceSaveOutcome> saveWorkspaceDefaultSection(
    String section,
  ) => _savePreference(PreferenceChange.section(section));

  Future<WorkspacePreferenceSaveOutcome> saveTerminalFontSizePreference(
    int fontSize,
  ) => _savePreference(PreferenceChange.fontSize(fontSize));

  Future<WorkspacePreferenceSaveOutcome> saveTerminalThemePreference(
    VaultTerminalThemeChoice theme,
  ) => _savePreference(PreferenceChange.theme(theme));

  Future<WorkspacePreferenceSaveOutcome> saveTerminalShortcutsPreference(
    TerminalShortcutBindings bindings,
  ) => _savePreference(PreferenceChange.shortcuts(bindings));

  Future<WorkspacePreferenceSaveOutcome> _savePreference(
    PreferenceChange change,
  ) async {
    assertEditsAllowed(requireWritableVault: true);
    final write = _writes.setting(_selection, change);
    final envelope = await write.enqueue();
    if (!write.applyIfCurrent(_selection, envelope)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    showNotice(change.saved);
    if (write.isCurrent(_selection)) await refreshSyncStatus();
    if (!write.isCurrent(_selection)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    automaticSync.scheduleEdit();
    notifyListeners();
    return WorkspacePreferenceSaveOutcome.savedToActiveVault;
  }

  WallpaperSyncAvailability get wallpaperSyncAvailability {
    final id = activeVault?.id;
    return WorkspaceWallpaper.availability(
      _selection,
      signedIn: session != null && identity != null && api != null,
      locked: workspaceLocked,
      personalSoloOwner:
          id != null &&
          vaultOrganization(id) == null &&
          vaultCatalog.hasSoleOwner(id),
    );
  }

  /// The Vault holding the account wallpaper, while it is available.
  String? get wallpaperSyncVaultId =>
      wallpaperSyncAvailability == WallpaperSyncAvailability.available
      ? activeVault?.id
      : null;

  VaultWallpaperRecord? get accountWallpaperRecord => _wallpaper.latest;

  /// A fresh attachment cipher for the wallpaper image.
  HostAttachmentCrypto wallpaperImageCrypto() =>
      HostAttachmentCrypto(randomBytes: crypto.randomBytes);

  /// Encrypts and queues the account wallpaper record in [vaultId] (which
  /// must still be the available wallpaper Vault). Its image objects must
  /// already be uploaded: the server only accepts references to them then.
  Future<void> saveAccountWallpaper(
    VaultWallpaperValue value, {
    required String vaultId,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    if (wallpaperSyncVaultId != vaultId) {
      throw StateError('The account wallpaper Vault is not available.');
    }
    final write = _wallpaper.prepare(_selection, value, revisionIds);
    final envelope = await write.enqueue();
    if (!write.applyIfCurrent(_selection, envelope)) return;
    await refreshSyncStatus();
    if (!write.isCurrent(_selection)) return;
    automaticSync.scheduleEdit();
    notifyListeners();
  }

  List<WindowCombination> get windowCombinations => preferenceState.windows;

  bool _savingWindowCombinations = false;

  Future<void> saveWindowCombinations(List<WindowCombination> values) async {
    if (_savingWindowCombinations) {
      throw StateError(currentL10n.theWindowSetIsBeingSaved);
    }
    _savingWindowCombinations = true;
    try {
      assertEditsAllowed(requireWritableVault: true);
      final write = _writes.windows(_selection, values);
      final envelope = await write.enqueue();
      if (!write.applyIfCurrent(_selection, envelope)) return;
      automaticSync.scheduleEdit();
      notifyListeners();
    } finally {
      _savingWindowCombinations = false;
    }
  }

  String? get _ownOpenWorkspaceRecordId =>
      _selection.openWorkspaceId(currentAccountId);

  SnapshotWriteTarget? get _snapshotTarget => _selection.snapshotTarget(
    accountId: currentAccountId,
    authToken: authScopeToken,
    selectionToken: vaultSelectionToken,
  );

  @protected
  bool carriesOpenWorkspace(String id) =>
      openWorkspaceSync.carries(id, _ownOpenWorkspaceRecordId);

  OpenWorkspaceSnapshot? get syncedOpenWorkspaceSnapshot {
    final id = _ownOpenWorkspaceRecordId;
    if (id == null || vaultRecordsLoadedFor != activeVault?.id) return null;
    return openWorkspaceSync.snapshot(id);
  }

  Future<bool> saveOpenWorkspaceSnapshot(OpenWorkspaceSnapshot snapshot) {
    if (!serverHostedClient) return Future.value(false);
    final target = _snapshotTarget;
    if (target == null) return Future.value(false);
    return openWorkspaceSync.save(
      repository: target.repository,
      recordId: target.recordId,
      snapshot: snapshot,
      isCurrent: () {
        if (!target.matches(_snapshotTarget)) return false;
        assertEditsAllowed(requireWritableVault: true);
        return true;
      },
      onSaved: (revision) {
        revisionIds[target.recordId] = revision;
        automaticSync.scheduleEdit();
        unawaited(
          refreshPendingCountForVault(target.repository.vaultId)
              .then<void>((_) {}, onError: (Object _) {}),
        );
      },
    );
  }

  @protected
  Future<void> settleOpenWorkspaceConflicts(
    SyncRepository repository, {
    required Iterable<String> local,
    required Iterable<String> feed,
  }) => openWorkspaceSync.settle(
    repository,
    local: local,
    feed: feed,
    isCurrent: () => _selection.canSettle(repository),
    onSaved: automaticSync.scheduleEdit,
  );

  Future<void> repairDefaultWorkspaceSectionConflict({
    required String retainedRecordId,
  }) => _repairPreference(WorkspaceSetting.section, retainedRecordId);

  Future<void> repairTerminalFontSizePreferenceConflict({
    required String retainedRecordId,
  }) => _repairPreference(WorkspaceSetting.fontSize, retainedRecordId);

  Future<void> repairTerminalThemePreferenceConflict({
    required String retainedRecordId,
  }) => _repairPreference(WorkspaceSetting.theme, retainedRecordId);

  Future<void> repairTerminalShortcutsPreferenceConflict({
    required String retainedRecordId,
  }) => _repairPreference(WorkspaceSetting.shortcuts, retainedRecordId);

  Future<void> _repairPreference(
    WorkspaceSetting setting,
    String retainedId,
  ) async {
    assertEditsAllowed(requireWritableVault: true);
    final target = _selection;
    final verification = PreferenceRepairSync(target, setting);
    final repair = PreferenceRepair(
      repository: verification.repository,
      preferences: preferenceState,
      revisions: revisionIds,
      isCurrent: () => target.current(_selection),
      syncAndVerify: () => _verifiedPreferenceRepairSync(verification),
      isIdle: () => syncStatus == 'idle',
      onChanged: notifyListenersIfAlive,
      onNotice: showNotice,
    );
    await repair.repair(setting, retainedId);
  }

  Future<void> _verifiedPreferenceRepairSync(
    PreferenceRepairSync repair,
  ) async {
    final pending = repair.pending(syncPasses);
    if (pending != null) await pending;
    final before = repair.begin(_selection, syncing: syncing);
    try {
      // Route repair syncs through the controller queue. An automatic pass
      // can start after the check above while the repository acquires its
      // key-operation lease; the queue coalesces that pass and waits for its
      // follow-up before returning a verified result.
      await synchronize(suppressSuccessNotice: true);
    } catch (_) {
      if (repair.selection.sameSelection(_selection)) {
        syncStatus = 'retry_wait';
        try {
          await reloadRecords();
          await refreshSyncStatus(keepStatus: true);
        } catch (_) {
          // Keep the conflict locked even if failure-state projection reloads
          // also fail. The encrypted outbox remains the recovery source.
        }
      }
      rethrow;
    }
    repair.selection.ensureRepairCurrent(_selection);
    await reloadRecords();
    repair.selection.ensureRepairCurrent(_selection);
    await refreshSyncStatus(keepStatus: true);
    repair.selection.ensureRepairCurrent(_selection);
    notifyListeners();
    await repair.verify(before, idle: syncStatus == 'idle');
  }
}
