import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../cloud/host_activity.dart';
import '../../../crypto/jcs.dart';
import '../../../domain/connection_source.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../mcp/mcp_ui.dart';
import '../../../platform/server_hosted.dart';
import '../../../remote_access/contracts.dart';
import '../../../remote_access/core/remote_access_host.dart';
import '../../../remote_access/egress/remote_egress_socket.dart';
import '../../../remote_access/egress/server_source_ack_queue.dart';
import '../../../remote_access/egress/source_dispatch.dart';
import '../../../remote_access/egress/source_dispatch_transport.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/ssh_service.dart';
import '../../../terminal/cloud_ssh_sessions.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'connection_contracts.dart';

/// Resolves the chosen connection source and its confirmation before opening a tab.
mixin ConnectionSources on WorkspaceContext
    implements TerminalLaunch, DesktopLaunch, ReconnectFeedback {
  @protected
  RemoteAccessHost get remoteAccessHost;
  RemoteAccessRequester? get remoteEgressRequesterForTesting;
  @protected
  RemoteAccessRequester get sourceRequester;
  @protected
  ServerSourceAckQueue get sourceAcknowledgements;
  HostActivityService get hostActivity;
  @protected
  CloudSshSessions get cloudSessions;
  bool canStartCloudSsh(HostRecord host);
  Future<void> openServerSyncTab(
    HostRecord host, {
    String? resumeSessionId,
    void Function(String tabId)? onTabOpened,
    bool activate = true,
  });

  late final _dispatch = SourceDispatch(
    acknowledgements: sourceAcknowledgements,
    scope: () => (
      owner: workspaceOwner,
      selection: selectionGenerationCounter,
      vaultId: activeVault?.id,
      serverSpaceId: instance?.serverSpaceId,
      accountId: session?.accountId,
      deviceId: session?.deviceId ?? identity?.deviceId,
    ),
    directory: () => remoteDirectory,
    plan: connectionSourcePlan,
    prompt: () => askServerSourceConfirm,
  );

  /// Only user-started opens may ask to send credentials to the server.
  /// Without a prompt, unacknowledged Server hosts fail closed (I35).
  Future<bool> Function(HostRecord host)? askServerSourceConfirm;

  /// Confirm a maintenance mark set by another user.
  Future<bool> Function(HostRecord host, HostMaintenance mark)?
  askHostMaintenanceConfirm;

  @protected
  Future<bool>? maintenanceGate(HostRecord host) {
    final ask = askHostMaintenanceConfirm;
    if (ask == null ||
        McpUiGuard.active ||
        Zone.current[maintenanceConfirmationKey] == host.id ||
        instance?.capabilities.contains(hostActivityCapability) != true) {
      return null;
    }
    hostActivity.sync();
    if (!hostActivity.available) return null;
    final current = pinWorkspaceScope();
    return hostActivity.maintenanceBeforeConnecting(host.id).then((mark) async {
      if (mark == null) return current();
      return await ask(host, mark) && current();
    });
  }

  Future<void> endCloudSshTab(String id) => cloudSessions.end(tabsById[id]);

  /// Connect the latest saved view of this protocol. [onTabOpened] runs
  /// before authentication. [activate] false leaves the active tab intact.
  /// [sourceOverride] stays with this tab across retries. [remoteSpawn]
  /// false keeps SSH on this client for files, forwarding and MCP.
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async => openHostBySource(
    hostSavedNow(host),
    onTabOpened: onTabOpened,
    userStarted: userStarted,
    activate: activate,
    sourceOverride: sourceOverride,
    remoteSpawn: remoteSpawn,
  );

  /// Files need a client-side SSH connection even for a Server Sync host.
  Future<void> openTerminalTabForFiles(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    HostConnectionSource? sourceOverride,
  }) async {
    host = hostSavedNow(host.tryForProtocol(HostProtocol.ssh) ?? host);
    final plan = connectionSourcePlan(host, sourceOverride: sourceOverride);
    // Preserve the normal open hook, including any workspace policy that
    // rejects the Host before it is dialled. Only Server Sync needs a reroute.
    if (!plan.serverSync) {
      return openTerminalTab(
        host,
        onTabOpened: onTabOpened,
        sourceOverride: sourceOverride,
        remoteSpawn: false,
      );
    }
    return openHostBySource(
      host,
      onTabOpened: onTabOpened,
      allowServerSync: false,
      sourceOverride: sourceOverride,
      remoteSpawn: false,
    );
  }

  RemoteSourcePlan connectionSourcePlan(
    HostRecord host, {
    HostConnectionSource? sourceOverride,
    bool allowServerSync = true,
  }) {
    final available =
        remoteEgressRequesterForTesting != null ||
        remoteAccess.requesterAvailable;
    return SourceRouter.plan(
      host,
      RemoteSourceContext(
        web: serverHostedClient,
        selfDeviceId: session?.deviceId ?? identity?.deviceId,
        serverCapabilities: instance?.capabilities.toSet() ?? const {},
        cloudSshStartable: canStartCloudSsh(host),
        requesterUnavailable: available
            ? null
            : remoteAccess.unavailableReason ?? RemoteErrorCode.disabled,
        device: remoteDirectory.device,
        allowServerSync: allowServerSync,
      ),
      override: sourceOverride,
    );
  }

  RemoteDirectory get remoteDirectory => sourceRequester.directory;

  @protected
  @override
  String? sourceDeviceName(String? deviceId) =>
      deviceId == null ? null : remoteDirectory.device(deviceId)?.name;

  /// Retry an unavailable source in [reuseTab] with a fresh decision.
  @internal
  Future<void> openHostBySource(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool allowServerSync = true,
    TerminalTabSession? reuseTab,
    bool Function()? retryCurrent,
    bool remoteSpawn = true,
  }) async {
    final scopeCurrent = pinWorkspaceScope();
    bool canContinue() {
      if (retryCurrent != null && !retryCurrent()) return false;
      if (!scopeCurrent() ||
          (expectedVaultId != null && activeVault?.id != expectedVaultId)) {
        throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
      }
      return true;
    }

    final gate = userStarted && reuseTab == null ? maintenanceGate(host) : null;
    if (gate != null) {
      if (!await gate || !canContinue()) return;
      host = hostSavedNow(host);
    }
    final prepared = _dispatch.prepare(
      host,
      current: canContinue,
      userStarted: userStarted,
      sourceOverride: sourceOverride,
      allowServerSync: allowServerSync,
    );
    final waiting = prepared is Future<RemoteSourcePlan?>;
    final plan = waiting ? await prepared : prepared;
    if (waiting && !canContinue()) return;
    if (plan == null) return;
    if (!plan.available) {
      _reportSourceFailure(
        host,
        plan,
        reuseTab: reuseTab,
        onTabOpened: onTabOpened,
        activate: activate,
        sourceOverride: sourceOverride,
        allowServerSync: allowServerSync,
      );
      return;
    }
    if (plan.requiresServerAck) host = hostSavedNow(host);
    if (retryCurrent != null && !retryCurrent()) return;
    if (plan.serverSync) {
      // A Server Sync window is its own kind of tab.
      if (reuseTab != null) {
        await closeTerminalTab(reuseTab.id);
        if (!scopeCurrent()) return;
      }
      return runZoned(
        () => openServerSyncTab(
          host,
          onTabOpened: onTabOpened,
          activate: activate,
        ),
        zoneValues: {maintenanceConfirmationKey: host.id},
      );
    }
    if (reuseTab != null) {
      return host.protocol.isTerminal
          ? connectTerminalTab(
              host,
              reuseTab: reuseTab,
              sourcePlan: plan,
              remoteSpawn: remoteSpawn,
            )
          : openDesktopTab(
              host,
              reuseTab: reuseTab,
              userStarted: userStarted,
              sourcePlan: plan,
            );
    }
    return connectTerminalTab(
      host,
      expectedVaultId: expectedVaultId,
      onTabOpened: onTabOpened,
      userStarted: userStarted,
      activate: activate,
      sourcePlan: plan,
      sourceOverride: sourceOverride,
      remoteSpawn: remoteSpawn,
    );
  }

  /// Preserve retry settings on an existing tab. New error tabs remember
  /// the requested source and whether a retry may switch to Server Sync.
  void _reportSourceFailure(
    HostRecord host,
    RemoteSourcePlan plan, {
    required TerminalTabSession? reuseTab,
    required void Function(String)? onTabOpened,
    required bool activate,
    required HostConnectionSource? sourceOverride,
    bool allowServerSync = true,
  }) {
    final code = plan.errorCode!;
    final message = remoteSourceErrorText(
      code,
      deviceName: plan.deviceName ?? sourceDeviceName(plan.deviceId),
      hostName: host.name,
    );
    final tab = reuseTab ?? addDeviceTab(host, activate: activate);
    if (reuseTab == null) {
      tab.sourceOverride = sourceOverride;
      tab.sourceAllowsServerSync = allowServerSync;
    }
    tab.remoteDeviceId = plan.deviceId;
    tab.sourceErrorCode = code;
    tab.state = 'failed';
    tab.errorMessage = message;
    tab.recovery?.update(connected: false);
    final progress = tab.connectProgress;
    if (!progress.isVisible &&
        tab.recovery?.everConnected == true &&
        tab.host?.protocol.isTerminal == true) {
      // Keep the output and Connection lost card on a failed reconnect.
      noteReconnectFailure(tab, message, remoteRefusal: true);
    } else {
      progress.fail(progress.begin(), message);
    }
    notifyListenersIfAlive();
    if (reuseTab == null) {
      onTabOpened?.call(tab.id);
      notifyListeners();
    }
  }

  @protected
  RemoteSourcePlan? checkedSourcePlan(
    HostRecord host, {
    TerminalTabSession? reuseTab,
    HostConnectionSource? sourceOverride,
    void Function(String tabId)? onTabOpened,
    bool activate = true,
  }) {
    final override = reuseTab?.sourceOverride ?? sourceOverride;
    final plan = _dispatch.checked(host, sourceOverride: override);
    if (plan.available) {
      reuseTab?.sourceErrorCode = null;
      return plan;
    }
    _reportSourceFailure(
      host,
      plan,
      reuseTab: reuseTab,
      onTabOpened: onTabOpened,
      activate: activate,
      sourceOverride: override,
    );
    return null;
  }

  SourceDispatchTransport _egress(
    String? tabId,
    String protocol,
    Future<void>? cancel,
  ) => SourceDispatchTransport(
    requester: () => sourceRequester,
    protocol: protocol,
    cancel: cancel,
    pinPrompt: (request) => remoteAccessHost.askRemotePin(tabId, request),
    onSocket: (socket) => terminalTabFor(tabId)?.remoteEgress = socket,
    blockAutomatic: () => terminalTabFor(tabId)?.recovery?.blockAutomatic(),
  );

  @protected
  bool? sshUseRelay(RemoteSourcePlan plan) =>
      SourceDispatchTransport.useRelay(plan);

  @protected
  SshDirectSocketConnector? sourceSocketConnector(
    RemoteSourcePlan plan, {
    required String? tabId,
    required String protocol,
    Future<void>? cancel,
  }) => _egress(tabId, protocol, cancel).connector(plan);

  @protected
  Future<RemoteEgressSocket> openRemoteEgress(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    String? tabId,
    Future<void>? cancel,
  }) => _egress(tabId, protocol, cancel).open(deviceId, host, port);

  @protected
  Future<RemoteChannel> requestEgressChannel(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    String? tabId,
    Future<void>? cancel,
  }) => _egress(tabId, protocol, cancel).request(deviceId, host, port);

  Future<bool> isServerSourceAcknowledged(HostRecord host) =>
      _dispatch.isAcknowledged(host);

  Future<void> acknowledgeServerSource(HostRecord host) =>
      _dispatch.acknowledge(host);

  @protected
  void seedServerSourceAcks() => _dispatch.seed(hosts);

  HostRecord? _savedHost(String id) =>
      hosts.where((host) => host.id == id).firstOrNull;

  /// A removed protocol must never silently use the new default.
  @protected
  HostRecord hostSavedNow(HostRecord host) {
    final saved = _savedHost(host.id);
    if (saved == null) return host;
    final view = saved.tryForProtocol(host.protocol);
    if (view == null) {
      throw StateError(
        currentL10n.mpConnProtocolGone(saved.name, host.protocol.label),
      );
    }
    return view;
  }

  bool hostProtocolRemoved(HostRecord held) =>
      _savedHost(held.id)?.supports(held.protocol) == false;

  /// Follow probe writebacks only on tabs still holding the previous record.
  @override
  void followHostObservationSave(HostRecord before, HostRecord saved) {
    if (before.id != saved.id) return;
    final previous = canonicalJson(before.toJson());
    final current = canonicalJson(saved.toJson());
    if (previous == current) return;
    var changed = false;
    for (final tab in tabsById.values) {
      final held = tab.host;
      final view = held == null ? null : saved.tryForProtocol(held.protocol);
      if (held != null &&
          view != null &&
          held.id == saved.id &&
          canonicalJson(held.toJson()) == previous) {
        tab.host = view;
        changed = true;
      }
      // Also as a Jump Host hop of another tab's connection.
      if (tab.connectionHostSnapshots[saved.id] == previous) {
        tab.connectionHostSnapshots[saved.id] = current;
      }
    }
    if (changed) notifyListenersIfAlive();
  }
}
