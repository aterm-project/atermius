// What the target-side terminal handlers (attach.terminal, spawn.console,
// list.serial_ports, session.end) need from the app. AppController provides
// it through a private adapter (app_controller.dart); tests use fakes.
import 'package:flutter/foundation.dart';

import '../../console/local_console_contract.dart';
import '../../terminal/mirrored_terminal.dart';
import '../contracts.dart';
import 'remote_tab_binding.dart';

/// One terminal session (a tab) of this target instance, as attach sees it.
abstract interface class RemoteAttachableTerminal {
  /// The tab id; it is the `session_id` of the state entry.
  String get sessionId;
  RemoteSessionProtocol get protocol;
  MirroredTerminal get terminal;

  /// The raw byte ring of a serial console; null otherwise.
  LocalConsoleRawBytes? get raw;

  /// Connected, driven by a transport this process owns, and not a moved
  /// mirror, a remote view or a Server Sync session (protocol §16.1
  /// `SESSION_NOT_ATTACHABLE`).
  bool get attachable;

  /// A's tab is shown in A's window: its size is authoritative (I16).
  bool get visible;

  /// Completes with the exit code when a console's process (or port) ends;
  /// null for sessions without one.
  Future<int>? get exited;

  /// Input as typed on A (SSH, Telnet, shell or serial).
  void input(String text);

  /// Raw serial bytes (only when [raw] is set).
  void inputBytes(Uint8List bytes);

  /// Resizes the session and its terminal (only while A's tab is hidden).
  void resize(int columns, int rows);

  /// The remote controller took the size (protocol §14.2 `resize` with
  /// `take`): the session and its terminal take [columns]×[rows], also while
  /// A's tab is shown, and A's tab shows that grid scaled until A's user
  /// types in it or takes the size back.
  void followViewer(int columns, int rows);

  /// A's tab decides its own size again: the viewer that took it lost the
  /// lease or left.
  void endFollowViewer();
}

/// Requested by `spawn.console` (protocol §14.5).
@immutable
class RemoteSpawnRequest {
  const RemoteSpawnRequest({
    required this.spawnedBy,
    required this.columns,
    required this.rows,
    this.serialPort,
    this.baudRate = 115200,
  });

  final String spawnedBy;
  final int columns;
  final int rows;

  /// Null for a shell.
  final String? serialPort;
  final int baudRate;
}

abstract interface class RemoteAttachHost implements Listenable {
  /// The session with id [sessionId] in this instance, or null.
  RemoteAttachableTerminal? terminal(String sessionId);

  /// Whether this device can start a local shell (Windows, Linux, macOS).
  bool get shellSupported;

  /// Whether this device has the serial Console.
  bool get serialSupported;

  /// The current `list.serial_ports` result (protocol §14.6), computed
  /// fresh for every call, at most 64 entries.
  Future<List<RemoteSerialPort>> serialPorts();

  /// POSIX: [path] opens with O_NOCTTY | O_NONBLOCK and is a terminal;
  /// Windows: `COMn` or `\\.\COMn`; Android: an adapter with USB access.
  Future<bool> serialDeviceUsable(String path);

  /// Opens a shell or serial tab for a remote requester without activating
  /// it (design §7.7, I17). Returns the new session id once the console is
  /// connected; throws [RemoteAccessException] (`CONSOLE_UNSUPPORTED`,
  /// `SERIAL_UNAVAILABLE`) when it could not start, leaving no tab behind.
  Future<String> openSpawnedConsole(RemoteSpawnRequest request);

  /// Closes a session's tab (session.end, the detached-spawn TTL).
  Future<void> closeSession(String sessionId);

  /// The id of A's active terminal tab while the terminal page is shown
  /// (a spawned session focused by A's user becomes a local tab).
  String? get focusedSessionId;
}
