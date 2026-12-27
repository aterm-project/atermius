import 'dart:async';

import '../ssh/cloud_ssh.dart';
import 'terminal_size_follow.dart';
import 'terminal_tab_session.dart';

/// Server Sync PTY ownership. The tab keeps the last acknowledged size and
/// outstanding requests across reconnects so a remote resize wins offline.
class CloudSshSize {
  const CloudSshSize({required this.isOpen, required this.applySize});

  final bool Function(TerminalTabSession) isOpen;
  final void Function(TerminalTabSession, int columns, int rows) applySize;

  void snapshot(TerminalTabSession tab, int columns, int rows) {
    final snapshotSize = (columns, rows);
    if (tab.cloudGuest) {
      // A guest follows the window's size until given the keyboard.
      tab.cloudSizeDecided = true;
      tab.cloudSizeOwner = false;
    } else if (!tab.cloudSizeDecided) {
      // A window that no other device has open sizes the PTY to itself;
      // joining one that is open elsewhere keeps that device's size.
      tab.cloudSizeDecided = true;
      tab.cloudSizeOwner = (tab.cloudSession?.attachedDevices ?? 0) == 0;
    } else if (tab.cloudSizeOwner &&
        tab.cloudOwnedSize != snapshotSize &&
        !tab.cloudSizesInFlight.contains(snapshotSize)) {
      // Back after a dropped link, and another device resized the PTY
      // meanwhile: that device decides now.
      tab.cloudSizeOwner = false;
    }
    tab.cloudSizesInFlight.clear();
    tab.cloudPendingSize = null;
    _apply(tab, columns, rows, snapshot: true);
    final grid = tab.viewGrid;
    if (tab.cloudSizeOwner && grid != null) {
      send(tab, grid.$1, grid.$2);
    }
  }

  /// Control decides the size: whoever has the keyboard sizes the window to
  /// their view, everybody else follows.
  void rosterChanged(TerminalTabSession tab, CloudSshRoster next) {
    final previous = tab.cloudRoster.value;
    tab.cloudRoster.value = next;
    if (!next.youControl) {
      tab.cloudSizeOwner = false;
      tab.cloudSizeDecided = true;
      tab.cloudPendingSize = null;
      tab.cloudResizeDebounce?.cancel();
      final size = tab.cloudSize;
      if (size != null) {
        tab.sizeFollow.value = TerminalSizeFollow(size.$1, size.$2);
      }
    } else if (previous?.youControl == false ||
        (previous == null && tab.cloudGuest)) {
      tab.cloudSizeOwner = true;
      tab.cloudSizeDecided = true;
      tab.sizeFollow.value = null;
      final grid = tab.viewGrid;
      if (grid != null) send(tab, grid.$1, grid.$2);
    }
  }

  /// Keep the last grid on a dropped link, but disable taking control.
  void disconnected(TerminalTabSession tab) {
    tab.cloudRoster.value = null;
    tab.cloudResizeDebounce?.cancel();
    final follow = tab.sizeFollow.value;
    if (tab.cloudEnded) {
      tab.sizeFollow.value = null;
    } else if (follow != null && follow.canTake) {
      tab.sizeFollow.value = TerminalSizeFollow(follow.columns, follow.rows);
    }
  }

  static const _settle = Duration(milliseconds: 150);

  void request(TerminalTabSession tab, int columns, int rows) {
    if (!tab.cloudSizeOwner) return;
    tab.cloudPendingSize = (columns, rows);
    tab.cloudResizeDebounce?.cancel();
    tab.cloudResizeDebounce = Timer(_settle, () {
      final size = tab.cloudPendingSize;
      tab.cloudPendingSize = null;
      if (size == null || !isOpen(tab) || !tab.cloudSizeOwner) {
        return;
      }
      send(tab, size.$1, size.$2);
    });
  }

  void send(TerminalTabSession tab, int columns, int rows) {
    final cloud = tab.cloudSsh;
    if (cloud == null) return;
    // The same limits CloudSshAttachment.resize applies; it skips its
    // current size, so only a real change is sent (and echoed back).
    final width = columns.clamp(1, 300), height = rows.clamp(1, 200);
    if (width == cloud.columns && height == cloud.rows) return;
    tab.cloudSizesInFlight.add((width, height));
    cloud.resize(width, height);
  }

  /// The Server Sync PTY is [columns]×[rows] now: the attach snapshot, or a
  /// resize by any window. The echo of this window's own request keeps it the
  /// owner; any other size means another device resized the PTY, and this
  /// window follows that size from now on.
  void _apply(
    TerminalTabSession tab,
    int columns,
    int rows, {
    bool snapshot = false,
  }) {
    applySize(tab, columns, rows);
    final size = (columns, rows);
    final previous = tab.cloudSize;
    tab.cloudSize = size;
    final inFlight = tab.cloudSizesInFlight;
    final index = inFlight.indexOf(size);
    if (index >= 0) {
      inFlight.removeRange(0, index + 1);
      // This window's size is the newest the PTY took: every device sees
      // the resizes in the same order, so the last writer owns the size on
      // all of them, also when two windows asked for it at once.
      if (!snapshot) tab.cloudSizeOwner = true;
    } else if (!snapshot && tab.cloudSizeOwner && size != previous) {
      tab.cloudSizeOwner = false;
      tab.cloudPendingSize = null;
      tab.cloudResizeDebounce?.cancel();
    }
    if (tab.cloudSizeOwner) tab.cloudOwnedSize = size;
    tab.sizeFollow.value = tab.cloudSizeOwner
        ? null
        : TerminalSizeFollow(
            columns,
            rows,
            canTake: tab.cloudRoster.value?.youControl ?? !tab.cloudGuest,
          );
  }

  void resized(TerminalTabSession tab, int columns, int rows) =>
      _apply(tab, columns, rows);
}
