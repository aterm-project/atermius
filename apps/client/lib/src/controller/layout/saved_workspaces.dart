import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../domain/models.dart';
import '../../../domain/workspace_layout.dart';
import '../../../l10n/l10n.dart';
import '../../../ssh/ssh_service.dart';
import '../../../ssh/tmux_service.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../../../workspace/workspace_layouts.dart';
import '../../../workspace/workspace_panes.dart';
import '../../../workspace/workspace_ssh_binding.dart';
import '../../../workspace/workspace_tmux.dart';
import '../terminal/connection_contracts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';

/// Saved layouts, pane selection and tmux actions.
mixin SavedWorkspaces on WorkspaceContext
    implements SourceLaunch, HostCredentials, SshHops {
  TmuxService? get tmuxServiceForTesting;
  HostRecord? savedHostView(String hostId, HostProtocol protocol);
  @protected
  Future<String> fingerprintConnectionCredential(CredentialRecord credential);
  @protected
  void handleTerminalConnectionEnded(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  });
  void showWorkspacePage(WorkspacePage value);

  /// Scopes (server, account, Vault) whose open tabs the browser client has
  /// already brought back, or decided not to, since the page was loaded.
  final Set<String> openWorkspaceRestoreHandled = {};

  @protected
  @override
  late final workspacePanes = WorkspacePanes(
    catalog: workspaceCatalog,
    tabById: (id) => tabsById[id],
    activate: activateTerminalTab,
    selectTerminal: () => page = WorkspacePage.terminal,
    // Always use a client-side terminal transport so tmux can reuse SSH.
    openTerminal: (host, vaultId, onTabOpened) => openHostBySource(
      terminalProtocolView(host),
      expectedVaultId: vaultId,
      allowServerSync: false,
      onTabOpened: onTabOpened,
    ),
  );

  @protected
  late final workspaceLayouts = WorkspaceLayouts(
    catalog: workspaceCatalog,
    beginWrite: (id) {
      assertEditsAllowed(requireWritableVault: true);
      if (activeVault == null) throw StateError(currentL10n.chooseAVaultFirst);
      final repository = requireRepository();
      return (
        saveRecord: repository.saveRecord,
        isCurrent: () =>
            identical(WorkspaceKeys.of(this).repository, repository),
        baseRevisionId: revisionIds[id],
      );
    },
    applyRevision: (id, revision) {
      // An earlier reload must not replace this local commit.
      recordsLoadGeneration++;
      if (revision == null) {
        revisionIds.remove(id);
        workspacePanes.forget(id);
      } else {
        revisionIds[id] = revision;
      }
    },
    reloadRecords: reloadRecords,
    scheduleSync: () => automaticSync.scheduleEdit(),
    refreshSyncStatus: refreshSyncStatus,
    notice: showNotice,
    changed: notifyListeners,
  );

  @protected
  late final workspaceTmux = WorkspaceTmux(
    panes: workspacePanes,
    service: tmuxServiceForTesting ?? SshTmuxService(),
    binding: WorkspaceSshBinding(
      sshHost: (id) => savedHostView(id, HostProtocol.ssh),
      jumpHostIds: (host, temporaryId) => resolveJumpHostConnection(
        host,
        temporaryJumpHostId: temporaryId,
      ).map((hop) => hop.host.id),
      credentialFor: (host) => resolveHostCredential(
        host: host,
        groupId: host.groupId,
        hostCredentialId: host.credentialId,
      ).credential,
      fingerprint: fingerprintConnectionCredential,
    ),
    save: workspaceLayouts.save,
    connectionEnded: handleTerminalConnectionEnded,
    notice: showNotice,
    setError: showError,
    changed: notifyListeners,
  );

  String? get activeSavedWorkspaceId => workspacePanes.selectedId;

  set activeSavedWorkspaceId(String? value) =>
      workspacePanes.selectedId = value;

  WorkspaceRecord? get activeSavedWorkspace => workspacePanes.selected;

  TerminalTabSession? workspacePaneTerminalTab(
    String workspaceId,
    String paneId,
  ) => workspacePanes.terminalTab(workspaceId, paneId);

  WorkspaceSessionDescriptor? workspacePaneSessionDescriptor(
    String workspaceId,
    String paneId,
  ) => workspaceCatalog.descriptor(workspaceId, paneId);

  bool workspacePaneTmuxBusy(String workspaceId, String paneId) =>
      workspaceTmux.busy(workspaceId, paneId);

  bool workspacePaneTmuxAttached(String workspaceId, String paneId) =>
      workspaceTmux.attached(workspaceId, paneId);

  Future<void> saveSplitWorkspace({
    required String name,
    required List<String> hostIds,
    required WorkspaceSplitAxis axis,
    int splitRatioBasisPoints = 5000,
    int activeIndex = 0,
  }) => workspaceLayouts.saveSplitWorkspace(
    name: name,
    hostIds: hostIds,
    axis: axis,
    splitRatioBasisPoints: splitRatioBasisPoints,
    activeIndex: activeIndex,
  );

  Future<void> saveWorkspaceLayout({
    required String name,
    required WorkspaceLayoutNode layoutTree,
    required String activePaneId,
  }) => workspaceLayouts.saveWorkspaceLayout(
    name: name,
    layoutTree: layoutTree,
    activePaneId: activePaneId,
  );

  Future<void> renameWorkspace(String workspaceId, String name) =>
      workspaceLayouts.renameWorkspace(workspaceId, name);

  Future<void> duplicateWorkspace(String workspaceId, String name) =>
      workspaceLayouts.duplicateWorkspace(workspaceId, name);

  Future<void> replaceWorkspaceHost(
    String workspaceId,
    String paneId,
    String replacementHostId,
  ) => workspaceLayouts.replaceWorkspaceHost(
    workspaceId,
    paneId,
    replacementHostId,
  );

  Future<void> removeWorkspacePane(String workspaceId, String paneId) =>
      workspaceLayouts.removeWorkspacePane(workspaceId, paneId);

  Future<void> deleteWorkspace(String workspaceId) =>
      workspaceLayouts.delete(workspaceId);

  /// Staging never starts a connection. Each pane is connected explicitly.
  void stageWorkspace(String workspaceId) {
    workspacePanes.stage(workspaceId);
    showWorkspacePage(WorkspacePage.terminal);
  }

  void clearStagedWorkspace() {
    workspacePanes.stage(null);
    notifyListeners();
  }

  Future<void> connectWorkspacePane(String workspaceId, String paneId) =>
      workspacePanes.connect(workspaceId, paneId);

  Future<void> startWorkspacePaneTmux(String workspaceId, String paneId) =>
      workspaceTmux.run(workspaceId, paneId, resume: false);

  Future<void> resumeWorkspacePaneTmux(String workspaceId, String paneId) =>
      workspaceTmux.run(workspaceId, paneId, resume: true);

  Future<void> clearWorkspacePaneTmuxReference(
    String workspaceId,
    String paneId,
  ) => workspaceTmux.clearReference(workspaceId, paneId);
}
