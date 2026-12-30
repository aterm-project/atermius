import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../controller/workspace_types.dart';
import '../../../domain/models.dart';
import '../../../remote_access/attach/attachment_runtime.dart';
import '../../../remote_access/attach/desktop_attach_handler.dart';
import '../../../remote_access/attach/host_requester.dart';
import '../../../remote_access/attach/opened_hosts.dart';
import '../../../remote_access/attach/remote_pane_state.dart';
import '../../../remote_access/attach/remote_tab_binding.dart';
import '../../../remote_access/attach/serial_access.dart';
import '../../../remote_access/attach/session_preview.dart';
import '../../../remote_access/attach/session_reporter.dart';
import '../../../remote_access/attach/session_viewer.dart';
import '../../../remote_access/attach/spawn_session.dart';
import '../../../remote_access/attach/terminal_attach_handler.dart';
import '../../../remote_access/contracts.dart';
import '../../../remote_access/core/remote_access_controller.dart';
import '../../../remote_access/core/remote_access_host.dart';
import '../../../ssh/cloud_ssh.dart';
import '../../../terminal/session_preview.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../workspace_context.dart';
import 'connection_contracts.dart';

const _uuid = Uuid();

/// Opens and controls remote hosts, consoles, viewers and previews.
mixin RemoteSessions on WorkspaceContext
    implements TerminalLaunch, ConsoleLaunch, ReconnectFeedback {
  @protected
  RemoteAccessHost get remoteAccessHost;
  RemoteAccessRequester? get remoteEgressRequesterForTesting;
  @protected
  RemoteAttachmentRuntime get remoteAttachments;
  @protected
  RemoteOpenedHosts get remoteOpenedHosts;
  String? deviceDisplayName(String deviceId);
  Future<int> refreshPendingCountForVault(String vaultId);
  @protected
  void releaseTerminalRecovery(TerminalTabSession tab);
  @protected
  String connectFailureMessage(Object error);
  bool get cloudSshAvailable;
  @protected
  @override
  String? sourceDeviceName(String? deviceId);
  @protected
  void applySessionSize(TerminalTabSession tab, int columns, int rows);
  void showWorkspacePage(WorkspacePage value);

  @protected
  RemoteAccessRequester get sourceRequester =>
      remoteEgressRequesterForTesting ?? remoteAccess;

  /// Requester-side PIN and confirmation prompts, installed by the shell
  /// (pane-scoped). Null: requester prompts fail with PIN_CANCELLED.
  Future<String?> Function(String? tabId, RemotePinRequest request)?
  askRemotePin;

  /// Target-side Allow/Deny prompt, installed by the shell. Null: approvals
  /// return null (PEER_NOT_ALLOWED, nothing persisted).
  RemoteAllowPrompt? askRemoteAllow;

  bool get remoteAccessAvailable => remoteAccess.available;

  @override
  RemoteTerminalAttachments get remoteTerminalAttachments =>
      remoteAttachments.terminals;

  @override
  SessionReporter get remoteSessionReporter => remoteAttachments.reporter;

  RemoteDesktopAttachOpener? remoteDesktopAttachOpener;

  RemoteDesktopAttachments get remoteDesktopAttachments =>
      remoteAttachments.desktops;

  /// Replaces the platform's serial access for remote spawns (tests).
  @internal
  RemoteSerialAccess? remoteSerialAccessForTesting;

  RemoteSerialAccess? _platformRemoteSerialAccess;

  @internal
  RemoteSerialAccess get remoteSerialAccess =>
      remoteSerialAccessForTesting ??
      (_platformRemoteSerialAccess ??= defaultRemoteSerialAccess());

  /// Replaces [RemoteAccessController.openChannel] for the requester-side
  /// attach methods (tests route OPENs to target handlers in-process).
  @visibleForTesting
  RemoteChannelOpener? remoteOpenChannelForTesting;

  @protected
  late final remoteViewer = RemoteSessionViewer(
    createTab: (title, protocol) {
      final tab = addDeviceTab(
        HostRecord(
          id: _uuid.v4(),
          name: title,
          address: 'localhost',
          protocol: protocol,
        ),
      );
      // Desktop mirrors have their own disconnect UI. Terminal viewers
      // recover the attachment only, never the transport on the other device.
      if (!protocol.isTerminal) releaseTerminalRecovery(tab);
      return tab;
    },
    tabById: (id) => tabsById[id],
    isOpen: (tab) => !workspaceDisposed && isTerminalTabOpen(tab),
    closeTab: closeTerminalTab,
    changed: notifyListenersIfAlive,
    applySize: applySessionSize,
    deviceName: remoteDeviceName,
    primaryInstance: (id) =>
        remoteAccess.directory.device(id)?.primaryInstanceId,
    openChannel: (target, open, {pinPrompt, cancel}) =>
        (remoteOpenChannelForTesting ?? remoteAccess.openChannel)(
          target,
          open,
          pinPrompt: pinPrompt,
          cancel: cancel,
        ),
    askPin: remoteAccessHost.askRemotePin,
  );

  @protected
  late final remoteHostRequester = RemoteHostRequester(
    viewer: remoteViewer,
    requester: sourceRequester,
    vaultId: () => activeVault?.id,
    isSaved: (id) => hosts.any((saved) => saved.id == id),
    createTab: addDeviceTab,
    uploadPending: (vaultId) async {
      if (await refreshPendingCountForVault(vaultId) > 0) {
        await synchronize(
          background: true,
          suppressSuccessNotice: true,
        ).timeout(const Duration(seconds: 10));
      }
    },
    openViaEgress: (host, tab, plan) =>
        connectTerminalTab(host, reuseTab: tab, sourcePlan: plan),
    deviceName: (id) => sourceDeviceName(id) ?? remoteDeviceName(id),
    failureMessage: connectFailureMessage,
    noteReconnectFailure: noteReconnectFailure,
    requestSync: automaticSync.hintReceived,
    userInfoPrompt: () => askSshUserInfoInTab,
  );

  /// The device that spawned [tabId] on this device while it is still a
  /// spawned session (for the tab's "remote" badge).
  String? remoteSpawnedBy(String tabId) =>
      remoteTerminalAttachments.spawnedBy(tabId);

  /// Whether A's tab [tab] is shown right now: its size is authoritative
  /// (I16). Shown means the active tab of the terminal page, a pane of the
  /// shown split, or a tab in its own live window.
  @internal
  bool terminalTabShown(TerminalTabSession tab) {
    if (tab.closed || workspaceLocked) return false;
    if (tab.detached) return true;
    if (page != WorkspacePage.terminal) return false;
    return focusedTabId == tab.id || RemoteTerminalPanes.instance.shown(tab.id);
  }

  @internal
  Future<List<RemoteSerialPort>> localSerialPortsForRemote() async {
    final candidates = await remoteSerialAccess.ports();
    final open = {
      for (final tab in tabsById.values)
        if (!tab.closed && tab.consoleSerialPort != null)
          tab.consoleSerialPort!,
    };
    return [
      for (final port in candidates.take(remoteSerialPortLimit))
        RemoteSerialPort(
          port.path,
          port.label,
          available: port.available,
          busy: open.contains(port.path),
        ),
    ];
  }

  /// Target side of `spawn.console`: opens a shell ([serialPort] null) or a
  /// serial port as a new tab WITHOUT activating it, so A's active tab and
  /// page never change (I17), and tags it as spawned by [spawnedBy]. Never
  /// shows a permission prompt. Returns null when the console could not
  /// start; no tab is left behind then.
  Future<String?> openRemoteSpawnedConsole({
    String? serialPort,
    int baudRate = 115200,
    required String spawnedBy,
  }) async {
    String? id;
    try {
      id = await connectConsoleTab(
        serialPort: serialPort,
        baudRate: baudRate,
        activate: false,
        consoleOpener: serialPort == null
            ? null
            : () => remoteSerialAccess.open(serialPort, baudRate),
      );
    } on Object {
      return null;
    }
    final tab = id == null ? null : tabsById[id];
    if (tab == null) return null;
    if (tab.state != 'connected' || tab.console == null) {
      await closeTerminalTab(tab.id);
      return null;
    }
    remoteTerminalAttachments.registerSpawned(tab.id, spawnedBy);
    return tab.id;
  }

  /// The `spawn.session` handler registered with Remote Access (null on
  /// Web, which is never a target). Tests route requester OPENs to it.
  SpawnSessionHandler? remoteSessionSpawnHandler;

  /// Shows that [deviceName] opened [hostName] here as tab [tabId] (AppShell:
  /// a top-right notice with a Show action). The tab is not selected.
  void Function(String tabId, String deviceName, String hostName)?
  onRemoteHostOpened;

  /// Asks a keyboard-interactive request inside tab [tabId]'s pane (AppShell).
  /// Used for tabs opened for another device: the request is answered there
  /// too, and it never covers what this device's user is working in.
  RemoteUserInfoPrompt? askSshUserInfoInTab;

  /// The device a remote viewer of [tabId] is attached from, when the tab
  /// was opened for that device (its remote badge).
  String? remoteOpenedForAttached(String tabId) {
    final device = tabsById[tabId]?.remoteOpenedFor;
    if (device == null) return null;
    return remoteTerminalAttachments.viewerDevices(tabId).contains(device)
        ? device
        : null;
  }

  /// Open a saved Host locally for another device, without activating it.
  Future<String> openRemoteSpawnedHost(RemoteHostSpawnRequest request) =>
      remoteOpenedHosts.openSpawnedHost(request);

  @internal
  String remoteDeviceName(String deviceId) =>
      remoteDeviceDisplayName(deviceId) ??
      (deviceId.length > 8 ? deviceId.substring(0, 8) : deviceId);

  /// The name of another device of this account in remote-access messages
  /// and badges: its advert name, else the name the handshake learnt for it
  /// as a requester of this device, else the account's device list loaded
  /// here (design §13: advert, activity, enrollment name). A requester with
  /// Remote Access off never advertises, so only the latter two name it.
  /// Null when nothing here knows its name.
  String? remoteDeviceDisplayName(String deviceId) {
    String? named(String? name) {
      final value = name?.trim();
      return value == null || value.isEmpty || value == deviceId ? null : value;
    }

    return named(remoteAccess.directory.device(deviceId)?.name) ??
        named(sourceRequester.directory.device(deviceId)?.name) ??
        remoteAccess.requesterName(deviceId) ??
        named(deviceDisplayName(deviceId));
  }

  /// Attach to an existing session, requesting a free lease for [control].
  Future<String?> openRemoteSession(
    RemoteTargetRef target,
    RemoteSessionInfo session, {
    bool control = false,
  }) => remoteViewer.openRemoteSession(
    target,
    session,
    control: control,
    remoteDesktopAttachOpener: remoteDesktopAttachOpener,
  );

  /// Opens [session], a tab of [host] that device [deviceId] shares, from
  /// the Home list: selects the tab of this window already showing it, else
  /// attaches a new one titled with [host]'s name. [control] asks for the
  /// controller lease, granted only while nobody else holds it (it is never
  /// taken over from here).
  Future<String?> openDeviceHostWindow(
    String deviceId,
    RemoteSessionInfo session, {
    required HostRecord host,
    required bool control,
  }) async {
    for (final tab in terminalTabs) {
      final binding = tab.remote;
      if (binding != null &&
          !tab.closed &&
          tab.recovery?.ended != true &&
          binding.deviceId == deviceId &&
          binding.sessionId == session.sessionId) {
        activateTerminalTab(tab.id);
        showWorkspacePage(WorkspacePage.terminal);
        return tab.id;
      }
    }
    return openRemoteSession(
      RemoteTargetRef(deviceId, instanceId: session.instanceId),
      session.withLabel(host.name),
      control: control,
    );
  }

  /// Replaces [RemoteAccessController.openPreviewChannel] (tests).
  @visibleForTesting
  RemotePreviewOpener? remotePreviewChannelForTesting;

  SessionPreview previewDeviceSession(
    String deviceId,
    RemoteSessionInfo session,
  ) => remoteSessionPreview(
    deviceId,
    session,
    remotePreviewChannelForTesting ?? remoteAccess.openPreviewChannel,
  );

  /// A live, view-only thumbnail of the Server Sync window [window]: it
  /// joins the window's output and never types into or resizes it.
  SessionPreview previewCloudSshSession(CloudSshSession window) {
    final api = this.api, vaultId = currentVaultId;
    if (api == null || vaultId.isEmpty || !cloudSshAvailable) {
      return SessionPreview.unavailable();
    }
    return SessionPreview.terminal((resize) async {
      final attachment = await CloudSshApi(
        api,
        vaultId,
      ).attach(window.id, onResize: resize);
      return TerminalPreviewSource(
        output: attachment.output,
        done: attachment.done,
        columns: attachment.columns,
        rows: attachment.rows,
        close: attachment.close,
      );
    });
  }

  Future<String?> openRemoteConsole(
    String deviceId, {
    String? serialPort,
    int baudRate = 115200,
  }) => remoteViewer.openRemoteConsole(
    deviceId,
    serialPort: serialPort,
    baudRate: baudRate,
  );

  Future<List<RemoteSerialPort>> listRemoteSerialPorts(String deviceId) =>
      remoteViewer.listRemoteSerialPorts(deviceId);

  Future<void> takeRemoteControl(String tabId, {bool takeover = false}) =>
      remoteViewer.takeRemoteControl(tabId, takeover: takeover);

  Future<void> releaseRemoteControl(String tabId) =>
      remoteViewer.releaseRemoteControl(tabId);

  /// Detach locally and leave the other device's session running.
  Future<void> detachRemote(String tabId) => remoteViewer.detachRemote(tabId);

  /// End a console this device spawned, then close its local tab.
  Future<void> endRemoteSpawned(String tabId) =>
      remoteViewer.endRemoteSpawned(tabId);

  @internal
  void showRemoteAccessNotice(String text, {required bool error}) {
    if (workspaceDisposed) return;
    if (error) {
      errorMessage = text;
      notifyListeners();
    } else {
      showNotice(text);
    }
  }

  @protected
  Future<void> seedRemotePeerPin(
    Object? deviceId,
    Object? key,
    Object? platform,
  ) async {
    if (deviceId is! String || key is! String) return;
    try {
      await remoteAccess.peerPins.seedFromEnrollment(
        deviceId,
        key,
        platform is String ? platform : 'unknown',
      );
    } catch (_) {
      // Seeding is an optimization over first-use pinning (protocol §10.9).
    }
  }
}
