import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'window_geometry.dart';

enum WindowTabMergeAction { hover, leave, drop, returnToSource }

/// Runs over the moved tab's existing authenticated socket. No session data
/// or launch capability is shared with another workspace.
class WindowTabMergeOwner {
  Future<bool> Function(WindowTabMergeAction, Offset?)? onRequest;
  bool _closed = false, _committed = false;

  void receive(
    Map<String, dynamic> data, {
    required ValueChanged<Map<String, Object?>> send,
    required Future<void> Function() onMerged,
  }) {
    final id = data['request'];
    final action = WindowTabMergeAction.values
        .where((action) => action.name == data['action'])
        .firstOrNull;
    final positioned =
        action == WindowTabMergeAction.hover ||
        action == WindowTabMergeAction.drop;
    final x = data['x'], y = data['y'];
    if (data['type'] != 'tab_merge_request' ||
        id is! int ||
        id < 1 ||
        id > 0x7fffffff ||
        action == null ||
        data.length != (positioned ? 5 : 3) ||
        (positioned &&
            (x is! int ||
                y is! int ||
                x.abs() > 1000000 ||
                y.abs() > 1000000))) {
      throw const FormatException('Invalid tab merge request.');
    }
    unawaited(() async {
      final commit =
          action == WindowTabMergeAction.drop ||
          action == WindowTabMergeAction.returnToSource;
      var accepted = false;
      try {
        if (!_closed && !_committed) {
          accepted =
              await onRequest?.call(
                action,
                positioned
                    ? Offset((x as int).toDouble(), (y as int).toDouble())
                    : null,
              ) ??
              false;
        }
        if (_closed || _committed) return;
        if (accepted && commit) _committed = true;
        send({'type': 'tab_merge_reply', 'request': id, 'accepted': accepted});
        if (accepted && commit) await onMerged();
      } on Object {
        // A disappearing target leaves the session in its current window.
      }
    }());
  }

  void close() {
    _closed = true;
    onRequest = null;
  }
}

class WindowTabMergeClient {
  WindowTabMergeClient(this._send, {WindowGeometry? geometry})
    : _geometry = geometry ?? WindowGeometry.instance;
  final ValueChanged<Map<String, Object?>> _send;
  final WindowGeometry _geometry;
  Completer<bool>? _pending;
  int _serial = 0;
  bool _closed = false, _hovering = false;
  bool _merged = false;
  bool get merged => _merged;
  DateTime _lastHover = DateTime.fromMillisecondsSinceEpoch(0);

  Future<bool> _request(WindowTabMergeAction action, [Offset? point]) async {
    if (_closed || _pending != null) return false;
    final pending = _pending = Completer<bool>();
    try {
      _send({
        'type': 'tab_merge_request',
        'request': ++_serial,
        'action': action.name,
        if (point != null) 'x': point.dx.round(),
        if (point != null) 'y': point.dy.round(),
      });
      return await pending.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => false,
      );
    } on Object {
      return false;
    } finally {
      if (!pending.isCompleted) pending.complete(false);
      if (identical(_pending, pending)) _pending = null;
    }
  }

  /// Physical coordinates in this Flutter view, also outside its bounds.
  Future<bool> mergeBack({Offset? viewPosition}) async {
    _hovering = false;
    final point = viewPosition == null
        ? null
        : await _geometry.screenPositionForTabDrop(viewPosition);
    if (viewPosition != null && point == null) {
      await _pending?.future;
      await _request(WindowTabMergeAction.leave);
      return false;
    }
    await _pending?.future;
    final accepted = await _request(
      point == null
          ? WindowTabMergeAction.returnToSource
          : WindowTabMergeAction.drop,
      point,
    );
    _merged = accepted;
    return accepted;
  }

  Future<void> hover(Offset? viewPosition) async {
    if (viewPosition == null && !_hovering) return;
    _hovering = viewPosition != null;
    if (viewPosition == null) {
      await _pending?.future;
      if (!_hovering) await _request(WindowTabMergeAction.leave);
      return;
    }
    final now = DateTime.now();
    if (_closed ||
        _pending != null ||
        now.difference(_lastHover) < const Duration(milliseconds: 80)) {
      return;
    }
    _lastHover = now;
    final point = await _geometry.screenPositionForTabDrop(viewPosition);
    if (_hovering && point != null) {
      await _request(WindowTabMergeAction.hover, point);
    }
  }

  bool receive(Map<String, dynamic> data) {
    if (data['type'] != 'tab_merge_reply' ||
        data.length != 3 ||
        data['request'] is! int ||
        data['accepted'] is! bool) {
      return false;
    }
    if (data['request'] == _serial && _pending?.isCompleted == false) {
      final pending = _pending!;
      _pending = null;
      pending.complete(data['accepted'] as bool);
    }
    return true;
  }

  void close() {
    _closed = true;
    _hovering = false;
    if (_pending?.isCompleted == false) _pending!.complete(false);
  }
}

/// A destination is scoped to the owner that still holds the live session.
class WindowTabMergeTarget {
  WindowTabMergeTarget({
    required this.hitTest,
    required this.clear,
    this.prepareInsertion,
  });
  final Future<VoidCallback?> Function(String tabId, Offset screenPosition)
  hitTest;
  final VoidCallback clear;
  final Future<WindowTabInsertion?> Function(Offset)? prepareInsertion;

  /// Capture the gap before the incoming tab changes the strip's widths.
  Future<WindowTabInsertion?> prepare(Offset point) async {
    if (prepareInsertion != null) return prepareInsertion!(point);
    if (await hitTest('__incoming_tab__', point) == null) return null;
    return (id) async => (await hitTest(id, point))?.call();
  }

  static final _targets = <Object, WindowTabMergeTarget>{};

  static VoidCallback register(Object owner, WindowTabMergeTarget target) {
    _targets[owner] = target;
    return () {
      if (identical(_targets[owner], target)) _targets.remove(owner);
      target.clear();
    };
  }

  static WindowTabMergeTarget? forOwner(Object owner) => _targets[owner];
}

typedef WindowTabInsertion = FutureOr<void> Function(String tabId);
