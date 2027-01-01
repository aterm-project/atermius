// Target side of state reporting (design §7.4, protocol §8): the sessions
// this process runs, as RemoteSessionInfo entries for the control socket.
// Only tabs whose transport this process owns are reported: moved mirrors
// (another window's session) and remote-attached views (another device's
// session) never are, and nothing is reported outside an account workspace
// (local profiles). Server Sync (cloud SSH) tabs are `via: server` and not
// attachable. The node label is sealed for the account's devices only.
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:sodium/sodium.dart';

import '../contracts.dart';
import '../crypto/session_label.dart';

/// Viewer counts, controllers and spawners of sessions (terminal attach
/// here; desktop attach can add its own).
abstract interface class RemoteAttachmentCounts implements Listenable {
  int viewerCount(String sessionId);
  bool remoteController(String sessionId);
  String? spawnedBy(String sessionId);
}

/// What the reporter needs to know about one tab. AppController maps its
/// terminal tabs to these.
@immutable
class RemoteReportedTab {
  const RemoteReportedTab({
    required this.sessionId,
    required this.protocol,
    required this.kind,
    required this.state,
    required this.label,
    this.serverSync = false,
    this.moved = false,
    this.remoteView = false,
    this.ownsTransport = false,
    this.desktopSession,
    this.vaultId,
    this.hostId,
  });

  final String sessionId;
  final RemoteSessionProtocol protocol;
  final RemoteSessionKind kind;
  final RemoteSessionState state;

  /// Host name, `user@address:port`, the shell name or `port · baud`.
  final String label;

  /// Runs on the server (Server Sync / cloud SSH): `via: server`.
  final bool serverSync;

  /// Shown here for another Atermius window, which owns the session.
  final bool moved;

  /// A view of another device's session (`TerminalTabSession.remote`).
  final bool remoteView;

  /// A live transport of this process drives the session (SSH, Telnet or a
  /// console; for desktops the engine). False while connecting or closed.
  final bool ownsTransport;

  /// The DesktopSession of an RDP/VNC tab.
  final Object? desktopSession;
  final String? vaultId;
  final String? hostId;
}

abstract interface class RemoteSessionReporterHost implements Listenable {
  /// Remote Access and Session Sync are on in an account workspace.
  bool get reporting;

  /// This device, for the label AAD.
  String? get deviceId;

  /// K_label (protocol §8), or null while locked or without an account key.
  Uint8List? get labelKey;
  Sodium get sodium;

  Iterable<RemoteReportedTab> get tabs;
}

class SessionReporter extends ChangeNotifier implements RemoteSessionSource {
  SessionReporter(this.host, {List<RemoteAttachmentCounts>? attachments})
    : _attachments = [...?attachments] {
    host.addListener(markChanged);
    for (final counts in _attachments) {
      counts.addListener(markChanged);
    }
  }

  final RemoteSessionReporterHost host;
  final List<RemoteAttachmentCounts> _attachments;

  /// Whether a desktop session can be attached (direct engine only); C5
  /// sets it. Desktop sessions are reported but not attachable until then.
  bool Function(Object desktopSession) desktopAttachable = (_) => false;

  /// The route of a session when it is not local (C3: `device` for a tab
  /// connected through another device). Server Sync is always `server`.
  RemoteSessionVia? Function(String sessionId)? viaOf;

  final Map<String, DateTime> _startedAt = {};
  final Map<String, ({String label, Uint8List key, String ct})> _labels = {};
  String? _signature;
  bool _disposed = false;

  /// Adds another source of viewer counts (desktop attach).
  void addAttachments(RemoteAttachmentCounts counts) {
    if (_attachments.contains(counts)) return;
    _attachments.add(counts);
    counts.addListener(markChanged);
    markChanged();
  }

  int _viewers(String id) {
    var total = 0;
    for (final counts in _attachments) {
      total += counts.viewerCount(id);
    }
    return total.clamp(0, 4);
  }

  bool _controlled(String id) =>
      _attachments.any((counts) => counts.remoteController(id));

  String? _spawner(String id) {
    for (final counts in _attachments) {
      final by = counts.spawnedBy(id);
      if (by != null) return by;
    }
    return null;
  }

  /// Reportable tabs: those whose transport this process owns.
  static bool reportable(RemoteReportedTab tab) =>
      !tab.moved && !tab.remoteView;

  @override
  List<RemoteSessionInfo> get sessions {
    if (_disposed || !host.reporting) return const [];
    final now = clock.now();
    final seen = <String>{};
    final out = <RemoteSessionInfo>[];
    final key = host.labelKey;
    final deviceId = host.deviceId;
    for (final tab in host.tabs) {
      if (!reportable(tab)) continue;
      final id = tab.sessionId;
      seen.add(id);
      final started = _startedAt.putIfAbsent(id, () => now);
      final desktop =
          tab.protocol == RemoteSessionProtocol.rdp ||
          tab.protocol == RemoteSessionProtocol.adb ||
          tab.protocol == RemoteSessionProtocol.vnc;
      final connected = tab.state == RemoteSessionState.connected;
      final attachable =
          !tab.serverSync &&
          connected &&
          tab.ownsTransport &&
          (!desktop ||
              (tab.desktopSession != null &&
                  _safeDesktopAttachable(tab.desktopSession!)));
      out.add(
        RemoteSessionInfo(
          sessionId: id,
          protocol: tab.protocol,
          kind: tab.kind,
          state: tab.state,
          attachable: attachable,
          via: tab.serverSync
              ? RemoteSessionVia.server
              : viaOf?.call(id) ?? RemoteSessionVia.local,
          startedAt: started,
          vaultId: tab.kind == RemoteSessionKind.host ? tab.vaultId : null,
          hostId: tab.kind == RemoteSessionKind.host ? tab.hostId : null,
          viewers: _viewers(id),
          remoteController: _controlled(id),
          spawnedBy: _spawner(id),
          labelCt: key == null || deviceId == null
              ? null
              : _seal(key, deviceId, id, tab.label),
        ),
      );
    }
    _startedAt.removeWhere((id, _) => !seen.contains(id));
    _labels.removeWhere((id, _) => !seen.contains(id));
    return out;
  }

  bool _safeDesktopAttachable(Object session) {
    try {
      return desktopAttachable(session);
    } catch (_) {
      return false;
    }
  }

  /// Sealing uses a random nonce, so the sealed label is kept while the
  /// label and key stay the same; otherwise every report would differ.
  String? _seal(
    Uint8List key,
    String deviceId,
    String sessionId,
    String label,
  ) {
    final clamped = RemoteSessionLabel.clamp(label);
    final cached = _labels[sessionId];
    if (cached != null &&
        cached.label == clamped &&
        listEquals(cached.key, key)) {
      return cached.ct;
    }
    try {
      final ct = RemoteSessionLabel.seal(
        host.sodium,
        labelKey: key,
        deviceId: deviceId,
        sessionId: sessionId,
        label: clamped,
      );
      _labels[sessionId] = (
        label: clamped,
        key: Uint8List.fromList(key),
        ct: ct,
      );
      return ct;
    } catch (_) {
      return null;
    }
  }

  /// Something about the tabs may have changed: tells the controller when
  /// the reported sessions did (it coalesces over 250 ms and sends only the
  /// difference).
  void markChanged() {
    if (_disposed) return;
    if (!host.reporting) {
      if (_signature != null) {
        _signature = null;
        notifyListeners();
      }
      return;
    }
    final buffer = StringBuffer();
    for (final session in sessions) {
      buffer
        ..write(session.sessionId)
        ..write(session.protocol.index)
        ..write(session.kind.index)
        ..write(session.state.index)
        ..write(session.attachable ? 1 : 0)
        ..write(session.via.index)
        ..write(session.viewers)
        ..write(session.remoteController ? 1 : 0)
        ..write(session.spawnedBy ?? '-')
        ..write(session.hostId ?? '-')
        ..write(session.labelCt ?? '-')
        ..write(';');
    }
    final signature = buffer.toString();
    if (signature == _signature) return;
    _signature = signature;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    host.removeListener(markChanged);
    for (final counts in _attachments) {
      counts.removeListener(markChanged);
    }
    super.dispose();
  }
}
