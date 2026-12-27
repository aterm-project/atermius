import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../admin/admin_session.dart';
import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/attach/session_reporter.dart';
import '../../../remote_access/attach/terminal_attach_handler.dart';
import '../../../ssh/ssh_service.dart';
import '../../../terminal/session_log.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../../../terminal/terminal_tabs.dart';

const _uuid = Uuid();

/// Live tab identities, focus, connection prompts and session log scope.
mixin TabState on AdminSession {
  RemoteTerminalAttachments get remoteTerminalAttachments;
  SessionReporter get remoteSessionReporter;
  ClientStage get stage;
  InstanceInfo? get instance;
  bool get authenticated;
  String get currentVaultId;
  WorkspacePage get page;
  set page(WorkspacePage value);
  AuthSession? get session;
  DeviceIdentity? get identity;
  VaultDescriptor? get activeVault;
  bool get workspaceLocked;
  HostRecord? get selectedHost;
  set selectedHost(HostRecord? value);
  @internal
  void notifyListenersIfAlive();
  @protected
  void installTerminalRecovery(TerminalTabSession tab);
  @protected
  TerminalTabSession createTerminalTab({
    required String id,
    required HostRecord? host,
  });
  @protected
  TerminalTabSession? compatibilityTerminalTab({bool create = false});
  Future<void> closeTerminalTab(String id);

  /// Identifies the authorization (and stored MCP policy) scope: the pinned
  /// server instance and space, the account and the Vault. Null while locked or
  /// before the server identity is known, which denies all MCP access.
  String? get terminalPolicyScope {
    final instance = this.instance;
    final session = this.session;
    if (!authenticated ||
        workspaceLocked ||
        activeVault == null ||
        instance == null ||
        session == null ||
        instance.instanceId.isEmpty ||
        instance.serverSpaceId.isEmpty) {
      return null;
    }
    return 'cloud:${instance.instanceId}:${instance.serverSpaceId}:'
        '${session.accountId}:$currentVaultId';
  }

  bool get hasVisibleTerminal => visibleTerminalTabs.any((tab) => !tab.closed);

  /// Cloud session logs: sanitized lifecycle rows (and opt-in output
  /// transcripts) kept in memory only, bound to server/account/device/Vault.
  /// A scope change or retirement (lock, logout, credential cleanup, dispose)
  /// discards the old book; late callbacks of old sessions cannot repopulate
  /// the new scope.
  @protected
  late final ScopedSessionLogBook sessionLogScope = ScopedSessionLogBook(
    () =>
        (api?.baseUrl, session?.accountId, identity?.deviceId, activeVault?.id),
  );

  SessionLogBook get sessionLogs => sessionLogScope.current;

  /// How many tabs were closed one by one ([closeTerminalTab]), as opposed
  /// to all being dropped by a lock, a sign-out or a Vault change.
  int terminalTabClosures = 0;

  @protected
  final tabRegistry = TerminalTabs();

  @protected
  Map<String, TerminalTabSession> get tabsById => tabRegistry.byId;

  @protected
  List<String> get orderedTabIds => tabRegistry.order;

  @protected
  String? get focusedTabId => tabRegistry.activeId;

  @protected
  set focusedTabId(String? id) => tabRegistry.activeId = id;

  @protected
  List<SftpName> legacySftpEntries = [];

  /// Host snapshot associated with the active live SSH session.
  /// `selectedHost` is a UI selection and can change without reconnecting.
  HostRecord? get connectedHost => activeTerminalTab?.host;

  set connectedHost(HostRecord? value) {
    final tab = compatibilityTerminalTab(create: value != null);
    if (tab == null) return;
    tab.host = value;
  }

  /// Backward-compatible alias for the active tab's connection.
  SshConnection? get terminalConnection => activeTerminalTab?.connection;

  set terminalConnection(SshConnection? value) {
    final tab = compatibilityTerminalTab(create: value != null);
    if (tab == null) return;
    tab.host ??= selectedHost;
    tab.connection = value;
    tab.state = value == null ? 'disconnected' : 'connected';
  }

  List<TerminalTabSession> get terminalTabs => tabRegistry.all;

  String? get activeTerminalTabId => focusedTabId;

  TerminalTabSession? get activeTerminalTab => tabRegistry.active;

  TerminalTabSession? terminalTabFor(String? id) =>
      id == null ? null : tabsById[id];

  List<SftpName> get sftpEntries =>
      activeTerminalTab?.sftpEntries ?? legacySftpEntries;

  set sftpEntries(List<SftpName> value) {
    final tab = activeTerminalTab;
    if (tab == null) {
      legacySftpEntries = value;
    } else {
      tab.sftpEntries = value;
    }
  }

  String get sftpPath => activeTerminalTab?.sftpPath ?? '/';

  Future<bool> Function(String endpoint, String fingerprint)? askTrustHost;

  Future<bool> Function(KnownHostApprovalRequest request)? askTrustHostApproval;

  Future<List<String>?> Function(
    HostRecord host,
    SSHUserInfoRequest request,
    Future<void> cancelled,
  )?
  askSshUserInfo;

  /// [activate] false adds the tab without selecting it or changing the
  /// page (a background Duplicate tab).
  @protected
  TerminalTabSession addDeviceTab(HostRecord host, {bool activate = true}) {
    if (workspaceLocked || stage != ClientStage.workspace) {
      throw StateError(currentL10n.unlockTheWorkspaceFirst);
    }
    final tab = createTerminalTab(id: _uuid.v4(), host: host);
    tabRegistry.add(tab, activate: activate);
    if (activate) {
      selectedHost = host;
      page = WorkspacePage.terminal;
    }
    installTerminalRecovery(tab);
    remoteSessionReporter.markChanged();
    return tab;
  }

  @internal
  bool isTerminalTabOpen(TerminalTabSession tab) => tabRegistry.isOpen(tab);

  List<TerminalTabSession> get visibleTerminalTabs => tabRegistry.visible;

  void reorderTerminalTab(String id, String? beforeId) {
    if (tabRegistry.reorder(id, beforeId)) notifyListenersIfAlive();
  }

  void markTerminalDetached(String id, bool detached) {
    if (!tabRegistry.markDetached(id, detached)) return;
    // Pulling a spawned tab into its own window transfers ownership.
    if (detached) remoteTerminalAttachments.convertSpawned(id);
    notifyListenersIfAlive();
  }

  void activateTerminalTab(String id) {
    if (tabRegistry.activate(id)) notifyListeners();
  }
}
