import 'dart:async';

import 'terminal_tab_session.dart';

/// The order includes detached tabs. Only a visible tab can inherit focus.
class TerminalTabs {
  final byId = <String, TerminalTabSession>{};
  final order = <String>[];
  String? activeId;

  TerminalTabSession? get active => byId[activeId];
  List<TerminalTabSession> get all => List.unmodifiable(
    order.map((id) => byId[id]).whereType<TerminalTabSession>(),
  );
  List<TerminalTabSession> get visible =>
      List.unmodifiable(all.where((tab) => !tab.detached));

  bool isOpen(TerminalTabSession tab) =>
      !tab.closed && identical(byId[tab.id], tab);

  void add(TerminalTabSession tab, {bool activate = true}) {
    if (tab.closed || byId.containsKey(tab.id)) {
      throw StateError('Cannot register a closed or duplicate tab');
    }
    byId[tab.id] = tab;
    order.add(tab.id);
    if (activate) activeId = tab.id;
  }

  bool activate(String id) {
    if (byId[id]?.closed != false || activeId == id) return false;
    activeId = id;
    return true;
  }

  bool reorder(String id, String? beforeId) {
    if (id == beforeId || !order.contains(id)) return false;
    if (beforeId != null && !order.contains(beforeId)) return false;
    order.remove(id);
    order.insert(beforeId == null ? order.length : order.indexOf(beforeId), id);
    return true;
  }

  bool markDetached(String id, bool detached) {
    final tab = byId[id];
    if (tab == null || tab.closed) return false;
    tab.detached = detached;
    if (detached && activeId == id) {
      activeId = visible.lastOrNull?.id;
    } else if (!detached) {
      activeId = id;
    }
    return true;
  }

  void _retire(TerminalTabSession tab) {
    tab.closed = true;
    tab.state = 'closed';
    tab.connectionGeneration++;
    tab.cancelPendingSshAuthentication();
  }

  bool remove(TerminalTabSession tab) {
    if (!isOpen(tab)) return false;
    byId.remove(tab.id);
    final index = order.indexOf(tab.id);
    order.removeAt(index);
    _retire(tab);
    if (activeId == tab.id) {
      bool shown(String id) => byId[id]?.detached == false;
      activeId =
          order.take(index).where(shown).lastOrNull ??
          order.where(shown).firstOrNull;
    }
    return true;
  }

  List<TerminalTabSession> drain() {
    final tabs = all;
    byId.clear();
    order.clear();
    activeId = null;
    for (final tab in tabs) {
      _retire(tab);
    }
    return tabs;
  }
}

/// Stop window renderers before releasing their session. Concurrent callers
/// share the entire close, including resources already removed from [tabs].
class TerminalTabCloser {
  TerminalTabCloser({
    required this.tabs,
    required this.closeWindows,
    required this.closeOwner,
    required this.removed,
    required this.cleared,
    required this.release,
  });

  final TerminalTabs tabs;
  final Future<void> Function(TerminalTabSession) closeWindows, release;
  final Future<void> Function() closeOwner;
  final void Function(String) removed;
  final void Function() cleared;
  final _closing = <String, Future<void>>{};
  final _released = Expando<Future<void>>();
  Future<void>? _closingAll;
  bool _drained = false;

  Future<void> close(String id) {
    final pending =
        _closing[id] ??
        (_drained && tabs.byId.containsKey(id) ? null : _closingAll);
    if (pending != null) return pending;
    final tab = tabs.byId[id];
    if (tab == null) return Future.value();
    final done = Completer<void>();
    _closing[id] = done.future;
    done.complete(
      _close(tab).whenComplete(() {
        _closing.remove(id);
      }),
    );
    return done.future;
  }

  Future<void> _releaseOnce(TerminalTabSession tab) =>
      _released[tab] ??= Future.sync(() => release(tab));

  Future<void> _close(TerminalTabSession tab) async {
    await closeWindows(tab);
    // If a lock claimed this tab first, share its resource drain without
    // counting an individual closure or waiting for the whole lock.
    if (!tabs.remove(tab)) {
      await _released[tab];
      return;
    }
    try {
      removed(tab.id);
    } finally {
      await _releaseOnce(tab);
    }
  }

  Future<void> closeAll() {
    final pending = _closingAll;
    // A new workspace can open tabs while the old transports are closing.
    if (pending != null && (!_drained || tabs.byId.isEmpty)) return pending;
    final done = Completer<void>();
    _closingAll = done.future;
    _drained = false;
    done.complete(
      _closeAll(pending).whenComplete(() {
        if (identical(_closingAll, done.future)) _closingAll = null;
      }),
    );
    return done.future;
  }

  Future<void> _closeAll(Future<void>? previous) async {
    try {
      await closeOwner();
    } finally {
      final remaining = tabs.drain();
      _drained = true;
      try {
        cleared();
      } finally {
        await Future.wait<void>([
          ?previous,
          ..._closing.values,
          ...remaining.map(_releaseOnce),
        ]);
      }
    }
  }
}
