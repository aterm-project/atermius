import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../domain/connection_source.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/cloud_ssh.dart';
import '../../../ssh/cloud_ssh_windows.dart';
import '../../../ssh/ssh_host_key_verifier.dart';
import '../../../terminal/cloud_ssh_sessions.dart';
import '../../../terminal/cloud_ssh_size.dart';
import '../../../terminal/connect_progress.dart';
import '../../../terminal/terminal_join_api.dart';
import '../../../terminal/terminal_join_host.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../records/record_contracts.dart';
import '../workspace_context.dart';
import 'connection_contracts.dart';

/// Opens or joins server-hosted terminals and handles session ownership.
mixin ServerSessions on WorkspaceContext
    implements HostCredentials, RecordMutationQueue {
  @protected
  TerminalJoinContext? terminalJoinContext(String vaultId);
  @protected
  Future<void> commitHostEditorChange({
    required HostRecord original,
    required HostRecord edited,
  });
  @protected
  Future<bool>? maintenanceGate(HostRecord host);
  Future<void> acknowledgeServerSource(HostRecord host);
  @protected
  HostRecord hostSavedNow(HostRecord host);
  @protected
  Future<T> connectWithVerifiedHostKeys<T extends Object>({
    required TerminalTabSession tab,
    required String reviewTabId,
    required int hostCount,
    required bool Function() attemptCurrent,
    required void Function(ConnectStage) advance,
    required String? initialKnownHostAccountId,
    required String? initialKnownHostDeviceId,
    required String? initialKnownHostVaultId,
    required Future<T> Function(VerifySshHostKey) connect,
    required Future<void> Function(T) close,
  });
  @protected
  void applySessionSize(TerminalTabSession tab, int columns, int rows);
  void showWorkspacePage(WorkspacePage value);

  CloudSshWorkspace get _cloudWorkspace => CloudSshWorkspace(
    serverUrl: api?.baseUrl,
    accountId: session?.accountId,
    vaultId: activeVault?.id,
    capabilities: instance?.capabilities ?? const [],
    canWrite: activeVault?.canWrite == true,
    locked: workspaceLocked,
    active: stage == ClientStage.workspace,
  );

  @protected
  late final cloudSessions = CloudSshSessions(
    windows: CloudSshWindows(
      savedHost: (id) => hosts.where((host) => host.id == id).firstOrNull,
      latestHost: hostSavedNow,
      resolveCredential: (host) => resolveHostCredential(
        host: host,
        groupId: host.groupId,
        hostCredentialId: host.credentialId,
      ),
    ),
    size: CloudSshSize(isOpen: isTerminalTabOpen, applySize: applySessionSize),
    workspace: () => _cloudWorkspace,
    apiFor: (vaultId) => CloudSshApi(requireApi(), vaultId),
    joinContext: terminalJoinContext,
    captureScope: pinWorkspaceScope,
    verify:
        ({
          required tab,
          required current,
          required advance,
          required connect,
        }) => connectWithVerifiedHostKeys<CloudSshSession>(
          tab: tab,
          reviewTabId: tab.id,
          hostCount: 1,
          attemptCurrent: current,
          advance: advance,
          initialKnownHostAccountId: tab.cloudAccountId,
          initialKnownHostDeviceId: identity?.deviceId,
          initialKnownHostVaultId: tab.cloudVaultId,
          close: (_) async {},
          connect: connect,
        ),
    maintenanceGate: maintenanceGate,
    noteHostRequested: noteHostRequested,
    tabs: () => terminalTabs,
    createTab: addDeviceTab,
    showTab: (id) {
      activateTerminalTab(id);
      showWorkspacePage(WorkspacePage.terminal);
    },
    closeTab: closeTerminalTab,
    isLive: (tab) => isTerminalTabOpen(tab) && !workspaceLocked,
    changed: notifyListenersIfAlive,
    friendlyError: friendlyError,
  );

  bool get cloudSshAvailable => _cloudWorkspace.available;

  /// Server Sync uses the Host's SSH view and cannot require this device.
  bool canStartCloudSsh(HostRecord host) => cloudSessions.canStart(host);

  Future<bool> prefersCloudSsh() async {
    final baseUrl = api?.baseUrl;
    final account = session?.accountId;
    if (baseUrl == null || account == null) return false;
    try {
      return await secureStore
          .prefersCloudSsh(baseUrl, account)
          .timeout(const Duration(seconds: 2));
    } on Object {
      return false;
    }
  }

  Future<void> setPrefersCloudSsh(bool enabled) {
    final baseUrl = api?.baseUrl;
    final account = session?.accountId;
    if (baseUrl == null || account == null || workspaceLocked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    return secureStore.setPrefersCloudSsh(baseUrl, account, enabled);
  }

  /// Saves [source] as the Connection Source of [host] (null: unset), as
  /// the editor would (design §13.1). Choosing Server here acknowledges it
  /// on this device (I35): the user picked it, having seen
  /// `cloudSshTrustNotice`.
  Future<void> setHostConnectionSource(
    HostRecord host,
    HostConnectionSource? source,
  ) async {
    final scopeCurrent = pinWorkspaceScope();
    await serializeGroupMutation(() {
      if (!scopeCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
      return commitHostEditorChange(
        original: host,
        edited: HostConnectionSource.write(host, source),
      );
    });
    if (source == HostConnectionSource.server) {
      await acknowledgeServerSource(host);
    }
  }

  /// Whether this server offers a Server source for [protocol] (design
  /// §7.9a): Server Sync or the relay for SSH, the relay for Telnet, the
  /// desktop gateway for RDP and VNC.
  bool serverSourceAvailable(HostProtocol protocol) =>
      SourceRouter.serverTransport(
        protocol,
        instance?.capabilities ?? const <String>[],
        allowCloudSsh: activeVault?.canWrite == true,
      ) !=
      null;

  Future<void> openCloudSshTab(HostRecord host, {bool activate = true}) =>
      cloudSessions.open(host, activate: activate);

  Future<void> openServerSyncTab(
    HostRecord host, {
    String? resumeSessionId,
    void Function(String tabId)? onTabOpened,
    bool activate = true,
  }) => cloudSessions.open(
    host,
    activate: activate,
    reuseHost: true,
    resumeSessionId: resumeSessionId,
    onTabOpened: onTabOpened,
  );

  Future<void> joinCloudSshSession(CloudSshSession description) =>
      cloudSessions.join(description);

  @protected
  Future<void> attachCloudSsh(TerminalTabSession tab) =>
      cloudSessions.attach(tab);

  bool get cloudSshJoinSupported => _cloudWorkspace.joinSupported;

  /// Joining needs no write access: a viewer may watch.
  bool get cloudSshJoinAvailable => _cloudWorkspace.joinAvailable;

  bool get terminalJoinAvailable => _cloudWorkspace.directJoinAvailable;

  /// Whether a colleague's session of either kind can be asked for.
  bool get sessionJoinAvailable =>
      cloudSshJoinAvailable || terminalJoinAvailable;

  /// The sessions of colleagues in [vaultId] that can be asked for, newest
  /// first, hosted and direct together.
  Future<List<CloudSshJoinable>> joinableSessions(String vaultId) async {
    final client = api;
    if (client == null) return const [];
    return listJoinableSessions(
      hosted: cloudSshJoinAvailable
          ? CloudSshApi(client, vaultId).joinable
          : null,
      direct: terminalJoinAvailable
          ? TerminalJoinApi(client, vaultId).joinable
          : null,
    );
  }

  /// How to ask for [window].
  SharedJoinApi sessionJoinApi(String vaultId, CloudSshJoinable window) =>
      window.direct
      ? TerminalJoinApi(requireApi(), vaultId)
      : CloudSshApi(requireApi(), vaultId);

  /// Opens a colleague's window after its starter approved the request.
  Future<void> openGuestCloudSshTab(CloudSshJoinable window) =>
      cloudSessions.joinGuest(window);
}
