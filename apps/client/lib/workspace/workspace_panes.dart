import 'dart:async';

import '../domain/models.dart';
import '../domain/workspace_layout.dart';
import '../l10n/l10n.dart';
import '../terminal/terminal_tab_session.dart';
import 'workspace_catalog.dart';

typedef WorkspacePaneKey = ({
  String vaultId,
  String workspaceId,
  String paneId,
});

/// A temporary in-memory selection, only for a same-Vault membership reload.
typedef StagedWorkspace = ({
  String workspaceId,
  int generation,
  Map<String, String> bindings,
});

/// Runtime bindings never enter the encrypted layout or the open-tab snapshot.
class WorkspacePanes {
  WorkspacePanes({
    required this.catalog,
    required this.tabById,
    required this.activate,
    required this.selectTerminal,
    required this.openTerminal,
  });

  final WorkspaceCatalog catalog;
  final TerminalTabSession? Function(String id) tabById;
  final void Function(String id) activate;
  final void Function() selectTerminal;
  final Future<void> Function(
    HostRecord savedHost,
    String expectedVaultId,
    void Function(String tabId) onTabOpened,
  )
  openTerminal;

  final _bindings = <String, Map<String, String>>{};
  final _connecting = <WorkspacePaneKey, Future<void>>{};
  int _generation = 0;
  String? selectedId;
  WorkspaceRecord? get selected =>
      selectedId == null ? null : catalog.find(selectedId!);

  void stage(String? id) {
    if (id != null) catalog.require(id);
    _generation++;
    selectedId = id;
  }

  void forget(String id) {
    _bindings.remove(id);
    if (selectedId == id) selectedId = null;
  }

  void reset() {
    selectedId = null;
    clearBindings();
  }

  void clearBindings() => _bindings.clear();

  void unbindTab(String id) {
    _bindings.removeWhere((_, bindings) {
      bindings.removeWhere((_, tabId) => tabId == id);
      return bindings.isEmpty;
    });
  }

  StagedWorkspace? capture() {
    final id = selectedId;
    if (id == null) return null;
    return (
      workspaceId: id,
      generation: _generation,
      bindings: Map<String, String>.of(_bindings[id] ?? const {}),
    );
  }

  void restore(StagedWorkspace? previous, String? previousVaultId) {
    if (previous == null ||
        previousVaultId == null ||
        catalog.vaultId() != previousVaultId ||
        previous.generation != _generation ||
        (selectedId != null && selectedId != previous.workspaceId)) {
      return;
    }
    final id = previous.workspaceId;
    final workspace = catalog.find(id);
    if (workspace == null) return;
    // A new connection during reload wins. Never infer a replacement by
    // display name or endpoint, even if several panes share the same host.
    final candidates = {...previous.bindings, ...?_bindings[id]};
    final valid = <String, String>{};
    for (final pane in workspace.panes) {
      final tabId = candidates[pane.paneId];
      if (tabId != null && _matchingTab(tabId, pane.hostId) != null) {
        valid[pane.paneId] = tabId;
      }
    }
    selectedId = id;
    if (valid.isEmpty) {
      _bindings.remove(id);
    } else {
      _bindings[id] = valid;
    }
  }

  TerminalTabSession? _matchingTab(String id, String hostId) {
    final tab = tabById(id);
    if (tab == null || tab.closed || tab.host?.id != hostId) return null;
    return tab;
  }

  TerminalTabSession? terminalTab(String workspaceId, String paneId) {
    final tabId = _bindings[workspaceId]?[paneId];
    if (tabId == null) return null;
    final pane = catalog
        .find(workspaceId)
        ?.panes
        .where((item) => item.paneId == paneId)
        .firstOrNull;
    return pane == null ? null : _matchingTab(tabId, pane.hostId);
  }

  Future<void> connect(String workspaceId, String paneId) {
    final vaultId = catalog.vaultId();
    if (vaultId == null) {
      return Future<void>.error(StateError(currentL10n.chooseAVaultFirst));
    }
    final key = (vaultId: vaultId, workspaceId: workspaceId, paneId: paneId);
    final existing = _connecting[key];
    if (existing != null) return existing;
    // Reserve before any credential fingerprinting or reentrant navigation.
    final completer = Completer<void>();
    _connecting[key] = completer.future;
    completer.complete(
      _connect(key).whenComplete(() {
        _connecting.remove(key);
      }),
    );
    return completer.future;
  }

  Future<void> _connect(WorkspacePaneKey key) async {
    final (:vaultId, :workspaceId, :paneId) = key;
    final pane = catalog.requirePane(workspaceId, paneId);
    final saved = catalog.host(pane.hostId);
    if (saved == null) {
      throw StateError(currentL10n.thisWorkspaceHostNoLongerExists);
    }
    selectedId = workspaceId;
    selectTerminal();
    final existing = terminalTab(workspaceId, paneId);
    if (existing != null &&
        (existing.connection != null ||
            existing.telnet != null ||
            existing.state == 'connecting')) {
      activate(existing.id);
      return;
    }
    _bindings[workspaceId]?.remove(paneId);
    await openTerminal(saved, vaultId, (tabId) {
      if (catalog.vaultId() == vaultId) {
        (_bindings[workspaceId] ??= {})[paneId] = tabId;
      }
    });
  }
}
