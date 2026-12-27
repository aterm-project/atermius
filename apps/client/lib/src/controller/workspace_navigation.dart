import 'dart:async';

import '../../controller/workspace_types.dart';
import '../../domain/models.dart';
import 'records/record_contracts.dart';
import 'workspace_context.dart';

/// Navigation and sorting within a workspace, including administration visibility.
mixin WorkspaceNavigation on WorkspaceContext implements VaultDeviceRefresh {
  Future<void> loadAudit({bool reset = false});
  Future<void> refreshDevices({bool background = false});

  /// Whether [value] may be shown for the signed-in account. The admin panel
  /// is never exposed to accounts that are not instance administrators; the
  /// server enforces the same rule on every admin endpoint.
  bool canShowWorkspacePage(WorkspacePage value) =>
      value != WorkspacePage.admin || instanceAccess.opensConsole;

  void showWorkspacePage(WorkspacePage value) {
    if (!canShowWorkspacePage(value)) return;
    if (value == WorkspacePage.terminal &&
        activeTerminalTab?.detached == true) {
      focusedTabId = visibleTerminalTabs.lastOrNull?.id;
    }
    if (stage == ClientStage.workspace) defaultWorkspaceAppliedForVault = true;
    page = value;
    if (value == WorkspacePage.devices) {
      unawaited(refreshDevices(background: true));
      if (activeVault != null) {
        unawaited(refreshVaultDeviceRows(background: true));
      }
    }
    if (value == WorkspacePage.audit) unawaited(loadAudit(reset: true));
    notifyListeners();
  }

  /// Puts Home back in place of a session area that has nothing left to
  /// show. This is not a navigation of the user, so unlike
  /// [showWorkspacePage] it leaves a Vault's default page to apply later.
  void leaveEmptySessionArea() {
    if (page != WorkspacePage.terminal) return;
    page = WorkspacePage.hosts;
    notifyListenersIfAlive();
  }

  void selectHost(HostRecord? host) {
    selectedHost = host;
    notifyListeners();
  }

  void setStage(ClientStage value) {
    stage = value;
    notifyListeners();
  }
}
