import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../controller/workspace_types.dart';
import '../../../desktop/window/desktop_tab_windows.dart';
import '../../../desktop/window/desktop_window.dart';
import '../../../domain/models.dart';
import '../../../platform/application_windows.dart';
import '../../../remote_access/attach/host_requester.dart';
import '../../../remote_access/attach/opened_hosts.dart';
import '../../../remote_access/attach/session_viewer.dart';
import '../../../ssh/native_ssh_connection.dart';
import '../../../ssh/ssh_service.dart';
import '../../../terminal/live_terminal_window.dart';
import '../../../terminal/moved_tab.dart';
import '../../../terminal/terminal_shell_history.dart';
import '../../../terminal/terminal_tab_recovery.dart';
import '../../../terminal/terminal_tab_resources.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../../../terminal/terminal_tabs.dart';
import '../../../workspace/workspace_tmux.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'connection_contracts.dart';

const _uuid = Uuid();

/// Creates, transfers, retries and closes tabs without losing the owning generation.
mixin TabLifecycle on WorkspaceContext
    implements TerminalLaunch, DesktopLaunch, ConsoleLaunch, SourceLaunch {
  @protected
  RemoteSessionViewer get remoteViewer;
  @protected
  RemoteHostRequester get remoteHostRequester;
  @protected
  RemoteOpenedHosts get remoteOpenedHosts;
  @protected
  WorkspaceTmux get workspaceTmux;
  @protected
  TerminalShellHistory get terminalHistory;
  @protected
  void clearShellIntegrationFor(
    TerminalTabSession tab, {
    bool clearHistory = false,
  });
  HostRecord? savedHostView(String hostId, HostProtocol protocol);
  Future<void> openCloudSshTab(HostRecord host, {bool activate = true});
  @protected
  Future<void> attachCloudSsh(TerminalTabSession tab);
  @protected
  void closePendingConsole(TerminalTabSession tab);
  @protected
  HostRecord hostSavedNow(HostRecord host);
  void sendTerminalInputFor(String? id, String input);
  void resizeTerminalFor(String? id, int columns, int rows);
  @protected
  void markTabInput(TerminalTabSession tab);

  late final _tabCloser = TerminalTabCloser(
    tabs: tabRegistry,
    closeWindows: (tab) => tab.desktop != null
        ? DesktopTabWindows.closeAll(
            windows: ApplicationWindows.instance,
            owner: this,
            tabId: tab.id,
          )
        : ApplicationWindows.instance.closeSession(this, tab.id),
    closeOwner: () => ApplicationWindows.instance.closeOwner(this),
    removed: (id) {
      terminalTabClosures++;
      workspacePanes.unbindTab(id);
      notifyListenersIfAlive();
      if (!workspaceDisposed) remoteSessionReporter.markChanged();
    },
    cleared: () {
      workspacePanes.clearBindings();
      legacySftpEntries = [];
      notifyListenersIfAlive();
      if (!workspaceDisposed) remoteSessionReporter.markChanged();
    },
    release: _closeTerminalTabResources,
  );

  /// Shows a terminal tab that was moved out of another Atermius window as
  /// a tab of this workspace. The session stays in that window: this tab
  /// shows what it prints and passes on what is typed, and closing it ends
  /// the session there. When that window ends the mirror instead (its
  /// session closed, or it took the tab back) the tab leaves this tab bar.
  /// Call [LiveTerminalWindowClient.confirmReady] once the tab is on screen.
  String showMovedTerminalTab(LiveTerminalWindowClient client) {
    final tab = addDeviceTab(
      HostRecord(id: _uuid.v4(), name: client.title, address: 'localhost'),
    );
    releaseTerminalRecovery(tab);
    tab.moved = client;
    tab.movedHostId = client.hostId;
    // A moved terminal is SSH when it offers files; otherwise the Host's
    // terminal protocol (see [movedTabHost]).
    tab.movedHostProtocol = client.canOpenFiles ? HostProtocol.ssh : null;
    tab.console = MovedTerminalConsole(client);
    tab.state = 'connected';
    // What the session printed so far, then everything it prints.
    client.attach(tab.terminal);
    notifyListeners();
    unawaited(_closeMovedTabWhenEnded(tab, client.done));
    return tab.id;
  }

  /// As [showMovedTerminalTab], for a remote desktop tab.
  String showMovedDesktopTab(MirroredDesktopSession desktop) {
    final saved = hosts.where((host) => host.id == desktop.hostId).firstOrNull;
    final tab = addDeviceTab(
      (saved == null ? null : _movedDesktopView(saved, desktop.hostProtocol)) ??
          HostRecord(
            id: _uuid.v4(),
            name: desktop.title,
            address: 'localhost',
            protocol: desktop.hostProtocol ?? HostProtocol.rdp,
          ),
    );
    releaseTerminalRecovery(tab);
    tab.movedHostId = desktop.hostId;
    tab.movedHostProtocol = desktop.hostProtocol;
    tab.desktop = desktop;
    tab.state = desktop.state;
    desktop.addListener(() {
      if (!isTerminalTabOpen(tab) || !identical(tab.desktop, desktop)) return;
      tab.state = desktop.state;
      notifyListenersIfAlive();
    });
    notifyListeners();
    unawaited(_closeMovedTabWhenEnded(tab, desktop.done));
    return tab.id;
  }

  /// The saved Host a moved tab belongs to, when this Vault has it, as its
  /// view for the protocol the moved session uses.
  HostRecord? movedTabHost(TerminalTabSession tab) {
    final id = tab.movedHostId;
    final saved = id == null
        ? null
        : hosts.where((host) => host.id == id).firstOrNull;
    if (saved == null) return null;
    if (tab.desktop != null) {
      return _movedDesktopView(saved, tab.movedHostProtocol);
    }
    final protocol = tab.movedHostProtocol;
    if (protocol != null) return saved.tryForProtocol(protocol);
    final view = terminalProtocolView(saved);
    return view.protocol.isTerminal ? view : null;
  }

  /// [saved] as the desktop protocol a moved desktop uses: [protocol] when
  /// known, else the Host's first desktop protocol. Null when it offers none.
  static HostRecord? _movedDesktopView(
    HostRecord saved,
    HostProtocol? protocol,
  ) {
    if (protocol != null) return saved.tryForProtocol(protocol);
    for (final candidate in saved.protocols) {
      if (!candidate.isTerminal) return saved.forProtocol(candidate);
    }
    return null;
  }

  // The session is another window's: nothing here may reconnect it.
  @protected
  void releaseTerminalRecovery(TerminalTabSession tab) =>
      TerminalTabRecovery.release(tab);

  Future<void> _closeMovedTabWhenEnded(
    TerminalTabSession tab,
    Future<void> ended,
  ) async {
    try {
      await ended;
      if (!workspaceDisposed && isTerminalTabOpen(tab)) {
        await closeTerminalTab(tab.id);
      }
    } on Object {
      // Closing never reports.
    }
  }

  late final _tabRecovery = TerminalTabRecovery(
    tabs: tabRegistry,
    scope: () {
      if (workspaceDisposed ||
          workspaceLocked ||
          stage != ClientStage.workspace) {
        return null;
      }
      return (
        authGeneration: loginGeneration,
        vaultGeneration: selectionGenerationCounter,
        apiGeneration: serverSelectionGeneration,
        accountId: session?.accountId,
        deviceId: identity?.deviceId,
        vaultId: activeVault?.id,
      );
    },
    hosts: hosts,
    savedNow: hostSavedNow,
    requested: noteHostRequested,
    terminal: (host, tab) => connectTerminalTab(host, reuseTab: tab),
    desktop: (host, tab) => openDesktopTab(host, reuseTab: tab),
    bySource: (host, tab, current) => openHostBySource(
      host,
      reuseTab: tab,
      retryCurrent: current,
      sourceOverride: tab.sourceOverride,
      allowServerSync: tab.sourceAllowsServerSync,
    ),
    console: (tab) async {
      await connectConsoleTab(
        shell: tab.consoleShell,
        serialPort: tab.consoleSerialPort,
        baudRate: tab.consoleBaudRate ?? 115200,
        reuseTab: tab,
      );
    },
    attachCloud: attachCloudSsh,
    attachRemote: (tab) => remoteViewer.reattachTerminal(tab),
    openCloud: openCloudSshTab,
    disconnect: disconnectTerminalTab,
    close: closeTerminalTab,
    friendlyError: friendlyError,
    changed: notifyListenersIfAlive,
  );

  @protected
  @override
  void installTerminalRecovery(TerminalTabSession tab) =>
      _tabRecovery.install(tab);

  /// Registers and selects a new SSH tab before any asynchronous work so the
  /// user sees the attempt immediately and can stop or close it. With
  /// [activate] false the tab is only added to the tab bar.
  @protected
  TerminalTabSession openPendingSshTab(
    HostRecord host,
    void Function(String tabId)? onTabOpened, {
    bool activate = true,
  }) {
    if (activate) {
      selectedHost = host;
      page = WorkspacePage.terminal;
    }
    final tab = createTerminalTab(id: _uuid.v4(), host: host);
    tab.connectionGeneration++;
    tab.state = 'connecting';
    tabRegistry.add(tab, activate: activate);
    installTerminalRecovery(tab);
    tab.connectProgress.begin();
    onTabOpened?.call(tab.id);
    notifyListeners();
    return tab;
  }

  @protected
  void failTerminalConnectAttempt(
    TerminalTabSession tab,
    int? progressAttempt,
    Object error,
  ) => _tabRecovery.fail(tab, progressAttempt, error);

  @protected
  String connectFailureMessage(Object error) =>
      _tabRecovery.failureMessage(error);

  bool canRetryTerminalConnect(String id) => _tabRecovery.canRetry(id);

  /// Stop loading but retain the tab with its retry and close controls.
  Future<void> cancelTerminalConnect(String id) => _tabResources.cancel(id);

  Future<void> retryTerminalConnect(String id) => _tabRecovery.retry(id);

  /// The temporary jump host of a tab, when it is still a saved Host.
  HostRecord? temporaryJumpHostFor(String id) {
    final jumpId = tabsById[id]?.temporaryJumpHostId;
    if (jumpId == null) return null;
    return savedHostView(jumpId, HostProtocol.ssh);
  }

  /// Whether the failed/stopped surface of [id] may offer a temporary jump
  /// host: an SSH tab whose retry is allowed.
  bool canUseTemporaryJumpHost(String id) => _tabRecovery.canUseJump(id);

  /// A temporary jump changes only this tab. Null restores the saved route.
  Future<void> retryTerminalConnectVia(String id, String? jumpHostId) =>
      _tabRecovery.retryVia(id, jumpHostId);

  Future<void> reconnectTerminalTab(String id) => _tabRecovery.reconnect(id);

  /// Ends the transport while retaining the tab, layout and scrollback.
  Future<void> disconnectTerminalTab(String id) => _tabResources.disconnect(id);

  late final _tabResources = TerminalTabResources(
    tabs: tabRegistry,
    locked: () => workspaceLocked,
    invalidate: _tabRecovery.invalidate,
    closeTab: closeTerminalTab,
    detachHost: (tab) => remoteHostRequester.detach(tab),
    cancelViewer: (tab) => remoteViewer.opens.cancel(tab),
    stopRemote: (tab) {
      remoteOpenedHosts.close(tab.id);
      if (tab.remoteSpawnedHost) {
        remoteHostRequester.dropLink(tab);
      } else {
        remoteViewer.stop(tab);
      }
    },
    closePendingConsole: closePendingConsole,
    detachTmux: (id) => workspaceTmux.detach(id),
    clearShell: clearShellIntegrationFor,
    remoteRefusal: noteRemoteEgressRefusal,
    cleanupEnded: _cleanupEndedTerminalConnection,
    friendlyError: friendlyError,
    changed: notifyListenersIfAlive,
  );

  @protected
  void handleTerminalConnectionEnded(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  }) => _tabResources.ended(tab, connection, error: error);

  @protected
  void noteRemoteEgressRefusal(TerminalTabSession tab) =>
      _tabRecovery.noteRemoteRefusal(tab);

  @protected
  void noteReconnectFailure(
    TerminalTabSession tab,
    String message, {
    required bool remoteRefusal,
  }) => TerminalTabRecovery.noteFailure(
    tab,
    message,
    remoteRefusal: remoteRefusal,
  );

  Future<void> _cleanupEndedTerminalConnection(
    StreamSubscription<String>? subscription,
    SshConnection? connection,
  ) => TerminalTabResources.cleanup(subscription, connection);

  @protected
  Future<List<String>?> requestTerminalUserInfo(
    TerminalTabSession tab,
    HostRecord host,
    SSHUserInfoRequest request,
  ) => requestSshUserInfo(
    host: host,
    request: request,
    current: () => isTerminalTabOpen(tab),
    ask: remoteOpenedHosts[tab.id]?.askUserInfo ?? askSshUserInfo,
    cancelled: tab.sshAuthenticationCancelled.future,
  );

  @protected
  @override
  TerminalTabSession createTerminalTab({
    required String id,
    required HostRecord? host,
  }) {
    final tab = TerminalTabSession(
      id: id,
      host: host,
      shellHistoryVaultId: activeVault?.id,
    );
    terminalHistory.bind(tab);
    tab.terminal.onOutput = (text) {
      if (!tab.cloudRenderingOutput && !tab.terminal.writing) {
        terminalJoinHost?.typed(terminalJoinKey(tab));
        markTabInput(tab);
      }
      sendTerminalInputFor(id, text);
    };
    tab.terminal.onResize = (columns, rows, _, _) =>
        resizeTerminalFor(id, columns, rows);
    return tab;
  }

  @protected
  Future<void> restoreTerminalShellHistory(TerminalTabSession tab) =>
      terminalHistory.restore(tab);

  @protected
  @override
  TerminalTabSession? compatibilityTerminalTab({bool create = false}) {
    final active = activeTerminalTab;
    if (active != null) return active;
    if (!create) return null;
    final id = 'legacy-${_uuid.v4()}';
    final tab = createTerminalTab(id: id, host: selectedHost);
    tab.state = 'disconnected';
    tabRegistry.add(tab);
    tab.shellHistoryRestoration = restoreTerminalShellHistory(tab);
    unawaited(tab.shellHistoryRestoration);
    return tab;
  }

  @override
  Future<void> closeTerminalTab(String id) => _tabCloser.close(id);

  Future<void> disconnectAllTerminalTabs() => _tabCloser.closeAll();

  Future<void> _closeTerminalTabResources(TerminalTabSession tab) =>
      _tabResources.release(tab);
}
