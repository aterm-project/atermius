import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sodium/sodium_sumo.dart';

import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/connection_source.dart';
import '../../../domain/models.dart';
import '../../../platform/device_name.dart';
import '../../../remote_access/attach/app_adapters.dart';
import '../../../remote_access/attach/attachment_runtime.dart';
import '../../../remote_access/attach/opened_hosts.dart';
import '../../../remote_access/attach/session_reporter.dart';
import '../../../remote_access/contracts.dart';
import '../../../remote_access/core/c1_security_suite.dart';
import '../../../remote_access/core/control_socket.dart'
    show RemoteSocketConnector;
import '../../../remote_access/core/inbound_host_label.dart';
import '../../../remote_access/core/remote_access_controller.dart';
import '../../../remote_access/core/remote_access_host.dart';
import '../../../remote_access/core/remote_security_suite.dart';
import '../../../remote_access/egress/server_source_ack.dart';
import '../../../remote_access/egress/server_source_ack_queue.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../sync/background_sync.dart';
import '../vault/workspace_keys.dart';
import '../workspace_dependencies.dart';
import 'commands.dart';
import 'connection_sources.dart';
import 'remote_sessions.dart';
import 'tab_lifecycle.dart';
import 'transports.dart';

/// Joins device discovery, session reporting and the target's tab adapters.
/// Only this layer needs both the remote protocol and local window actions.
mixin RemoteBindings
    on
        WorkspaceDependencies,
        RemoteSessions,
        ConnectionSources,
        WorkspaceTransports,
        TerminalCommands,
        TabLifecycle,
        BackgroundSync
    implements AttachmentTabs {
  @internal
  @override
  bool get hasConsoleOpener => localConsoleOpenerForTesting != null;

  @internal
  @override
  bool get hasSerialProvider => remoteSerialAccessForTesting != null;

  @internal
  @override
  String? get visibleTerminalId =>
      page == WorkspacePage.terminal ? activeTerminalTabId : null;

  @internal
  @override
  Future<bool> serialPortUsable(String path) => remoteSerialAccess.usable(path);

  Uint8List? get _labelKeyMaterial => WorkspaceKeys.of(this).account;

  @protected
  void initializeRemoteAccess({
    RemoteSecuritySuiteFactory? security,
    RemoteSocketConnector? connector,
  }) {
    remoteAccess = RemoteAccessController(
      host: remoteAccessHost,
      securityFactory:
          security ??
          RemoteSecuritySuites.factory ??
          c1SecuritySuiteFactory(() async => sodium),
      apiFactory: remoteAccessApiFactory,
      connector: connector,
    );
    _installRemoteAccessHandlers();
  }

  /// Remote Access core (design §21.4): requester and settings APIs.
  @override
  late final RemoteAccessController remoteAccess;

  @protected
  @override
  late final RemoteAccessHost remoteAccessHost = _AppRemoteAccessHost(this);

  @protected
  @override
  late final sourceAcknowledgements = ServerSourceAckQueue(
    serverSourceAckOverride ??
        ServerSourceAckStore.platform(remoteAccessHost.storagePath),
  );

  @protected
  @override
  late final RemoteAttachmentRuntime remoteAttachments;

  void _installRemoteAccessHandlers() {
    remoteAttachments = RemoteAttachmentRuntime(
      core: remoteAccess,
      terminalHost: TerminalAttachmentHost(this),
      desktopHost: DesktopAttachmentHost(this),
      reporterHost: _AppSessionReporterHost(this),
      spawnHost: remoteOpenedHosts,
      viaOf: (id) => switch (tabsById[id]?.sourceRoute) {
        RemoteSourceRoute.device => RemoteSessionVia.device,
        RemoteSourceRoute.server => RemoteSessionVia.server,
        _ => null,
      },
      onViewersChanged: () {
        if (tabsById.values.any((tab) => tab.remoteOpenedFor != null)) {
          notifyListenersIfAlive();
        }
      },
    );
    remoteAccess.addListener(deviceActivity.nameChanged);
    remoteSessionSpawnHandler = remoteAttachments.spawnHandler;
    remoteDesktopAttachOpener = remoteViewer.openRemoteDesktop;
  }

  /// What the session reporter sees of this controller's tabs (tests).
  @visibleForTesting
  List<RemoteReportedTab> get remoteReportedTabsForTesting =>
      _AppSessionReporterHost(this).tabs.toList();

  /// The connect state and prompts of tabs opened for another device, by
  /// tab id, while the tab is open.
  @protected
  @override
  late final remoteOpenedHosts = RemoteOpenedHosts(
    _AppRemoteHostWorkspace(this),
  );

  @protected
  void stopRemoteAccess() {
    remoteAccess.removeListener(deviceActivity.nameChanged);
    remoteAttachments.dispose();
  }
}

/// The only workspace access needed by a target-side saved-host session.
class _AppRemoteHostWorkspace implements RemoteHostWorkspace {
  _AppRemoteHostWorkspace(this._app);

  final RemoteBindings _app;

  @override
  Listenable get changes => _app;

  @override
  bool get available =>
      !_app.workspaceDisposed &&
      !_app.workspaceLocked &&
      _app.stage == ClientStage.workspace;

  @override
  String? get vaultId => _app.activeVault?.id;

  @override
  HostRecord? savedHostView(String hostId, HostProtocol protocol) =>
      _app.savedHostView(hostId, protocol);

  @override
  Future<void> pullChanges() =>
      _app.synchronize(background: true, suppressSuccessNotice: true);

  @override
  TerminalTabSession? tab(String id) => _app.terminalTabFor(id);

  @override
  bool isOpen(TerminalTabSession tab) => _app.isTerminalTabOpen(tab);

  @override
  Future<void> openLocal(
    HostRecord host, {
    required ValueChanged<String> onTabOpened,
  }) => _app.openHostBySource(
    host,
    onTabOpened: onTabOpened,
    userStarted: false,
    activate: false,
    sourceOverride: HostConnectionSource.local,
    remoteSpawn: false,
  );

  @override
  void hostOpened(String tabId, String deviceId, String hostName) => _app
      .onRemoteHostOpened
      ?.call(tabId, _app.remoteDeviceName(deviceId), hostName);

  @override
  Future<void> retry(String tabId) => _app.retryTerminalConnect(tabId);

  @override
  RemoteUserInfoPrompt? get askSshUserInfoInTab => _app.askSshUserInfoInTab;
}

/// Exposes the active device identity and its capabilities to remote access.
class _AppRemoteAccessHost implements RemoteAccessHost {
  _AppRemoteAccessHost(this._app) {
    unawaited(
      deviceActivityPayload()
          .then((payload) {
            final name = payload['device_name'];
            if (name is String && name.isNotEmpty) _defaultName = name;
          })
          .catchError((Object _) {}),
    );
  }

  final RemoteBindings _app;
  String? _defaultName;

  @override
  ApiClient? get api => _app.api;

  @override
  String? get accountId => _app.session?.accountId;

  @override
  String? get deviceId => _app.session?.deviceId;

  @override
  String? get serverSpaceId => _app.instance?.serverSpaceId;

  /// The live identity: it is disposed and cleared after
  /// RemoteAccessController.suspend has signed its `locked: true` advert.
  @override
  DeviceIdentity? get deviceIdentity => _app.identity;

  @override
  Set<String> get serverCapabilities =>
      _app.instance?.capabilities.toSet() ?? const <String>{};

  @override
  bool get accountWorkspace => _app.session != null && _app.api != null;

  @override
  Listenable get workspaceUnlocked => _app;

  @override
  bool get unlocked =>
      !_app.workspaceLocked &&
      _app.identity != null &&
      _app.stage == ClientStage.workspace;

  @override
  Future<String?> storagePath() async {
    final override = _app.remoteStorageOverride;
    if (override != null) return override();
    if (kIsWeb) return null;
    try {
      return (await getApplicationSupportDirectory()).path;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> accountDevices() async {
    final client = _app.api;
    if (client == null) return const [];
    return client.devices();
  }

  @override
  Future<bool> verifyAccountPasswordLocally(String password) =>
      _app.verifyAccountPasswordLocally(password);

  @override
  Future<Uint8List?> sessionLabelKey() async {
    final key = _app._labelKeyMaterial;
    final account = _app.session?.accountId;
    if (key == null || account == null || _app.workspaceLocked) return null;
    return remoteSessionLabelKey(key, account);
  }

  @override
  String? savedHostLabel({
    required String address,
    int? port,
    String? protocol,
  }) => remoteSavedHostLabel(
    _app.hosts,
    address: address,
    port: port,
    protocol: protocol,
  );

  @override
  Future<String?> readDeviceSecret(String name) =>
      _app.secureStore.readDeviceSecret(name);

  @override
  Future<void> writeDeviceSecret(String name, String value) =>
      _app.secureStore.writeDeviceSecret(name, value);

  @override
  String defaultDeviceName() => _defaultName ?? platform;

  @override
  String get platform {
    if (kIsWeb) return 'web';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'android',
      TargetPlatform.iOS => 'ios',
      TargetPlatform.macOS => 'macos',
      TargetPlatform.windows => 'windows',
      TargetPlatform.linux || TargetPlatform.fuchsia => 'linux',
    };
  }

  @override
  void showNotice(String text, {bool error = false}) =>
      _app.showRemoteAccessNotice(text, error: error);

  @override
  Future<void> refreshSession() async {
    await _app.refreshSessionForSyncHint();
  }

  @override
  Future<String?> askRemotePin(String? tabId, RemotePinRequest request) {
    final prompt = _app.askRemotePin;
    // No prompt installed: null cancels, which fails with PIN_CANCELLED.
    if (prompt == null) return Future.value();
    return prompt(tabId, request);
  }

  @override
  Future<bool?> askRemoteAllow(RemoteAllowRequest request) async {
    final prompt = _app.askRemoteAllow;
    if (prompt == null) return null;
    return prompt(request);
  }
}

/// The session reporter's view of this controller (C4, design §7.4).
class _AppSessionReporterHost implements RemoteSessionReporterHost {
  _AppSessionReporterHost(this._app);

  final RemoteBindings _app;
  Uint8List? _accountKey;
  String? _accountId;
  Uint8List? _labelKey;

  @override
  void addListener(VoidCallback listener) => _app.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _app.removeListener(listener);

  @override
  bool get reporting =>
      !_app.workspaceDisposed &&
      _app.session != null &&
      _app.api != null &&
      _app.remoteAccess.sessionSyncEnabled;

  @override
  String? get deviceId => _app.session?.deviceId;

  @override
  Sodium get sodium => _app.sodium;

  @override
  Uint8List? get labelKey {
    final key = _app._labelKeyMaterial;
    final account = _app.session?.accountId;
    if (key == null || account == null || _app.workspaceLocked) return null;
    if (!identical(key, _accountKey) || account != _accountId) {
      try {
        _labelKey = remoteSessionLabelKey(key, account);
      } catch (_) {
        _labelKey = null;
      }
      _accountKey = key;
      _accountId = account;
    }
    return _labelKey;
  }

  @override
  Iterable<RemoteReportedTab> get tabs sync* {
    final app = _app;
    for (final tab in app.terminalTabs) {
      if (tab.closed) continue;
      final host = tab.host;
      final protocol = attachmentProtocolOf(tab);
      final console =
          protocol == RemoteSessionProtocol.console ||
          protocol == RemoteSessionProtocol.serial;
      final saved =
          !console && host != null && app.hosts.any((h) => h.id == host.id);
      final interrupted = tab.recovery?.interrupted ?? false;
      final state = switch (tab.state) {
        'connected' => RemoteSessionState.connected,
        'connecting' =>
          interrupted
              ? RemoteSessionState.reconnecting
              : RemoteSessionState.connecting,
        _ =>
          interrupted && (tab.recovery?.automaticEnabled ?? false)
              ? RemoteSessionState.reconnecting
              : RemoteSessionState.disconnected,
      };
      final String label;
      if (protocol == RemoteSessionProtocol.serial) {
        label = '${tab.consoleSerialPort} · ${tab.consoleBaudRate ?? ''}';
      } else if (console || saved || host == null) {
        label = host?.name ?? '';
      } else {
        final user = host.username.isEmpty ? '' : '${host.username}@';
        label = '$user${host.endpoint}';
      }
      final desktop = tab.desktop;
      yield RemoteReportedTab(
        sessionId: tab.id,
        protocol: protocol,
        kind: console
            ? RemoteSessionKind.console
            : saved
            ? RemoteSessionKind.host
            : RemoteSessionKind.quick,
        state: state,
        label: label,
        serverSync: tab.cloudSsh != null || tab.cloudSession != null,
        moved: tab.isMoved,
        remoteView: tab.remote != null,
        ownsTransport: desktop != null
            ? !tab.isMoved
            : tab.connection != null ||
                  tab.telnet != null ||
                  tab.console != null,
        desktopSession: desktop,
        vaultId: saved
            ? (tab.shellHistoryVaultId ?? app.activeVault?.id)
            : null,
        hostId: saved ? host.id : null,
      );
    }
  }
}
