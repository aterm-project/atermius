import '../app_controller.dart';
import '../terminal/connect_progress.dart';
import 'mcp_prompts.dart';
import 'mcp_ui.dart';
import 'mcp_workspace.dart';

/// [ui] operates the window that shows [app] for the `ui_*` tools,
/// [dialogOpen] tells whether a dialog is open over a tab's pane, and
/// [uiFrame] resolves panes that are not sessions (file managers): see
/// [McpWorkspace.uiFrame].
McpWorkspace appMcpWorkspace(
  AppController app, {
  McpUiDriver? ui,
  bool Function(String tabId)? dialogOpen,
  String? Function(String frameId)? uiFrame,
  McpPasswordExport? requestPasswordExport,
}) => McpWorkspace(
  ui: ui,
  requestPasswordExport: requestPasswordExport,
  uiFrame: (id) => uiFrame?.call(id) ?? mcpDefaultUiFrame(id),
  scope: () => _cloudScope(app),
  // Host/session counters are computed by the tool runner from the
  // policy-filtered lists so denied machines are never counted.
  describe: () => {'mode': 'account', 'vault_id': app.currentVaultId},
  hosts: () => List.of(app.hosts),
  groups: () => [
    for (final group in app.groups)
      McpGroup(id: group.id, name: group.name, parentId: group.parentId),
  ],
  sessions: () => app.terminalTabs
      .map(
        (tab) => McpSession(
          id: tab.id,
          name: tab.host?.name ?? 'Console',
          kind: _isConsoleTab(tab)
              ? 'console'
              : tab.host?.protocol.name ?? 'ssh',
          hostId: _isConsoleTab(tab) ? null : tab.host?.id,
          state: tab.state,
          isAlive: () => !tab.closed && app.terminalTabs.contains(tab),
          terminal: tab.desktop == null ? tab.terminal : null,
          connection: tab.connection,
          desktop: tab.desktop,
          notice: tab.desktop?.showNotice,
          isFocused: () =>
              app.activeTerminalTabId == tab.id &&
              app.page == WorkspacePage.terminal,
          prompt: () => _tabPrompt(tab),
          dialogOpen: dialogOpen == null ? null : () => dialogOpen(tab.id),
          // What the pane shows for a failed attempt; never credentials.
          error: () => tab.connectProgress.phase == ConnectPhase.failed
              ? tab.connectProgress.error ?? tab.errorMessage
              : tab.state == 'failed' || tab.state == 'disconnected'
              ? tab.errorMessage
              : null,
          input: (text) => app.sendTerminalInputFor(tab.id, text),
          focus: () {
            app.activateTerminalTab(tab.id);
            app.showWorkspacePage(WorkspacePage.terminal);
          },
          close: () => app.closeTerminalTab(tab.id),
        ),
      )
      .toList(),
  // MCP runs commands over this device's own SSH connection: a Host whose
  // source is another device connects through its egress (design §7.7a).
  connect: (host) =>
      app.openTerminalTab(host, userStarted: false, remoteSpawn: false),
  openConsole: app.openConsoleTab,
);

/// Identifies the authorization (and stored MCP policy) scope: the pinned
/// server instance and space, the account and the Vault. Null while locked or
/// before the server identity is known, which denies all MCP access.
String? _cloudScope(AppController app) {
  final instance = app.instance;
  final session = app.session;
  if (!app.authenticated ||
      app.workspaceLocked ||
      app.activeVault == null ||
      instance == null ||
      session == null ||
      instance.instanceId.isEmpty ||
      instance.serverSpaceId.isEmpty) {
    return null;
  }
  return 'cloud:${instance.instanceId}:${instance.serverSpaceId}:'
      '${session.accountId}:${app.currentVaultId}';
}

// Keep a failed Shell/serial startup identifiable without exposing its
// synthetic Host id as a saved SSH host. A saved Host opened via
// `spawn.session` (`remoteSpawnedHost`) keeps its real Host protocol and id.
bool _isConsoleTab(TerminalTabSession tab) =>
    (tab.console != null && !tab.remoteSpawnedHost) ||
    tab.consoleShell != null ||
    tab.consoleSerialPort != null;

/// The question [tab] waits on: an SSH host key review asked inside its pane
/// or the RDP certificate review of its desktop session.
McpSessionPrompt? _tabPrompt(TerminalTabSession tab) =>
    mcpConnectPrompt(tab.connectProgress, (question, answer) {
      final request = question.request;
      return request is KnownHostApprovalRequest
          ? mcpSshHostKeyPrompt(
              question: question,
              host: request.host,
              port: request.port,
              algorithm: request.algorithm,
              fingerprint: request.fingerprint,
              previouslyRevoked: request.previouslyRevoked,
              legacyAlgorithms: request.legacyAlgorithms,
              offline: request.offlineTransportUnavailable,
              answer: answer,
            )
          : null;
    }) ??
    mcpRdpCertificatePrompt(tab.desktop);
