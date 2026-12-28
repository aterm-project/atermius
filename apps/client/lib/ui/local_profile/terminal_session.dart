import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../console/local_console.dart';
import '../../desktop/desktop_session.dart';
import '../../desktop/window/desktop_window.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../platform/window_tab_merge.dart';
import '../../ssh/ssh_service.dart';
import '../../telnet/telnet_errors.dart';
import '../../telnet/telnet_session.dart';
import '../../telnet/telnet_transport.dart';
import '../../terminal/connect_progress.dart';
import '../../terminal/live_terminal_window.dart';
import '../../terminal/mirrored_terminal.dart';
import '../../terminal/session_log.dart';
import '../../terminal/session_recovery.dart';
import '../../terminal/terminal_output_coalescer.dart';
import '../../terminal/terminal_scrollback.dart';
import '../../terminal/terminal_scrollback_tiers.dart';
import '../../terminal/terminal_session_reset.dart';

class LocalTerminalSession {
  /// SSH tab shown as soon as the user connects: no transport yet. The
  /// connection is attached by [attachSsh] once credential lookup, host-key
  /// review and authentication finished for the current attempt.
  LocalTerminalSession.pending(this.host) : connection = null, log = null {
    connected.value = false;
  }

  /// Initial-connection surface (loading / failed / stopped) of this tab.
  final ConnectProgress progress = ConnectProgress();

  /// SSH Host this tab connects through instead of the target's saved Jump
  /// Host; chosen on the failed-connection surface, never saved to the Host.
  String? temporaryJumpHostId;

  /// Cancels the sockets of the SSH attempt in flight (stop loading/close).
  SshConnectCancellation? sshCancellation;

  Future<void> attachSsh(
    SshConnection value,
    SessionLogRecorder? recorder,
  ) async {
    final generation = connectionGeneration;
    final old = connection;
    _resetOutputCoalescer(flushPending: false);
    final output = _stdout, errors = _stderr;
    await output?.cancel();
    await errors?.cancel();
    await old?.close();
    if (_closed || connectionGeneration != generation) {
      await value.close();
      return;
    }
    connection = value;
    log = recorder;
    _reconnectFailure = null;
    lastDisconnectReason = null;
    _bindSsh(value);
    connected.value = true;
  }

  String? _reconnectFailure;
  String? lastDisconnectReason;
  TerminalOutputCoalescer? _outputCoalescer;

  void _resetOutputCoalescer({bool flushPending = false}) {
    final active = _outputCoalescer;
    _outputCoalescer = null;
    active?.close(flushPending: flushPending);
  }

  /// Why reconnecting this once-connected tab failed, written to its terminal
  /// (the "Connection lost" overlay stays above it). Automatic retries repeat
  /// every few seconds, so the same reason is written once per interruption.
  void noteReconnectFailure(String message) {
    if (_closed || _reconnectFailure == message) return;
    _reconnectFailure = message;
    terminal.write('\r\n\x1b[31m$message\x1b[0m\r\n');
  }

  void _bindSsh(SshConnection connection) {
    // A reconnect reuses this terminal; the new shell starts from defaults.
    resetTerminalForNewSession(terminal);
    terminal.onOutput = connection.input;
    terminal.onResize = (width, height, _, _) =>
        connection.resize(width, height);
    // A reconnect keeps this view's dimensions, so layout has no resize
    // event to send to the newly-created remote PTY.
    connection.resize(terminal.viewWidth, terminal.viewHeight);
    _resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (_closed || !identical(this.connection, connection)) return;
        terminal.write(batch);
        log?.output(batch);
      },
    );
    _outputCoalescer = coalescer;
    _stdout = connection.output.listen(
      (text) {
        if (_closed || !identical(this.connection, connection)) return;
        coalescer.add(text);
      },
      onError: (Object error) {
        if (_closed || !identical(this.connection, connection)) return;
        _resetOutputCoalescer(flushPending: true);
        lastDisconnectReason =
            sshConnectionHealthOf(connection)?.keepaliveTimedOut == true
            ? 'keepalive_timeout'
            : 'transport_error';
        connected.value = false;
        resetTerminalForNewSession(terminal);
        terminal.write(currentL10n.sshOutputStreamError);
        log?.markClosed(SessionLogEndReason.error, error: error);
      },
      onDone: () {
        if (_closed || !identical(this.connection, connection)) return;
        _resetOutputCoalescer(flushPending: true);
        lastDisconnectReason =
            sshConnectionHealthOf(connection)?.keepaliveTimedOut == true
            ? 'keepalive_timeout'
            : 'remote_closed';
        connected.value = false;
        // Whatever was running can no longer restore the modes it set.
        resetTerminalForNewSession(terminal);
        terminal.write(currentL10n.sshConnectionClosed);
        log?.markClosed(SessionLogEndReason.remote);
      },
    );
    _stderr = utf8.decoder.bind(connection.session.stderr).listen((text) {
      if (_closed || !identical(this.connection, connection)) return;
      coalescer.add(text);
    }, onError: (_) => terminal.write(currentL10n.sshErrorStreamUnavailable));
  }

  /// Session-log lifecycle handle (SSH tabs only; null when logging is
  /// unavailable). Output reaches it only if transcript capture was enabled
  /// before this session started.
  SessionLogRecorder? log;
  LocalTerminalSession.console(
    LocalConsole value, {
    String? title,
    String? serialPort,
    int? baudRate,
    LocalShellLaunch? shell,
  }) : host = HostRecord(
         id: const Uuid().v4(),
         name: title ?? currentL10n.localConsole,
         address: 'localhost',
       ),
       connection = null,
       log = null {
    consoleSerialPort = serialPort;
    consoleBaudRate = baudRate;
    consoleShell = serialPort == null ? shell : null;
    attachConsole(value);
  }

  /// Console/shell tab whose process could not start. It keeps the launch
  /// metadata so the progress surface can retry in the same tab.
  LocalTerminalSession.failedConsole({
    required String title,
    String? serialPort,
    int? baudRate,
    LocalShellLaunch? shell,
  }) : host = HostRecord(
         id: const Uuid().v4(),
         name: title,
         address: 'localhost',
       ),
       connection = null,
       log = null {
    consoleSerialPort = serialPort;
    consoleBaudRate = baudRate;
    consoleShell = serialPort == null ? shell : null;
    connected.value = false;
  }

  bool get isConsoleTab =>
      console != null || consoleSerialPort != null || consoleShell != null;

  void attachConsole(LocalConsole value) {
    _resetOutputCoalescer(flushPending: false);
    console = value;
    terminal.onOutput = value.input;
    terminal.onResize = (w, h, _, _) => value.resize(w, h);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (_closed || !identical(console, value)) return;
        terminal.write(batch);
      },
    );
    _outputCoalescer = coalescer;
    var outputDone = false;
    _stdout = value.output.listen(
      (text) {
        if (_closed || !identical(console, value)) return;
        coalescer.add(text);
      },
      onError: (_) {
        outputDone = true;
        if (!_closed && identical(console, value)) {
          _resetOutputCoalescer(flushPending: true);
          connected.value = false;
        }
      },
      onDone: () {
        outputDone = true;
        if (!_closed && identical(console, value)) {
          _resetOutputCoalescer(flushPending: true);
        }
      },
    );
    unawaited(
      value.exitCode.then((code) {
        if (!_closed && identical(console, value)) {
          if (outputDone) {
            _resetOutputCoalescer(flushPending: true);
          } else {
            // PTY 场景下 exitCode 可能先于 stdout 尾包与 onDone 到达：先冲刷已缓冲数据并取消定时器，
            // 保留合批器直至 onDone/onError/close，防止晚到的尾包被静默吞掉。
            coalescer.flush();
          }
          connected.value = false;
          // A serial device keeps running whatever it was running.
          if (consoleSerialPort == null) resetTerminalForNewSession(terminal);
          terminal.write(currentL10n.consoleExitedCode(code));
        }
      }, onError: (Object _) {}),
    );
    connected.value = true;
  }

  /// Plaintext Telnet tab. The tab appears immediately in `connecting`
  /// state; [telnetReady] completes when the connection attempt settles.
  /// A late completion after [close] is closed and never attached.
  LocalTerminalSession.telnet(
    this.host, {
    required TelnetChannelConnector connector,
    this.log,
    VoidCallback? onStateChanged,
  }) : connection = null {
    _onTelnetStateChanged = onStateChanged;
    telnetState = 'connecting';
    connected.value = false;
    terminal.write(telnetPlaintextTerminalNotice(host.endpoint));
    final cancellation = TelnetConnectCancellation();
    _telnetCancellation = cancellation;
    progress.begin(ConnectStage.connecting);
    telnetReady = _connectTelnet(connector, cancellation);
  }

  Future<void> retryTelnet(
    HostRecord target,
    TelnetChannelConnector connector,
  ) {
    host = target;
    telnetState = 'connecting';
    telnetError = null;
    _resetOutputCoalescer();
    final cancellation = TelnetConnectCancellation();
    _telnetCancellation = cancellation;
    if (progress.isVisible) progress.begin(ConnectStage.connecting);
    return _connectTelnet(connector, cancellation);
  }

  Future<void> _connectTelnet(
    TelnetChannelConnector connector,
    TelnetConnectCancellation cancellation,
  ) async {
    // Tracked only for a new tab or a retry from the progress surface.
    final attempt = progress.isLoading ? progress.attempt : null;
    try {
      final session = await TelnetSession.connect(
        host: host.address,
        port: host.port,
        connector: connector,
        cancellation: cancellation,
        columns: terminal.viewWidth,
        rows: terminal.viewHeight,
      );
      if (_closed ||
          cancellation.isCancelled ||
          !identical(_telnetCancellation, cancellation)) {
        await session.close();
        return;
      }
      telnet = session;
      _telnetCancellation = null;
      resetTerminalForNewSession(terminal);
      terminal.onOutput = (text) {
        if (session.input(text) == TelnetInputResult.tooLarge) {
          // Rejected whole; nothing partial was sent.
          terminal.write(
            '\r\n\x1b[33m${currentL10n.telnetInputTooLarge}\x1b[0m\r\n',
          );
        }
      };
      terminal.onResize = (width, height, _, _) =>
          session.resize(width, height);
      _resetOutputCoalescer(flushPending: false);
      final coalescer = TerminalOutputCoalescer(
        onFlush: (batch) {
          if (_closed || !identical(telnet, session)) return;
          terminal.write(batch);
          log?.output(batch);
        },
      );
      _outputCoalescer = coalescer;
      _stdout = session.output.listen(
        (text) {
          if (_closed || !identical(telnet, session)) return;
          coalescer.add(text);
        },
        onError: (Object error) {
          if (_closed || !identical(telnet, session)) return;
          _resetOutputCoalescer(flushPending: true);
          telnetError = error is TelnetException
              ? error.toString()
              : telnetFailureMessage(TelnetFailure.connectionLost);
          log?.markClosed(SessionLogEndReason.error, error: error);
        },
        onDone: () {
          if (_closed || !identical(telnet, session)) return;
          _resetOutputCoalescer(flushPending: true);
          telnetState = 'disconnected';
          connected.value = false;
          resetTerminalForNewSession(terminal);
          terminal.write(currentL10n.telnetConnectionClosedTerminal);
          log?.markClosed(SessionLogEndReason.remote);
          _onTelnetStateChanged?.call();
        },
      );
      session.resize(terminal.viewWidth, terminal.viewHeight);
      log?.markConnected();
      telnetState = 'connected';
      _reconnectFailure = null;
      if (attempt != null) progress.succeed(attempt);
      connected.value = true;
    } catch (error) {
      if (_closed ||
          cancellation.isCancelled ||
          !identical(_telnetCancellation, cancellation)) {
        return;
      }
      _telnetCancellation = null;
      telnetState = 'failed';
      telnetError = error is TelnetException
          ? error.toString()
          : telnetFailureMessage(TelnetFailure.unreachable);
      log?.markFailed(error);
      if (attempt != null) {
        terminal.write('\r\n\x1b[31m$telnetError\x1b[0m\r\n');
        progress.fail(attempt, telnetError!);
      } else {
        // An automatic reconnect repeats: one line per interruption, as SSH.
        noteReconnectFailure(telnetError!);
      }
      _onTelnetStateChanged?.call();
    }
  }

  LocalTerminalSession.desktop(this.host, DesktopSession value)
    : connection = null,
      log = null {
    connected.value = false;
    attachDesktop(value);
  }

  /// Binds [value] as this tab's desktop. A retry replaces a never-connected
  /// session; the replaced one is closed and can no longer change this tab.
  void attachDesktop(DesktopSession value) {
    desktop = value;
    value.addListener(() {
      if (!_closed && identical(desktop, value)) {
        connected.value = value.state == 'connected';
      }
    });
  }

  final String id = const Uuid().v4();
  HostRecord host;
  SshConnection? connection;
  SessionRecovery? recovery;
  int connectionGeneration = 0;
  LocalConsole? console;
  String? consoleSerialPort;
  int? consoleBaudRate;
  LocalShellLaunch? consoleShell;
  DesktopSession? desktop;

  /// A terminal tab that was moved here from another Atermius window: the
  /// session is that window's, and [console] passes on what is typed.
  LiveTerminalWindowClient? moved;

  /// The saved Host a moved tab belongs to in the window it came from.
  String? movedHostId;

  /// Shown here for another window, which keeps the session (a terminal
  /// through [moved], a desktop through its mirror).
  bool get isMoved => moved != null || desktop is MirroredDesktopSession;

  WindowTabMergeClient? get tabMerge {
    final remoteDesktop = desktop;
    return moved?.tabMerge ??
        (remoteDesktop is MirroredDesktopSession
            ? remoteDesktop.tabMerge
            : null);
  }

  /// Set only for Telnet tabs (never SSH/Console); SSH-only tools check
  /// [connection], which stays null here.
  TelnetSession? telnet;
  TelnetConnectCancellation? _telnetCancellation;
  VoidCallback? _onTelnetStateChanged;
  String? telnetState;
  String? telnetError;
  Future<void> telnetReady = Future<void>.value();
  bool get isTelnet =>
      host.protocol == HostProtocol.telnet &&
      desktop == null &&
      console == null;
  final terminal = MirroredTerminal(
    maxLines: terminalScrollbackLines,
    scrollback: newTerminalScrollback(),
  );
  final connected = ValueNotifier<bool>(true);
  bool sshViewShown = false;
  bool get isClosed => _closed;
  StreamSubscription<String>? _stdout, _stderr;
  bool _closed = false;
  Future<void>? _closing;
  void _cancelTelnet() {
    _telnetCancellation?.cancel();
    _telnetCancellation = null;
  }

  /// Stop an in-flight attempt without closing the tab or its retry surface.
  Future<void> stopConnecting() async {
    if (_closed || !progress.cancel()) return;
    recovery?.blockAutomatic();
    connectionGeneration++;
    final ssh = sshCancellation;
    sshCancellation = null;
    _cancelTelnet();
    if (isTelnet) telnetState = 'disconnected';
    telnetError = null;
    connected.value = false;
    recovery?.update(connected: false);
    await ssh?.cancel();
    await desktop?.close();
  }

  /// Invalidate pending credential lookup, authentication and transport
  /// callbacks before another attempt can take ownership of the terminal.
  void cancelPendingConnection() {
    progress.cancel();
    connectionGeneration++;
    final ssh = sshCancellation;
    sshCancellation = null;
    unawaited(ssh?.cancel());
    _cancelTelnet();
  }

  Future<void> disconnect() async {
    if (_closed) return;
    recovery?.blockAutomatic();
    cancelPendingConnection();
    _resetOutputCoalescer(flushPending: false);
    final output = _stdout, errors = _stderr, oldTelnet = telnet;
    _stdout = null;
    _stderr = null;
    telnet = null;
    if (isTelnet) telnetState = 'disconnected';
    telnetError = null;
    log?.markClosed(SessionLogEndReason.user);
    connected.value = false;
    recovery?.update(connected: false);
    await output?.cancel();
    await errors?.cancel();
    await oldTelnet?.close();
    await connection?.close();
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    _resetOutputCoalescer(flushPending: false);
    progress.retire();
    final cancellation = sshCancellation;
    sshCancellation = null;
    unawaited(cancellation?.cancel());
    recovery?.dispose();
    recovery = null;
    log?.markClosed(SessionLogEndReason.user);
    connected.value = false;
    terminal.onOutput = null;
    terminal.onResize = null;
    await Future.wait([
      if (_stdout != null) _stdout!.cancel(),
      if (_stderr != null) _stderr!.cancel(),
    ]);
    await terminal.closeMirror();
    _cancelTelnet();
    _onTelnetStateChanged = null;
    await telnet?.close();
    await connection?.close();
    await console?.close();
    await desktop?.close();
    desktop?.dispose();
    connected.dispose();
  }
}
