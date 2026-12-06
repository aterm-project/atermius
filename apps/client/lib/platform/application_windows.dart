import '../ssh/scp_transfer_types.dart';
import '../domain/window_placement.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../desktop/desktop_session.dart';
import '../desktop/window/desktop_window.dart';
import '../terminal/live_terminal_window.dart';
import '../terminal/mirrored_terminal.dart';
import 'window_chrome.dart';
import 'window_tab_merge.dart';
import 'window_tab_transfer.dart';
import '../ssh/scp_transfer_activity.dart';

typedef LiveTerminalWindowOpener = Future<LiveTerminalWindowHandle> Function({
  required MirroredTerminal terminal,
  required String title,
  SavedWindowPlacement? initialPlacement,
  VoidCallback? onReady,
  ValueChanged<LiveTerminalWindowCloseReason>? onClosed,
  ValueChanged<SshTransferProtocol>? onOpenFiles,
  String? workspace,
  String? hostId,
  WindowTabReceiver? receiver,
});

typedef DesktopWindowOpener = Future<LiveTerminalWindowHandle> Function({
  required DesktopSession session,
  required DesktopWindowSpec spec,
  VoidCallback? onReady,
  WindowTabReceiver? receiver,
});

/// Coordinates the windows that show this window's tabs, without moving SSH
/// or credentials: a tab moved out of the tab bar is shown by another
/// workspace window (a whole Atermius window, started like a new window)
/// while its session stays here. An owner must revoke its windows before
/// locking/discarding its session keys.
class ApplicationWindows extends ChangeNotifier {
  ApplicationWindows({
    WindowChromeController? windowChrome,
    LiveTerminalWindowOpener? opener,
    DesktopWindowOpener? desktopOpener,
    bool? liveWindowsSupported,
    WindowTabTransfer? tabTransfer,
    this.transferDrainTimeout = const Duration(seconds: 5),
  }) : _chrome = windowChrome ?? WindowChromeController.instance,
       _open = opener ?? openLiveTerminalWindow,
       _openDesktop = desktopOpener ?? openDesktopWindow,
       _supported = liveWindowsSupported ?? supportsLiveTerminalWindows,
       _tabTransfer = tabTransfer ?? WindowTabTransfer.instance;
  static final instance = ApplicationWindows();
  final WindowChromeController _chrome;
  final LiveTerminalWindowOpener _open;
  final DesktopWindowOpener _openDesktop;
  final bool _supported;
  final WindowTabTransfer _tabTransfer;
  final Duration transferDrainTimeout;
  final Map<_WindowKey, _WindowEntry> _entries = {};
  final Map<LiveTerminalWindowHandle, _WindowKey> _retiredChildren = {};
  final Set<LiveTerminalWindowHandle> _userClosing = {};
  final Map<Object, Future<void> Function()> _visibleClosers = {};
  final Map<Object, Future<void> Function()> _ownerClosers = {};
  bool _hidden = false,
      _parentClosing = false,
      _handlingClose = false,
      _exiting = false;
  int _finishing = 0;
  bool get hasDetachedWindows =>
      _entries.values.any((entry) => entry.ready && !entry.revoked);
  bool get supported =>
      _supported && _chrome.supported && _chrome.state.enabled;
  bool isDetached(Object owner, String sessionId) =>
      _entries[_WindowKey(owner, sessionId)]?.ready == true;
  Set<String> detachedSessionIds(Object owner) => _entries.values
      .where(
        (entry) =>
            identical(entry.key.owner, owner) && entry.ready && !entry.revoked,
      )
      .map((entry) => entry.key.sessionId)
      .toSet();

  /// In-memory window identities only; convert them to recipe pane indices.
  Future<List<DetachedWindowPlacement>> captureWindowPlacements(
    Object owner,
  ) async {
    final entries = _entries.values
        .where(
          (entry) =>
              identical(entry.key.owner, owner) &&
              entry.ready &&
              !entry.revoked,
        )
        .toList();
    if (entries.length > 32)
      throw StateError('Too many detached windows to save.');
    final snapshots = <DetachedWindowPlacement>[];
    await Future.wait(
      entries.map((entry) async {
        SavedWindowPlacement? placement;
        try {
          placement = await entry.handle?.capturePlacement?.call();
        } catch (_) {}
        if (identical(_entries[entry.key], entry) &&
            entry.ready &&
            !entry.revoked) {
          snapshots.add(
            DetachedWindowPlacement(
              windowId: entry.key.sessionId,
              placement: placement,
              desktopSpec: entry.desktopSpec,
            ),
          );
        }
      }),
    );
    return List.unmodifiable(snapshots);
  }

  Future<bool> applyWindowPlacement(
    Object owner,
    String windowId,
    SavedWindowPlacement placement,
  ) async {
    final key = _WindowKey(owner, windowId),
        entry = _entries[_WindowKey(owner, windowId)];
    if (entry == null || !entry.ready || entry.revoked) return false;
    try {
      final applied =
          await entry.handle?.applyPlacement?.call(placement) ?? false;
      return applied && !entry.revoked && identical(_entries[key], entry);
    } catch (_) {
      return false;
    }
  }

  /// [plainWindow]: a window with nothing to close first (the notice shown
  /// for a window request that could not be verified). [desktopChild]: a
  /// monitor window, which only renders a desktop of another window. Every
  /// other window is a workspace window, also the one that was started to
  /// show a moved tab: closing it closes its tabs in order.
  Future<void> start({
    bool plainWindow = false,
    bool desktopChild = false,
  }) async {
    await _chrome.start();
    await _chrome.setCloseGuard(
      plainWindow
          ? _chrome.closeNow
          : desktopChild
          ? () async {
              await closeDesktopWindowClient();
              await _chrome.closeNow();
            }
          : requestParentClose,
    );
  }

  VoidCallback registerVisibleOwner(
    Object owner,
    Future<void> Function() closeVisible,
  ) {
    _visibleClosers[owner] = closeVisible;
    return () {
      if (identical(_visibleClosers[owner], closeVisible)) {
        _visibleClosers.remove(owner);
      }
    };
  }

  VoidCallback registerOwnerCloser(
    Object owner,
    Future<void> Function() closeOwner,
  ) {
    _ownerClosers[owner] = closeOwner;
    return () {
      if (identical(_ownerClosers[owner], closeOwner)) {
        _ownerClosers.remove(owner);
      }
    };
  }

  Future<bool> detach({
    required Object owner,
    required String sessionId,
    required MirroredTerminal terminal,
    required String title,
    required VoidCallback onDetached,
    required FutureOr<void> Function() onUserClosed,
    required VoidCallback onRestored,
    ValueChanged<SshTransferProtocol>? onOpenFiles,
    SavedWindowPlacement? initialPlacement,
    String? workspace,
    String? hostId,
    WindowTabReceiver? receiver,
  }) async {
    return _detachWith(
      receiver: receiver,
      owner: owner,
      sessionId: sessionId,
      onDetached: onDetached,
      onUserClosed: onUserClosed,
      onRestored: onRestored,
      open: (entry, onReady, receiver) => _open(
        receiver: receiver,
        terminal: terminal,
        title: title,
        initialPlacement: initialPlacement,
        workspace: workspace,
        hostId: hostId,
        onReady: onReady,
        onOpenFiles: onOpenFiles == null
            ? null
            : (protocol) {
                if (entry.revoked || !entry.ready) return;
                unawaited(
                  showParent()
                      .then((_) => onOpenFiles(protocol))
                      .catchError((Object _) {}),
                );
              },
      ),
    );
  }

  /// Show an RDP/VNC session (or one remote monitor of it) in its own window.
  /// The session, Host and credentials stay in this process; the child only
  /// mirrors frames and returns input. Keys are per [windowId], so one
  /// session can have several monitor windows. Owner revocation closes them
  /// exactly like terminal windows.
  Future<bool> detachDesktop({
    required Object owner,
    required String windowId,
    required DesktopSession session,
    required DesktopWindowSpec spec,
    required VoidCallback onDetached,
    required FutureOr<void> Function() onUserClosed,
    required VoidCallback onRestored,
    WindowTabReceiver? receiver,
  }) => _detachWith(
    receiver: receiver,
    owner: owner,
    desktopSpec: spec,
    sessionId: windowId,
    onDetached: onDetached,
    onUserClosed: onUserClosed,
    onRestored: onRestored,
    open: (entry, onReady, receiver) => _openDesktop(
      session: session,
      spec: spec,
      onReady: onReady,
      receiver: receiver,
    ),
  );

  Future<bool> _detachWith({
    DesktopWindowSpec? desktopSpec,
    required Object owner,
    required String sessionId,
    required VoidCallback onDetached,
    required FutureOr<void> Function() onUserClosed,
    required VoidCallback onRestored,
    WindowTabReceiver? receiver,
    required Future<LiveTerminalWindowHandle> Function(
      _WindowEntry entry,
      VoidCallback onReady,
      WindowTabReceiver? receiver,
    )
    open,
  }) async {
    if (!supported || _exiting || (_parentClosing && !_hidden)) return false;
    final key = _WindowKey(owner, sessionId);
    final previous = _entries[key];
    if (previous != null) return previous.readiness.future;
    final entry = _WindowEntry(
      key,
      onUserClosed,
      onRestored,
      desktopSpec: desktopSpec,
    );
    _entries[key] = entry;
    entry.reopen = (receiver) => _detachWith(
      owner: owner,
      sessionId: sessionId,
      desktopSpec: desktopSpec,
      onDetached: onDetached,
      onUserClosed: onUserClosed,
      onRestored: onRestored,
      receiver: receiver,
      open: open,
    );
    try {
      final handle = await open(entry, () {
        if (entry.revoked || entry.finished.isCompleted) return;
        entry.ready = true;
        try {
          onDetached();
        } catch (_) {}
        notifyListeners();
      }, receiver);
      entry.handle = handle;
      handle.tabMerge?.onRequest = (action, point) async {
        bool current() =>
            identical(_entries[key], entry) &&
            entry.ready &&
            !entry.revoked &&
            !entry.finishing &&
            !_exiting &&
            (!_parentClosing || _hidden);
        if (!current() || desktopSpec?.isTab == false) return false;
        final target = WindowTabMergeTarget.forOwner(owner);
        if (action == WindowTabMergeAction.leave) {
          target?.clear();
          _tabTransfer.clear(owner);
          return true;
        }
        if (action == WindowTabMergeAction.returnToSource) {
          target?.clear();
          _tabTransfer.clear(owner);
          return true;
        }
        if (point == null) {
          return false;
        }
        final insert = !_hidden && !_parentClosing
            ? await target?.hitTest(sessionId, point)
            : null;
        if (!current()) {
          target?.clear();
          return false;
        }
        final destination = insert == null
            ? await _tabTransfer.destination(owner, point)
            : null;
        if (!current()) {
          target?.clear();
          _tabTransfer.clear(owner);
          return false;
        }
        if (action == WindowTabMergeAction.drop) {
          target?.clear();
          entry.insertMergedTab = insert;
          entry.destination = destination;
        }
        return insert != null || destination != null;
      };
      entry.started.complete();
      unawaited(handle.outcome.then((reason) => _finish(entry, reason)));
      if (entry.revoked) await handle.close();
      final ready = await handle.ready;
      if (!entry.readiness.isCompleted) {
        entry.readiness.complete(ready && !entry.revoked);
      }
      return ready && !entry.revoked;
    } catch (_) {
      if (!entry.started.isCompleted) entry.started.complete();
      await _finish(entry, LiveTerminalWindowCloseReason.startupFailed);
      return false;
    }
  }

  Future<void> _finish(
    _WindowEntry entry,
    LiveTerminalWindowCloseReason reason,
  ) async {
    if (entry.finishing || entry.finished.isCompleted) return;
    entry.finishing = true;
    WindowTabMergeTarget.forOwner(entry.key.owner)?.clear();
    _tabTransfer.clear(entry.key.owner);
    _finishing++;
    if (identical(_entries[entry.key], entry)) _entries.remove(entry.key);
    if (!entry.readiness.isCompleted) entry.readiness.complete(false);
    final handle = entry.handle;
    if (handle != null) {
      _retiredChildren[handle] = entry.key;
      unawaited(
        handle.processExited.then((_) {
          _retiredChildren.remove(handle);
        }),
      );
      if (reason == LiveTerminalWindowCloseReason.user) {
        _userClosing.add(handle);
      }
    }
    try {
      if (!entry.revoked && entry.ready) {
        if (reason == LiveTerminalWindowCloseReason.user) {
          await entry.onUserClosed();
        } else {
          final destination = entry.destination;
          if (reason == LiveTerminalWindowCloseReason.merged &&
              destination != null &&
              await entry.reopen!(destination)) {
            return;
          }
          entry.onRestored();
          if (reason == LiveTerminalWindowCloseReason.merged) {
            entry.insertMergedTab?.call();
          }
          await showParent();
        }
      }
    } catch (_) {
      if (!entry.revoked && entry.ready) {
        try {
          entry.onRestored();
        } catch (_) {}
        await showParent();
      }
    } finally {
      if (handle != null) _userClosing.remove(handle);
      _finishing--;
      entry.finished.complete();
      notifyListeners();
      await _exitHiddenParentIfDone();
    }
  }

  Future<void> closeSession(Object owner, String sessionId) async {
    // Monitor mirrors are owned by their source session even after restore.
    final related = _entries.values
        .where(
          (entry) =>
              identical(entry.key.owner, owner) &&
              entry.key.sessionId.startsWith('$sessionId#'),
        )
        .toList();
    await Future.wait(
      related.map((entry) => closeSession(owner, entry.key.sessionId)),
    );

    final key = _WindowKey(owner, sessionId);
    final entry = _entries[key];
    final retired = _retiredChildren.entries
        .where(
          (item) =>
              (item.value == key ||
                  (identical(item.value.owner, owner) &&
                      item.value.sessionId.startsWith('$sessionId#'))) &&
              !_userClosing.contains(item.key),
        )
        .map((item) => item.key)
        .toList();
    if (entry != null) {
      entry.revoked = true;
      await entry.started.future;
      await entry.handle?.close();
      await entry.finished.future;
    }
    await Future.wait(retired.map((handle) => handle.close()));
  }

  Future<void> closeOwner(Object owner) async {
    final entries = _entries.values
        .where((entry) => identical(entry.key.owner, owner))
        .toList();
    final retired = _retiredChildren.entries
        .where((item) => identical(item.value.owner, owner))
        .map((item) => item.key)
        .toList();
    for (final entry in entries) {
      entry.revoked = true;
    }
    await Future.wait([
      ...entries.map((entry) => closeSession(owner, entry.key.sessionId)),
      ...retired.map((handle) => handle.close()),
    ]);
  }

  Future<void> closeAll() async {
    final entries = _entries.values.toList();
    final retired = _retiredChildren.keys.toList();
    for (final entry in entries) {
      entry.revoked = true;
    }
    await Future.wait([
      ...entries.map(
        (entry) => closeSession(entry.key.owner, entry.key.sessionId),
      ),
      ...retired.map((handle) => handle.close()),
    ]);
  }

  Future<void> showParent() async {
    _hidden = false;
    _parentClosing = false;
    await _chrome.show();
  }

  /// Asked first when the main window is closed: a background service (MCP
  /// on Windows) returns true after it hid the window to keep this process,
  /// its sessions and its listener running. [requestParentClose] with
  /// `quit: true` skips it.
  Future<bool> Function()? keepRunningOnClose;

  /// Runs once when the main window really ends (not when it is hidden to
  /// keep running), after every session and child window is closed and the
  /// window is out of sight: the updater switches to a ready release here.
  Future<void> Function()? beforeExit;

  /// How long [beforeExit] may keep the hidden process alive.
  Duration beforeExitLimit = const Duration(seconds: 40);

  /// The main window is on its way out (sessions closing, then the
  /// process ends); a hidden window must not come back meanwhile.
  bool get quitting => _parentClosing || _exiting;

  Future<void> requestParentClose({bool quit = false}) async {
    if (_handlingClose || _exiting) return;
    final keep = keepRunningOnClose;
    if (!quit && keep != null) {
      _handlingClose = true;
      try {
        if (await keep()) return;
      } on Object {
        // Fall through to a normal close.
      } finally {
        _handlingClose = false;
      }
    }
    _handlingClose = true;
    _parentClosing = true;
    try {
      // Transfer channels must stop before their owning SSH sessions close.
      sshTransferActivity.cancelAll();
      if (sshTransferActivity.activeCount > 0) {
        final drained = Completer<void>();
        void check() {
          if (sshTransferActivity.activeCount == 0 && !drained.isCompleted) {
            drained.complete();
          }
        }

        sshTransferActivity.addListener(check);
        try {
          check();
          await drained.future.timeout(transferDrainTimeout);
        } on TimeoutException {
          if (!quit) rethrow;
        } finally {
          sshTransferActivity.removeListener(check);
        }
      }
      await Future.wait(
        _retiredChildren.keys.toList().map((handle) => handle.close()),
      );
      // Pending launches have not detached: close them before visible-session
      // cleanup so a late ready cannot claim a session already being closed.
      final pending = _entries.values.where((entry) => !entry.ready).toList();
      for (final entry in pending) {
        await closeSession(entry.key.owner, entry.key.sessionId);
      }
      for (final close in _visibleClosers.values.toList()) {
        await close();
      }
      if (!quit && hasDetachedWindows) {
        _hidden = true;
        await _chrome.hide();
      } else {
        await _closeNativeAfterOwners();
      }
    } catch (_) {
      _parentClosing = false;
      await _chrome.show();
    } finally {
      _handlingClose = false;
    }
  }

  Future<void> _exitHiddenParentIfDone() async {
    if (_parentClosing && _hidden && _entries.isEmpty && _finishing == 0) {
      await _closeNativeAfterOwners();
    }
  }

  Future<void> _closeNativeAfterOwners() async {
    if (_exiting) return;
    _exiting = true;
    try {
      // A concurrently revoking owner may have no visible detached windows
      // while its child process is still exiting. Drain every owned handle.
      await closeAll();
      for (final close in _ownerClosers.values.toList().reversed) {
        await close();
      }
      final last = beforeExit;
      if (last != null) {
        try {
          await _chrome.hide();
          await last().timeout(beforeExitLimit);
        } on Object {
          // Closing never waits on it.
        }
      }
      await _chrome.closeNow();
    } catch (_) {
      _exiting = false;
      _parentClosing = false;
      _hidden = false;
      await _chrome.show();
    }
  }
}

class _WindowKey {
  const _WindowKey(this.owner, this.sessionId);
  final Object owner;
  final String sessionId;
  @override
  bool operator ==(Object other) =>
      other is _WindowKey &&
      identical(owner, other.owner) &&
      sessionId == other.sessionId;
  @override
  int get hashCode => Object.hash(identityHashCode(owner), sessionId);
}

class _WindowEntry {
  _WindowEntry(
    this.key,
    this.onUserClosed,
    this.onRestored, {
    this.desktopSpec,
  });
  final DesktopWindowSpec? desktopSpec;
  final _WindowKey key;
  final FutureOr<void> Function() onUserClosed;
  final VoidCallback onRestored;
  final started = Completer<void>(), finished = Completer<void>();
  final readiness = Completer<bool>();
  LiveTerminalWindowHandle? handle;
  VoidCallback? insertMergedTab;
  WindowTabReceiver? destination;
  Future<bool> Function(WindowTabReceiver)? reopen;
  bool ready = false, revoked = false, finishing = false;
}

class DetachedWindowPlacement {
  const DetachedWindowPlacement({
    required this.windowId,
    required this.placement,
    this.desktopSpec,
  });
  final String windowId;
  final SavedWindowPlacement? placement;
  final DesktopWindowSpec? desktopSpec;
}
