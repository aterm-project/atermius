import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:uuid/uuid.dart';

import '../../../console/local_console.dart';
import '../../../controller/workspace_types.dart';
import '../../../desktop/desktop_tab_sessions.dart';
import '../../../desktop/desktop_tunnels.dart';
import '../../../desktop/direct/connection.dart' show DirectDesktopConnection;
import '../../../domain/connection_source.dart';
import '../../../domain/models.dart';
import '../../../remote_access/contracts.dart';
import '../../../remote_access/core/remote_access_api.dart'
    show ApiClientRemoteAccessApi, RemoteAccessApi;
import '../../../remote_access/core/remote_access_host.dart';
import '../../../remote_access/egress/remote_egress_socket.dart';
import '../../../remote_access/egress/server_desktop_via_remote.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/ssh_host_key_verifier.dart';
import '../../../ssh/ssh_service.dart';
import '../../../sync/known_host_decision_lock.dart';
import '../../../telnet/telnet_transport.dart';
import '../../../terminal/console_sessions.dart';
import '../../../terminal/telnet_sessions.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../../../terminal/transport_tabs.dart';
import '../workspace_context.dart';
import 'connection_contracts.dart';

const _uuid = Uuid();

/// Binds desktop, console, serial and Telnet transports to the open tabs.
mixin WorkspaceTransports on WorkspaceContext
    implements ReconnectFeedback, SshHops, EgressRouting {
  @protected
  RemoteAccessHost get remoteAccessHost;
  @protected
  RemoteAccessApi Function(RemoteAccessHost host)? get remoteAccessApiFactory;
  @protected
  RemoteAccessRequester get sourceRequester;
  @protected
  KnownHostDecisionLock get decisionLock;
  DirectDesktopConnection Function(HostRecord)? get desktopConnectionForTesting;
  Future<TelnetByteChannel> Function(String, int)?
  get telnetConnectorForTesting;
  @override
  HostRecord? savedHostFor(HostRecord held);
  @protected
  String connectFailureMessage(Object error);
  @protected
  @override
  String? sourceDeviceName(String? deviceId);
  @protected
  Future<RemoteEgressSocket> openRemoteEgress(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    String? tabId,
    Future<void>? cancel,
  });
  @protected
  Future<RemoteChannel> requestEgressChannel(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    String? tabId,
    Future<void>? cancel,
  });
  @protected
  SshHostKeyVerifier get sshHostKeys;
  @protected
  void noteRemoteEgressRefusal(TerminalTabSession tab);
  @protected
  Future<List<String>?> requestTerminalUserInfo(
    TerminalTabSession tab,
    HostRecord host,
    SSHUserInfoRequest request,
  );

  late final _transportTabs = TransportTabs(
    create: addDeviceTab,
    isOpen: isTerminalTabOpen,
    scope: () => (
      accountId: session?.accountId,
      deviceId: identity?.deviceId,
      vaultId: activeVault?.id,
    ),
    generation: () =>
        (workspaceOwner, authScopeToken, selectionGenerationCounter),
    workspaceActive: () =>
        !workspaceDisposed &&
        !workspaceLocked &&
        stage == ClientStage.workspace,
    changed: notifyListenersIfAlive,
  );

  late final _desktopSessions = DesktopTabSessions(
    tabs: _transportTabs,
    tunnels: DesktopTunnels(
      jumps: resolveJumpHostConnection,
      verifier: sshHostKeys,
      decisionScope: () => requireRepository().knownHostDecisionScope,
      sshService: (client, deviceId, plan, tabId, cancel) => SshService(
        api: client,
        deviceId: deviceId,
        knownHostDecisionLock: decisionLock,
        useRelay: sshUseRelay(plan),
        directSocketConnector: sourceSocketConnector(
          plan,
          tabId: tabId,
          protocol: 'ssh',
          cancel: cancel,
        ),
      ),
      requestUserInfo: requestTerminalUserInfo,
      openChannel: requestEgressChannel,
      connectFailure: connectFailureMessage,
      friendlyError: friendlyError,
    ),
    writeback: this,
    latestHost: (id) => hosts.where((h) => h.id == id).firstOrNull,
    noteHostRequested: noteHostRequested,
    serverSound: () =>
        instance?.capabilities.contains('desktop_audio_v1') ?? false,
    directConnection: desktopConnectionForTesting,
    openBridge: (deviceId, target, tabId) => openServerDesktopViaRemote(
      requester: sourceRequester,
      api:
          remoteAccessApiFactory?.call(remoteAccessHost) ??
          ApiClientRemoteAccessApi(requireApi()),
      deviceId: deviceId,
      host: target,
      pinPrompt: (request) => remoteAccessHost.askRemotePin(tabId, request),
    ),
    deviceName: sourceDeviceName,
    friendlyError: friendlyError,
    disposeAfterFrame: (previous) {
      // The view must swap to the new session before disposal.
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.dispose());
      SchedulerBinding.instance.ensureVisualUpdate();
    },
  );

  @protected
  Future<void> openDesktopTab(
    HostRecord host, {
    void Function(String)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    RemoteSourcePlan? sourcePlan,
    HostConnectionSource? sourceOverride,
  }) async {
    // A retry decides the source again (no plan handed in).
    final plan =
        sourcePlan ??
        checkedSourcePlan(
          host,
          reuseTab: reuseTab,
          sourceOverride: sourceOverride,
          onTabOpened: onTabOpened,
          activate: activate,
        );
    if (plan == null) return;
    await _desktopSessions.open(
      host,
      plan: plan,
      client: requireApi(),
      signedIn: session != null,
      reuseTab: reuseTab,
      userStarted: userStarted,
      activate: activate,
      onTabOpened: onTabOpened,
      sourceOverride: sourceOverride,
    );
  }

  late final _telnetSessions = TelnetSessions(
    tabs: _transportTabs,
    savedHostFor: savedHostFor,
    beginLog: (host) => sessionLogs.begin(host: host, viaJump: false),
    openEgress: openRemoteEgress,
    friendlyError: friendlyError,
    noteReconnectFailure: noteReconnectFailure,
    noteRemoteEgressRefusal: noteRemoteEgressRefusal,
    setNotice: showNotice,
    setError: showError,
  );

  @protected
  Future<void> openTelnetTab(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool activate = true,
    required RemoteSourcePlan sourcePlan,
    HostConnectionSource? sourceOverride,
  }) => _telnetSessions.open(
    host,
    client: api,
    signedIn: session != null,
    connectorOverride: telnetConnectorForTesting,
    expectedVaultId: expectedVaultId,
    onTabOpened: onTabOpened,
    reuseTab: reuseTab,
    activate: activate,
    sourcePlan: sourcePlan,
    sourceOverride: sourceOverride,
  );

  /// Test seam: replaces the native PTY / serial console opener.
  @internal
  LocalConsole Function({
    LocalShellLaunch? shell,
    String? serialPort,
    int baudRate,
  })?
  localConsoleOpenerForTesting;

  /// Opens a local shell (no [serialPort]) or a serial Console (COM port,
  /// /dev/cu.* or Android `usb:` adapter id). The signature is kept for
  /// MCP/quick-connect callers; see [openLocalShellTab].
  Future<void> openConsoleTab({
    String? serialPort,
    int baudRate = 115200,
  }) async {
    if (serialPort == null) {
      await openLocalShellTab();
    } else {
      await connectConsoleTab(serialPort: serialPort, baudRate: baudRate);
    }
  }

  /// Starts an embedded local shell in its own PTY and returns the new tab id
  /// (null when the tab could not be created). Startup failures leave a
  /// disconnected tab with a sanitized, localized reason.
  Future<String?> openLocalShellTab({
    LocalShellLaunch launch = LocalShellLaunch.systemDefault,
  }) => connectConsoleTab(shell: launch);

  /// Opens an independent copy of a Console tab: a serial console reopens the
  /// same port/baud (never a shell), and a local shell reuses its shell
  /// kind and the shell's current (or launch) working directory. With
  /// [activate] false the copy is only added to the tab bar.
  Future<String?> duplicateConsoleTab(String id, {bool activate = true}) =>
      _consoleSessions.duplicate(tabsById[id], activate: activate);

  late final _consoleSessions = ConsoleSessions(
    newId: () => _uuid.v4(),
    createTab: addDeviceTab,
    isOpen: isTerminalTabOpen,
    changed: notifyListenersIfAlive,
    openerOverride: () => localConsoleOpenerForTesting,
  );

  @protected
  Future<String?> connectConsoleTab({
    LocalShellLaunch? shell,
    String? serialPort,
    int baudRate = 115200,
    TerminalTabSession? reuseTab,
    bool activate = true,
    LocalConsole Function()? consoleOpener,
  }) => _consoleSessions.open(
    shell: shell,
    serialPort: serialPort,
    baudRate: baudRate,
    reuseTab: reuseTab,
    activate: activate,
    consoleOpener: consoleOpener,
  );

  @protected
  void closePendingConsole(TerminalTabSession tab) =>
      ConsoleSessions.closePending(tab);
}
