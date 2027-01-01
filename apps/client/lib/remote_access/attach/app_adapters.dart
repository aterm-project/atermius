import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../console/local_console.dart';
import '../../desktop/desktop_session.dart';
import '../../domain/models.dart';
import '../../terminal/mirrored_terminal.dart';
import '../../terminal/terminal_tab_session.dart';
import '../contracts.dart';
import 'attach_host.dart';
import 'desktop_attach_handler.dart';
import 'remote_tab_binding.dart';

/// Local screen and input capabilities for the target side of an attachment.
abstract interface class AttachmentTabs implements Listenable {
  TerminalTabSession? terminalTabFor(String? id);
  bool get workspaceLocked;
  bool get hasConsoleOpener;
  bool get hasSerialProvider;
  String? get visibleTerminalId;
  bool terminalTabShown(TerminalTabSession tab);
  Future<List<RemoteSerialPort>> localSerialPortsForRemote();
  Future<bool> serialPortUsable(String path);
  Future<String?> openRemoteSpawnedConsole({
    String? serialPort,
    int baudRate = 115200,
    required String spawnedBy,
  });
  Future<void> closeTerminalTab(String id);
  void sendTerminalInputFor(String? id, String input);
  void followViewerSize(TerminalTabSession tab, int columns, int rows);
  void endViewerSize(TerminalTabSession tab);
  void notifyListenersIfAlive();
}

/// Remote attach's view of this controller's terminal tabs (C4, target side).
class TerminalAttachmentHost implements RemoteAttachHost {
  TerminalAttachmentHost(this._app);

  final AttachmentTabs _app;

  @override
  void addListener(VoidCallback listener) => _app.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _app.removeListener(listener);

  @override
  RemoteAttachableTerminal? terminal(String sessionId) {
    final tab = _app.terminalTabFor(sessionId);
    if (tab == null || tab.closed) return null;
    return _AppAttachableTerminal(_app, tab);
  }

  @override
  bool get shellSupported => _app.hasConsoleOpener || localConsoleSupported;

  @override
  bool get serialSupported =>
      _app.hasConsoleOpener || _app.hasSerialProvider || serialConsoleSupported;

  @override
  Future<List<RemoteSerialPort>> serialPorts() =>
      _app.localSerialPortsForRemote();

  @override
  Future<bool> serialDeviceUsable(String path) => _app.serialPortUsable(path);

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
  String? get focusedSessionId => _app.visibleTerminalId;
}

/// Remote desktop attach's view of this controller's desktop tabs (C5,
/// target side).
class DesktopAttachmentHost implements RemoteDesktopAttachHost {
  DesktopAttachmentHost(this._app);

  final AttachmentTabs _app;

  @override
  void addListener(VoidCallback listener) => _app.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _app.removeListener(listener);

  @override
  RemoteAttachableDesktop? desktop(String sessionId) {
    final tab = _app.terminalTabFor(sessionId);
    final desktop = tab?.desktop;
    if (tab == null || tab.closed || desktop == null) return null;
    return _AppAttachableDesktop(_app, tab, desktop);
  }
}

class _AppAttachableDesktop implements RemoteAttachableDesktop {
  _AppAttachableDesktop(this._app, this._tab, this.session);

  final AttachmentTabs _app;
  final TerminalTabSession _tab;
  @override
  final DesktopSession session;

  @override
  String get sessionId => _tab.id;

  @override
  RemoteSessionProtocol get protocol => attachmentProtocolOf(_tab);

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
  bool get visible => _app.terminalTabShown(_tab);
}

/// The protocol a terminal tab reports (protocol §8).
RemoteSessionProtocol attachmentProtocolOf(TerminalTabSession tab) {
  if (tab.consoleSerialPort != null) return RemoteSessionProtocol.serial;
  if (tab.consoleShell != null) return RemoteSessionProtocol.console;
  if (tab.desktop != null || tab.host?.protocol == HostProtocol.rdp) {
    // A moved desktop's mirror knows no Host; the protocol it came with does.
    final protocol =
        tab.desktop?.protocol ?? tab.movedHostProtocol ?? tab.host?.protocol;
    if (protocol == HostProtocol.adb) return RemoteSessionProtocol.adb;
    return protocol == HostProtocol.vnc
        ? RemoteSessionProtocol.vnc
        : RemoteSessionProtocol.rdp;
  }
  if (tab.host?.protocol == HostProtocol.adb) return RemoteSessionProtocol.adb;
  if (tab.host?.protocol == HostProtocol.vnc) return RemoteSessionProtocol.vnc;
  if (tab.host?.protocol == HostProtocol.telnet) {
    return RemoteSessionProtocol.telnet;
  }
  return RemoteSessionProtocol.ssh;
}

class _AppAttachableTerminal implements RemoteAttachableTerminal {
  _AppAttachableTerminal(this._app, this._tab);

  final AttachmentTabs _app;
  final TerminalTabSession _tab;

  @override
  String get sessionId => _tab.id;

  @override
  RemoteSessionProtocol get protocol => attachmentProtocolOf(_tab);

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
  bool get visible => _app.terminalTabShown(_tab);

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
    _app.followViewerSize(_tab, columns, rows);
    _app.notifyListenersIfAlive();
  }

  @override
  void endFollowViewer() {
    if (!_tab.viewerOwnsSize) return;
    _app.endViewerSize(_tab);
    _app.notifyListenersIfAlive();
  }
}
