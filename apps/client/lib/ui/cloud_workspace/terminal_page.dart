import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../../app_controller.dart';
import '../../desktop/desktop_view.dart';
import '../../domain/models.dart';
import '../../domain/vault_preference.dart';
import '../../domain/workspace_layout.dart';
import '../../l10n/l10n.dart';
import '../../platform/application_windows.dart';
import '../../ssh/scp_transfer_types.dart';
import '../../terminal/keyword_highlighter.dart';
import '../../terminal/terminal_shortcuts.dart';
import '../../terminal/terminal_size_follow.dart';
import '../../terminal/terminal_tools.dart';
import '../app_density.dart';
import '../app_menu.dart';
import '../app_motion.dart';
import '../app_notice.dart';
import '../app_theme.dart';
import '../cloud_ssh_collaboration.dart';
import '../connect_progress_view.dart';
import '../dialog_frames.dart';
import '../file_workspace_tabs.dart';
import '../mcp_ui_scope.dart';
import '../new_window.dart';
import '../paste_safety_dialog.dart';
import '../remote_file_workspace.dart';
import '../session_recovery_overlay.dart';
import '../session_workspace.dart';
import '../ssh_port_forwarding_dialog.dart';
import '../tab_throw.dart';
import '../temporary_jump_host_picker.dart';
import '../terminal_context_menu.dart';
import '../terminal_font_zoom.dart';
import '../terminal_keybar.dart';
import '../terminal_link_dialog.dart';
import '../terminal_palette.dart';
import '../terminal_size_frame.dart';
import '../terminal_tools_sidebar.dart';
import '../wallpaper.dart';
import '../workspace_controls.dart';
import '../workspace_widgets.dart';
import 'desktop_windows.dart';
import 'host_actions.dart';
import 'shell_integration_dialog.dart';
import 'split_workspace_layout.dart';
import 'ssh_host_key_review.dart';
import 'staged_workspace.dart';
import 'terminal_search_session.dart';

/// Display label for a terminal tab's stable state id. Unknown ids are shown
/// verbatim; the ids themselves are never localized or persisted translated.
String terminalStateLabel(AppLocalizations l10n, String state) =>
    switch (state) {
      'connected' => l10n.terminalStateConnected,
      'connecting' => l10n.terminalStateConnecting,
      'reconnecting' => l10n.terminalStateReconnecting,
      'disconnected' => l10n.terminalStateDisconnected,
      'closed' => l10n.terminalStateClosed,
      'ended' => l10n.terminalStateEnded,
      'failed' => l10n.terminalStateFailed,
      _ => state,
    };

class CloudTerminalPage extends StatefulWidget {
  const CloudTerminalPage({
    super.key,
    required this.app,
    required this.tools,
    this.previewId,
    required this.sessionWorkspace,
    required this.dragScope,
    required this.fileTabs,
    required this.onSessionFiles,
    required this.onWorkspaceSelect,
    required this.onWorkspaceClose,
    required this.onEndCloudSsh,
    required this.onWorkspaceUnsplit,
    required this.onWorkspaceDuplicate,
    this.onWorkspaceSplit,
    this.workspaceSplitTargets,
    this.enableWebCommandSuggestionsForTesting = false,
  });
  final AppController app;
  final TerminalToolsWorkspace tools;
  final String? previewId;
  final SessionWorkspaceController sessionWorkspace;
  final FileWorkspaceTabs fileTabs;
  final ValueChanged<String> onSessionFiles;
  final ValueChanged<String> onWorkspaceSelect;
  final ValueChanged<String> onWorkspaceClose,
      onWorkspaceUnsplit,
      onWorkspaceDuplicate;
  final Future<void> Function(String) onEndCloudSsh;
  final void Function(String id, Axis axis)? onWorkspaceSplit;
  final Iterable<String> Function()? workspaceSplitTargets;
  final String dragScope;
  final bool enableWebCommandSuggestionsForTesting;
  @override
  State<CloudTerminalPage> createState() => CloudTerminalPageState();
}

class CloudTerminalPageState extends State<CloudTerminalPage> {
  TerminalToolsWorkspace get _tools => widget.tools;
  String? _searchTarget;

  TerminalSearchSession _searchFor(TerminalTabSession tab) =>
      _terminalSearches.putIfAbsent(
        tab.id,
        () => TerminalSearchSession(
          tab.terminal,
          onChanged: () {
            if (mounted) setState(() {});
          },
        ),
      );

  void toggleSearchField(TerminalTabSession tab) {
    setState(() => _tools.toggleQuery(_focusNodeFor(tab.id)));
  }

  void toggleTools() {
    final id = widget.sessionWorkspace.selectedId;
    if (id == null) return;
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.desktop != null) return;
    if (_tools.open) {
      _closeTerminalSearch();
      _focusNodeFor(id).requestFocus();
    } else {
      _openTerminalTools(tab, TerminalToolsSection.search);
    }
  }

  final Map<String, FocusNode> _terminalFocusNodes = {};
  final Map<String, GlobalKey<TerminalViewState>> _terminalViewKeys = {};
  final Map<String, TerminalSearchSession> _terminalSearches = {};
  String? _focusRequestedForTab;
  final _focusedAndroidTerminalTabs = <String>{};

  bool get _androidTerminalInput =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  AppController get app => widget.app;

  FocusNode _focusNodeFor(String id) => _terminalFocusNodes.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'SSH terminal input $id'),
  );

  GlobalKey<TerminalViewState> _viewKeyFor(String id) =>
      _terminalViewKeys.putIfAbsent(id, () => GlobalKey<TerminalViewState>());

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    for (final node in _terminalFocusNodes.values) {
      node.dispose();
    }
    for (final search in _terminalSearches.values) {
      search.dispose();
    }
    super.dispose();
  }

  Future<void> _confirmWorkspaceTmuxAction({
    required WorkspaceRecord workspace,
    required WorkspacePane pane,
    required bool resume,
  }) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(
          resume
              ? context.l10n.resumeTmuxSession
              : context.l10n.startResumableTmuxSession,
        ),
        content: Text(
          resume
              ? context.l10n.thisAttachesTheCurrentSshPane
              : context.l10n.thisCreatesATmuxSessionOn,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: ValueKey(
              resume ? 'tmux-resume-confirm' : 'tmux-start-confirm',
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              resume ? context.l10n.resumeSession : context.l10n.startSession,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (resume) {
        await app.resumeWorkspacePaneTmux(workspace.id, pane.paneId);
      } else {
        await app.startWorkspacePaneTmux(workspace.id, pane.paneId);
      }
    } catch (error) {
      if (!mounted) return;
      final message = error is StateError
          ? error.message.toString()
          : context.l10n.couldntCompleteTheTmuxSessionAction;
      AppNotices.of(context).show(message);
    }
  }

  Future<void> _confirmClearWorkspaceTmuxReference({
    required WorkspaceRecord workspace,
    required WorkspacePane pane,
  }) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.removeTmuxSessionReference),
        content: Text(context.l10n.thisRemovesTheEncryptedWorkspaceReference),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('tmux-clear-reference-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.removeReference),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await app.clearWorkspacePaneTmuxReference(workspace.id, pane.paneId);
    } catch (error) {
      if (!mounted) return;
      final message = error is StateError
          ? error.message.toString()
          : context.l10n.couldntSaveChangesToTheTmux;
      AppNotices.of(context).show(message);
    }
  }

  @override
  Widget build(BuildContext context) {
    _pruneClosedTerminalState();
    final preview = widget.previewId;
    final shownIds = preview == null
        ? widget.sessionWorkspace.sessionIds
        : widget.sessionWorkspace.layoutFor(preview).sessionIds;
    if (shownIds.any((id) => widget.fileTabs.find(id) != null)) {
      final selected = app.terminalTabFor(
        widget.sessionWorkspace.selectedId ?? '',
      );
      if (preview == null && selected?.liveTerminalTransport != null) {
        _focusConnectedTerminalAfterMount(
          selected!.id,
          selected.liveTerminalTransport!,
        );
      } else {
        _focusRequestedForTab = null;
      }
      return _workspaceView();
    }
    final activeTab = preview == null
        ? app.activeTerminalTab
        : app.terminalTabFor(preview);
    final connected = activeTab?.connection != null;
    // Telnet renders like a device terminal; SSH-only actions keep using
    // [connected] (SSH connection only).
    final deviceSession =
        activeTab?.desktop != null ||
        activeTab?.console != null ||
        activeTab?.telnet != null ||
        activeTab?.cloudSession != null;
    final stagedWorkspace = app.activeSavedWorkspace;
    final stagedSplitTabs = stagedWorkspace?.isSplit == true
        ? [
            for (final pane in stagedWorkspace!.panes)
              app
                          .workspacePaneTerminalTab(
                            stagedWorkspace.id,
                            pane.paneId,
                          )
                          ?.detached ==
                      true
                  ? null
                  : app.workspacePaneTerminalTab(
                      stagedWorkspace.id,
                      pane.paneId,
                    ),
          ]
        : const <TerminalTabSession?>[];
    final liveSplitReady =
        stagedWorkspace?.isSplit == true &&
        stagedSplitTabs.length == stagedWorkspace!.panes.length &&
        stagedSplitTabs.any(
          (tab) => tab?.connection != null || tab?.telnet != null,
        ) &&
        stagedSplitTabs.any((tab) => tab?.id == activeTab?.id);
    if (preview == null &&
        activeTab != null &&
        activeTab.liveTerminalTransport != null) {
      _focusConnectedTerminalAfterMount(
        activeTab.id,
        activeTab.liveTerminalTransport!,
      );
    } else {
      _focusRequestedForTab = null;
    }
    // A session takes the whole area on every platform. The tab bar already
    // switches and opens sessions, so no host list sits beside the terminal
    // and no frame is drawn around it.
    final showsSession =
        shownIds.length > 1 ||
        (!liveSplitReady &&
            (connected ||
                deviceSession ||
                activeTab?.connectProgress.isVisible == true ||
                // A dropped SSH/Telnet tab keeps its terminal (scrollback)
                // under the "Connection lost" overlay.
                activeTab?.recovery?.everConnected == true) &&
            activeTab != null);
    // A staged saved layout keeps its pane buttons and its way out in one
    // row above the sessions; with nothing connected it is the content.
    final stagedBar =
        stagedWorkspace != null && (showsSession || liveSplitReady);
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          if (stagedWorkspace != null && stagedBar)
            StagedWorkspaceBar(
              app: app,
              workspace: stagedWorkspace,
              // The live split shows every pane itself, each with its own
              // connect button.
              showPanes: !liveSplitReady,
            ),
          Expanded(
            child: showsSession
                ? _workspaceView()
                : liveSplitReady
                ? _liveSplitTerminalViews(stagedWorkspace, stagedSplitTabs)
                : stagedWorkspace != null
                ? StagedWorkspacePreview(
                    app: app,
                    workspace: stagedWorkspace,
                    errorMessage: activeTab?.errorMessage,
                  )
                : _TerminalWelcome(errorMessage: activeTab?.errorMessage),
          ),
          // A terminal of another device (Remote Access) is typed into like
          // an SSH tab; on a phone the bar's keyboard button is also the
          // only way to the soft keyboard.
          if (activeTab != null && activeTab.takesTerminalKeybar)
            // The key bar types into this tab's session: for the MCP ui_*
            // tools it belongs to that session's machine, like the pane.
            McpUiScope.frame(
              activeTab.id,
              child: TerminalKeybar(
                terminal: activeTab.terminal,
                terminalBackground: terminalColorThemeOf(
                  context,
                  app.terminalTheme,
                  usesWallpaper: true,
                ).background,
                focusNode: _focusNodeFor(activeTab.id),
                readOnly: activeTab.state != 'connected',
                // Exclude the rows above the sessions.
                availablePaneHeight:
                    constraints.maxHeight -
                    (stagedBar ? StagedWorkspaceBar.height : 0),
              ),
            ),
        ],
      ),
    );
  }

  /// The phone bar provides its own dedicated file and close controls.
  /// Other actions retain their original pane, target and permission checks.
  List<WorkspaceAction> phonePaneActions(String id) {
    final tab = app.terminalTabFor(id);
    if (!mounted || tab == null || tab.closed || tab.desktop != null) {
      return const [];
    }
    return [
      for (final action in _terminalMenuActions(tab))
        if (action.id != 'terminal-disconnect' &&
            action.id != 'terminal-open-files' &&
            action.id != 'terminal-properties' &&
            !action.id.startsWith('terminal-close-'))
          action,
    ];
  }

  /// The function menu of one terminal session (SSH, Telnet or local
  /// console). It lives in the white handle of the session's pane (or in the
  /// header of a saved-layout pane) instead of a header row above the
  /// terminal, which only repeated the tab's `user@host`.
  List<WorkspaceAction> _terminalMenuActions(TerminalTabSession tab) {
    final connected = tab.connection != null;
    final stagedWorkspace = app.activeSavedWorkspace;
    final tmuxWorkspacePane = stagedWorkspace?.panes
        .where(
          (pane) =>
              app
                  .workspacePaneTerminalTab(stagedWorkspace.id, pane.paneId)
                  ?.id ==
              tab.id,
        )
        .firstOrNull;
    final tmuxDescriptor = tmuxWorkspacePane == null
        ? null
        : app.workspacePaneSessionDescriptor(
            stagedWorkspace!.id,
            tmuxWorkspacePane.paneId,
          );
    final tmuxBusy =
        tmuxWorkspacePane != null &&
        app.workspacePaneTmuxBusy(
          stagedWorkspace!.id,
          tmuxWorkspacePane.paneId,
        );
    final tmuxAttached =
        tmuxWorkspacePane != null &&
        app.workspacePaneTmuxAttached(
          stagedWorkspace!.id,
          tmuxWorkspacePane.paneId,
        );
    return [
      if (connected && tmuxWorkspacePane != null)
        WorkspaceAction(
          'terminal-workspace-tmux-session',
          tmuxDescriptor == null
              ? context.l10n.startResumableSession
              : context.l10n.resumeTmuxSession2,
          Icons.terminal,
          () => _confirmWorkspaceTmuxAction(
            workspace: stagedWorkspace!,
            pane: tmuxWorkspacePane,
            resume: tmuxDescriptor != null,
          ),
          enabled: !tmuxBusy && !tmuxAttached,
        ),
      if (tmuxWorkspacePane != null && tmuxDescriptor != null)
        WorkspaceAction(
          'terminal-workspace-tmux-clear-reference',
          context.l10n.removeTmuxSessionReference2,
          Icons.link_off,
          () => _confirmClearWorkspaceTmuxReference(
            workspace: stagedWorkspace!,
            pane: tmuxWorkspacePane,
          ),
          enabled: !tmuxBusy && !tmuxAttached,
        ),
      if (connected)
        WorkspaceAction(
          'terminal-port-forwarding',
          context.l10n.sshPortForwarding,
          Icons.hub_outlined,
          () => _openPortForwarding(tab),
        ),
      if (connected || app.shellIntegrationHistoryFor(tab.id).isNotEmpty)
        WorkspaceAction(
          'terminal-shell-integration',
          app.shellIntegrationActiveFor(tab.id) || !connected
              ? context.l10n.viewCommandHistory
              : context.l10n.enableBashCommandHistory,
          Icons.history,
          () => showShellIntegrationDialog(context, app, tab),
        ),
      if (connected && (kIsWeb || widget.enableWebCommandSuggestionsForTesting))
        WorkspaceAction(
          'terminal-command-suggestions',
          context.l10n.commandSuggestions,
          Icons.auto_awesome_outlined,
          () => _showTerminalCommandSuggestions(tab),
        ),
      if (connected)
        WorkspaceAction(
          'terminal-search',
          context.l10n.searchTerminalScrollback,
          Icons.search,
          () => openTerminalSearch(tab),
        ),
      if (connected)
        WorkspaceAction(
          'terminal-open-files',
          context.l10n.browseFiles2,
          Icons.folder_open_outlined,
          () => widget.onSessionFiles(tab.id),
        ),
      if (tab.host != null)
        WorkspaceAction(
          'terminal-properties',
          context.l10n.properties,
          Icons.info_outline,
          () => showHostProperties(
            context,
            tab.host!,
            state: tab.state,
            onEdit: sessionHostEditAction(context, app, tab.host),
          ),
        ),
      WorkspaceAction(
        'terminal-disconnect',
        context.l10n.disconnect,
        Icons.link_off,
        () => app.disconnectTerminalTab(tab.id),
        enabled:
            tab.console != null ||
            tab.state == 'connected' ||
            tab.state == 'connecting' ||
            tab.recovery?.automaticEnabled == true,
        destructive: true,
      ),
      ..._cloudSshCloseActions(tab),
    ];
  }

  Iterable<WorkspaceAction> _cloudSshCloseActions(
    TerminalTabSession tab,
  ) sync* {
    if (tab.cloudVaultId == null) return;
    yield WorkspaceAction(
      'terminal-close-local-${tab.id}',
      context.l10n.cloudSshCloseLocalTab,
      Icons.close,
      () => widget.onWorkspaceClose(tab.id),
    );
    if (tab.canEndCloudSsh) {
      yield WorkspaceAction(
        'terminal-close-cloud-${tab.id}',
        context.l10n.cloudSshCloseWindow,
        Icons.cloud_off_outlined,
        () => widget.onEndCloudSsh(tab.id),
        destructive: true,
      );
    }
  }

  /// [tab]'s function menu as a button. In a pane's handle actions
  /// ([slot]) it keeps the actions on screen while it is open, so the choice
  /// still has a receiver after the pointer leaves the pane. [compact] sizes
  /// it for a saved-layout pane header.
  Widget _terminalMenuButton(
    String id, {
    SessionPaneActionSlot? slot,
    bool compact = false,
  }) => AnimatedBuilder(
    animation: app,
    builder: (context, _) {
      final tab = app.terminalTabFor(id);
      if (tab == null || tab.closed) return const SizedBox.shrink();
      return WorkspaceOverflowMenu(
        key: const ValueKey('terminal_function_menu'),
        actions: _terminalMenuActions(tab),
        // The pane's own overflow (narrow panes) uses the
        // horizontal dots.
        icon: slot != null
            ? Icon(Icons.more_vert, size: appMenuIconSize(context))
            : compact
            ? const Icon(Icons.more_horiz, size: 16)
            : null,
        padding: slot != null || compact
            ? EdgeInsets.zero
            : const EdgeInsets.all(8),
        onOpened: slot?.hold,
        onClosed: slot?.release,
      );
    },
  );

  Widget _workspaceView() {
    if (widget.previewId != null) {
      return TerminalToolsLayout(child: _workspaceViewContent());
    }
    final selected = widget.sessionWorkspace.selectedId;
    final selectedTab = app.terminalTabFor(selected);
    final tab = selectedTab != null && selectedTab.desktop == null
        ? selectedTab
        : widget.sessionWorkspace.sessionIds
              .map(app.terminalTabFor)
              .nonNulls
              .where((tab) => tab.desktop == null)
              .firstOrNull;
    final child = _workspaceViewContent();
    return tab == null
        ? TerminalToolsLayout(child: child)
        : _terminalToolsLayout(tab, child);
  }

  Widget _workspaceViewContent() => SessionWorkspaceView(
    previewId: widget.previewId,
    controller: widget.sessionWorkspace,
    dragScope: widget.dragScope,
    tabMergeFor: (id) => app.terminalTabFor(id)?.tabMerge,
    acceptsSession: (id) =>
        widget.fileTabs.find(id) != null ||
        app.visibleTerminalTabs.any((tab) => tab.id == id && !tab.closed),
    onSelect: widget.onWorkspaceSelect,
    onClose: widget.onWorkspaceClose,
    onUnsplit: widget.onWorkspaceUnsplit,
    onDuplicate: widget.onWorkspaceDuplicate,
    onSplit: widget.onWorkspaceSplit,
    splitTargets: widget.workspaceSplitTargets,
    paneLabel: (id) =>
        widget.fileTabs.find(id)?.title ??
        app.terminalTabFor(id)?.host?.name ??
        context.l10n.console,
    paneStatus: (id) => widget.fileTabs.find(id) != null
        ? context.l10n.fileManager
        : app.terminalTabFor(id)?.state ?? '',
    terminalBuilder: (context, id) {
      final file = widget.fileTabs.find(id);
      if (file != null) {
        return RemoteFileWorkspace(
          key: ValueKey(file.id),
          controller: file.controller,
          onDirectoryChanged: (path) {
            final owner = app.terminalTabFor(file.sourceSessionId);
            if (owner != null &&
                file.controller.protocol == SshTransferProtocol.sftp &&
                identical(owner.connection, file.controller.connection)) {
              owner.sftpPath = path;
            }
          },
        );
      }
      final pane = ExcludeFocus(
        excluding: widget.sessionWorkspace.selectedId != id,
        child: _withConnectProgress(
          id,
          SessionRecoveryOverlay(
            recovery: app.terminalTabFor(id)?.desktop == null
                ? app.terminalTabFor(id)?.recovery
                : null,
            onClose: () => widget.onWorkspaceClose(id),
            child: CloudSshSessionOverlay(
              app: app,
              tabId: id,
              child: _temporarySessionPane(id),
            ),
          ),
        ),
      );
      // A remote desktop puts its own session menu into the handle.
      if (app.terminalTabFor(id)?.desktop != null) return pane;
      return SessionPaneAction(
        key: ValueKey('terminal-pane-menu-$id'),
        action: (context, slot) => _terminalMenuButton(id, slot: slot),
        details: app.terminalTabFor(id)?.cloudSession == null
            ? null
            : (context, slot) => _cloudSshHandleDetails(id, slot),
        child: pane,
      );
    },
  );

  Widget _cloudSshHandleDetails(String id, SessionPaneActionSlot slot) =>
      AnimatedBuilder(
        animation: app,
        builder: (context, _) {
          final tab = app.terminalTabFor(id);
          // A guest cannot end a colleague's session, and it may be one that
          // runs on their device and not on the server.
          if (tab == null ||
              tab.cloudSession == null ||
              tab.cloudGuest ||
              tab.closed) {
            return const SizedBox.shrink();
          }
          Future<void> end() async {
            slot.hold();
            try {
              await widget.onEndCloudSsh(id);
            } finally {
              slot.release();
            }
          }

          return Padding(
            key: ValueKey('server-sync-details-$id'),
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth < 360 ||
                    MediaQuery.textScalerOf(context).scale(12) > 16;
                final label = context.l10n.cloudSshCloseWindow;
                final onEnd = tab.canEndCloudSsh ? end : null;
                return Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: context.l10n.cloudSshSyncHint,
                        child: Text(
                          context.l10n.cloudSshSyncHint,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.palette.muted,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                    if (compact)
                      IconButton(
                        key: ValueKey('server-sync-end-$id'),
                        tooltip: label,
                        onPressed: onEnd,
                        color: context.palette.red,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      )
                    else
                      TextButton.icon(
                        key: ValueKey('server-sync-end-$id'),
                        onPressed: onEnd,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                        label: Text(label),
                        style: TextButton.styleFrom(
                          foregroundColor: context.palette.red,
                        ),
                      ),
                  ],
                );
              },
            ),
          );
        },
      );

  /// Loading / failed / stopped surface of a tab's initial connection, with
  /// stop loading, retry and close. Covers the pane until the first connect.
  Widget _withConnectProgress(String id, Widget child) {
    final tab = app.terminalTabFor(id);
    if (tab == null) return child;
    final host = tab.host;
    final console = tab.consoleShell != null || tab.consoleSerialPort != null;
    return ConnectProgressView(
      key: ValueKey('connect_progress_$id'),
      progress: tab.connectProgress,
      title: host?.name ?? context.l10n.console,
      detail: console || host == null
          ? context.l10n.console
          : connectProgressDetail(host),
      canRetry: () => app.canRetryTerminalConnect(id),
      onEdit: () => console
          ? null
          : sessionHostEditAction(
              context,
              app,
              app.terminalTabFor(id)?.host,
              retryTabId: id,
            ),
      onTemporaryJump: () => app.canUseTemporaryJumpHost(id)
          ? () => unawaited(_pickTemporaryJumpHost(id))
          : null,
      temporaryJumpName: () => app.temporaryJumpHostFor(id)?.name,
      onStop: () => unawaited(app.cancelTerminalConnect(id)),
      onRetry: () => unawaited(app.retryTerminalConnect(id)),
      onClose: () => widget.onWorkspaceClose(id),
      questionBuilder: (context, request, answer) =>
          request is KnownHostApprovalRequest
          ? sshHostKeyReview(
              context,
              endpoint: request.endpoint,
              fingerprint: request.fingerprint,
              algorithm: request.algorithm,
              legacyAlgorithms: request.legacyAlgorithms,
              previouslyRevoked: request.previouslyRevoked,
              offlineTransportUnavailable: request.offlineTransportUnavailable,
              answer: answer,
            )
          : request is RemoteSpawnOtherQuestion
          ? AlertDialog(
              key: const ValueKey('remote-spawn-other-question'),
              icon: Icon(Icons.help_outline, color: context.palette.orange),
              content: Text(
                context.l10n.remoteSpawnOtherQuestion(request.deviceName),
              ),
              actions: [
                TextButton(
                  key: const ValueKey('remote-spawn-other-reject'),
                  onPressed: () => answer(false),
                  child: Text(context.l10n.reject2),
                ),
              ],
            )
          : const SizedBox.shrink(),
      child: child,
    );
  }

  /// Failed/stopped SSH tab: choose a jump host for this tab only and retry.
  Future<void> _pickTemporaryJumpHost(String id) async {
    final target = app.terminalTabFor(id)?.host;
    if (target == null) return;
    final choice = await showTemporaryJumpHostPicker(
      context,
      target: target,
      candidates: temporaryJumpHostCandidates(target, app.hosts),
      groups: app.groups,
      currentJumpHostId: app.terminalTabFor(id)?.temporaryJumpHostId,
    );
    if (choice == null) return;
    await app.retryTerminalConnectVia(id, choice.jumpHostId);
  }

  /// The desktop's own "move to a window" control: as from the tab bar, the
  /// tab is thrown out of this window while the other one is starting.
  Future<void> _moveDesktopToWindow(String id) async {
    if (TabThrow.leaving.value.contains(id)) return;
    final thrown = TabThrow.start(
      context,
      tabId: id,
      title: app.terminalTabFor(id)?.host?.name ?? context.l10n.remoteDesktop,
      icon: const Icon(Icons.open_in_new),
    );
    var moved = false;
    try {
      moved = await detachCloudDesktop(app, id);
      if (!moved && mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.theNewWindowWasntReadyThe2,
          error: true,
        );
      }
    } finally {
      thrown.finish(moved: moved);
    }
  }

  Widget _temporarySessionPane(String id) {
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.detached) return const SizedBox.shrink();
    if (tab.desktop != null) {
      return DesktopView(
        key: ValueKey(tab.id),
        session: tab.desktop!,
        // A desktop that was itself moved here stays in this window.
        onDetach: ApplicationWindows.instance.supported && !tab.isMoved
            ? () => unawaited(_moveDesktopToWindow(id))
            : null,
        onOpenMonitorWindows:
            ApplicationWindows.instance.supported && !tab.isMoved
            ? () => unawaited(
                openCloudDesktopMonitors(app, id).then((missing) {
                  if (missing > 0 && mounted) {
                    showWorkspaceNotice(
                      context,
                      context.l10n.missingPlural11MonitorWindow(missing),
                      error: true,
                    );
                  }
                }),
              )
            : null,
      );
    }
    final search = _searchFor(tab);
    final surface = kIsWeb
        ? _webTerminalInputSurface(
            tab,
            autofocus: id == app.activeTerminalTabId,
          )
        : TerminalFontZoom(
            terminal: tab.terminal,
            builder: (context, fontScale) {
              final textStyle = TerminalStyle(
                fontSize: app.terminalFontSize.toDouble() * fontScale,
                fontFamily: 'monospace',
              );
              final padding = TerminalToolsInset.padding(context, 12);
              return _sizedTerminal(
                tab,
                textStyle: textStyle,
                padding: padding,
                view: (autoResize, theme) => TerminalView(
                  tab.terminal,
                  foregroundDecorator: TerminalKeywordHighlighter.instance,
                  onLinkTap: showTerminalLink,
                  onBeforePaste: (ctx, text) => confirmTerminalPaste(
                    ctx,
                    text,
                    bracketedPasteActive: tab.terminal.bracketedPasteMode,
                  ),
                  key: _viewKeyFor(id),
                  controller: search.controller,
                  scrollController: search.scrollController,
                  focusNode: _focusNodeFor(id),
                  autofocus:
                      id == app.activeTerminalTabId && !_androidTerminalInput,
                  hardwareKeyboardOnly: false,
                  showKeyboardOnTap: !terminalTouchKeyboardOnDemand,
                  keyboardAppearance: Theme.of(context).brightness,
                  readOnly: tab.state != 'connected',
                  autoResize: autoResize,
                  onKeyEvent: (_, event) => _handleTerminalKeyEvent(id, event),
                  padding: padding,
                  backgroundOpacity: 0,
                  textStyle: textStyle,
                  theme: theme,
                ),
              );
            },
          );
    return GestureDetector(
      // On release: a program that takes the mouse wins the click from this
      // detector however long the button is held.
      onSecondaryTapUp: (event) => unawaited(
        _showTerminalContextMenu(context, tab, event.globalPosition),
      ),
      child: Column(
        children: [
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) {
                app.activateTerminalTab(id);
                if (terminalTouchKeyboardOnDemand) {
                  // Touch only focuses; the keybar button opens the keyboard.
                  _focusTerminalWithoutKeyboard(id);
                } else {
                  _requestTerminalKeyboard(id, fromUserGesture: true);
                }
              },
              child: WallpaperTerminalBackdrop(
                child: kIsWeb
                    ? surface
                    : MergeSemantics(
                        child: Semantics(
                          label: context.l10n.sshTerminalInput,
                          textField: true,
                          enabled: tab.liveTerminalTransport != null,
                          onTap: () => _requestTerminalKeyboard(
                            id,
                            fromUserGesture: true,
                          ),
                          child: surface,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The right-click menu of a terminal pane: the clipboard entries, then
  /// what concerns the session.
  Future<void> _showTerminalContextMenu(
    BuildContext context,
    TerminalTabSession tab,
    Offset position,
  ) {
    final id = tab.id;
    return showWorkspaceContextMenu(context, position, [
      ...terminalClipboardActions(
        context,
        id: id,
        view: _viewKeyFor(id).currentState,
        canPaste: tab.state == 'connected',
      ),
      if (tab.host?.protocol.isTerminal == true && tab.console == null)
        WorkspaceAction(
          'terminal-disconnect-$id',
          context.l10n.disconnect,
          Icons.link_off,
          () => app.disconnectTerminalTab(id),
          enabled:
              tab.state == 'connected' ||
              tab.state == 'connecting' ||
              tab.recovery?.automaticEnabled == true,
        ),
      WorkspaceAction(
        'terminal-properties-$id',
        context.l10n.properties,
        Icons.info_outline,
        () => showHostProperties(
          context,
          tab.host!,
          state: terminalStateLabel(context.l10n, tab.state),
          onEdit: sessionHostEditAction(context, app, tab.host),
        ),
        enabled: tab.host != null,
      ),
      WorkspaceAction(
        'terminal-files-$id',
        context.l10n.browseFiles,
        Icons.folder_open_outlined,
        () => widget.onSessionFiles(id),
        enabled: tab.connection != null,
      ),
      if (tab.sizeFollow.value?.canTake == true)
        WorkspaceAction(
          'terminal-fit-size-$id',
          context.l10n.terminalFitToThisWindow,
          Icons.fit_screen_outlined,
          () => app.takeTerminalSize(id),
        ),
      ..._cloudSshCloseActions(tab),
    ]);
  }

  void _focusConnectedTerminalAfterMount(String id, Object connection) {
    if (_focusRequestedForTab == id) return;
    _focusRequestedForTab = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          app.activeTerminalTabId != id ||
          !identical(
            app.terminalTabFor(id)?.liveTerminalTransport,
            connection,
          )) {
        return;
      }
      if (_androidTerminalInput && !_focusedAndroidTerminalTabs.add(id)) {
        _focusTerminalWithoutKeyboard(id);
      } else {
        _requestTerminalKeyboard(id);
      }
    });
  }

  /// A tab's TerminalView inside a TerminalSizeFrame: a shared session
  /// (Server Sync window, Remote Access view) keeps one grid on every device,
  /// scaled to fit here, instead of reflowing to this view's width.
  Widget _sizedTerminal(
    TerminalTabSession tab, {
    required TerminalStyle textStyle,
    required EdgeInsets padding,
    required Widget Function(bool autoResize, TerminalTheme theme) view,
  }) => ValueListenableBuilder<TerminalSizeFollow?>(
    valueListenable: tab.sizeFollow,
    builder: (context, follow, _) {
      final theme = terminalColorThemeOf(
        context,
        app.terminalTheme,
        usesWallpaper: true,
      );
      // A followed grid can leave part of a cell or a larger margin empty.
      // Paint the tint once across the pane, outside the scaled view.
      return ColoredBox(
        color: theme.background.withValues(
          alpha: wallpaperTerminalBackgroundOpacity(context),
        ),
        child: TerminalSizeFrame(
          follow: follow,
          textStyle: textStyle,
          padding: padding,
          onPreferredSize: (columns, rows) =>
              app.terminalViewGridChanged(tab.id, columns, rows),
          onTakeSize: () => app.takeTerminalSize(tab.id),
          builder: (context, autoResize) => view(autoResize, theme),
        ),
      );
    },
  );

  /// [padding] is the text inset of the pane: the native views' 12 px, or
  /// their 10 px in a live split pane.
  Widget _webTerminalInputSurface(
    TerminalTabSession tab, {
    bool autofocus = true,
    double padding = 12,
  }) {
    final focusNode = _focusNodeFor(tab.id);
    final viewKey = _viewKeyFor(tab.id);
    final terminalView = TerminalFontZoom(
      terminal: tab.terminal,
      builder: (context, fontScale) {
        final textStyle = TerminalStyle(
          fontSize: app.terminalFontSize.toDouble() * fontScale,
          fontFamily: 'monospace',
        );
        final insets = TerminalToolsInset.padding(context, padding);
        return _sizedTerminal(
          tab,
          textStyle: textStyle,
          padding: insets,
          view: (autoResize, theme) => TerminalView(
            tab.terminal,
            foregroundDecorator: TerminalKeywordHighlighter.instance,
            onLinkTap: showTerminalLink,
            onBeforePaste: (ctx, text) => confirmTerminalPaste(
              ctx,
              text,
              bracketedPasteActive: tab.terminal.bracketedPasteMode,
            ),
            key: viewKey,
            controller: _searchFor(tab).controller,
            scrollController: _searchFor(tab).scrollController,
            focusNode: focusNode,
            autofocus: autofocus,
            hardwareKeyboardOnly: false,
            readOnly: tab.state != 'connected',
            autoResize: autoResize,
            onKeyEvent: (_, event) => _handleTerminalKeyEvent(tab.id, event),
            padding: insets,
            backgroundOpacity: 0,
            textStyle: textStyle,
            theme: theme,
          ),
        );
      },
    );

    // Keep Web's editable semantics node beside the repainting terminal
    // surface. Merging it with the terminal's changing scroll semantics lets
    // Flutter detach the active DOM input during remote echo updates.
    return Stack(
      children: [
        Positioned.fill(child: ExcludeSemantics(child: terminalView)),
        // The editable node covers the pane so a pointer can focus it anywhere.
        Positioned.fill(
          child: ListenableBuilder(
            listenable: focusNode,
            builder: (context, _) => Semantics(
              label: context.l10n.sshTerminalInput,
              textField: true,
              container: true,
              enabled: tab.liveTerminalTransport != null,
              focusable: true,
              focused: focusNode.hasFocus,
              onFocus: () =>
                  _requestTerminalKeyboard(tab.id, fromUserGesture: true),
              onTap: () =>
                  _requestTerminalKeyboard(tab.id, fromUserGesture: true),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _liveSplitTerminalViews(
    WorkspaceRecord workspace,
    List<TerminalTabSession?> tabs,
  ) {
    final tree = workspace.layoutTree;
    if (tree == null) return const SizedBox.shrink();
    var splitIndex = 0;
    Widget buildNode(WorkspaceLayoutNode node) {
      if (node is WorkspaceTerminalNode) {
        final paneIndex = workspace.panes.indexWhere(
          (pane) => pane.paneId == node.paneId,
        );
        if (paneIndex < 0 || paneIndex >= tabs.length) {
          return const SizedBox.shrink();
        }
        final tab = tabs[paneIndex];
        return tab?.connection != null || tab?.telnet != null
            ? _liveSplitTerminalPane(workspace, tab!, paneIndex)
            : _disconnectedLiveSplitPane(workspace, paneIndex);
      }
      final split = node as WorkspaceSplitNode;
      final index = splitIndex++;
      return SplitWorkspaceLayoutPreview(
        keyPrefix: index == 0
            ? 'workspace-live-split'
            : 'workspace-live-split-nested-$index',
        axis: split.axis,
        ratioBasisPoints: split.splitRatioBasisPoints,
        firstPane: buildNode(split.first),
        secondPane: buildNode(split.second),
      );
    }

    final child = buildNode(tree);
    final tab = app.activeTerminalTab;
    return tab == null ? child : _terminalToolsLayout(tab, child);
  }

  Widget _liveSplitTerminalPane(
    WorkspaceRecord workspace,
    TerminalTabSession tab,
    int index,
  ) {
    final search = _searchFor(tab);
    final host = tab.host;
    final sftpActionLabel = context.l10n.browseFilesOnValuevalue(
      host?.name ?? 'terminal',
    );
    final Widget inputSurface;
    if (kIsWeb) {
      inputSurface = _webTerminalInputSurface(
        tab,
        autofocus: tab.id == app.activeTerminalTabId,
        padding: 10,
      );
    } else {
      inputSurface = MergeSemantics(
        child: Semantics(
          label: context.l10n.sshTerminalInput,
          textField: true,
          enabled: true,
          onFocus: () => _requestTerminalKeyboard(tab.id),
          onTap: () => _requestTerminalKeyboard(tab.id, fromUserGesture: true),
          child: TerminalFontZoom(
            terminal: tab.terminal,
            builder: (context, fontScale) => TerminalView(
              tab.terminal,
              foregroundDecorator: TerminalKeywordHighlighter.instance,
              onLinkTap: showTerminalLink,
              onBeforePaste: (ctx, text) => confirmTerminalPaste(
                ctx,
                text,
                bracketedPasteActive: tab.terminal.bracketedPasteMode,
              ),
              key: _viewKeyFor(tab.id),
              controller: search.controller,
              scrollController: search.scrollController,
              focusNode: _focusNodeFor(tab.id),
              autofocus:
                  tab.id == app.activeTerminalTabId && !_androidTerminalInput,
              hardwareKeyboardOnly: false,
              showKeyboardOnTap: !terminalTouchKeyboardOnDemand,
              keyboardAppearance: Theme.of(context).brightness,
              onKeyEvent: (_, event) => _handleTerminalKeyEvent(tab.id, event),
              padding: TerminalToolsInset.padding(context, 10),
              backgroundOpacity: wallpaperTerminalBackgroundOpacity(context),
              textStyle: TerminalStyle(
                fontSize: app.terminalFontSize.toDouble() * fontScale,
                fontFamily: 'monospace',
              ),
              theme: terminalColorThemeOf(
                context,
                app.terminalTheme,
                usesWallpaper: true,
              ),
            ),
          ),
        ),
      );
    }

    // Each live split pane is a frame of its own, like a session pane.
    return DialogFrame(
      id: tab.id,
      child: Container(
        key: ValueKey(
          'workspace-live-split-pane-${workspace.panes[index].paneId}',
        ),
        decoration: BoxDecoration(
          color: wallpaperWindowFill(context, const Color(0xFF080C11)),
          borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
        ),
        clipBehavior: Clip.antiAlias,
        // Stable slot: follow-splits wallpaper for this pane (incl. its chrome).
        child: WallpaperPaneBackdrop(
          child: Column(
            children: [
              SizedBox(
                height: 34,
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        context.l10n.paneValuevalueValuevalue2Valuevalue3(
                          index + 1,
                          host?.name ?? 'Terminal',
                          host?.endpoint ?? '',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 10,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: context.l10n.searchValuevalueScrollback(
                        host?.name ?? 'terminal',
                      ),
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: () {
                        app.activateTerminalTab(tab.id);
                        openTerminalSearch(tab);
                      },
                      icon: const Icon(Icons.search, size: 16),
                    ),
                    IconButton(
                      key: ValueKey(
                        'workspace-live-split-sftp-${workspace.id}-${workspace.panes[index].paneId}',
                      ),
                      tooltip: sftpActionLabel,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: () => widget.onSessionFiles(tab.id),
                      icon: const Icon(Icons.folder_open_outlined, size: 16),
                    ),
                    SizedBox(
                      width: 30,
                      height: 30,
                      child: Listener(
                        onPointerDown: (_) => app.activateTerminalTab(tab.id),
                        child: _terminalMenuButton(tab.id, compact: true),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: CloudSshSessionOverlay(
                  app: app,
                  tabId: tab.id,
                  child: GestureDetector(
                    onSecondaryTapUp: (event) => unawaited(
                      _showTerminalContextMenu(
                        context,
                        tab,
                        event.globalPosition,
                      ),
                    ),
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (_) {
                        app.activateTerminalTab(tab.id);
                        if (terminalTouchKeyboardOnDemand) {
                          // Touch only focuses; the keybar button opens the
                          // keyboard.
                          _focusTerminalWithoutKeyboard(tab.id);
                        } else {
                          _requestTerminalKeyboard(
                            tab.id,
                            fromUserGesture: true,
                          );
                        }
                      },
                      child: WallpaperTerminalBackdrop(child: inputSurface),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _disconnectedLiveSplitPane(WorkspaceRecord workspace, int index) {
    final pane = workspace.panes[index];
    final host = app.hosts.where((item) => item.id == pane.hostId).firstOrNull;
    // A dropped session keeps its menu here (history, properties, and a
    // stale tmux reference stays removable while offline).
    final tab = app.workspacePaneTerminalTab(workspace.id, pane.paneId);
    final menu = tab == null || _terminalMenuActions(tab).isEmpty
        ? null
        : Positioned(
            top: -4,
            right: -4,
            child: SizedBox(
              width: 30,
              height: 30,
              child: Listener(
                onPointerDown: (_) => app.activateTerminalTab(tab.id),
                child: _terminalMenuButton(tab.id, compact: true),
              ),
            ),
          );
    return DialogFrame(
      id: tab?.id,
      child: Container(
        key: ValueKey('workspace-live-split-pane-${pane.paneId}'),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: workspaceBlockFill(context),
          borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
        ),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: _disconnectedLiveSplitPaneBody(workspace, pane, host),
            ),
            ?menu,
          ],
        ),
      ),
    );
  }

  Widget _disconnectedLiveSplitPaneBody(
    WorkspaceRecord workspace,
    WorkspacePane pane,
    HostRecord? host,
  ) {
    final index = workspace.panes.indexOf(pane);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            context.l10n.paneValuevalueValuevalue2(
              index + 1,
              host?.name ?? context.l10n.missingHost,
            ),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.palette.muted, fontSize: 10),
          ),
          const SizedBox(height: 4),
          Text(
            host == null
                ? context.l10n.hostUnavailable
                : context.l10n.disconnected2,
            style: TextStyle(color: context.palette.muted, fontSize: 10),
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            key: ValueKey(
              'workspace-live-split-connect-${workspace.id}-${pane.paneId}',
            ),
            onPressed: host == null
                ? null
                : () async {
                    try {
                      await app.connectWorkspacePane(workspace.id, pane.paneId);
                    } catch (error) {
                      if (mounted) {
                        showWorkspaceNotice(
                          context,
                          app.friendlyError(error),
                          error: true,
                        );
                      }
                    }
                  },
            icon: const Icon(Icons.play_arrow_rounded, size: 15),
            label: Text(
              context.l10n.connect,
              style: const TextStyle(fontSize: 10),
            ),
            style: TextButton.styleFrom(
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
    );
  }

  void _focusTerminalWithoutKeyboard(String id) {
    if (app.activeTerminalTabId != id ||
        app.terminalTabFor(id)?.liveTerminalTransport == null) {
      return;
    }
    final view = _viewKeyFor(id).currentState;
    if (view != null) {
      view.requestFocusWithoutKeyboard();
    } else {
      _focusNodeFor(id).requestFocus();
    }
  }

  void _requestTerminalKeyboard(String id, {bool fromUserGesture = false}) {
    final focusNode = _focusNodeFor(id);
    final viewKey = _viewKeyFor(id);
    if (app.activeTerminalTabId != id ||
        app.terminalTabFor(id)?.liveTerminalTransport == null) {
      return;
    }
    if (fromUserGesture && focusNode.hasFocus) {
      // If connection autofocus has already placed focus, show the existing
      // Web TextInput connection on the pointer/semantic event stack itself.
      viewKey.currentState?.requestKeyboard();
    }
    focusNode.requestFocus();
    void openWhenFocused() {
      if (!mounted ||
          app.activeTerminalTabId != id ||
          app.terminalTabFor(id)?.liveTerminalTransport == null ||
          !focusNode.hasFocus) {
        return;
      }
      viewKey.currentState?.requestKeyboard();
    }

    if (fromUserGesture) {
      // FocusManager applies the request in a microtask. Open TextInput in the
      // same browser activation task so WebKit/Chromium allow the editable host
      // to attach and receive subsequent hardware keyboard events.
      scheduleMicrotask(() {
        if (focusNode.hasFocus && app.activeTerminalTabId == id) {
          openWhenFocused();
        } else {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => openWhenFocused(),
          );
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => openWhenFocused());
  }

  Future<void> _showTerminalCommandSuggestions(TerminalTabSession tab) async {
    if (tab.connection == null ||
        tab.closed ||
        app.activeTerminalTabId != tab.id) {
      return;
    }
    var queryText = '';
    String? selectedCommand;
    selectedCommand = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final suggestions = app.terminalCommandSuggestionsFor(
            tab.id,
            queryText,
          );
          return AlertDialog(
            scrollable: true,
            key: const ValueKey('terminal-command-suggestions-dialog'),
            title: Text(context.l10n.commandSuggestions),
            content: SizedBox(
              width: appDialogWidth(context, 620),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.l10n.searchThisHostsCompletedCommandsPlain),
                  const SizedBox(height: 12),
                  TextField(
                    textAlignVertical: TextAlignVertical.center,
                    key: const ValueKey('terminal-command-suggestion-query'),
                    autofocus: true,
                    onChanged: (value) =>
                        setDialogState(() => queryText = value),
                    decoration: InputDecoration(
                      labelText: context.l10n.filterCommands,
                      prefixIcon: const Icon(Icons.search),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (queryText.trim().isEmpty)
                    Text(context.l10n.typeACommandFragmentToSee)
                  else if (suggestions.isEmpty)
                    Text(context.l10n.noMatchingSingleLineCommands)
                  else ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        context.l10n.countSuggestions(suggestions.length),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 180),
                      // The dialog scrolls and asks for intrinsic sizes, which
                      // a lazy list has not.
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (
                              var index = 0;
                              index < suggestions.length;
                              index++
                            )
                              ListTile(
                                key: ValueKey(
                                  'terminal-command-suggestion-$index',
                                ),
                                dense: true,
                                title: Text(
                                  suggestions[index],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                  ),
                                ),
                                onTap: () => Navigator.pop(
                                  dialogContext,
                                  suggestions[index],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(context.l10n.close),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || selectedCommand == null) return;
    if (!app.insertTerminalCommandSuggestionFor(tab.id, selectedCommand)) {
      showWorkspaceNotice(
        context,
        context.l10n.theTerminalChangedBeforeTheSuggestion,
        error: true,
      );
      return;
    }
    _requestTerminalKeyboard(tab.id, fromUserGesture: true);
  }

  KeyEventResult _handleTerminalKeyEvent(String tabId, KeyEvent event) {
    final windowResult = handleNewWindowKeyEvent(context, event);
    if (windowResult == KeyEventResult.handled) return windowResult;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    return dispatchTerminalShortcut(
      bindings: app.terminalShortcutBindings,
      logicalKey: event.logicalKey,
      controlPressed: HardwareKeyboard.instance.isControlPressed,
      metaPressed: HardwareKeyboard.instance.isMetaPressed,
      altPressed: HardwareKeyboard.instance.isAltPressed,
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      platform: defaultTargetPlatform,
      onAction: (action) {
        final tab = app.terminalTabFor(tabId);
        if (tab == null || tab.connection == null) return;
        switch (action) {
          case TerminalShortcutAction.search:
            toggleSearchField(tab);
          case TerminalShortcutAction.searchNext:
            final search = _terminalSearches[tabId];
            if (!_tools.open || search == null) {
              openTerminalSearch(tab);
            } else {
              search.nextMatch();
            }
          case TerminalShortcutAction.searchPrevious:
            final search = _terminalSearches[tabId];
            if (!_tools.open || search == null) {
              openTerminalSearch(tab);
            } else {
              search.previousMatch();
            }
          case TerminalShortcutAction.disconnect:
            unawaited(app.disconnectTerminalTab(tabId));
        }
      },
    );
  }

  void _openTerminalTools(
    TerminalTabSession tab,
    TerminalToolsSection section,
  ) {
    app.activateTerminalTab(tab.id);
    _focusNodeFor(tab.id).unfocus();
    openTerminalSearch(tab);
    setState(() => _tools.show(section));
  }

  Widget _terminalToolsLayout(TerminalTabSession tab, Widget child) {
    final search = _searchFor(tab);
    if (_tools.open && _searchTarget != tab.id) {
      final previous = _terminalSearches[_searchTarget];
      _searchTarget = tab.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (previous != _terminalSearches[_searchTarget]) {
          previous?.clearQuery();
        }
        if (!_tools.open || _searchTarget != tab.id) return;
        search.updateQuery(_tools.query.text);
      });
    }
    return TerminalToolsLayout(
      sidebar: _tools.open
          // The sidebar works on this tab's session: for the MCP ui_*
          // tools it belongs to that session's machine, like the pane.
          ? McpUiScope.frame(
              tab.id,
              child: TerminalToolsSidebar(
                key: const ValueKey('workspace-terminal-tools'),
                section: _tools.section,
                showQuery: _tools.showQuery,
                onSection: (section) => setState(() => _tools.show(section)),
                onClose: _closeTerminalSearch,
                query: _tools.query,
                queryFocus: _tools.focus,
                onQuery: search.updateQuery,
                searchStatus: search.matchCountLabel,
                previous: search.matches.isEmpty ? null : search.previousMatch,
                next: search.matches.isEmpty ? null : search.nextMatch,
                searchHistory: _tools.history,
                onSearchKey: (_, event) =>
                    _handleTerminalKeyEvent(tab.id, event),
                loadCommands: () async => terminalQuickCommands(app.snippets),
                editCommand: (existing) async {
                  final draft = await editTerminalQuickCommand(
                    context,
                    existing: existing,
                  );
                  if (draft == null ||
                      !mounted ||
                      tab.closed ||
                      app.workspaceLocked) {
                    return;
                  }
                  final original = app.snippets
                      .where((s) => s.id == draft.id)
                      .firstOrNull;
                  if (existing != null &&
                      (original == null ||
                          original.body != existing.command ||
                          terminalQuickCommands([original]).isEmpty)) {
                    throw StateError(context.l10n.snippetChanged);
                  }
                  await app.saveSnippet(
                    updateTerminalQuickCommand(original, draft),
                  );
                },
                deleteCommand: (item) async {
                  final original = app.snippets
                      .where((s) => s.id == item.id)
                      .firstOrNull;
                  if (original != null) await app.deleteSnippet(original);
                },
                history: () => [
                  for (final command
                      in app.shellIntegrationHistoryFor(tab.id).reversed)
                    TerminalCommandItem(
                      id: '${command.commandId}-${command.completedAt.microsecondsSinceEpoch}',
                      title: context.l10n.tolocalExitExitstatus(
                        command.completedAt.toLocal(),
                        command.exitStatus,
                      ),
                      command: command.command,
                    ),
                ],
                historyChanges: app,
                onInsert: (command) {
                  if (!isSafeTerminalCommand(command) ||
                      app.activeTerminalTabId != tab.id ||
                      tab.closed ||
                      tab.state != 'connected' ||
                      app.workspaceLocked) {
                    return false;
                  }
                  app.sendTerminalInputFor(tab.id, command);
                  _requestTerminalKeyboard(tab.id, fromUserGesture: true);
                  return true;
                },
                onConfigureHistory: () =>
                    showShellIntegrationDialog(context, app, tab),
                onClearHistory: () => app.clearTerminalShellHistoryFor(tab.id),
                historyNotice: () => app.shellIntegrationActiveFor(tab.id)
                    ? null
                    : context.l10n.completedCommandsAreRecordedAfterEnabling2,
              ),
            )
          : null,
      child: child,
    );
  }

  void openTerminalSearch(TerminalTabSession tab) {
    _searchFor(tab);
    setState(() => _tools.show(TerminalToolsSection.search));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _tools.open &&
          _tools.showQuery &&
          _tools.section == TerminalToolsSection.search) {
        _tools.focus.requestFocus();
      }
    });
  }

  /// Binds the shared forwarding dialog to this tab's Host inside the Vault
  /// that was active when it opened. Profiles persist through the normal
  /// encrypted Host save path; the runtime follows the tab's live connection.
  Future<void> _openPortForwarding(TerminalTabSession tab) async {
    final hostId = tab.host?.id;
    final vaultId = app.activeVault?.id;
    bool inScope() =>
        hostId != null && vaultId != null && app.activeVault?.id == vaultId;
    await showSshPortForwardingDialog(
      context,
      hostName: tab.host?.name ?? 'SSH',
      changes: app,
      storageDescription: context.l10n.profilesAreEncryptedInsideThisHost,
      // Forwards belong to the Host's SSH endpoint.
      profiles: () => inScope()
          ? app.hosts
                .where((host) => host.id == hostId)
                .firstOrNull
                ?.tryForProtocol(HostProtocol.ssh)
                ?.portForwardProfiles
          : null,
      saveProfiles: (profiles) {
        if (!inScope()) {
          throw StateError(context.l10n.theVaultChangedReopenPortForwarding);
        }
        return app.saveHostPortForwardProfiles(
          hostId: hostId!,
          profiles: profiles,
        );
      },
      manager: () => tab.closed || tab.state != 'connected'
          ? null
          : tab.connection?.portForwards,
      canEdit: () => inScope() && app.activeVault?.canWrite == true,
      readOnlyReason: context.l10n.youHaveReadOnlyAccessTo,
      describeSaveError: (_) => context.l10n.couldNotSaveForwardingSettingsSync,
    );
    // Menu labels show the running count; refresh them after the dialog.
    if (mounted) setState(() {});
  }

  void _closeTerminalSearch() {
    _terminalSearches[_searchTarget]?.clearQuery();
    _searchTarget = null;
    setState(_tools.close);
  }

  void _pruneClosedTerminalState() {
    final openIds = app.terminalTabs.map((tab) => tab.id).toSet();
    for (final id in _terminalFocusNodes.keys.toList()) {
      if (!openIds.contains(id)) _terminalFocusNodes.remove(id)?.dispose();
    }
    _terminalViewKeys.removeWhere((id, _) => !openIds.contains(id));
    _focusedAndroidTerminalTabs.removeWhere((id) => !openIds.contains(id));
    for (final id in _terminalSearches.keys.toList()) {
      if (!openIds.contains(id)) _terminalSearches.remove(id)?.dispose();
    }
  }
}

class _TerminalWelcome extends StatelessWidget {
  const _TerminalWelcome({this.errorMessage});
  final String? errorMessage;

  // Welcome ⇄ connection-failed swap replays a short fade + 4 px lift so the
  // error reads as a new state; the panel holds no session or input.
  @override
  Widget build(BuildContext context) => MotionEntrance(
    trigger: errorMessage == null,
    duration: MotionDurations.standard,
    offset: const Offset(0, 4),
    child: _content(context),
  );

  Widget _content(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            color: context.palette.lime.withValues(alpha: .1),
            borderRadius: BorderRadius.circular(
              AppDensity.of(context).radiusLg,
            ),
          ),
          child: Icon(
            Icons.terminal_rounded,
            size: 29,
            color: context.palette.lime,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          errorMessage == null
              ? currentL10n.secureTerminalWorkspace
              : currentL10n.sshConnectionFailed,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        if (errorMessage != null) ...[
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.red, height: 1.45),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
