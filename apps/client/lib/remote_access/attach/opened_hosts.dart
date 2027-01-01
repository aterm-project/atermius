import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../../domain/models.dart';
import '../../terminal/connect_progress.dart';
import '../../terminal/terminal_tab_session.dart';
import '../contracts.dart';
import 'spawn_session.dart';

typedef RemoteUserInfoPrompt = Future<List<String>?> Function(
  String tabId,
  HostRecord host,
  SSHUserInfoRequest request,
  Future<void> cancelled,
);

/// Workspace operations needed to serve incoming saved-host requests.
abstract interface class RemoteHostWorkspace {
  Listenable get changes;
  bool get available;
  String? get vaultId;
  HostRecord? savedHostView(String hostId, HostProtocol protocol);
  Future<void> pullChanges();
  TerminalTabSession? tab(String id);
  bool isOpen(TerminalTabSession tab);

  /// Open locally without activation, forwarding or another remote spawn.
  Future<void> openLocal(
    HostRecord host, {
    required ValueChanged<String> onTabOpened,
  });
  void hostOpened(String tabId, String deviceId, String hostName);
  Future<void> retry(String tabId);
  RemoteUserInfoPrompt? get askSshUserInfoInTab;
}

/// Owns exactly one observer per tab opened for a requester. Detaching a
/// viewer leaves the observer alive for a later attach by the same device.
class RemoteOpenedHosts implements RemoteSessionSpawnHost {
  RemoteOpenedHosts(this.workspace);

  final RemoteHostWorkspace workspace;
  final _sessions = <String, RemoteOpenedHostSession>{};

  RemoteOpenedHostSession? operator [](String? id) => _sessions[id];

  void close(String id) => _sessions.remove(id)?.dispose();

  @override
  RemoteSpawnedSession? spawnedSession(
    String sessionId,
    String requesterDeviceId,
  ) {
    final session = _sessions[sessionId];
    if (session == null ||
        !workspace.isOpen(session._tab) ||
        session._tab.remoteOpenedFor != requesterDeviceId) {
      return null;
    }
    return session;
  }

  @override
  int openedCount(String requesterDeviceId) => _sessions.values
      .where(
        (session) =>
            workspace.isOpen(session._tab) &&
            session._tab.remoteOpenedFor == requesterDeviceId,
      )
      .length;

  /// Target side of `spawn.session`: opens saved Host
  /// [RemoteHostSpawnRequest.hostId] of the Vault this device has open, with
  /// this device's copy of the Host and its credentials, exactly as this
  /// device's user would (Connection Source Local: it never chains through
  /// another device, I28), but WITHOUT activating the tab, so the active tab
  /// and page never change (I17). Returns the tab id as soon as the tab
  /// exists; the connection continues in the tab.
  @override
  Future<String> openSpawnedHost(RemoteHostSpawnRequest request) async {
    if (!workspace.available) {
      throw const RemoteAccessException(RemoteErrorCode.hostUnavailable);
    }
    final protocol = switch (request.protocol) {
      RemoteSessionProtocol.ssh => HostProtocol.ssh,
      RemoteSessionProtocol.telnet => HostProtocol.telnet,
      _ => null,
    };
    if (protocol == null) {
      throw const RemoteAccessException(RemoteErrorCode.hostNotFound);
    }
    bool sameVault() => workspace.vaultId?.toLowerCase() == request.vaultId;
    // A multi-protocol Host opens with the protocol the requester asked for
    // (its view: that protocol's port and login), whatever its default is.
    HostRecord? lookup() =>
        sameVault() ? workspace.savedHostView(request.hostId, protocol) : null;
    var host = lookup();
    if (sameVault() && host == null) {
      // Saved (or changed) on the requester a moment ago, as "Save and
      // connect" does: pull once before refusing.
      try {
        await workspace.pullChanges().timeout(const Duration(seconds: 5));
      } on Object {
        // Refused below as not found.
      }
      if (!workspace.available) {
        throw const RemoteAccessException(RemoteErrorCode.hostUnavailable);
      }
      host = lookup();
    }
    if (host == null || host.protocol != protocol) {
      throw const RemoteAccessException(RemoteErrorCode.hostNotFound);
    }
    // Port forwards listen on the device that runs SSH: the requester's user
    // expects them on the requester, which connects through egress instead.
    if (host.portForwardProfiles.isNotEmpty) {
      throw const RemoteAccessException(RemoteErrorCode.hostUnavailable);
    }
    final opened = Completer<String>();
    final opening = workspace.openLocal(
      host,
      onTabOpened: (id) {
        final tab = workspace.tab(id);
        if (tab != null && !tab.closed && !opened.isCompleted) {
          tab.remoteOpenedFor = request.spawnedBy;
          close(id);
          _sessions[id] = RemoteOpenedHostSession(workspace, tab);
          opened.complete(id);
        }
      },
    );
    unawaited(
      opening.then<void>(
        (_) {
          if (!opened.isCompleted) {
            opened.completeError(
              const RemoteAccessException(RemoteErrorCode.hostUnavailable),
            );
          }
        },
        onError: (Object _) {
          // A failure after the tab exists is shown in the tab (and sent to
          // the requester as its state).
          if (!opened.isCompleted) {
            opened.completeError(
              const RemoteAccessException(RemoteErrorCode.hostUnavailable),
            );
          }
        },
      ),
    );
    final id = await opened.future;
    final tab = workspace.tab(id);
    if (tab == null || tab.closed) {
      throw const RemoteAccessException(RemoteErrorCode.hostUnavailable);
    }
    workspace.hostOpened(id, request.spawnedBy, host.name);
    return id;
  }
}

/// A keyboard-interactive request of a tab opened for another device: the
/// first answer wins, from this device's pane or from that device.
class _PendingRemoteUserInfo {
  _PendingRemoteUserInfo(this.request);

  final SSHUserInfoRequest request;
  final Completer<List<String>?> _answer = Completer<List<String>?>();
  Future<List<String>?> get future => _answer.future;
  bool get answered => _answer.isCompleted;

  void complete(List<String>? responses) {
    if (!_answer.isCompleted) _answer.complete(responses);
  }
}

/// Target side of `spawn.session` (design §7.7a): the connect state and the
/// open question of a tab this device opened for another device. The tab is
/// an ordinary tab of this device; this only describes it to that device.
class RemoteOpenedHostSession extends ChangeNotifier
    implements RemoteSpawnedSession {
  RemoteOpenedHostSession(this._workspace, this._tab) {
    _tab.connectProgress.addListener(_update);
    _workspace.changes.addListener(_update);
    _update();
  }

  final RemoteHostWorkspace _workspace;
  final TerminalTabSession _tab;
  bool _disposed = false;
  bool _everConnected = false;
  RemoteSpawnedState _state = RemoteSpawnedState.connecting;
  String? _error, _reason;
  RemoteSpawnPrompt? _prompt;
  Object? _promptSource;
  int _promptSerial = 0;
  _PendingRemoteUserInfo? _userInfo;

  @override
  RemoteSpawnedState get state => _state;

  @override
  String? get error => _error;

  @override
  String? get reason => _reason;

  @override
  RemoteSpawnPrompt? get prompt => _prompt;

  void _update() {
    if (_disposed || !_workspace.isOpen(_tab)) return;
    final tab = _tab;
    final progress = tab.connectProgress;
    final RemoteSpawnedState state;
    String? error, reason;
    if (tab.state == 'connected') {
      _everConnected = true;
      state = RemoteSpawnedState.connected;
    } else if (tab.state == 'connecting') {
      state = RemoteSpawnedState.connecting;
    } else if (!_everConnected && tab.recovery?.everConnected != true) {
      state = progress.isLoading
          ? RemoteSpawnedState.connecting
          : RemoteSpawnedState.failed;
      error = progress.error ?? tab.errorMessage;
    } else {
      state = RemoteSpawnedState.disconnected;
      error = tab.errorMessage ?? tab.recovery?.lastDisconnectMessage;
      reason = tab.recovery?.lastDisconnectReason;
    }
    final question = progress.question;
    final pending = _userInfo;
    Object? source;
    RemoteSpawnPrompt? prompt;
    if (question != null) {
      source = question;
      prompt = identical(_promptSource, question)
          ? _prompt
          : _describe(question.request);
    } else if (pending != null && !pending.answered) {
      source = pending;
      prompt = identical(_promptSource, pending)
          ? _prompt
          : RemoteSpawnPrompt.userInfo(
              id: 'p${++_promptSerial}',
              name: pending.request.name,
              instruction: pending.request.instruction,
              prompts: [
                for (final item in pending.request.prompts)
                  (text: item.promptText, echo: item.echo),
              ],
            );
    }
    if (state == _state &&
        error == _error &&
        reason == _reason &&
        identical(prompt, _prompt)) {
      return;
    }
    _state = state;
    _error = error;
    _reason = reason;
    _prompt = prompt;
    _promptSource = source;
    notifyListeners();
  }

  RemoteSpawnPrompt _describe(Object request) {
    final id = 'p${++_promptSerial}';
    if (request is KnownHostApprovalRequest) {
      return RemoteSpawnPrompt.hostKey(
        id: id,
        host: request.host,
        port: request.port,
        algorithm: request.algorithm,
        fingerprint: request.fingerprint,
        revoked: request.previouslyRevoked,
        changed: request.changed,
        savedKeys: request.savedKeys,
        legacyAlgorithms: request.legacyAlgorithms,
        offline: request.offlineTransportUnavailable,
      );
    }
    return RemoteSpawnPrompt.other(id: id);
  }

  @override
  bool answer(
    String id, {
    bool approve = false,
    bool confirmDangerous = false,
    List<String>? responses,
  }) {
    final prompt = _prompt, source = _promptSource;
    if (_disposed || prompt == null || prompt.id != id) return false;
    if (source is ConnectQuestion) {
      // A question this build cannot describe is only ever rejected.
      final approved = prompt.kind != RemoteSpawnPromptKind.other && approve;
      if (approved && prompt.dangerous && !confirmDangerous) return false;
      _tab.connectProgress.answer(source, approved);
      return true;
    }
    if (source is _PendingRemoteUserInfo) {
      if (responses != null &&
          responses.length != source.request.prompts.length) {
        return false;
      }
      source.complete(responses);
      _update();
      return true;
    }
    return false;
  }

  @override
  void retry() {
    if (_disposed || !_workspace.isOpen(_tab)) return;
    if (_tab.state == 'connected' || _tab.state == 'connecting') return;
    final progress = _tab.connectProgress;
    final recovery = _tab.recovery;
    if (progress.isVisible && !progress.isLoading) {
      unawaited(_workspace.retry(_tab.id));
    } else if (recovery != null && recovery.interrupted) {
      unawaited(recovery.retry());
    }
  }

  /// A keyboard-interactive request of this tab: asked in its own pane here
  /// (when a pane can ask) and on the device it was opened for at once.
  Future<List<String>?> askUserInfo(
    HostRecord host,
    SSHUserInfoRequest request,
    Future<void> cancelled,
  ) async {
    _userInfo?.complete(null);
    final pending = _userInfo = _PendingRemoteUserInfo(request);
    final localCancel = Completer<void>();
    unawaited(cancelled.then((_) => pending.complete(null)));
    final local = _workspace.askSshUserInfoInTab;
    if (local != null) {
      unawaited(
        local(
          _tab.id,
          host,
          request,
          Future.any([cancelled, localCancel.future]),
        ).then(pending.complete, onError: (Object _) => pending.complete(null)),
      );
    }
    _update();
    try {
      return await pending.future;
    } finally {
      if (!localCancel.isCompleted) localCancel.complete();
      if (identical(_userInfo, pending)) _userInfo = null;
      _update();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _userInfo?.complete(null);
    _userInfo = null;
    _tab.connectProgress.removeListener(_update);
    _workspace.changes.removeListener(_update);
    _disposed = true;
    super.dispose();
  }
}
