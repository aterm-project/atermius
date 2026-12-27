import '../remote_access/attach/terminal_attach_client.dart';
import '../telnet/telnet_session.dart';
import 'terminal_size_follow.dart';
import 'terminal_tab_session.dart';
import 'terminal_tabs.dart';

/// Routes tab input and grid changes. A resize received from a session
/// updates its terminal without echoing the resize back to the transport.
class TerminalTabIo {
  const TerminalTabIo({
    required this.tabs,
    required this.disposed,
    required this.locked,
    required this.tmuxInput,
    required this.tmuxResize,
    required this.oversizedPaste,
    required this.resized,
    required this.localTookSize,
    required this.requestCloudSize,
    required this.sendCloudSize,
    required this.cloudTypedIn,
    required this.changed,
  });

  final TerminalTabs tabs;
  final bool Function() disposed, locked;
  final bool Function(String?, String) tmuxInput;
  final bool Function(String?, int, int) tmuxResize;
  final void Function() oversizedPaste, changed;
  final void Function(String, TerminalTabSession?, int, int) resized;
  final void Function(String) localTookSize;
  final void Function(TerminalTabSession, int, int) requestCloudSize,
      sendCloudSize;
  final void Function(TerminalTabSession) cloudTypedIn;

  void input(String? id, String text) {
    if (disposed() || locked() || tmuxInput(id, text)) return;
    final tab = tabs.byId[id];
    if (tab == null) return;
    final cloud = tab.cloudSsh;
    if (cloud != null) {
      cloud.input(text, automatic: tab.cloudRenderingOutput);
      return;
    }
    tab.console?.input(text);
    if (tab.telnet?.input(text) == TelnetInputResult.tooLarge) {
      oversizedPaste();
    }
    tab.connection?.input(text);
  }

  void resize(String? id, int columns, int rows) {
    if (disposed() || locked()) return;
    final tab = tabs.byId[id];
    if (!tmuxResize(id, columns, rows) &&
        tab != null &&
        !tab.applyingFollowedSize) {
      // A shared Server Sync PTY only takes the size of the window that owns
      // it, after the resize settles: a window drag would otherwise send a
      // burst of sizes, each one a full redraw of a program like Claude Code.
      if (tab.cloudSsh != null) requestCloudSize(tab, columns, rows);
      tab.console?.resize(columns, rows);
      tab.telnet?.resize(columns, rows);
      tab.connection?.resize(columns, rows);
    }
    if (id != null) {
      resized(id, tab, columns, rows);
    }
  }

  /// The grid [id]'s view can show at its current size and font
  /// (TerminalSizeFrame). A Remote Access view asks the target for it (that
  /// applies only while this device controls the session and the target's
  /// own tab is hidden); a Server Sync window that owns the size applies it.
  void gridChanged(String id, int columns, int rows) {
    final tab = tabs.byId[id];
    if (tab == null ||
        !tabs.isOpen(tab) ||
        disposed() ||
        columns < 1 ||
        rows < 1) {
      return;
    }
    tab.viewGrid = (columns, rows);
    if (locked()) return;
    final console = tab.console;
    if (console is RemoteAttachedConsole && tab.sizeFollow.value != null) {
      console.resize(columns, rows);
    }
    if (tab.cloudSsh != null && tab.cloudSizeOwner) {
      requestCloudSize(tab, columns, rows);
    }
  }

  /// "Fit to this window": this window decides the shared session's size
  /// from now on; the other devices keep that grid, scaled. A Server Sync
  /// window resizes the shared PTY; a Remote Access view that holds the
  /// lease asks the target to take its size; a target's tab whose size a
  /// viewer took takes it back.
  void takeSize(String id) {
    final tab = tabs.byId[id];
    if (tab == null || !tabs.isOpen(tab) || disposed() || locked()) {
      return;
    }
    if (tab.viewerOwnsSize) {
      localTookSize(id);
      endViewer(tab);
      changed();
      return;
    }
    final console = tab.console;
    if (console is RemoteAttachedConsole) {
      final grid = tab.viewGrid;
      if (grid != null) console.takeSize(grid.$1, grid.$2);
      return;
    }
    if (tab.cloudSsh == null || tab.state != 'connected') return;
    // Somebody else has the keyboard, so their view decides the size.
    if (!(tab.cloudRoster.value?.youControl ?? !tab.cloudGuest)) return;
    tab.cloudSizeOwner = true;
    tab.cloudSizeDecided = true;
    tab.sizeFollow.value = null;
    final grid = tab.viewGrid;
    if (grid != null) sendCloudSize(tab, grid.$1, grid.$2);
    changed();
  }

  /// The user typed in [tab] (not a reply the terminal sent while rendering
  /// output, and not input from AI tools or a Remote Access viewer): the
  /// window in use decides the size, on every kind of shared session.
  void typedIn(TerminalTabSession tab) {
    if (tab.viewerOwnsSize) {
      takeSize(tab.id);
      return;
    }
    final follow = tab.sizeFollow.value;
    if (tab.console is RemoteAttachedConsole) {
      final grid = tab.viewGrid;
      // Taken already when the target's size is this view's grid.
      if (follow != null &&
          follow.canTake &&
          grid != null &&
          (follow.columns, follow.rows) != grid) {
        takeSize(tab.id);
      }
      return;
    }
    cloudTypedIn(tab);
  }

  /// Remote Access target: the controlling viewer took [tab]'s size. The
  /// session and every viewer take [columns]×[rows]; [tab] shows that grid
  /// scaled (TerminalSizeFrame) instead of resizing it back to its view.
  void followViewer(TerminalTabSession tab, int columns, int rows) {
    if (!tabs.isOpen(tab) || disposed()) return;
    tab.viewerOwnsSize = true;
    tab.sizeFollow.value = TerminalSizeFollow(columns, rows, canTake: true);
    if (tab.terminal.viewWidth != columns || tab.terminal.viewHeight != rows) {
      // resize: the PTY, then every viewer (protocol `size`).
      tab.terminal.resize(columns, rows);
    }
  }

  /// [tab] decides its own size again: back to the grid its view shows.
  void endViewer(TerminalTabSession tab) {
    if (!tab.viewerOwnsSize) return;
    tab.viewerOwnsSize = false;
    tab.sizeFollow.value = null;
    final grid = tab.viewGrid;
    if (grid == null || !tabs.isOpen(tab) || disposed()) {
      return;
    }
    if (tab.terminal.viewWidth != grid.$1 ||
        tab.terminal.viewHeight != grid.$2) {
      tab.terminal.resize(grid.$1, grid.$2);
    }
  }

  /// Puts [tab]'s terminal at the shared session's size without sending that
  /// size back to the session as this tab's own.
  void applySize(TerminalTabSession tab, int columns, int rows) {
    if (tab.terminal.viewWidth == columns && tab.terminal.viewHeight == rows) {
      return;
    }
    tab.applyingFollowedSize = true;
    try {
      tab.terminal.resize(columns, rows);
    } finally {
      tab.applyingFollowedSize = false;
    }
  }
}
