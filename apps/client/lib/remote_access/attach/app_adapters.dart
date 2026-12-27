part of '../../app_controller.dart';

/// The only workspace access needed by a target-side saved-host session.
class _AppRemoteHostWorkspace implements RemoteHostWorkspace {
  _AppRemoteHostWorkspace(this._app);

  final AppController _app;

  @override
  Listenable get changes => _app;

  @override
  bool get available =>
      !_app._controllerDisposed &&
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
  TerminalTabSession? tab(String id) => _app._terminalTabs[id];

  @override
  bool isOpen(TerminalTabSession tab) => _app._isTerminalTabOpen(tab);

  @override
  Future<void> openLocal(
    HostRecord host, {
    required ValueChanged<String> onTabOpened,
  }) => _app._openHostBySource(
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
      ?.call(tabId, _app._remoteDeviceName(deviceId), hostName);

  @override
  Future<void> retry(String tabId) => _app.retryTerminalConnect(tabId);

  @override
  RemoteUserInfoPrompt? get askSshUserInfoInTab => _app.askSshUserInfoInTab;
}

/// RemoteAccessHost over this AppController (design §21.4).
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

  final AppController _app;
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
    final override = _app.remoteAccessStoragePathForTesting;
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
    final key = _app._accountKey;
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
      _app._showRemoteAccessNotice(text, error: error);

  @override
  Future<void> refreshSession() async {
    await _app._refreshSessionForSyncHint();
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

/// Remote attach's view of this controller's terminal tabs (C4, target side).
class _AppRemoteAttachHost implements RemoteAttachHost {
  _AppRemoteAttachHost(this._app);

  final AppController _app;

  @override
  void addListener(VoidCallback listener) => _app.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _app.removeListener(listener);

  @override
  RemoteAttachableTerminal? terminal(String sessionId) {
    final tab = _app._terminalTabs[sessionId];
    if (tab == null || tab.closed) return null;
    return _AppAttachableTerminal(_app, tab);
  }

  @override
  bool get shellSupported =>
      _app.localConsoleOpenerForTesting != null || localConsoleSupported;

  @override
  bool get serialSupported =>
      _app.localConsoleOpenerForTesting != null ||
      _app.remoteSerialAccessForTesting != null ||
      serialConsoleSupported;

  @override
  Future<List<RemoteSerialPort>> serialPorts() =>
      _app._localSerialPortsForRemote();

  @override
  Future<bool> serialDeviceUsable(String path) =>
      _app._remoteSerialAccess.usable(path);

  @override
  Future<String> openSpawnedConsole(RemoteSpawnRequest request) async {
    final id = await _app.openRemoteSpawnedConsole(
      serialPort: request.serialPort,
      baudRate: request.baudRate,
      spawnedBy: request.spawnedBy,
    );
    if (id == null) {
      throw RemoteAccessException(
        request.serialPort == null
            ? RemoteErrorCode.consoleUnsupported
            : RemoteErrorCode.serialUnavailable,
      );
    }
    return id;
  }

  @override
  Future<void> closeSession(String sessionId) =>
      _app.closeTerminalTab(sessionId);

  @override
  String? get focusedSessionId =>
      _app.page == WorkspacePage.terminal ? _app._activeTerminalTabId : null;
}

/// Remote desktop attach's view of this controller's desktop tabs (C5,
/// target side).
class _AppRemoteDesktopHost implements RemoteDesktopAttachHost {
  _AppRemoteDesktopHost(this._app);

  final AppController _app;

  @override
  void addListener(VoidCallback listener) => _app.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _app.removeListener(listener);

  @override
  RemoteAttachableDesktop? desktop(String sessionId) {
    final tab = _app._terminalTabs[sessionId];
    final desktop = tab?.desktop;
    if (tab == null || tab.closed || desktop == null) return null;
    return _AppAttachableDesktop(_app, tab, desktop);
  }
}

class _AppAttachableDesktop implements RemoteAttachableDesktop {
  _AppAttachableDesktop(this._app, this._tab, this.session);

  final AppController _app;
  final TerminalTabSession _tab;
  @override
  final DesktopSession session;

  @override
  String get sessionId => _tab.id;

  @override
  RemoteSessionProtocol get protocol => _remoteProtocolOf(_tab);

  /// Only a session whose engine this process drives: never a moved
  /// window's mirror, a view of another device or a guacd path.
  @override
  bool get attachable =>
      !_tab.closed &&
      !_tab.isMoved &&
      _tab.remote == null &&
      !_app.workspaceLocked &&
      session.state == 'connected' &&
      session.directEngineActive;

  @override
  bool get visible => _app._terminalTabShown(_tab);
}

/// The protocol a terminal tab reports (protocol §8).
RemoteSessionProtocol _remoteProtocolOf(TerminalTabSession tab) {
  if (tab.consoleSerialPort != null) return RemoteSessionProtocol.serial;
  if (tab.consoleShell != null) return RemoteSessionProtocol.console;
  if (tab.desktop != null || tab.host?.protocol == HostProtocol.rdp) {
    // A moved desktop's mirror knows no Host; the protocol it came with does.
    final protocol =
        tab.desktop?.protocol ?? tab.movedHostProtocol ?? tab.host?.protocol;
    return protocol == HostProtocol.vnc
        ? RemoteSessionProtocol.vnc
        : RemoteSessionProtocol.rdp;
  }
  if (tab.host?.protocol == HostProtocol.vnc) return RemoteSessionProtocol.vnc;
  if (tab.host?.protocol == HostProtocol.telnet) {
    return RemoteSessionProtocol.telnet;
  }
  return RemoteSessionProtocol.ssh;
}

class _AppAttachableTerminal implements RemoteAttachableTerminal {
  _AppAttachableTerminal(this._app, this._tab);

  final AppController _app;
  final TerminalTabSession _tab;

  @override
  String get sessionId => _tab.id;

  @override
  RemoteSessionProtocol get protocol => _remoteProtocolOf(_tab);

  @override
  MirroredTerminal get terminal => _tab.terminal;

  @override
  LocalConsoleRawBytes? get raw {
    final console = _tab.console;
    return _tab.consoleSerialPort != null && console is LocalConsoleRawBytes
        ? console as LocalConsoleRawBytes
        : null;
  }

  @override
  bool get attachable {
    final tab = _tab;
    if (tab.closed ||
        tab.isMoved ||
        tab.remote != null ||
        tab.cloudSsh != null ||
        tab.cloudSession != null ||
        tab.desktop != null ||
        tab.state != 'connected') {
      return false;
    }
    return tab.connection != null || tab.telnet != null || tab.console != null;
  }

  @override
  bool get visible => _app._terminalTabShown(_tab);

  @override
  Future<int>? get exited {
    final console = _tab.console;
    if (console == null || _tab.isMoved || _tab.remote != null) return null;
    return console.exitCode;
  }

  @override
  void input(String text) => _app.sendTerminalInputFor(_tab.id, text);

  @override
  void inputBytes(Uint8List bytes) {
    if (_app.workspaceLocked) return;
    raw?.inputBytes(bytes);
  }

  @override
  void resize(int columns, int rows) {
    if (_tab.closed) return;
    if (_tab.terminal.viewWidth == columns &&
        _tab.terminal.viewHeight == rows) {
      return;
    }
    _tab.terminal.resize(columns, rows);
  }

  @override
  void followViewer(int columns, int rows) {
    if (_tab.closed || _app.workspaceLocked) return;
    _app._followViewerSize(_tab, columns, rows);
    _app._notifyListenersIfAlive();
  }

  @override
  void endFollowViewer() {
    if (!_tab.viewerOwnsSize) return;
    _app._endViewerSize(_tab);
    _app._notifyListenersIfAlive();
  }
}

/// The session reporter's view of this controller (C4, design §7.4).
class _AppSessionReporterHost implements RemoteSessionReporterHost {
  _AppSessionReporterHost(this._app);

  final AppController _app;
  Uint8List? _accountKey;
  String? _accountId;
  Uint8List? _labelKey;

  @override
  void addListener(VoidCallback listener) => _app.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _app.removeListener(listener);

  @override
  bool get reporting =>
      !_app._controllerDisposed &&
      _app.session != null &&
      _app.api != null &&
      _app.remoteAccess.sessionSyncEnabled;

  @override
  String? get deviceId => _app.session?.deviceId;

  @override
  Sodium get sodium => _app.sodium;

  @override
  Uint8List? get labelKey {
    final key = _app._accountKey;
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
    for (final id in app._terminalTabOrder) {
      final tab = app._terminalTabs[id];
      if (tab == null || tab.closed) continue;
      final host = tab.host;
      final protocol = _remoteProtocolOf(tab);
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
