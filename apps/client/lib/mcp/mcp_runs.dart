import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import '../ssh/ssh_service.dart';
import 'mcp_workspace.dart';

typedef McpOutputPiece = ({
  String text,
  String stdout,
  String stderr,
  int missed,
});

/// Output of one command as it arrives, standard output and standard error
/// in the order they came. Text is addressed by character offset from the
/// start of the output, so a reader can continue where it stopped; the
/// oldest text is dropped once more than [retained] characters are kept.
class McpRunOutput {
  static const retained = 1024 * 1024;

  final _chunks = Queue<({String text, bool stderr})>();
  int _first = 0;
  int _length = 0;

  /// Offset of the oldest character still kept.
  int get first => _first;

  /// Offset one past the newest character.
  int get end => _first + _length;

  void add(String text, {bool stderr = false}) {
    if (text.isEmpty) return;
    _chunks.add((text: text, stderr: stderr));
    _length += text.length;
    while (_length > retained && _chunks.length > 1) {
      final dropped = _chunks.removeFirst().text.length;
      _first += dropped;
      _length -= dropped;
    }
  }

  /// The text from [offset] on. [missed] counts characters between [offset]
  /// and the oldest kept one that are gone.
  McpOutputPiece since(int offset) {
    final from = offset.clamp(_first, end);
    final text = StringBuffer(), out = StringBuffer(), err = StringBuffer();
    var at = _first;
    for (final chunk in _chunks) {
      final next = at + chunk.text.length;
      if (next > from) {
        final part = at >= from ? chunk.text : chunk.text.substring(from - at);
        text.write(part);
        (chunk.stderr ? err : out).write(part);
      }
      at = next;
    }
    return (
      text: text.toString(),
      stdout: out.toString(),
      stderr: err.toString(),
      missed: max(0, _first - offset),
    );
  }
}

/// [text] cut to [max] characters by leaving out the middle: the start says
/// what the command was doing and the end how it finished.
({String text, int omitted}) mcpElide(String text, int max) {
  if (text.length <= max) return (text: text, omitted: 0);
  final head = max ~/ 3, tail = max - head;
  final omitted = text.length - head - tail;
  return (
    text:
        '${text.substring(0, head)}\n… $omitted characters omitted …\n'
        '${text.substring(text.length - tail)}',
    omitted: omitted,
  );
}

/// A command started with `ssh_run`, on an SSH channel of its own.
class McpRun {
  McpRun._(this.id, this.session, this.hostId, this.command);

  final String id;

  /// The session whose connection carries the command.
  final McpSession session;
  final String hostId;
  final String command;
  final output = McpRunOutput();
  final started = DateTime.now();
  final _finished = Completer<void>();
  final _changes = StreamController<void>.broadcast(sync: true);
  late final SshExecWatch _watch;
  DateTime? finishedAt;

  /// How far `ssh_run_output` has read.
  int readOffset = 0;

  int? exitCode;
  String? exitSignal;
  bool timedOut = false, cancelled = false, truncated = false;

  /// The command could not be started or the channel failed.
  bool failed = false;

  bool get running => !_finished.isCompleted;
  Future<void> get finished => _finished.future;
  Duration get duration => (finishedAt ?? DateTime.now()).difference(started);

  /// Fires when output arrived or the command ended.
  Stream<void> get changes => _changes.stream;

  void cancel() => _watch.cancel();

  void _finish() {
    if (_finished.isCompleted) return;
    finishedAt = DateTime.now();
    _finished.complete();
    _changes.add(null);
    unawaited(_changes.close());
  }

  /// Completes when the command ended or [limit] passed, whichever is first.
  Future<void> wait(Duration limit) => running
      ? finished.timeout(limit, onTimeout: () {})
      : Future<void>.value();

  Map<String, Object?> statusJson() => {
    'run_id': id,
    'running': running,
    if (!running && exitCode != null) 'exit_code': exitCode,
    if (!running && exitSignal != null) 'exit_signal': exitSignal,
    if (timedOut) 'timed_out': true,
    if (cancelled) 'cancelled': true,
    if (failed) 'failed': true,
    if (truncated) 'output_limit_reached': true,
    'duration_ms': duration.inMilliseconds,
  };
}

class _TextSink implements Sink<String> {
  _TextSink(this.onText);
  final void Function(String) onText;
  @override
  void add(String data) => onText(data);
  @override
  void close() {}
}

/// The commands `ssh_run` started for one MCP listener. They end with it:
/// [cancelAll] runs when MCP stops, the workspace locks or changes.
class McpRuns {
  /// Commands that may run at once.
  static const maxRunning = 16;

  /// Finished commands kept so their output can still be read.
  static const maxFinished = 32;
  static const keepFinished = Duration(minutes: 10);

  /// A command that printed this much is stopped.
  static const outputLimit = 16 * 1024 * 1024;

  final _runs = <String, McpRun>{};
  final _guards = <McpRun, void Function()>{};

  /// Hosts an `ssh_run` call is opening right now and whose tab is not
  /// there yet. Calls for the same host that arrive in that moment wait for
  /// that tab instead of opening the host once more.
  final opening = <String>{};
  final _random = Random.secure();

  int get running => _runs.values.where((run) => run.running).length;

  McpRun? operator [](String id) {
    _prune();
    return _runs[id];
  }

  String _newId() => [
    for (var i = 0; i < 6; i++)
      _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  /// Starts [command] on [session]'s connection. [guard] throws when the
  /// command must not go on (access to the machine was taken away); it is
  /// asked on every [revalidate]. [onEnd] runs once when the command ended.
  McpRun start({
    required McpSession session,
    required String hostId,
    required String command,
    required Duration timeout,
    List<int>? stdin,
    required void Function() guard,
    void Function(McpRun run)? onEnd,
  }) {
    final connection = session.connection;
    if (connection == null) {
      throw const McpToolException(
        'ssh_required',
        'A connected SSH session is required.',
      );
    }
    _prune();
    if (running >= maxRunning) {
      throw const McpToolException(
        'too_many_runs',
        'Too many commands are still running. Read them with ssh_run_output or stop some with ssh_run_kill.',
      );
    }
    final run = McpRun._(_newId(), session, hostId, command);
    Sink<List<int>> decoder(bool stderr) =>
        const Utf8Decoder(allowMalformed: true).startChunkedConversion(
          _TextSink((text) {
            run.output.add(text, stderr: stderr);
            if (!run._changes.isClosed) run._changes.add(null);
          }),
        );
    final out = decoder(false), err = decoder(true);
    run._watch = SshExecWatch(
      onOutput: (bytes, {required stderr}) => (stderr ? err : out).add(bytes),
    );
    _runs[run.id] = run;
    _guards[run] = guard;
    unawaited(
      _execute(connection, run, timeout, stdin).whenComplete(() {
        out.close();
        err.close();
        run._finish();
        _guards.remove(run);
        try {
          onEnd?.call(run);
        } catch (_) {
          // Showing the result must not affect it.
        }
      }),
    );
    return run;
  }

  Future<void> _execute(
    SshConnection connection,
    McpRun run,
    Duration timeout,
    List<int>? stdin,
  ) async {
    try {
      final result = await mcpExecute(
        connection,
        run.command,
        cancellation: run._watch,
        stdinData: stdin,
        timeout: timeout,
        maxOutputBytes: outputLimit,
      );
      run
        ..exitCode = result.exitCode
        ..exitSignal = result.exitSignal
        ..timedOut = result.timedOut
        ..cancelled = result.cancelled
        ..truncated = result.outputTruncated;
    } catch (_) {
      run.failed = true;
    }
  }

  /// Stops commands whose guard no longer holds.
  void revalidate() {
    for (final MapEntry(key: run, value: guard) in _guards.entries.toList()) {
      try {
        guard();
      } catch (_) {
        run.cancel();
      }
    }
  }

  void cancelAll() {
    for (final run in _runs.values.toList()) {
      if (run.running) run.cancel();
    }
  }

  void _prune() {
    final now = DateTime.now();
    final finished = [
      for (final run in _runs.values)
        if (!run.running) run,
    ]..sort((a, b) => a.finishedAt!.compareTo(b.finishedAt!));
    for (final (index, run) in finished.indexed) {
      if (finished.length - index > maxFinished ||
          now.difference(run.finishedAt!) > keepFinished) {
        _runs.remove(run.id);
      }
    }
  }
}

/// [SshConnection.executeRemoteCommand], waiting its turn: a connection
/// opens one exec channel at a time, and several clients (or one working in
/// parallel) may ask at the same moment.
Future<SshExecResult> mcpExecute(
  SshConnection connection,
  String command, {
  required SshExecCancellation cancellation,
  List<int>? stdinData,
  required Duration timeout,
  required int maxOutputBytes,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (true) {
    try {
      return await connection.executeRemoteCommand(
        command,
        cancellation: cancellation,
        stdinData: stdinData,
        timeout: timeout,
        maxOutputBytes: maxOutputBytes,
      );
    } on StateError catch (error) {
      // Another channel is still being opened on this connection; nothing
      // of this command was sent yet. Any other state error is final.
      if (!error.message.contains('still pending') ||
          cancellation.isCancelled ||
          DateTime.now().isAfter(deadline)) {
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }
}
