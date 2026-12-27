import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../attachments/attachment_file_saver.dart';
import '../../../controller/workspace_types.dart';
import '../../../domain/models.dart';
import '../../../domain/snippet_invocation.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/attach/terminal_attach_handler.dart';
import '../../../sftp/sftp_session_service.dart';
import '../../../sftp/sftp_text_editor_service.dart';
import '../../../ssh/ssh_service.dart';
import '../../../sync/sync_repository.dart';
import '../../../terminal/cloud_ssh_sessions.dart';
import '../../../terminal/shell_history_storage.dart';
import '../../../terminal/shell_history_sync.dart';
import '../../../terminal/shell_integration_protocol.dart';
import '../../../terminal/snippet_execution_service.dart';
import '../../../terminal/snippet_review.dart';
import '../../../terminal/terminal_shell_history.dart';
import '../../../terminal/terminal_tab_io.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../../../workspace/workspace_tmux.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'connection_contracts.dart';

/// File and command actions, shell history, keyboard input and size negotiation.
mixin TerminalCommands on WorkspaceContext implements HostCredentials, SshHops {
  @override
  RemoteTerminalAttachments get remoteTerminalAttachments;
  @protected
  WorkspaceTmux get workspaceTmux;
  Future<KnownHostTrustStatus> knownHostTrustStatus({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
  });
  @protected
  Future<String> fingerprintConnectionCredential(CredentialRecord credential);
  @protected
  CloudSshSessions get cloudSessions;

  late final _historyStorage = ShellHistoryStorage(
    database: database,
    crypto: crypto,
    available: () => !workspaceDisposed && !workspaceLocked && !exiting,
    scope: () => (
      login: workspaceOwner,
      baseUrl: api?.baseUrl ?? serverUrl,
      accountId: session?.accountId,
      identity: identity,
    ),
  );

  @protected
  late final shellHistorySync = ShellHistorySync(
    storage: _historyStorage,
    preferences: secureStore,
    vault: () => activeVault,
    selection: () => selectionGenerationCounter,
    repository: () => WorkspaceKeys.of(this).repository,
    vaultKey: (id) => WorkspaceKeys.of(this).vaults.active[id],
    hosts: hosts,
    reload: reloadRecords,
    scheduleSync: () => automaticSync.scheduleEdit(),
    changed: notifyListenersIfAlive,
  );

  @protected
  late final terminalHistory = TerminalShellHistory(
    storage: _historyStorage,
    tabFor: terminalTabFor,
    activeTabId: () => activeTerminalTabId,
    vaultId: () => activeVault?.id,
    records: shellHistoryRecords,
    snippets: snippets,
    sendInput: sendTerminalInputFor,
    changed: notifyListenersIfAlive,
    recorded: shellHistorySync.recorded,
  );

  /// Starts an opt-in Bash shell-integration binding for [tabId]. The returned
  /// command is for the user to inspect and paste into the interactive shell;
  /// it is never sent over SSH by this method. Completed events are stored in
  /// the account/device's encrypted local history when that scope is present.
  String enableShellIntegrationFor(String tabId) =>
      terminalHistory.enable(tabId);

  void disableShellIntegrationFor(String tabId) =>
      terminalHistory.disable(tabId);

  bool shellIntegrationActiveFor(String tabId) => terminalHistory.active(tabId);

  List<ShellIntegrationCompletedCommand> shellIntegrationHistoryFor(
    String tabId,
  ) => terminalHistory.history(tabId);

  List<String> terminalCommandSuggestionsFor(String tabId, String query) =>
      terminalHistory.suggestions(tabId, query);

  bool insertTerminalCommandSuggestionFor(String tabId, String command) =>
      terminalHistory.insert(tabId, command);

  bool get shellHistorySyncEnabled => shellHistorySync.enabled;

  Future<void> loadShellHistorySyncPreference({bool Function()? isCurrent}) =>
      shellHistorySync.load(isCurrent: isCurrent);

  Future<void> setShellHistorySyncEnabled(bool enabled) =>
      shellHistorySync.setEnabled(enabled);

  Future<void> clearTerminalShellHistoryFor(String tabId) =>
      terminalHistory.clear(tabId);

  @protected
  void clearShellIntegrationFor(
    TerminalTabSession tab, {
    bool clearHistory = false,
  }) {
    tab.disableShellIntegration(clearHistory: clearHistory);
  }

  late final _tabIo = TerminalTabIo(
    tabs: tabRegistry,
    disposed: () => workspaceDisposed,
    locked: () => workspaceLocked,
    tmuxInput: workspaceTmux.input,
    tmuxResize: workspaceTmux.resize,
    oversizedPaste: () => showError(currentL10n.telnetInputTooLarge),
    resized: (id, tab, columns, rows) {
      if (tab != null) terminalJoinHost?.resized(terminalJoinKey(tab));
      remoteTerminalAttachments.sessionResized(id, columns, rows);
    },
    localTookSize: (id) => remoteTerminalAttachments.localTookSize(id),
    requestCloudSize: _requestCloudSize,
    sendCloudSize: _sendCloudSize,
    cloudTypedIn: _cloudTypedIn,
    changed: notifyListenersIfAlive,
  );

  void sendTerminalInputFor(String? id, String input) =>
      _tabIo.input(id, input);

  void resizeTerminalFor(String? id, int columns, int rows) =>
      _tabIo.resize(id, columns, rows);

  void terminalViewGridChanged(String id, int columns, int rows) =>
      _tabIo.gridChanged(id, columns, rows);

  void takeTerminalSize(String id) => _tabIo.takeSize(id);

  /// Typing in a Server Sync window that follows another device's size
  /// makes this window decide it (like tmux's `window-size latest`): the
  /// device in use shows the session at its own size, the others scale it.
  /// This also recovers when the device that decided the size is gone.
  void _cloudTypedIn(TerminalTabSession tab) {
    if (tab.cloudSizeOwner || tab.sizeFollow.value?.canTake != true) return;
    takeTerminalSize(tab.id);
  }

  @protected
  void markTabInput(TerminalTabSession tab) => _tabIo.typedIn(tab);

  @internal
  void followViewerSize(TerminalTabSession tab, int columns, int rows) =>
      _tabIo.followViewer(tab, columns, rows);

  @internal
  void endViewerSize(TerminalTabSession tab) => _tabIo.endViewer(tab);

  void _requestCloudSize(TerminalTabSession tab, int columns, int rows) =>
      cloudSessions.size.request(tab, columns, rows);

  void _sendCloudSize(TerminalTabSession tab, int columns, int rows) =>
      cloudSessions.size.send(tab, columns, rows);

  @protected
  void applySessionSize(TerminalTabSession tab, int columns, int rows) =>
      _tabIo.applySize(tab, columns, rows);

  TerminalTabSession? _fileOrSnippetTab(String? id) =>
      id == null ? activeTerminalTab : tabsById[id];

  late final _sftpSessions = SftpSessionService(
    tabFor: _fileOrSnippetTab,
    isTabOpen: isTerminalTabOpen,
    onChanged: notifyListeners,
    onNotice: showNotice,
    onError: showError,
    friendlyError: friendlyError,
    saveFile: saveAttachmentFile,
  );

  Future<void> makeSftpDirectory(String name, {String? sessionId}) =>
      _sftpSessions.makeSftpDirectory(name, sessionId: sessionId);

  Future<SftpTextSaveResult> saveSftpTextFile(
    SftpTextDocument document,
    String text, {
    Uint8List? expectedRemoteBytes,
    String? saveAsName,
    String? sessionId,
  }) => _sftpSessions.saveSftpTextFile(
    document,
    text,
    expectedRemoteBytes: expectedRemoteBytes,
    saveAsName: saveAsName,
    sessionId: sessionId,
  );

  Future<void> downloadSftpFile(
    String name, {
    String? sessionId,
    String? remotePath,
    int? maximumBytes,
  }) => _sftpSessions.downloadSftpFile(
    name,
    sessionId: sessionId,
    remotePath: remotePath,
    maximumBytes: maximumBytes,
  );

  late final _snippetExecution = SnippetExecutionService(
    review: SnippetReview(
      sessionFor: (id) => SnippetSession.fromTab(_fileOrSnippetTab(id)),
      hostFor: (id) => hosts.where((item) => item.id == id).firstOrNull,
      snippetFor: (id) => snippets.where((item) => item.id == id).firstOrNull,
      credentialFor: (id) =>
          credentials.where((item) => item.id == id).firstOrNull,
    ),
    resolveCredential: (host) => resolveHostCredential(
      host: host,
      groupId: host.groupId,
      hostCredentialId: host.credentialId,
    ).credential,
    resolveRoute: resolveJumpHostConnection,
    fingerprint: fingerprintConnectionCredential,
    isTrusted: (proof) async =>
        await knownHostTrustStatus(
          host: proof.host,
          port: proof.port,
          algorithm: proof.algorithm,
          fingerprint: proof.fingerprint,
        ) ==
        KnownHostTrustStatus.trusted,
    friendlyError: friendlyError,
    showTerminal: () => page = WorkspacePage.terminal,
    onChanged: notifyListeners,
  );

  PreparedSnippetExecution prepareSnippetExecution(
    SnippetRecord snippet, {
    String? terminalTabId,
  }) => _snippetExecution.review.prepare(snippet, terminalTabId: terminalTabId);

  SnippetInvocationPreview previewSnippetExecution(
    SnippetRecord snippet, {
    Map<String, String> values = const {},
  }) => _snippetExecution.review.preview(snippet, values: values);

  Future<List<SnippetBatchTargetOutcome>> executeSnippetBatch({
    required SnippetRecord snippet,
    required List<PreparedSnippetExecution> targets,
    required SnippetInvocationPreview confirmedPreview,
    Map<String, String> values = const {},
    required SshExecCancellation cancellation,
    void Function(int index, PreparedSnippetExecution target)? onTargetStarted,
  }) => _snippetExecution.executeSnippetBatch(
    snippet: snippet,
    targets: targets,
    confirmedPreview: confirmedPreview,
    values: values,
    cancellation: cancellation,
    onTargetStarted: onTargetStarted,
  );

  Future<SshExecResult?> executeSnippet(
    SnippetRecord snippet, {
    required PreparedSnippetExecution prepared,
    required SnippetInvocationPreview confirmedPreview,
    Map<String, String> values = const {},
    SshExecCancellation? cancellation,
    void Function()? onRemoteExecDispatch,
  }) => _snippetExecution.executeSnippet(
    snippet,
    prepared: prepared,
    confirmedPreview: confirmedPreview,
    values: values,
    cancellation: cancellation,
    onRemoteExecDispatch: onRemoteExecDispatch,
  );
}
