import '../domain/models.dart';
import '../domain/workspace_layout.dart';
import '../l10n/l10n.dart';

/// The decrypted saved layouts of a single controller (including an offline
/// controller). Read the scope and host projection at use time, across reloads.
class WorkspaceCatalog {
  WorkspaceCatalog({required this.vaultId, required this.host});

  final String? Function() vaultId;
  final HostRecord? Function(String id) host;
  final records = <WorkspaceRecord>[];

  WorkspaceRecord? find(String id) =>
      records.where((item) => item.id == id).firstOrNull;

  WorkspaceRecord require(String id) =>
      find(id) ?? (throw StateError(currentL10n.theWorkspaceNoLongerExistsIn));

  WorkspacePane requirePane(String id, String paneId) =>
      require(id).panes.where((pane) => pane.paneId == paneId).firstOrNull ??
      (throw StateError(currentL10n.theWorkspacePaneNoLongerExists));

  WorkspaceSessionDescriptor? descriptor(String id, String paneId) {
    final workspace = find(id);
    final pane = workspace?.panes.where((p) => p.paneId == paneId).firstOrNull;
    if (pane == null) return null;
    return workspace!.sessionDescriptors
        .where((ref) => ref.paneId == paneId && ref.hostId == pane.hostId)
        .firstOrNull;
  }
}
