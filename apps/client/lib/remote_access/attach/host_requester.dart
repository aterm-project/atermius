import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../../domain/connection_source.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../platform/server_hosted.dart';
import '../../terminal/connect_progress.dart';
import '../../terminal/terminal_session_reset.dart';
import '../../terminal/terminal_tab_session.dart';
import '../contracts.dart';
import '../core/remote_access_l10n.dart';
import '../egress/source_router.dart';
import 'opened_hosts.dart' show RemoteUserInfoPrompt;
import 'remote_tab_binding.dart';
import 'session_viewer.dart';
import 'spawn_session.dart';
import 'terminal_attach_client.dart';
import 'terminal_attach_handler.dart' show RemoteAttachCloseCode;

/// A saved SSH/Telnet Host runs on its source device. This requester owns
/// the attachment, prompt relay and retry state, never the remote transport.
class RemoteHostRequester {
  RemoteHostRequester({
    required this.viewer,
    required this.requester,
    required this.vaultId,
    required this.isSaved,
    required this.createTab,
    required this.uploadPending,
    required this.openViaEgress,
    required this.deviceName,
    required this.failureMessage,
    required this.noteReconnectFailure,
    required this.requestSync,
    required this.userInfoPrompt,
  });

  final RemoteSessionViewer viewer;
  final RemoteAccessRequester requester;
  final String? Function() vaultId;
  final bool Function(String id) isSaved;
  final TerminalTabSession Function(HostRecord host, {required bool activate})
  createTab;
  final Future<void> Function(String vaultId) uploadPending;
  final Future<void> Function(HostRecord, TerminalTabSession, RemoteSourcePlan)
  openViaEgress;
  final String Function(String deviceId) deviceName;
  final String Function(Object error) failureMessage;
  final void Function(TerminalTabSession, String, {required bool remoteRefusal})
  noteReconnectFailure;
  final Future<void> Function() requestSync;
  final RemoteUserInfoPrompt? Function() userInfoPrompt;
  final _links = <TerminalTabSession, _RemoteSpawnLink>{};

  /// Why [host] cannot be opened on [plan]'s device by `spawn.session`
  /// (known before anything is sent), or null when it can.
  String? staticFallback(HostRecord host, RemoteSourcePlan plan) {
    final l10n = currentL10n;
    if (kIsWeb || serverHostedClient) return l10n.remoteSpawnReasonBrowser;
    final vault = vaultId();
    if (vault == null || !isSaved(host.id)) {
      return l10n.remoteSpawnReasonNotSaved;
    }
    if (host.portForwardProfiles.isNotEmpty) {
      return l10n.remoteSpawnReasonForwards;
    }
    final device = requester.directory.device(plan.deviceId!);
    if (device == null ||
        !device.features.contains(RemoteFeature.spawnSession)) {
      return l10n.remoteSpawnReasonOlder;
    }
    return null;
  }

  /// The tab runs here through [deviceId]'s egress from now on: one line
  /// in its terminal says so and why (the source stays that device).
  void noteFallback(TerminalTabSession tab, String deviceId, String reason) {
    dropLink(tab);
    tab.remoteSpawnedHost = false;
    tab.remote = null;
    if (tab.remoteSpawnFallback != null) return;
    tab.remoteSpawnFallback = reason;
    final line = currentL10n.remoteSpawnFallbackLine(
      deviceName(deviceId),
      reason,
    );
    tab.terminal.write('\x1b[2m[$line]\x1b[0m\r\n');
  }

  /// Ends this tab's attachment to the session on the other device, if any
  /// (the session stays there).
  void dropLink(TerminalTabSession tab) {
    _retireLink(tab);
    viewer.stop(tab);
    final console = tab.console;
    if (console is RemoteAttachedConsole) {
      tab.console = null;
      final output = tab.outputSubscription;
      tab.outputSubscription = null;
      tab.resetOutputCoalescer(flushPending: false);
      unawaited(output?.cancel());
      unawaited(console.close().catchError((Object _) {}));
    }
  }

  Future<void> open(
    HostRecord host, {
    required RemoteSourcePlan plan,
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool activate = true,
    HostConnectionSource? sourceOverride,
  }) async {
    final deviceId = plan.deviceId!;
    if (expectedVaultId != null && vaultId() != expectedVaultId) {
      throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
    }
    final vault = vaultId()!;
    final tab = reuseTab ?? createTab(host, activate: activate);
    if (reuseTab == null) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = deviceId;
    tab.sourceRoute = plan.route;
    tab.sourceErrorCode = null;
    tab.remoteEgress = null;
    tab.remoteSpawnedHost = true;
    tab.host = host;
    final previous = tab.remote;
    final live = _links[tab];
    if (live != null &&
        !live.console.isClosed &&
        identical(tab.console, live.console) &&
        previous != null &&
        previous.deviceId == deviceId &&
        previous.sessionId.isNotEmpty) {
      // Still attached: the session there tries again (its first connection
      // after a failure, or a reconnect after a drop).
      tab.state = 'connecting';
      tab.errorMessage = null;
      if (tab.connectProgress.isVisible) {
        live.attempt = tab.connectProgress.begin(ConnectStage.connecting);
      }
      viewer.changed();
      await live.console.sendControl(const {'t': 'retry'});
      return;
    }
    dropLink(tab);
    final reattach =
        previous != null &&
            previous.deviceId == deviceId &&
            previous.sessionId.isNotEmpty
        ? previous
        : null;
    final protocol = host.protocol == HostProtocol.telnet
        ? RemoteSessionProtocol.telnet
        : RemoteSessionProtocol.ssh;
    tab.remote = RemoteTabBinding(
      deviceId: deviceId,
      instanceId:
          reattach?.instanceId ??
          requester.directory.device(deviceId)?.primaryInstanceId ??
          '',
      sessionId: reattach?.sessionId ?? '',
      protocol: protocol,
      mode: RemoteTabMode.control,
      spawned: false,
    );
    final generation = ++tab.connectionGeneration;
    tab.state = 'connecting';
    tab.errorMessage = null;
    final attempt = reuseTab == null || reuseTab.connectProgress.isVisible
        ? tab.connectProgress.begin(ConnectStage.connecting)
        : null;
    if (reuseTab == null) onTabOpened?.call(tab.id);
    viewer.changed();
    bool current() =>
        viewer.isOpen(tab) && tab.connectionGeneration == generation;
    if (reattach == null) {
      // That device opens its own copy of the Host: an edit saved here a
      // moment ago ("Save and connect") is uploaded first, so it can pull it.
      try {
        await uploadPending(vault);
      } on Object {
        // Asked anyway; that device answers HOST_NOT_FOUND if it lacks it.
      }
      if (!current()) return;
    }
    final RemoteChannel? channel;
    try {
      channel = await viewer.opens.open(
        tab,
        current: current,
        connect: (cancel) => requester.openChannel(
          reattach?.target ?? RemoteTargetRef(deviceId),
          {
            'kind': RemoteChannelKind.spawnSession,
            'vault_id': vault,
            'host_id': host.id,
            'protocol': protocol.name,
            'columns': tab.viewColumns.clamp(1, 500),
            'rows': tab.viewRows.clamp(1, 300),
            if (reattach != null) 'session_id': reattach.sessionId,
            'window': 262144,
          },
          pinPrompt: (request) => viewer.askPin(tab.id, request),
          cancel: cancel,
        ),
      );
    } on Object catch (error) {
      if (!current()) return;
      final code = error is RemoteAccessException
          ? error.code
          : RemoteErrorCode.internal;
      final reason = SourceRouter.spawnRefusalFallback(code);
      if (reason != null) {
        noteFallback(tab, deviceId, reason);
        return openViaEgress(host, tab, plan);
      }
      if (remoteSourceFinalCodes.contains(code)) tab.recovery?.blockAutomatic();
      final message = error is RemoteAccessException
          ? remoteAccessErrorText(
              RemoteAccessException(
                code,
                retryAfter: error.retryAfter,
                attemptsLeft: error.attemptsLeft,
                deviceId: deviceId,
              ),
              deviceName: deviceName(deviceId),
            )
          : failureMessage(error);
      _failRemoteSpawnedHost(tab, attempt, message, remoteRefusal: true);
      return;
    }
    if (channel == null) return;
    final sessionId = channel.info['session_id'];
    if (!current() ||
        sessionId is! String ||
        sessionId.isEmpty ||
        sessionId.length > 64) {
      // Only this attachment ends: the tab there is that device's own.
      unawaited(
        channel.close(RemoteAttachCloseCode.detached).catchError((Object _) {}),
      );
      if (current()) {
        _failRemoteSpawnedHost(
          tab,
          attempt,
          remoteAccessErrorText(
            const RemoteAccessException(RemoteErrorCode.protocolError),
            deviceName: deviceName(deviceId),
          ),
          remoteRefusal: true,
        );
      }
      return;
    }
    final reattached = channel.info['reattached'] == true;
    tab.remote = tab.remote!.withSessionId(sessionId);
    if (reattached) {
      // The history that follows is the whole session again.
      tab.terminal.write('\x1b[H\x1b[2J\x1b[3J');
    } else if (tab.recovery?.everConnected == true) {
      // A new session there: it starts below what the old one printed.
      beginTerminalSession(tab.terminal);
    }
    final console = RemoteAttachedConsole(channel, raw: false);
    final link = _links[tab] = _RemoteSpawnLink(console)..attempt = attempt;
    link.control = console.otherControl.listen(
      (message) => _onRemoteSpawnControl(tab, link, message),
    );
    viewer.attachConsole(
      tab,
      console,
      onHostEnded: () => _remoteSpawnedHostEnded(tab, console),
    );
    final state = channel.info['state'];
    _applyRemoteSpawnState(tab, link, state is String ? state : 'connecting');
    if (reattached &&
        (state == RemoteSpawnedState.failed.name ||
            state == RemoteSpawnedState.disconnected.name)) {
      // A retry or reconnect of this tab: the session there tries again.
      tab.state = 'connecting';
      if (tab.connectProgress.isVisible && !tab.connectProgress.isLoading) {
        link.attempt = tab.connectProgress.begin(ConnectStage.connecting);
      }
      await console.sendControl(const {'t': 'retry'});
    }
    viewer.changed();
    // Like a connection made here, the call returns once the session there
    // connected, failed or this attachment ended.
    if (tab.state == 'connecting') await link.settled.future;
  }

  void _failRemoteSpawnedHost(
    TerminalTabSession tab,
    int? attempt,
    String message, {
    bool remoteRefusal = false,
  }) {
    tab.state = 'failed';
    tab.errorMessage = message;
    tab.recovery?.update(connected: false);
    if (attempt != null && tab.connectProgress.isCurrent(attempt)) {
      tab.connectProgress.fail(attempt, message);
    } else if (tab.recovery?.everConnected == true) {
      noteReconnectFailure(tab, message, remoteRefusal: remoteRefusal);
    } else if (tab.connectProgress.isVisible &&
        !tab.connectProgress.isLoading) {
      tab.connectProgress.fail(tab.connectProgress.begin(), message);
    }
    viewer.changed();
  }

  void _onRemoteSpawnControl(
    TerminalTabSession tab,
    _RemoteSpawnLink link,
    Map<String, Object?> message,
  ) {
    if (!viewer.isOpen(tab) || !identical(_links[tab], link)) {
      return;
    }
    switch (message['t']) {
      case 'state':
        final state = message['state'], error = message['error'];
        final reason = message['reason'];
        if (state is! String) return;
        _applyRemoteSpawnState(
          tab,
          link,
          state,
          error: error is String && error.isNotEmpty
              ? (error.length > RemoteSpawnLimits.maxErrorChars
                    ? error.substring(0, RemoteSpawnLimits.maxErrorChars)
                    : error)
              : null,
          reason: reason is String && RegExp(r'^[a-z_]{1,64}$').hasMatch(reason)
              ? reason
              : null,
        );
        viewer.changed();
      case 'prompt':
        final prompt = RemoteSpawnPrompt.parse(message);
        if (prompt != null) _showRemoteSpawnPrompt(tab, link, prompt);
      case 'prompt.closed':
        if (message['id'] == link.promptId) {
          _closeRemoteSpawnPrompt(tab, link);
          viewer.changed();
        }
    }
  }

  void _applyRemoteSpawnState(
    TerminalTabSession tab,
    _RemoteSpawnLink link,
    String state, {
    String? error,
    String? reason,
  }) {
    final attempt = link.attempt;
    switch (state) {
      case 'connected':
        link.attempt = null;
        tab.state = 'connected';
        tab.errorMessage = null;
        final progress = tab.connectProgress;
        if (attempt != null && progress.isCurrent(attempt)) {
          progress.succeed(attempt);
        } else if (progress.isVisible) {
          // Connected after a retry made there: the failure shown here ends.
          progress.succeed(progress.begin(ConnectStage.connecting));
        }
        tab.recovery?.update(connected: true);
        if (link.hostKeyReviewed) {
          // That device stored the approval of a new host key: pull it now,
          // so a connection of this device's own to the same Host (Files)
          // finds it instead of asking for a second, conflicting approval.
          link.hostKeyReviewed = false;
          unawaited(requestSync());
        }
        link.settle();
      case 'connecting':
        tab.state = 'connecting';
        tab.errorMessage = null;
        final progress = tab.connectProgress;
        if (progress.isVisible && !progress.isLoading) {
          // A retry made there (or here): the failure shown here is loading
          // again.
          link.attempt = progress.begin(ConnectStage.connecting);
        }
      case 'failed':
        link.attempt = null;
        final device = deviceName(tab.remote?.deviceId ?? '');
        _failRemoteSpawnedHost(
          tab,
          attempt,
          error ?? currentL10n.remoteSpawnFailedOn(device),
        );
        link.settle();
      case 'disconnected':
        link.attempt = null;
        tab.state = 'disconnected';
        tab.errorMessage = error;
        if (attempt != null && tab.connectProgress.isCurrent(attempt)) {
          final device = deviceName(tab.remote?.deviceId ?? '');
          tab.connectProgress.fail(
            attempt,
            error ?? currentL10n.remoteSpawnFailedOn(device),
          );
        }
        // That device's terminal (shown here) says why; the Connection lost
        // card and this device's reconnect policy apply as for any tab.
        tab.recovery?.update(
          connected: false,
          disconnectReason: reason ?? 'remote_closed',
        );
        link.settle();
    }
  }

  void _showRemoteSpawnPrompt(
    TerminalTabSession tab,
    _RemoteSpawnLink link,
    RemoteSpawnPrompt prompt,
  ) {
    _closeRemoteSpawnPrompt(tab, link);
    link.promptId = prompt.id;
    void send(Map<String, Object?> answer) {
      if (link.promptId != prompt.id) return;
      link.promptId = null;
      link.question = null;
      link.promptCancel = null;
      unawaited(link.console.sendControl(answer));
      viewer.changed();
    }

    switch (prompt.kind) {
      case RemoteSpawnPromptKind.sshHostKey:
        link.hostKeyReviewed = true;
        final answer = tab.connectProgress.ask(
          KnownHostApprovalRequest(
            host: prompt.host,
            port: prompt.port,
            algorithm: prompt.algorithm,
            fingerprint: prompt.fingerprint,
            previouslyRevoked: prompt.revoked,
            changed: prompt.changed,
            savedKeys: prompt.savedKeys,
            legacyAlgorithms: prompt.legacyAlgorithms,
            offlineTransportUnavailable: prompt.offline,
            tabId: tab.id,
          ),
        );
        link.question = tab.connectProgress.question;
        unawaited(
          answer.then(
            (approved) => send(
              remoteSpawnAnswer(
                prompt.id,
                approve: approved,
                // The review here showed that the key changed or was revoked
                // before: trusting it is the confirmation.
                confirmDangerous: approved && prompt.dangerous,
              ),
            ),
          ),
        );
      case RemoteSpawnPromptKind.sshUserInfo:
        final ask = userInfoPrompt();
        final host = tab.host;
        // Without a pane to ask in, that device's user answers it.
        if (ask == null || host == null) return;
        final cancel = link.promptCancel = Completer<void>();
        final request = SSHUserInfoRequest(prompt.name, prompt.instruction, [
          for (final item in prompt.prompts)
            SSHUserInfoPrompt(item.text, item.echo),
        ]);
        unawaited(
          ask(tab.id, host, request, cancel.future).then(
            (responses) => send(
              remoteSpawnAnswer(
                prompt.id,
                userInfo: true,
                responses:
                    responses != null &&
                        responses.length == request.prompts.length &&
                        remoteSpawnResponsesFit(responses)
                    ? responses
                    : null,
              ),
            ),
            onError: (Object _) =>
                send(remoteSpawnAnswer(prompt.id, userInfo: true)),
          ),
        );
      default:
        final answer = tab.connectProgress.ask(
          RemoteSpawnOtherQuestion(
            deviceName: deviceName(tab.remote?.deviceId ?? ''),
          ),
        );
        link.question = tab.connectProgress.question;
        // Only a rejection can be given for a question not shown here.
        unawaited(answer.then((_) => send(remoteSpawnAnswer(prompt.id))));
    }
    viewer.changed();
  }

  /// The other side answered (or withdrew) the open prompt: close it here
  /// without answering.
  void _closeRemoteSpawnPrompt(TerminalTabSession tab, _RemoteSpawnLink link) {
    link.promptId = null;
    final question = link.question;
    link.question = null;
    if (question != null) tab.connectProgress.answer(question, false);
    final cancel = link.promptCancel;
    link.promptCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  /// Resolve the outstanding attempt even when a tab is closed mid-prompt.
  int? _retireLink(TerminalTabSession tab) {
    final link = _links.remove(tab);
    if (link == null) return null;
    _closeRemoteSpawnPrompt(tab, link);
    unawaited(link.control?.cancel());
    link.settle();
    return link.attempt;
  }

  void _remoteSpawnedHostEnded(
    TerminalTabSession tab,
    RemoteAttachedConsole console,
  ) {
    tab.outputCoalescer?.flush();
    final attempt = _retireLink(tab);
    final binding = tab.remote;
    final device = deviceName(binding?.deviceId ?? tab.remoteDeviceId ?? '');
    final reason = console.closeReason ?? RemoteErrorCode.linkClosed;
    final String message;
    switch (reason) {
      case RemoteAttachCloseCode.ended:
        // The tab there was closed: the next attempt opens the Host there
        // again. Nothing reopens it on its own.
        if (binding != null) tab.remote = binding.withSessionId('');
        message = currentL10n.remoteSessionEndedOn(device);
        tab.recovery?.blockAutomatic();
      case RemoteAttachCloseCode.replaced:
        message = currentL10n.remoteSessionReplaced;
        tab.recovery?.blockAutomatic();
      default:
        message = remoteAccessErrorText(
          RemoteAccessException(reason, deviceId: binding?.deviceId),
          deviceName: device,
        );
        if (remoteSourceFinalCodes.contains(reason)) {
          tab.recovery?.blockAutomatic();
        }
    }
    final wasConnected = tab.state == 'connected';
    resetTerminalForNewSession(tab.terminal);
    if (attempt != null && tab.connectProgress.isCurrent(attempt)) {
      tab.state = 'failed';
      tab.errorMessage = message;
      tab.recovery?.update(connected: false);
      tab.connectProgress.fail(attempt, message);
    } else {
      tab.state = 'disconnected';
      tab.errorMessage = message;
      tab.recovery?.update(
        connected: false,
        disconnectReason: reason == RemoteAttachCloseCode.ended
            ? 'remote_closed'
            : 'transport_error',
      );
      if (wasConnected || tab.recovery?.everConnected == true) {
        noteReconnectFailure(tab, message, remoteRefusal: true);
      }
    }
    viewer.changed();
  }

  /// Disconnect, Stop loading and Detach of a tab attached to a Host session
  /// of another device: only this attachment ends; the tab there stays that
  /// device's (Retry attaches to it again).
  Future<void> detach(TerminalTabSession tab) async {
    tab.recovery?.blockAutomatic();
    tab.connectProgress.cancel();
    tab.connectionGeneration++;
    dropLink(tab);
    tab.state = 'disconnected';
    tab.errorMessage = null;
    tab.recovery?.update(connected: false);
    viewer.changed();
  }
}

/// Requester side of one `spawn.session` attachment (design §7.7a): the
/// prompt of the session there shown in this tab, and the progress attempt
/// its state settles.
class _RemoteSpawnLink {
  _RemoteSpawnLink(this.console);

  final RemoteAttachedConsole console;
  StreamSubscription<Map<String, Object?>>? control;

  /// The progress attempt the next connected/failed state ends.
  int? attempt;

  /// The prompt of the session there shown here, until either side answers.
  String? promptId;
  ConnectQuestion? question;
  Completer<void>? promptCancel;

  /// A host key review was shown: that device may have stored a new
  /// approval, which this device pulls once the session is connected.
  bool hostKeyReviewed = false;

  /// Completes once the session there connected, failed or dropped, or
  /// this attachment ended.
  final Completer<void> settled = Completer<void>();
  void settle() {
    if (!settled.isCompleted) settled.complete();
  }
}
