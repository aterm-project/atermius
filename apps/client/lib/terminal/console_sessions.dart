import 'dart:async';

import '../console/local_console.dart';
import '../console/local_shell_l10n.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import 'connect_progress.dart';
import 'terminal_output_coalescer.dart';
import 'terminal_session_reset.dart';
import 'terminal_tab_session.dart';
import 'transport_tabs.dart';

typedef ConsoleOpener = LocalConsole Function({
  LocalShellLaunch? shell,
  String? serialPort,
  int baudRate,
});

/// Opens local PTYs and serial ports. Android USB startup can span a stop
/// and retry in the same tab, so only the owning attempt can attach output.
class ConsoleSessions {
  const ConsoleSessions({
    required this.newId,
    required this.createTab,
    required this.isOpen,
    required this.changed,
    required this.openerOverride,
  });

  final String Function() newId;
  final CreateTransportTab createTab;
  final bool Function(TerminalTabSession) isOpen;
  final void Function() changed;
  final ConsoleOpener? Function() openerOverride;

  Future<String?> duplicate(
    TerminalTabSession? source, {
    required bool activate,
  }) async {
    // A remote view's console is another device's session: copying its
    // tab would start a local shell here instead.
    if (source == null ||
        source.closed ||
        source.console == null ||
        source.isMoved ||
        source.remote != null) {
      return null;
    }
    final serialPort = source.consoleSerialPort;
    if (serialPort != null) {
      return open(
        serialPort: serialPort,
        baudRate: source.consoleBaudRate ?? 115200,
        activate: activate,
      );
    }
    var launch = source.consoleShell ?? LocalShellLaunch.systemDefault;
    if (source.console case final LocalConsoleWorkingDirectory probe) {
      final cwd = await probe
          .currentWorkingDirectory()
          .timeout(const Duration(seconds: 1), onTimeout: () => null)
          .catchError((Object _) => null);
      if (cwd != null && isPlausibleLocalShellWorkingDirectory(cwd)) {
        launch = launch.copyWith(workingDirectory: cwd);
      }
    }
    if (!isOpen(source)) return null;
    return open(shell: launch, activate: activate);
  }

  Future<String?> open({
    LocalShellLaunch? shell,
    String? serialPort,
    int baudRate = 115200,
    TerminalTabSession? reuseTab,
    bool activate = true,
    LocalConsole Function()? consoleOpener,
  }) async {
    if (openerOverride() == null && consoleOpener == null) {
      // Android has the serial Console (USB adapters) but never a shell.
      if (serialPort == null && !localConsoleSupported) {
        throw UnsupportedError(currentL10n.theLocalConsoleRequiresTheDesktop);
      }
      if (serialPort != null && !serialConsoleSupported) {
        throw UnsupportedError(currentL10n.theComSerialConsoleRequiresThe);
      }
    }
    final launch = serialPort == null
        ? shell ?? LocalShellLaunch.systemDefault
        : null;
    final tab =
        reuseTab ??
        createTab(
          HostRecord(
            id: newId(),
            name: serialPort != null
                ? '$serialPort · $baudRate'
                : localShellTabTitle(currentL10n, launch!),
            address: 'localhost',
          ),
          activate: activate,
        );
    tab.consoleSerialPort = serialPort;
    tab.consoleBaudRate = serialPort == null ? null : baudRate;
    tab.consoleShell = launch;
    final connectionGeneration = ++tab.connectionGeneration;
    tab.resetOutputCoalescer(flushPending: false);
    final progressAttempt = tab.connectProgress.begin(
      ConnectStage.startingSession,
    );
    tab.state = 'connecting';
    tab.errorMessage = null;
    changed();
    try {
      final opener = openerOverride();
      final console = opener != null
          ? opener(shell: launch, serialPort: serialPort, baudRate: baudRate)
          : consoleOpener != null
          ? consoleOpener()
          : serialPort == null
          ? openLocalConsole(launch: launch!)
          : openSerialConsole(serialPort, baudRate: baudRate);
      if (console case final LocalConsoleStartup startup) {
        // An Android USB adapter opens after Android's USB access prompt.
        // The tab stays connecting meanwhile; Stop, disconnect and close end
        // the pending console at once.
        tab.pendingConsole = console;
        try {
          await startup.ready;
        } on LocalConsoleStartException {
          if (isOpen(tab) && tab.connectionGeneration == connectionGeneration) {
            unawaited(console.close().catchError((Object _) {}));
            rethrow;
          }
        } finally {
          if (identical(tab.pendingConsole, console)) tab.pendingConsole = null;
        }
      }
      if (!isOpen(tab) || tab.connectionGeneration != connectionGeneration) {
        // The tab was closed, stopped or reset while starting.
        unawaited(console.close().catchError((Object _) {}));
        return null;
      }
      tab.console = console;
      tab.state = 'connected';
      tab.connectProgress.succeed(progressAttempt);
      _listen(tab, console, serial: serialPort != null);
    } catch (error) {
      if (tab.connectionGeneration != connectionGeneration) return null;
      tab.state = 'disconnected';
      tab.errorMessage = switch (error) {
        LocalShellException() => localShellIssueMessage(
          currentL10n,
          error.issue,
        ),
        LocalConsoleStartException() => error.message,
        _ =>
          serialPort == null
              ? currentL10n.couldntStartTheLocalShell
              : currentL10n.theSerialConsoleFailedToStart,
      };
      tab.terminal.write('\r\n[${tab.errorMessage}]\r\n');
      tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
    }
    changed();
    return tab.id;
  }

  void _listen(
    TerminalTabSession tab,
    LocalConsole console, {
    required bool serial,
  }) {
    bool attached() => isOpen(tab) && identical(tab.console, console);
    tab.resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (!attached()) return;
        tab.terminal.write(batch);
      },
    );
    tab.outputCoalescer = coalescer;
    var outputDone = false;
    tab.outputSubscription = console.output.listen(
      (text) {
        if (!attached()) return;
        coalescer.add(text);
      },
      onError: (_) {
        outputDone = true;
        if (attached()) {
          tab.resetOutputCoalescer(flushPending: true);
          tab.state = 'disconnected';
          tab.errorMessage = currentL10n.theConsoleOutputStreamClosed;
          changed();
        }
      },
      onDone: () {
        outputDone = true;
        if (attached()) {
          tab.resetOutputCoalescer(flushPending: true);
        }
      },
      cancelOnError: true,
    );
    unawaited(
      console.exitCode.then((code) {
        if (!attached()) return;
        if (outputDone) {
          tab.resetOutputCoalescer(flushPending: true);
        } else {
          // PTY 场景下 exitCode 可能先于 stdout 尾包与 onDone 到达：先冲刷已缓冲数据并取消定时器，
          // 保留合批器直至 onDone/onError/close，防止晚到的尾包被静默吞掉。
          coalescer.flush();
        }
        tab.state = 'disconnected';
        // A serial device keeps running whatever it was running.
        if (!serial) resetTerminalForNewSession(tab.terminal);
        tab.terminal.write(currentL10n.consoleExitedCode(code));
        changed();
      }, onError: (Object _) {}),
    );
  }

  static void closePending(TerminalTabSession tab) {
    final pending = tab.pendingConsole;
    tab.pendingConsole = null;
    unawaited(pending?.close().catchError((Object _) {}));
  }
}
