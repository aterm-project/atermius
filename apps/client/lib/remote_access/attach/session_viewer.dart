import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../terminal/connect_progress.dart';
import '../../terminal/terminal_output_coalescer.dart';
import '../../terminal/terminal_session_reset.dart';
import '../../terminal/terminal_size_follow.dart';
import '../../terminal/terminal_tab_session.dart';
import '../contracts.dart';
import '../core/remote_access_l10n.dart';
import '../egress/source_router.dart' show remoteSourceFinalCodes;
import 'desktop_attach_client.dart';
import 'remote_pane_state.dart';
import 'remote_tab_binding.dart';
import 'serial_access.dart';
import 'terminal_attach_client.dart';
import 'terminal_attach_handler.dart' show RemoteAttachCloseCode;

typedef RemoteChannelOpener = Future<RemoteChannel> Function(
  RemoteTargetRef target,
  Map<String, Object?> open, {
  RemotePinPrompt? pinPrompt,
  Future<void>? cancel,
});

/// An OPEN belongs to one attempt, even when a retry reuses the same tab.
/// A late ACCEPT must detach only its own channel. Never end the target tab.
class RemoteTabOpens {
  final _pending = <TerminalTabSession, Completer<void>>{};

  void cancel(TerminalTabSession tab) => _pending.remove(tab)?.complete();

  Future<RemoteChannel?> open(
    TerminalTabSession tab, {
    required bool Function() current,
    required Future<RemoteChannel> Function(Future<void> cancel) connect,
  }) async {
    if (!current()) return null;
    cancel(tab);
    final cancelOpen = _pending[tab] = Completer<void>();
    try {
      final channel = await connect(cancelOpen.future);
      if (!cancelOpen.isCompleted && current()) return channel;
      unawaited(
        channel.close(RemoteAttachCloseCode.detached).catchError((Object _) {}),
      );
      return null;
    } on Object {
      if (cancelOpen.isCompleted || !current()) return null;
      rethrow;
    } finally {
      if (identical(_pending[tab], cancelOpen)) _pending.remove(tab);
    }
  }
}

/// Requester-side lifecycle shared by attached desktops, terminals and
/// spawned consoles. A saved-host attachment uses the same console observer
/// but has its own connection progress and recovery policy.
class RemoteSessionViewer {
  RemoteSessionViewer({
    required this.createTab,
    required this.tabById,
    required this.isOpen,
    required this.closeTab,
    required this.changed,
    required this.applySize,
    required this.deviceName,
    required this.primaryInstance,
    required this.openChannel,
    required this.askPin,
  });

  final TerminalTabSession Function(String title, HostProtocol protocol)
  createTab;
  final TerminalTabSession? Function(String id) tabById;
  final bool Function(TerminalTabSession tab) isOpen;
  final Future<void> Function(String id) closeTab;
  final VoidCallback changed;
  final void Function(TerminalTabSession, int, int) applySize;
  final String Function(String deviceId) deviceName;
  final String? Function(String deviceId) primaryInstance;
  final RemoteChannelOpener openChannel;
  final Future<String?> Function(String? tabId, RemotePinRequest request)
  askPin;
  final opens = RemoteTabOpens();
  final _observers = <TerminalTabSession, VoidCallback>{};

  /// Called before the owner closes the tab's transport or reuses the tab.
  void stop(TerminalTabSession tab) {
    opens.cancel(tab);
    _observers.remove(tab)?.call();
    RemoteTerminalPanes.instance.setViewOnly(tab.id, null);
  }

  (TerminalTabSession, int) _openRemoteTab(
    String title,
    RemoteTabBinding binding,
  ) {
    final protocol = switch (binding.protocol) {
      RemoteSessionProtocol.vnc => HostProtocol.vnc,
      RemoteSessionProtocol.adb => HostProtocol.adb,
      RemoteSessionProtocol.rdp => HostProtocol.rdp,
      _ => HostProtocol.ssh,
    };
    final tab = createTab(title, protocol);
    tab.remote = binding;
    tab.state = 'connecting';
    final attempt = tab.connectProgress.begin(ConnectStage.connecting);
    changed();
    return (tab, attempt);
  }

  /// The empty tab belongs to this OPEN. Failed opens close it and surface
  /// the original refusal (e.g. SERIAL_BUSY) to the UI. Cancellation is quiet.
  Future<String?> _connectRemoteTab(
    TerminalTabSession tab,
    int attempt,
    RemoteTargetRef target,
    Map<String, Object?> open, {
    required bool raw,
    String? desktopDevice,
  }) async {
    bool current() => isOpen(tab) && tab.connectProgress.isCurrent(attempt);
    try {
      final channel = await opens.open(
        tab,
        current: current,
        connect: (cancel) => openChannel(
          target,
          open,
          pinPrompt: (request) => askPin(tab.id, request),
          cancel: cancel,
        ),
      );
      if (channel == null) return null;
      if (!current()) {
        unawaited(
          channel
              .close(RemoteAttachCloseCode.detached)
              .catchError((Object _) {}),
        );
        return null;
      }
      if (desktopDevice != null) {
        final mirror = RemoteMirroredDesktop.attach(
          channel,
          describeClose: (reason) =>
              _closeMessage(reason, target.deviceId, desktopDevice),
        );
        tab.connectProgress.succeed(attempt);
        _attachRemoteDesktop(tab, mirror);
        mirror.showNotice(
          currentL10n.remoteDesktopReducedFrameRate(desktopDevice),
        );
      } else {
        final sessionId = channel.info['session_id'];
        final binding = tab.remote;
        if (binding != null &&
            binding.sessionId.isEmpty &&
            sessionId is String) {
          tab.remote = binding.withSessionId(sessionId);
        }
        tab.connectProgress.succeed(attempt);
        attachConsole(tab, RemoteAttachedConsole(channel, raw: raw));
        changed();
      }
      return tab.id;
    } on Object {
      if (isOpen(tab)) await closeTab(tab.id);
      rethrow;
    }
  }

  String _closeMessage(String reason, String? deviceId, String device) =>
      switch (reason) {
        RemoteAttachCloseCode.ended => currentL10n.remoteSessionEndedOn(device),
        RemoteAttachCloseCode.replaced => currentL10n.remoteSessionReplaced,
        RemoteAttachCloseCode.detached || RemoteAttachCloseCode.closed =>
          currentL10n.remoteSessionDetached(device),
        _ => remoteAccessErrorText(
          RemoteAccessException(reason, deviceId: deviceId),
          deviceName: device,
        ),
      };

  void attachConsole(
    TerminalTabSession tab,
    RemoteAttachedConsole console, {
    VoidCallback? onHostEnded,
  }) {
    bool current() => isOpen(tab) && identical(tab.console, console);
    tab.console = console;
    if (onHostEnded == null) {
      tab.state = 'connected';
      tab.errorMessage = null;
      tab.recovery?.update(connected: true);
    }
    tab.resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (!current()) {
          return;
        }
        // The target answered terminal queries already; this terminal's
        // own answers are not typed into the session again.
        console.renderingOutput = true;
        try {
          tab.terminal.write(batch);
        } finally {
          console.renderingOutput = false;
        }
      },
    );
    tab.outputCoalescer = coalescer;
    tab.outputSubscription = console.output.listen(
      (text) {
        if (current()) {
          coalescer.add(text);
        }
      },
      onDone: () {
        if (current()) {
          coalescer.flush();
        }
      },
      onError: (Object _) {},
    );
    // The target's tab (or its controller) decides the size (protocol §14.2
    // `size`): this view keeps that grid, scaled to fit, instead of
    // reflowing the target's output to its own width. While this view holds
    // the lease it can take the size (Fit to this window, or typing here).
    void sizeChanged() {
      final size = console.size.value;
      if (size == null || !current()) {
        return;
      }
      applySize(tab, size.columns, size.rows);
      tab.sizeFollow.value = TerminalSizeFollow(
        size.columns,
        size.rows,
        canTake: console.control.value.holding && !console.isClosed,
      );
    }

    void controlChanged() {
      if (current()) _syncControl(tab, console.control.value, console.isClosed);
      sizeChanged();
    }

    console.control.addListener(controlChanged);
    console.size.addListener(sizeChanged);
    void unsubscribe() {
      console.control.removeListener(controlChanged);
      console.size.removeListener(sizeChanged);
      tab.sizeFollow.value = null;
    }

    _observers[tab] = unsubscribe;
    unawaited(
      console.exitCode.then((_) {
        if (!identical(_observers[tab], unsubscribe)) return;
        stop(tab);
        if (!current()) return;
        if (onHostEnded != null) {
          onHostEnded();
        } else {
          _remoteConsoleEnded(tab, console);
        }
      }),
    );
    console.resize(tab.viewColumns, tab.viewRows);
    sizeChanged();
    if (current()) _syncControl(tab, console.control.value, console.isClosed);
  }

  void _syncControl(
    TerminalTabSession tab,
    RemoteAttachControl control,
    bool closed,
  ) {
    if (closed) {
      RemoteTerminalPanes.instance.setViewOnly(tab.id, null);
      return;
    }
    final holding = control.holding;
    final binding = tab.remote;
    if (binding != null) {
      tab.remote = binding.withMode(
        holding ? RemoteTabMode.control : RemoteTabMode.view,
      );
    }
    RemoteTerminalPanes.instance.setViewOnly(
      tab.id,
      holding
          ? null
          : RemoteViewOnlyState(
              takeControl: ({bool takeover = false}) =>
                  takeRemoteControl(tab.id, takeover: takeover),
            ),
    );
    changed();
  }

  void _remoteConsoleEnded(
    TerminalTabSession tab,
    RemoteAttachedConsole console,
  ) {
    tab.resetOutputCoalescer(flushPending: true);
    tab.console = null;
    unawaited(tab.outputSubscription?.cancel());
    tab.outputSubscription = null;
    unawaited(console.close().catchError((Object _) {}));
    final binding = tab.remote;
    final device = binding == null ? '' : deviceName(binding.deviceId);
    final reason = console.closeReason ?? RemoteErrorCode.linkClosed;
    final message = switch ((reason, binding?.protocol)) {
      (RemoteErrorCode.sessionNotAttachable, RemoteSessionProtocol.ssh) =>
        currentL10n.sshSessionClosed,
      (RemoteErrorCode.sessionNotAttachable, RemoteSessionProtocol.telnet) =>
        currentL10n.telnetConnectionLost,
      _ => _closeMessage(reason, binding?.deviceId, device),
    };
    resetTerminalForNewSession(tab.terminal);
    tab.terminal.write('\r\n[$message]\r\n');
    _interrupted(tab, reason, message);
  }

  void _interrupted(TerminalTabSession tab, String reason, String message) {
    tab.state = 'disconnected';
    tab.errorMessage = message;
    final recovery = tab.recovery;
    if (tab.remote?.sessionId.isNotEmpty != true ||
        reason == RemoteAttachCloseCode.ended ||
        reason == RemoteAttachCloseCode.replaced ||
        reason == RemoteErrorCode.instanceGone ||
        reason == RemoteErrorCode.sessionNotFound) {
      // A replacement from this device already has the session. Reopening
      // this viewer would evict it and start a loop between the two tabs.
      recovery?.end(message);
    } else {
      if (reason == RemoteAttachCloseCode.detached ||
          remoteSourceFinalCodes.contains(reason)) {
        recovery?.blockAutomatic();
      }
      recovery?.update(connected: false, disconnectReason: 'transport_error');
      recovery?.noteDisconnectMessage(message);
    }
    changed();
  }

  Map<String, Object?> _terminalOpen(
    TerminalTabSession tab,
    RemoteTabBinding binding,
  ) => {
    'kind': RemoteChannelKind.attachTerminal,
    'session_id': binding.sessionId,
    'mode': binding.mode.name,
    'columns': tab.viewColumns.clamp(1, 500),
    'rows': tab.viewRows.clamp(1, 300),
    'encoding': binding.protocol == RemoteSessionProtocol.serial
        ? 'raw'
        : 'utf8',
    'window': 262144,
  };

  /// Restore only the link to the original session. Even a shell or serial
  /// port we started is now an existing session on the target.
  Future<void> reattachTerminal(TerminalTabSession tab) async {
    final binding = tab.remote;
    if (binding == null ||
        binding.sessionId.isEmpty ||
        !tab.isRemoteViewer ||
        tab.state != 'disconnected' ||
        tab.console != null ||
        tab.desktop != null) {
      return;
    }
    final generation = ++tab.connectionGeneration;
    bool current() =>
        isOpen(tab) &&
        tab.recovery?.available == true &&
        tab.connectionGeneration == generation &&
        identical(tab.remote, binding);
    if (!current()) return;
    final RemoteChannel? channel;
    try {
      channel = await opens.open(
        tab,
        current: current,
        connect: (cancel) => openChannel(
          binding.target,
          _terminalOpen(tab, binding),
          pinPrompt: (request) => askPin(tab.id, request),
          cancel: cancel,
        ),
      );
    } on Object catch (error) {
      if (!current()) return;
      final code = error is RemoteAccessException
          ? error.code
          : RemoteErrorCode.linkClosed;
      _interrupted(
        tab,
        code,
        remoteAccessErrorText(error, deviceName: deviceName(binding.deviceId)),
      );
      return;
    }
    if (channel == null) return;
    if (!current()) {
      unawaited(
        channel.close(RemoteAttachCloseCode.detached).catchError((Object _) {}),
      );
      return;
    }
    // ACCEPT replays the target's history. Keep the old screen until then.
    resetTerminalForNewSession(tab.terminal);
    tab.terminal.write('\x1b[H\x1b[2J\x1b[3J');
    attachConsole(
      tab,
      RemoteAttachedConsole(
        channel,
        raw: binding.protocol == RemoteSessionProtocol.serial,
      ),
    );
    changed();
  }

  RemoteAttachedConsole _remoteConsoleOf(String tabId) {
    final tab = tabById(tabId);
    final console = tab?.console;
    if (tab == null || tab.closed || tab.remote == null) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotFound);
    }
    if (console is! RemoteAttachedConsole || console.isClosed) {
      throw const RemoteAccessException(RemoteErrorCode.linkClosed);
    }
    return console;
  }

  /// Requester side: opens a tab showing [session] of another device
  /// (`attach.terminal`; desktops through the desktop opener). In
  /// [control] mode the lease is taken only if no one holds it. Throws
  /// [RemoteAccessException] when the session could not be attached.
  Future<String?> openRemoteSession(
    RemoteTargetRef target,
    RemoteSessionInfo session, {
    bool control = false,
    RemoteDesktopAttachOpener? remoteDesktopAttachOpener,
  }) async {
    if (session.protocol == RemoteSessionProtocol.rdp ||
        session.protocol == RemoteSessionProtocol.adb ||
        session.protocol == RemoteSessionProtocol.vnc) {
      final opener = remoteDesktopAttachOpener;
      if (opener == null) {
        throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
      }
      return opener(target, session, control: control);
    }
    final ref = RemoteTargetRef(
      target.deviceId,
      instanceId: session.instanceId ?? target.instanceId,
    );
    final raw = session.protocol == RemoteSessionProtocol.serial;
    final label = session.label ?? session.protocol.name.toUpperCase();
    final (tab, attempt) = _openRemoteTab(
      currentL10n.remoteSessionTabTitle(label, deviceName(ref.deviceId)),
      RemoteTabBinding(
        deviceId: ref.deviceId,
        instanceId: ref.instanceId ?? '',
        sessionId: session.sessionId,
        protocol: session.protocol,
        mode: control ? RemoteTabMode.control : RemoteTabMode.view,
        spawned: false,
      ),
    );
    return _connectRemoteTab(
      tab,
      attempt,
      ref,
      _terminalOpen(tab, tab.remote!),
      raw: raw,
    );
  }

  /// Requester side: starts a shell ([serialPort] null) or opens a serial
  /// port on another device (`spawn.console`) in a new tab of this window.
  Future<String?> openRemoteConsole(
    String deviceId, {
    String? serialPort,
    int baudRate = 115200,
  }) {
    final device = deviceName(deviceId);
    final label = serialPort == null
        ? currentL10n.console
        : '$serialPort · $baudRate';
    final (tab, attempt) = _openRemoteTab(
      currentL10n.remoteSessionTabTitle(label, device),
      RemoteTabBinding(
        deviceId: deviceId,
        instanceId: primaryInstance(deviceId) ?? '',
        sessionId: '',
        protocol: serialPort == null
            ? RemoteSessionProtocol.console
            : RemoteSessionProtocol.serial,
        mode: RemoteTabMode.control,
        spawned: true,
      ),
    );
    return _connectRemoteTab(tab, attempt, RemoteTargetRef(deviceId), {
      'kind': RemoteChannelKind.spawnConsole,
      if (serialPort == null)
        'shell': true
      else
        'serial': {'port': serialPort, 'baud': baudRate},
      'columns': tab.terminal.viewWidth.clamp(1, 500),
      'rows': tab.terminal.viewHeight.clamp(1, 300),
      'window': 262144,
    }, raw: serialPort != null);
  }

  /// Requester side: the serial ports of another device
  /// (`list.serial_ports`).
  Future<List<RemoteSerialPort>> listRemoteSerialPorts(String deviceId) async {
    final channel = await openChannel(RemoteTargetRef(deviceId), const {
      'kind': RemoteChannelKind.listSerialPorts,
      'window': 65536,
    }, pinPrompt: (request) => askPin(null, request));
    final ports = <RemoteSerialPort>[];
    final listed = channel.info['ports'];
    if (listed is List) {
      for (final entry in listed.take(remoteSerialPortLimit)) {
        if (entry is! Map) continue;
        final path = entry['path'], label = entry['label'];
        if (path is! String || path.isEmpty || path.length > 512) continue;
        final text = label is String && label.isNotEmpty ? label : path;
        ports.add(
          RemoteSerialPort(
            path,
            text.length > 256 ? text.substring(0, 256) : text,
            available: entry['available'] != false,
            busy: entry['busy'] == true,
          ),
        );
      }
    }
    if (!channel.isClosed) {
      unawaited(channel.close().catchError((Object _) {}));
    }
    return ports;
  }

  /// Asks the target for the controller lease of an attached tab. With
  /// [takeover] another viewer's lease is taken (after confirmation).
  /// Throws `CONTROL_BUSY` while another device controls and no takeover was
  /// asked, `FEATURE_OFF` for a view-only grant.
  Future<void> takeRemoteControl(String tabId, {bool takeover = false}) {
    final desktop = _remoteDesktopOf(tabId);
    if (desktop != null) return desktop.requestControl(takeover: takeover);
    return _remoteConsoleOf(tabId).requestControl(takeover: takeover);
  }

  /// Gives the controller lease back; the tab becomes view-only.
  Future<void> releaseRemoteControl(String tabId) {
    final desktop = _remoteDesktopOf(tabId);
    if (desktop != null) return desktop.releaseControl();
    return _remoteConsoleOf(tabId).releaseControl();
  }

  /// Detaches an attached tab: it closes here, the session keeps running on
  /// the other device (a spawned one for 30 minutes).
  Future<void> detachRemote(String tabId) async {
    final tab = tabById(tabId);
    if (tab == null || tab.remote == null) return;
    await closeTab(tabId);
  }

  /// "End on device": ends a session this device spawned there
  /// (`session.end`), then closes the tab.
  Future<void> endRemoteSpawned(String tabId) async {
    final tab = tabById(tabId);
    final binding = tab?.remote;
    if (tab == null || binding == null || !binding.spawned) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotFound);
    }
    if (binding.sessionId.isNotEmpty) {
      final channel = await openChannel(binding.target, {
        'kind': RemoteChannelKind.sessionEnd,
        'session_id': binding.sessionId,
        'window': 4096,
      }, pinPrompt: (request) => askPin(tabId, request));
      await channel.done.timeout(
        const Duration(seconds: 10),
        onTimeout: () => RemoteAttachCloseCode.closed,
      );
    }
    if (tabById(tabId) != null) await closeTab(tabId);
  }

  /// The mirror of an attached desktop tab, or null for any other tab.
  RemoteMirroredDesktop? _remoteDesktopOf(String tabId) {
    final tab = tabById(tabId);
    final desktop = tab?.desktop;
    if (tab == null || tab.closed || tab.remote == null) return null;
    if (desktop is! RemoteMirroredDesktop) return null;
    if (desktop.isClosed) {
      throw const RemoteAccessException(RemoteErrorCode.linkClosed);
    }
    return desktop;
  }

  /// Opens a tab showing a desktop session of
  /// another device (`attach.desktop`). The session keeps running there
  /// when the tab is closed (detach).
  Future<String?> openRemoteDesktop(
    RemoteTargetRef target,
    RemoteSessionInfo session, {
    required bool control,
  }) async {
    final ref = RemoteTargetRef(
      target.deviceId,
      instanceId: session.instanceId ?? target.instanceId,
    );
    final device = deviceName(ref.deviceId);
    final label = session.label ?? session.protocol.name.toUpperCase();

    final (tab, attempt) = _openRemoteTab(
      currentL10n.remoteSessionTabTitle(label, device),
      RemoteTabBinding(
        deviceId: ref.deviceId,
        instanceId: ref.instanceId ?? '',
        sessionId: session.sessionId,
        protocol: session.protocol,
        mode: control ? RemoteTabMode.control : RemoteTabMode.view,
        spawned: false,
      ),
    );
    return _connectRemoteTab(
      tab,
      attempt,
      ref,
      remoteDesktopAttachOpen(sessionId: session.sessionId, control: control),
      raw: false,
      desktopDevice: device,
    );
  }

  void _attachRemoteDesktop(
    TerminalTabSession tab,
    RemoteMirroredDesktop mirror,
  ) {
    tab.desktop = mirror;
    tab.errorMessage = null;
    bool current() => isOpen(tab) && identical(tab.desktop, mirror);
    void sessionChanged() {
      if (!current()) return;
      tab.state = mirror.state;
      if (mirror.state == 'disconnected') {
        tab.errorMessage = mirror.error;
        stop(tab);
      }
      changed();
    }

    void controlChanged() {
      if (current()) _syncControl(tab, mirror.control.value, mirror.isClosed);
    }

    mirror
      ..addListener(sessionChanged)
      ..control.addListener(controlChanged);
    _observers[tab] = () {
      mirror.removeListener(sessionChanged);
      mirror.control.removeListener(controlChanged);
    };
    sessionChanged();
    controlChanged();
  }
}
