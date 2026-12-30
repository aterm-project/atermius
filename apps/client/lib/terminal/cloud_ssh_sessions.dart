import 'dart:async';

import '../api/api_client.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../remote_access/egress/source_router.dart'
    show remoteSourceCloudSshCapability;
import '../ssh/cloud_ssh.dart';
import '../ssh/cloud_ssh_windows.dart';
import 'cloud_ssh_size.dart';
import 'connect_progress.dart';
import 'terminal_join_api.dart';
import 'terminal_join_guest.dart';
import 'terminal_join_host.dart' show TerminalJoinContext;
import 'terminal_join_trust.dart';
import 'terminal_session_reset.dart';
import 'terminal_tab_session.dart';

/// Current account and server permissions. A viewer may join a colleague's
/// window without permission to start a server-held SSH connection.
class CloudSshWorkspace {
  const CloudSshWorkspace({
    required this.serverUrl,
    required this.accountId,
    required this.vaultId,
    required this.capabilities,
    required this.canWrite,
    required this.locked,
    required this.active,
  });

  final String? serverUrl, accountId, vaultId;
  final List<String> capabilities;
  final bool canWrite, locked, active;

  bool get _signedIn => serverUrl != null && accountId != null;
  bool get _hosted => capabilities.contains(remoteSourceCloudSshCapability);
  bool get available => _signedIn && _hosted && canWrite;
  bool get joinSupported =>
      _hosted && capabilities.contains(cloudSshJoinCapability);
  bool get joinAvailable => _signedIn && joinSupported;
  bool get directJoinAvailable =>
      _signedIn && capabilities.contains(terminalJoinCapability);

  void bind(TerminalTabSession tab) {
    tab.cloudVaultId = vaultId!;
    tab.cloudAccountId = accountId!;
    tab.cloudServerUrl = serverUrl!;
  }

  bool matches(TerminalTabSession tab) =>
      vaultId == tab.cloudVaultId &&
      accountId == tab.cloudAccountId &&
      serverUrl == tab.cloudServerUrl;
}

typedef CloudSshVerification = Future<CloudSshSession> Function({
  required TerminalTabSession tab,
  required bool Function() current,
  required void Function(ConnectStage) advance,
  required CloudSshConnect connect,
});

/// Manages the local tabs attached to server-held windows and approved
/// direct guests. Only [end] stops a remote PTY. An attachment that arrives
/// after a tab or workspace change is closed without ending the window.
class CloudSshSessions {
  const CloudSshSessions({
    required this.windows,
    required this.size,
    required this.workspace,
    required this.apiFor,
    required this.joinContext,
    required this.captureScope,
    required this.verify,
    required this.maintenanceGate,
    required this.noteHostRequested,
    required this.tabs,
    required this.createTab,
    required this.showTab,
    required this.closeTab,
    required this.isLive,
    required this.changed,
    required this.friendlyError,
  });

  final CloudSshWindows windows;
  final CloudSshSize size;
  final CloudSshWorkspace Function() workspace;
  final CloudSshApi Function(String vaultId) apiFor;
  final TerminalJoinContext? Function(String vaultId) joinContext;
  final bool Function() Function() captureScope;
  final CloudSshVerification verify;
  final Future<bool>? Function(HostRecord) maintenanceGate;
  final void Function(HostRecord) noteHostRequested;
  final Iterable<TerminalTabSession> Function() tabs;
  final TerminalTabSession Function(HostRecord, {required bool activate})
  createTab;
  final void Function(String id) showTab;
  final Future<void> Function(String id) closeTab;
  // Once attached, a Vault switch leaves a running tab alive. A lock or
  // a closed tab still invalidates callbacks, including terminal output.
  final bool Function(TerminalTabSession tab) isLive;
  final void Function() changed;
  final String Function(Object error) friendlyError;

  CloudSshApi _apiFor(TerminalTabSession tab) {
    final scope = workspace();
    if (scope.locked || !scope.active || !scope.matches(tab)) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    return apiFor(tab.cloudVaultId!);
  }

  bool canStart(HostRecord host) =>
      workspace().available && windows.canStart(host);

  Future<void> open(
    HostRecord host, {
    required bool activate,
    bool reuseHost = false,
    String? resumeSessionId,
    void Function(String tabId)? onTabOpened,
  }) async {
    host = windows.latestHost(host.tryForProtocol(HostProtocol.ssh) ?? host);
    if (!canStart(host)) throw StateError(currentL10n.cloudSshUnsupported);
    if (resumeSessionId == null) {
      final gate = maintenanceGate(host);
      if (gate != null && !await gate) return;
    }
    final tab = createTab(host, activate: activate);
    noteHostRequested(host);
    workspace().bind(tab);
    final generation = ++tab.connectionGeneration;
    final cloud = _apiFor(tab);
    final progress = tab.connectProgress.begin(ConnectStage.connecting);
    final scopeCurrent = captureScope();
    bool current() =>
        isLive(tab) && tab.connectionGeneration == generation && scopeCurrent();
    changed();
    onTabOpened?.call(tab.id);
    try {
      if (reuseHost || resumeSessionId != null) {
        final sessions = await cloud.list();
        if (!current()) return;
        final existing = CloudSshWindows.find(
          sessions,
          host.id,
          sessionId: resumeSessionId,
        );
        if (existing != null) {
          tab.cloudSession = existing;
          await attach(tab);
          return;
        }
        if (resumeSessionId != null) {
          tab.cloudEnded = true;
          throw StateError(currentL10n.sshSessionClosed);
        }
      }
      final description = await windows.start(
        cloud: cloud,
        id: reuseHost
            ? CloudSshWindows.sharedId(
                tab.cloudAccountId!,
                tab.cloudVaultId!,
                host.id,
              )
            : tab.id,
        host: host,
        current: current,
        verified: (connect) => verify(
          tab: tab,
          current: current,
          advance: (stage) => tab.connectProgress.advance(progress, stage),
          connect: connect,
        ),
      );
      if (!current()) return; // The created window remains discoverable.
      tab.cloudSession = description;
      await attach(tab);
    } catch (error) {
      if (current()) {
        tab.state = 'failed';
        tab.errorMessage = friendlyError(error);
        tab.connectProgress.fail(progress, tab.errorMessage!);
        changed();
      }
      rethrow;
    }
  }

  Future<void> join(CloudSshSession description) async {
    final scope = workspace();
    if (!scope.available || scope.locked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    for (final tab in tabs()) {
      if (tab.cloudSession?.id == description.id &&
          !tab.closed &&
          !tab.cloudEnded &&
          scope.matches(tab)) {
        await _showExisting(tab);
        return;
      }
    }
    final host = windows.joinHost(description.hostId, description.hostName);
    final tab = createTab(host, activate: true);
    workspace().bind(tab);
    tab.cloudSession = description;
    changed();
    await attach(tab);
  }

  /// Called after the starter approves the join request. A fresh approval
  /// can reopen a guest tab whose previous access expired.
  Future<void> joinGuest(CloudSshJoinable window) async {
    final scope = workspace();
    final available = window.direct
        ? scope.directJoinAvailable
        : scope.joinAvailable;
    if (!available || scope.locked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    for (final tab in tabs()) {
      if (tab.cloudSession?.id == window.sessionId &&
          tab.cloudGuest &&
          !tab.closed &&
          tab.cloudVaultId == scope.vaultId &&
          tab.cloudAccountId == scope.accountId) {
        await _showExisting(tab, approved: true);
        return;
      }
    }
    final name = currentL10n.sessionJoinWindow(window.starter);
    final host = windows.joinHost(window.hostId, name);
    final tab = createTab(host, activate: true);
    tab.cloudGuest = true;
    tab.directJoin = window.direct;
    workspace().bind(tab);
    tab.cloudSession = CloudSshSession.fromJson({
      'session_id': window.sessionId,
      'host_id': window.hostId,
      'host_name': host.name,
      'window_name': name,
      'state': 'running',
      'attached_devices': 1,
    });
    changed();
    await attach(tab);
  }

  Future<void> _showExisting(
    TerminalTabSession tab, {
    bool approved = false,
  }) async {
    showTab(tab.id);
    if (tab.cloudSsh == null && tab.state != 'connecting') {
      if (approved) {
        tab.cloudEnded = false;
        tab.recovery?.renewAccess();
      }
      await attach(tab);
    }
  }

  Future<void> attach(TerminalTabSession tab) async {
    final cloud = _apiFor(tab);
    if (tab.cloudEnded) return;
    final generation = ++tab.connectionGeneration;
    final scopeCurrent = captureScope();
    bool tabCurrent() => isLive(tab) && tab.connectionGeneration == generation;
    bool current() => tabCurrent() && scopeCurrent();
    final previous = tab.cloudSsh;
    final previousOutput = tab.outputSubscription;
    tab.cloudSsh = null;
    tab.outputSubscription = null;
    tab.cloudRoster.value = null;
    tab.state = 'connecting';
    // Initial progress covers the terminal and ignores clicks on the recovery
    // card. Keep a dropped window on that card throughout reattachment.
    final progress = tab.recovery?.everConnected == true
        ? null
        : tab.connectProgress.begin(ConnectStage.connecting);
    changed();
    try {
      await previous?.close();
      await previousOutput?.cancel();
      if (!current()) return;
      void resized(int columns, int rows) {
        if (!tabCurrent() || tab.cloudSsh == null) return;
        size.resized(tab, columns, rows);
      }

      final CloudSshAttachment attachment;
      if (tab.directJoin) {
        final join = joinContext(tab.cloudVaultId!);
        if (join == null) throw StateError(currentL10n.theWorkspaceChanged);
        attachment = await TerminalJoinAttachment.attach(
          join: join,
          sessionId: tab.cloudSession!.id,
          columns: tab.terminal.viewWidth,
          rows: tab.terminal.viewHeight,
          onResize: resized,
        );
      } else {
        attachment = await cloud.attach(
          tab.cloudSession!.id,
          collaboration: workspace().joinSupported,
          onResize: resized,
        );
      }
      if (!current()) {
        await attachment.close();
        return;
      }
      _bindAttachment(tab, attachment, progress, tabCurrent);
    } catch (error) {
      if (current()) {
        tab.state = 'disconnected';
        // The approval lapsed or the window is gone: a guest has to ask again.
        tab.errorMessage =
            tab.cloudGuest && error is ApiException && error.statusCode == 404
            ? currentL10n.sessionJoinAccessEnded
            : error is TerminalJoinUntrusted
            ? currentL10n.sessionJoinUnverified
            : friendlyError(error);
        if (error is ApiException && error.statusCode == 404) {
          tab.cloudEnded = true;
        }
        if (progress != null) {
          tab.connectProgress.fail(progress, tab.errorMessage!);
        } else if (tab.cloudEnded) {
          tab.recovery?.end(tab.errorMessage!);
        } else {
          tab.recovery?.noteDisconnectMessage(tab.errorMessage!);
        }
        tab.recovery?.update(connected: false);
        changed();
      }
      rethrow;
    } finally {
      if (tabCurrent() &&
          !scopeCurrent() &&
          (progress == null || tab.connectProgress.cancel())) {
        tab.state = 'disconnected';
        changed();
      }
    }
  }

  void _bindAttachment(
    TerminalTabSession tab,
    CloudSshAttachment attachment,
    int? progress,
    bool Function() tabCurrent,
  ) {
    bool active() => tabCurrent() && identical(tab.cloudSsh, attachment);
    tab.cloudSsh = attachment;
    resetTerminalForNewSession(tab.terminal);
    size.snapshot(tab, attachment.columns, attachment.rows);
    tab.outputSubscription = attachment.output.listen((text) {
      if (!active()) return;
      tab.cloudRenderingOutput = true;
      try {
        tab.terminal.write(text);
      } finally {
        tab.cloudRenderingOutput = false;
      }
      tab.publishOutputToFanout(text);
    });
    tab.state = 'connected';
    tab.errorMessage = null;
    if (progress != null) tab.connectProgress.succeed(progress);
    tab.recovery?.update(connected: true);
    void rosterChanged() {
      if (!active()) return;
      final roster = attachment.roster.value;
      if (roster == null) return;
      size.rosterChanged(tab, roster);
      changed();
    }

    attachment.roster.addListener(rosterChanged);
    rosterChanged();
    changed();
    unawaited(
      attachment.done.then((_) {
        attachment.roster.removeListener(rosterChanged);
        if (!active()) return;
        tab.cloudSsh = null;
        tab.state = 'disconnected';
        tab.cloudEnded = attachment.remoteEnded || attachment.removed;
        size.disconnected(tab);
        if (tab.cloudEnded) {
          final message = attachment.removed
              ? currentL10n.sessionJoinRemoved
              : currentL10n.sshSessionClosed;
          tab.errorMessage = message;
          resetTerminalForNewSession(tab.terminal);
          tab.terminal.write('\r\n$message\r\n');
          tab.recovery?.end(message);
        } else {
          tab.recovery?.update(
            connected: false,
            disconnectReason: 'transport_error',
          );
        }
        changed();
      }),
    );
  }

  Future<void> end(TerminalTabSession? tab) async {
    if (tab == null || !tab.canEndCloudSsh) return;
    try {
      await _apiFor(tab).stop(tab.cloudSession!.id);
    } on ApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
    tab.cloudEnded = true;
    await closeTab(tab.id);
  }
}
