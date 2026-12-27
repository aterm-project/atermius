import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../../../cloud/host_activity.dart';
import '../../../cloud/host_activity_note.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/cloud_ssh.dart';
import '../../../terminal/terminal_join_api.dart';
import '../../../terminal/terminal_join_host.dart';
import '../../../terminal/terminal_join_tab.dart';
import '../../../terminal/terminal_screen_snapshot.dart';
import '../../../terminal/terminal_size_follow.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';

/// Publishes local connections and offers approved terminal shares.
mixin SessionCollaboration on WorkspaceContext {
  void sendTerminalInputFor(String? id, String input);
  @internal
  void followViewerSize(TerminalTabSession tab, int columns, int rows);
  @internal
  void endViewerSize(TerminalTabSession tab);

  /// Who else is connected to a Host, and maintenance marks. Off without
  /// `host_activity_v1`.
  late final HostActivityService hostActivity = HostActivityService(
    scope: _hostActivityScope,
    backend: HostActivityHttpBackend(
      api: () => api,
      seal: _sealMaintenanceNote,
      open: _openMaintenanceNote,
    ),
  );

  /// Tabs seen connected to a saved Host, so they stay reported while
  /// another Vault is selected.
  final Set<String> _hostActivityTabs = {};

  HostActivityScope _hostActivityScope() {
    final account = session?.accountId, base = api?.baseUrl;
    if (account == null ||
        base == null ||
        instance?.capabilities.contains(hostActivityCapability) != true) {
      return HostActivityScope.none;
    }
    final active = !workspaceLocked && stage == ClientStage.workspace;
    final current = activeVault?.id;
    final connections = <HostActivityConnection>[];
    if (active) {
      for (final tab in tabsById.values) {
        final hostId = tab.host?.id;
        final vaultId = tab.cloudVaultId ?? tab.shellHistoryVaultId;
        // Another device's session and a moved tab are reported by their
        // owners; a local console reaches no Host.
        if (tab.closed ||
            tab.state != 'connected' ||
            tab.remote != null ||
            tab.isMoved ||
            tab.console != null ||
            hostId == null ||
            vaultId == null) {
          continue;
        }
        if (vaultId == current && hosts.any((host) => host.id == hostId)) {
          _hostActivityTabs.add(tab.id);
        }
        // A quick connection is not a saved Host.
        if (!_hostActivityTabs.contains(tab.id)) continue;
        connections.add(
          HostActivityConnection(
            tabKey: '${tab.id}:${tab.connectionGeneration}',
            vaultId: vaultId,
            hostId: hostId,
            via:
                tab.cloudSession != null ||
                    tab.sourceRoute == RemoteSourceRoute.server
                ? 'server'
                : tab.sourceRoute == RemoteSourceRoute.device
                ? 'device'
                : 'direct',
          ),
        );
      }
      _hostActivityTabs.removeWhere((id) => !tabsById.containsKey(id));
    }
    return HostActivityScope(
      key: '$base|$account|${session!.deviceId}',
      active: active,
      selfUserId: account,
      selfUsername: authenticatedUsername ?? '',
      currentVaultId: current,
      sharedVaults: {
        for (final vault in [...vaultCatalog.descriptors, ?activeVault])
          if (vault.status == 'active' && vaultIsShared(vault.id)) vault.id,
      },
      connections: connections,
    );
  }

  /// Colleagues joining this window's directly connected terminals
  /// (`terminal_join_v1`). Offered only where host activity is reported too.
  @protected
  @override
  TerminalJoinHost? terminalJoinHost;

  bool _terminalJoinSyncScheduled = false;

  /// When each offered connection was first seen.
  final Map<String, DateTime> _terminalJoinStarted = {};

  bool get _terminalJoinOffered =>
      instance?.capabilities.contains(terminalJoinCapability) == true &&
      instance?.capabilities.contains(hostActivityCapability) == true;

  TerminalJoinHost _newTerminalJoinHost() => TerminalJoinHost(
    scope: _terminalJoinScope,
    context: terminalJoinContext,
    api: () => api,
    onProblem: (problem) {
      if (workspaceDisposed || workspaceLocked) return;
      showNotice(
        problem == TerminalJoinProblem.untrusted
            ? currentL10n.sessionJoinUnverified
            : currentL10n.sessionJoinFailed,
      );
    },
  );

  /// The participants of [tab] while it is shared, for either kind of session.
  SharedWindowActions? sharedWindowFor(String tabId) {
    final tab = tabsById[tabId];
    if (tab == null) return null;
    return tab.cloudSsh ?? terminalJoinHost?.actionsFor(terminalJoinKey(tab));
  }

  @protected
  TerminalJoinContext? terminalJoinContext(String vaultId) {
    final device = identity, account = session?.accountId, client = api;
    final membership = int.tryParse(
      [...vaultCatalog.descriptors, ?activeVault]
              .where((vault) => vault.id == vaultId)
              .firstOrNull
              ?.membershipVersion ??
          '',
    );
    if (workspaceLocked ||
        device == null ||
        account == null ||
        client == null ||
        membership == null) {
      return null;
    }
    return TerminalJoinContext(
      api: client,
      crypto: crypto,
      identity: device,
      accountId: account,
      username: authenticatedUsername ?? '',
      vaultId: vaultId,
      membershipVersion: membership,
    );
  }

  TerminalJoinScope _terminalJoinScope() {
    final account = session?.accountId, base = api?.baseUrl;
    if (account == null || base == null || !_terminalJoinOffered) {
      return TerminalJoinScope.none;
    }
    final active = !workspaceLocked && stage == ClientStage.workspace;
    final writable = <String>{
      for (final vault in [...vaultCatalog.descriptors, ?activeVault])
        if (vault.status == 'active' &&
            vault.canWrite &&
            vaultIsShared(vault.id))
          vault.id,
    };
    final sources = <TerminalJoinSource>[];
    final keys = <String>{};
    if (active) {
      for (final tab in tabsById.values) {
        final hostId = tab.host?.id;
        final vaultId = tab.cloudVaultId ?? tab.shellHistoryVaultId;
        // Only a connection this device itself holds to a saved Host.
        if (tab.closed ||
            tab.state != 'connected' ||
            tab.remote != null ||
            tab.isMoved ||
            tab.console != null ||
            tab.cloudSession != null ||
            (tab.connection == null && tab.telnet == null) ||
            hostId == null ||
            vaultId == null ||
            !writable.contains(vaultId) ||
            !_hostActivityTabs.contains(tab.id)) {
          continue;
        }
        final key = terminalJoinKey(tab);
        keys.add(key);
        sources.add(
          TerminalJoinTab(
            key: key,
            vaultId: vaultId,
            hostId: hostId,
            startedAt: _terminalJoinStarted.putIfAbsent(key, clock.now),
            size: () => (tab.terminal.viewWidth, tab.terminal.viewHeight),
            screen: () => terminalScreenSnapshot(tab.terminal),
            listen: (onOutput) {
              final token = tab.addOutputFanout(onOutput);
              return () => tab.removeOutputFanout(token);
            },
            input: (bytes) async {
              try {
                if (terminalJoinKey(tab) == key && tab.state == 'connected') {
                  sendTerminalInputFor(
                    tab.id,
                    utf8.decode(bytes, allowMalformed: true),
                  );
                }
              } finally {
                bytes.fillRange(0, bytes.length, 0);
              }
            },
            follow: (size) {
              if (size != null) {
                tab.joinSized = true;
                followViewerSize(tab, size.$1, size.$2);
                tab.sizeFollow.value = TerminalSizeFollow(size.$1, size.$2);
              } else if (tab.joinSized) {
                tab.joinSized = false;
                endViewerSize(tab);
              }
            },
            show: (roster) {
              if (workspaceDisposed ||
                  identical(tab.cloudRoster.value, roster)) {
                return;
              }
              tab.cloudRoster.value = roster;
              // The tab's attention dot follows the waiting requests.
              notifyListenersIfAlive();
            },
          ),
        );
      }
    }
    _terminalJoinStarted.removeWhere((key, _) => !keys.contains(key));
    return TerminalJoinScope(
      key: '$base|$account|${session!.deviceId}',
      active: active,
      sources: sources,
    );
  }

  /// After the change that asked for it, so that showing a roster can notify.
  @internal
  void syncTerminalJoin() {
    if (workspaceDisposed || _terminalJoinSyncScheduled) return;
    if (terminalJoinHost == null && !_terminalJoinOffered) return;
    _terminalJoinSyncScheduled = true;
    scheduleMicrotask(() {
      _terminalJoinSyncScheduled = false;
      if (workspaceDisposed) return;
      (terminalJoinHost ??= _newTerminalJoinHost()).sync();
    });
  }

  @protected
  void syncHostActivity() {
    if (workspaceDisposed) return;
    if (instance?.capabilities.contains(hostActivityCapability) != true &&
        !hostActivityStarted) {
      return;
    }
    hostActivityStarted = true;
    hostActivity.sync();
  }

  @protected
  bool hostActivityStarted = false;

  Future<String> _sealMaintenanceNote(
    String vaultId,
    String hostId,
    String note,
  ) async {
    final key = WorkspaceKeys.of(this).vaults.active[vaultId];
    if (key == null || workspaceLocked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    return sealHostMaintenanceNote(
      crypto,
      vaultKey: key,
      vaultId: vaultId,
      hostId: hostId,
      note: note,
    );
  }

  Future<String?> _openMaintenanceNote(
    String vaultId,
    String hostId,
    String envelope,
  ) async {
    if (workspaceLocked) return null;
    return openHostMaintenanceNote(
      crypto,
      vaultKeys: [
        ?WorkspaceKeys.of(this).vaults.active[vaultId],
        ...?WorkspaceKeys.of(this).vaults.byVersion[vaultId]?.values,
      ],
      vaultId: vaultId,
      hostId: hostId,
      envelope: envelope,
    );
  }
}
