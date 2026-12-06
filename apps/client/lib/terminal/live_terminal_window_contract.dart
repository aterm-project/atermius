import '../ssh/scp_transfer_types.dart';
import '../domain/window_placement.dart';
import '../platform/window_tab_merge.dart';

import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';

/// A tab that was moved out of another Atermius window: this process is an
/// ordinary workspace window that shows it as one of its tabs. The session
/// itself stays in the window it came from.
class LiveTerminalWindowLaunch {
  const LiveTerminalWindowLaunch({
    required this.port,
    required this.sessionId,
    required this.capability,
    this.workspace,
  });
  final int port;
  final String sessionId;
  final String capability;

  /// Which workspace the tab came from ([movedTabLocalWorkspace] or
  /// [movedTabCloudWorkspace]), so the new window opens the same one. Null
  /// opens whatever this device starts with.
  final String? workspace;
}

const movedTabLocalWorkspace = 'local';
const movedTabCloudWorkspace = 'cloud';

enum LiveTerminalWindowCloseReason {
  user,
  merged,
  transportLost,
  parentClosed,
  startupFailed,
}

class LiveTerminalWindowHandle {
  const LiveTerminalWindowHandle({
    required this.ready,
    required this.closed,
    required this.close,
    required this.port,
    required this.sessionId,
    required this.outcome,
    Future<void>? processExited,
    this.capturePlacement,
    this.applyPlacement,
    this.tabMerge,
  }) : processExited = processExited ?? closed;
  final Future<SavedWindowPlacement?> Function()? capturePlacement;
  final Future<bool> Function(SavedWindowPlacement)? applyPlacement;
  final WindowTabMergeOwner? tabMerge;
  final Future<bool> ready;
  final Future<void> closed;
  final Future<LiveTerminalWindowCloseReason> outcome;

  /// The other window no longer shows the session: its process ended, or (a
  /// workspace window, which goes on with its other tabs) it let go of the
  /// tab. Distinct from a disconnected mirror socket.
  final Future<void> processExited;
  final Future<void> Function() close;
  final int port;
  final String sessionId;
}

/// The window's end of a moved terminal tab. It owns no terminal: the tab's
/// own [Terminal] is handed to [attach], exactly as a connection would be
/// bound to it.
abstract class LiveTerminalWindowClient extends ChangeNotifier {
  WindowTabMergeClient? get tabMerge => null;
  String get title;

  /// The Host the session belongs to in the window it came from, when it is
  /// a saved Host. Only used to show the tab like that Host's other tabs.
  String? get hostId;
  bool get connected;
  bool get historyTruncated;
  bool get canOpenFiles;

  /// Completes when the mirror ended, whoever ended it.
  Future<void> get done;

  /// Replays what the session printed so far into [terminal] and keeps it
  /// current. Key presses and resizes of [terminal] reach the session
  /// through [input] and [resize].
  void attach(Terminal terminal);
  void input(String text);
  void resize(int columns, int rows, [int pixelWidth = 0, int pixelHeight = 0]);

  /// The tab is on screen: the window it came from hides its own.
  void confirmReady();
  void openFiles([SshTransferProtocol protocol = SshTransferProtocol.sftp]);
  Future<void> close();

  /// The user closed the tab (or its window): the session ends with it.
  Future<void> requestUserClose();
}
