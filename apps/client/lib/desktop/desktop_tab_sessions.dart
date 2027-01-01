import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../api/api_client.dart';
import '../cloud/host_writeback.dart';
import '../domain/connection_source.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../remote_access/contracts.dart';
import '../remote_access/egress/server_desktop_via_remote.dart';
import '../remote_access/egress/source_router.dart';
import '../remote_access/egress/remote_egress_socket.dart';
import '../ssh/host_operating_system_persistence.dart';
import '../terminal/connect_progress.dart';
import '../terminal/terminal_tab_session.dart';
import '../terminal/transport_tabs.dart';
import 'desktop_session.dart';
import 'desktop_tunnels.dart';
import 'direct/connection.dart';
import 'rdp_certificate_persistence.dart';

/// One desktop session per attempt. Retries replace the failed session,
/// while in-session reconnects use the latest saved Host.
class DesktopTabSessions {
  const DesktopTabSessions({
    required this.tabs,
    required this.tunnels,
    required this.writeback,
    required this.latestHost,
    required this.noteHostRequested,
    required this.serverSound,
    required this.openBridge,
    required this.deviceName,
    required this.friendlyError,
    required this.disposeAfterFrame,
    this.directConnection,
  });

  final TransportTabs tabs;
  final DesktopTunnels tunnels;
  final CloudHostWriteback writeback;
  final HostRecord? Function(String) latestHost;
  final void Function(HostRecord) noteHostRequested;
  final bool Function() serverSound;
  final Future<RemoteDesktopBridgeTicket> Function(
    String deviceId,
    HostRecord host,
    String tabId,
  )
  openBridge;
  final String? Function(String?) deviceName;
  final String Function(Object) friendlyError;
  final void Function(DesktopSession) disposeAfterFrame;
  final DirectDesktopConnection Function(HostRecord)? directConnection;

  Future<void> open(
    HostRecord host, {
    void Function(String)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    required RemoteSourcePlan plan,
    required ApiClient client,
    required bool signedIn,
    HostConnectionSource? sourceOverride,
  }) async {
    final viaDevice = plan.route == RemoteSourceRoute.device;
    final deviceId = tabs.scope().deviceId;
    if ((plan.route != RemoteSourceRoute.local ||
            !DesktopSession.supportsDirect(host.protocol)) &&
        (deviceId == null || !signedIn)) {
      throw StateError(currentL10n.remoteDesktopRequiresASignIn);
    }
    final issue = host.validate();
    if (issue != null) throw StateError(issue);
    // A retry replaces the never-connected desktop session of the same tab;
    // it needs the tab's scope (the recovery fence) to still be current.
    if (reuseTab != null &&
        (!tabs.isOpen(reuseTab) || reuseTab.recovery?.available != true)) {
      return;
    }
    final tab = reuseTab ?? tabs.create(host, activate: activate);
    if (reuseTab == null) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = plan.deviceId;
    tab.sourceRoute = plan.route;
    tab.sourceErrorCode = null;
    final previousDesktop = reuseTab?.desktop;
    final reviewed = tabs.scope();
    final current = tabs.capture(tab, reviewed);
    bool allowed() => current() && tab.recovery?.available == true;

    Future<HostRecord> saveSettings(
      HostRecord updated, {
      bool devices = false,
    }) async {
      final saved = await DesktopDisplayPersistence.saveCloud(
        controller: writeback,
        updated: updated,
        isCurrent: current,
        devices: devices,
      );
      if (!current()) throw StateError(currentL10n.theWorkspaceChanged);
      tab.host = saved;
      tabs.changed();
      return saved;
    }

    final desktop = DesktopSession(
      serverSound: serverSound,
      adbIdentityScope:
          '${reviewed.accountId}/${reviewed.vaultId}/${reviewed.deviceId}/${plan.route.name}/${plan.deviceId}',
      openAdbRoute: viaDevice && host.protocol == HostProtocol.adb
          ? (target, cancel) => () async {
              if (!allowed() || cancel.isCancelled) {
                throw StateError(currentL10n.theWorkspaceChanged);
              }
              final channel = await tunnels.openChannel(
                plan.deviceId!,
                target.address,
                target.port,
                protocol: 'tcp',
                tabId: tab.id,
                cancel: cancel.whenCancelled,
              );
              if (!allowed() || cancel.isCancelled) {
                await channel.close('closed');
                throw StateError(currentL10n.theWorkspaceChanged);
              }
              return RemoteEgressSocket(channel);
            }
          : null,
      directConnectionForTesting: directConnection,
      onUserReconnect: () => noteHostRequested(host),
      openSshTunnel: (target, cancellation) => tunnels.ssh(
        target: target,
        cancellation: cancellation,
        allowed: allowed,
        tab: tab,
        client: client,
        scope: reviewed,
        plan: plan,
      ),
      openRemoteRoute:
          viaDevice && !plan.desktopBridge && host.protocol != HostProtocol.adb
          ? (target, cancellation) => tunnels.remote(
              target: target,
              cancellation: cancellation,
              allowed: allowed,
              deviceId: plan.deviceId!,
              tabId: tab.id,
            )
          : null,
      reconnectAllowed: allowed,
      latestHost: latestHost,
      saveRdpCertificate: (reviewed, pin) async {
        final saved = await RdpCertificatePersistence.saveCloud(
          controller: writeback,
          reviewed: reviewed,
          pin: pin,
          isCurrent: current,
        );
        if (!current()) throw StateError(currentL10n.theWorkspaceChanged);
        tab.host = saved;
        return saved;
      },
      saveOperatingSystem: (connected, system) async {
        final vaultId = reviewed.vaultId;
        if (vaultId == null) return null;
        final saved = await HostOperatingSystemPersistence.saveCloud(
          controller: writeback,
          connectedHost: connected,
          observation: system,
          vaultId: vaultId,
          isCurrentConnection: current,
        );
        if (saved == null || !current()) return null;
        tab.host = saved;
        tabs.changed();
        return saved;
      },
      saveDisplaySettings: saveSettings,
    );
    desktop.saveDeviceSettings = (updated) =>
        saveSettings(updated, devices: true);
    final progressAttempt = tab.connectProgress.begin(ConnectStage.connecting);
    tab.host = host;
    tab.state = 'connecting';
    tab.errorMessage = null;
    tab.desktop = desktop;
    _observe(tab, desktop, progressAttempt, current);
    if (previousDesktop != null) {
      unawaited(previousDesktop.close());
      disposeAfterFrame(previousDesktop);
    }
    if (reuseTab == null) onTabOpened?.call(tab.id);
    tabs.changed();
    switch (plan.route) {
      case RemoteSourceRoute.device when plan.desktopBridge:
        // Browser: the server's guacd dials through the device (§7.9b).
        await desktop.connectViaRemoteServer(
          host,
          openBridge: (target) => openBridge(plan.deviceId!, target, tab.id),
          describeError: (error) => error is RemoteAccessException
              ? remoteSourceErrorText(
                  error,
                  deviceName: deviceName(plan.deviceId),
                )
              : friendlyError(error),
        );
      case RemoteSourceRoute.device:
        // Native engines (and the local guacd on Linux without the engine)
        // dial the route tunnel; a jump host's first hop goes through it.
        await desktop.connectLocal(host, userStarted: userStarted);
      case RemoteSourceRoute.server:
        // The server desktop gateway (a jump host: hop 0 over the relay).
        await desktop.connect(client, deviceId!, host);
      case RemoteSourceRoute.local:
        if (DesktopSession.supportsDirect(host.protocol) ||
            (!kIsWeb && host.jumpHostId != null)) {
          await desktop.connectLocal(host, userStarted: userStarted);
        } else {
          await desktop.connect(client, deviceId!, host);
        }
    }
  }

  void _observe(
    TerminalTabSession tab,
    DesktopSession desktop,
    int progressAttempt,
    bool Function() current,
  ) {
    desktop.addListener(() {
      if (!tabs.isOpen(tab) || !identical(tab.desktop, desktop)) return;
      final progress = tab.connectProgress;
      if (progress.isCurrent(progressAttempt)) {
        switch (desktop.state) {
          case 'connected':
            if (!current()) {
              // The first frame arrived after the account/Vault scope this
              // attempt was started in ended: never show it.
              unawaited(desktop.close());
              tab.state = 'failed';
              tab.errorMessage = currentL10n.theWorkspaceChanged;
              progress.fail(progressAttempt, currentL10n.theWorkspaceChanged);
              tab.recovery?.update(connected: false);
              tabs.changed();
              return;
            }
            progress.succeed(progressAttempt);
          case 'certificate':
            progress.advance(progressAttempt, ConnectStage.awaitingUser);
          case 'connecting':
            // Waiting for the user in an Android permission prompt.
            progress.advance(
              progressAttempt,
              desktop.awaitingPermission
                  ? ConnectStage.awaitingUser
                  : ConnectStage.connecting,
            );
          case 'disconnected':
            progress.fail(
              progressAttempt,
              desktop.error ?? currentL10n.theRemoteDesktopConnectionFailed,
            );
        }
      }
      tab.state = desktop.state;
      tab.errorMessage = desktop.error;
      tab.recovery?.update(
        connected: desktop.state == 'connected',
        connecting:
            desktop.state == 'connecting' || desktop.state == 'certificate',
      );
      tabs.changed();
    });
  }
}
