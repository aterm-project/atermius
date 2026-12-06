import '../ssh/scp_transfer_types.dart';
import '../platform/window_launch_environment.dart';
import '../domain/window_placement.dart';
import '../platform/window_geometry.dart';
import '../platform/window_geometry_rpc.dart';
import '../platform/window_tab_merge.dart';
import '../platform/window_tab_transfer_contract.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';
import 'live_terminal_window_contract.dart';
import 'mirrored_terminal.dart';
import 'terminal_attach_feed.dart';

const _origin = 'atermius://terminal-window';
const _protocol = 'atermius-terminal-v1';
const _capabilityEnv = 'ATERMIUS_TERMINAL_WINDOW_CAPABILITY';
const _maxFrameBytes = 4 * 1024 * 1024;
const _maxInputBytes = 64 * 1024;
const _maxOutstandingBytes = 512 * 1024;

// The window that takes a moved tab is a whole workspace window, started
// like `--new-window`. Its arguments keep the `--terminal-window-` prefix the
// macOS runner passes on, but not the `--terminal-window-port=` one that made
// the Windows runner give the old terminal-only window an icon and taskbar
// group of its own.
const _portArgument = '--terminal-window-tab-port=';
const _sessionArgument = '--terminal-window-tab-session=';
const _workspaceArgument = '--terminal-window-tab-workspace=';

// What the window may type per second stays under what the broker accepts
// (256 KiB and 512 messages), so a large paste never ends the mirror.
const _inputPieceChars = 8 * 1024;
const _inputBytesPerSecond = 160 * 1024;

// Output that arrives while the window is still starting waits here.
const _maxBacklogChars = 8 * 1024 * 1024;

// The owning engine can be hidden safely by the Windows/macOS close-guard bridge.
// Linux is not offered this yet. The define only lets the build machine run
// the same code end to end in a Linux bundle (it is never set for a release).
const linuxTabWindowsForTesting = bool.fromEnvironment(
  'ATERMIUS_LINUX_TAB_WINDOWS',
);
bool get supportsLiveTerminalWindows =>
    Platform.isWindows ||
    Platform.isMacOS ||
    (linuxTabWindowsForTesting && Platform.isLinux);
String _nonce(int bytes) => base64UrlEncode(
  List<int>.generate(bytes, (_) => Random.secure().nextInt(256)),
).replaceAll('=', '');
bool _validId(String value) => RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(value);
bool _validCapability(String value) =>
    RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value);
bool _equalCapability(String supplied, String expected) {
  if (supplied.length != expected.length) return false;
  var difference = 0;
  for (var index = 0; index < expected.length; index++) {
    difference |= supplied.codeUnitAt(index) ^ expected.codeUnitAt(index);
  }
  return difference == 0;
}

LiveTerminalWindowLaunch? detectLiveTerminalWindow(
  List<String> arguments, {
  Map<String, String>? environment,
}) {
  List<String> values(String name) => [
    for (final argument in arguments)
      if (argument.startsWith(name)) argument.substring(name.length),
  ];
  final ports = values(_portArgument);
  final sessions = values(_sessionArgument);
  final workspaces = values(_workspaceArgument);
  // The terminal-only window of earlier versions is gone: its arguments are
  // refused instead of opening a workspace window nobody asked for.
  final retired = arguments.any(
    (argument) =>
        argument.startsWith('--terminal-window-port=') ||
        argument.startsWith('--terminal-window-session='),
  );
  if (ports.isEmpty && sessions.isEmpty && workspaces.isEmpty && !retired) {
    return null;
  }
  if (retired ||
      ports.length != 1 ||
      sessions.length != 1 ||
      workspaces.length > 1) {
    throw const FormatException('Invalid terminal window launch.');
  }
  final port = int.tryParse(ports.single);
  final sessionId = sessions.single;
  final workspace = workspaces.firstOrNull;
  final capability =
      (environment ?? Platform.environment)[_capabilityEnv] ?? '';
  if (port == null ||
      port < 1 ||
      port > 65535 ||
      !_validId(sessionId) ||
      !_validCapability(capability) ||
      (workspace != null &&
          workspace != movedTabLocalWorkspace &&
          workspace != movedTabCloudWorkspace)) {
    throw const FormatException('Invalid terminal window launch.');
  }
  return LiveTerminalWindowLaunch(
    port: port,
    sessionId: sessionId,
    capability: capability,
    workspace: workspace,
  );
}

/// The arguments a workspace window is started with to show the tab.
List<String> liveTerminalWindowArguments({
  required int port,
  required String sessionId,
  String? workspace,
}) => [
  '--new-window',
  '$_portArgument$port',
  '$_sessionArgument$sessionId',
  if (workspace != null) '$_workspaceArgument$workspace',
];

/// Testable loopback endpoint. It never owns, reconnects, or closes SSH.
class LiveTerminalBroker {
  final tabMerge = WindowTabMergeOwner();
  LiveTerminalBroker._(
    this._server,
    this.terminal,
    this.title,
    this.sessionId,
    this._capability,
    this._onReady,
    this._onClosed,
    this._onOpenFiles,
    this._initialPlacement,
    this.hostId,
  );
  final HttpServer _server;
  final MirroredTerminal terminal;
  final String title, sessionId, _capability;

  /// The saved Host the session belongs to, so the window that shows the
  /// tab can give it that Host's icon. Not a credential and not a path.
  final String? hostId;
  final VoidCallback? _onReady;
  final ValueChanged<LiveTerminalWindowCloseReason>? _onClosed;
  final ValueChanged<SshTransferProtocol>? _onOpenFiles;
  final SavedWindowPlacement? _initialPlacement;
  final _geometry = WindowGeometryRpcOwner();
  final _ready = Completer<bool>();
  final _closed = Completer<void>();
  final _outcome = Completer<LiveTerminalWindowCloseReason>();
  WebSocket? _socket;
  void Function(String)? _sshInput;
  void Function(int, int, int, int)? _ptyResize;
  bool _ownsTerminalCallbacks = false;
  TerminalAttachFeed<MirroredTerminalChunk, MirroredTerminalSnapshot>? _output;
  bool _claimed = false, _disposed = false, _clientReady = false;

  /// A window connected for the tab (whether or not it got to show it):
  /// from then on it is a window the user can see and work in.
  bool get claimed => _claimed;
  // Output the window has not acknowledged, and what it may type: the same
  // helper remote terminal attach uses (terminal_attach_feed.dart).
  final _backlog = TerminalOutputBacklog(
    maxBytes: _maxOutstandingBytes,
    maxEntries: 256,
  );
  final _input = TerminalInputMeter(TerminalInputCaps.liveWindow);
  int _lastSent = 0, _lastAcknowledged = 0;
  Timer? _timer;
  int get port => _server.port;
  Future<bool> get ready => _ready.future;
  Future<void> get closed => _closed.future;
  Future<LiveTerminalWindowCloseReason> get outcome => _outcome.future;
  LiveTerminalWindowLaunch get launch => LiveTerminalWindowLaunch(
    port: port,
    sessionId: sessionId,
    capability: _capability,
  );

  Future<SavedWindowPlacement?> capturePlacement() async {
    if (_disposed || !_clientReady) return null;
    return _geometry.capture((message) => _socket?.add(jsonEncode(message)));
  }

  Future<bool> applyPlacement(SavedWindowPlacement value) async {
    if (_disposed || !_clientReady) return false;
    return _geometry.apply((message) => _socket?.add(jsonEncode(message)), value,
    );
  }

  static Future<LiveTerminalBroker> bind({
    required MirroredTerminal terminal,
    required String title,
    VoidCallback? onReady,
    ValueChanged<LiveTerminalWindowCloseReason>? onClosed,
    ValueChanged<SshTransferProtocol>? onOpenFiles,
    SavedWindowPlacement? initialPlacement,
    String? hostId,
    Duration readyTimeout = const Duration(seconds: 30),
  }) async {
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    final broker = LiveTerminalBroker._(
      server,
      terminal,
      title.substring(0, title.length.clamp(0, 256)),
      _nonce(16),
      _nonce(32),
      onReady,
      onClosed,
      onOpenFiles,
      initialPlacement,
      hostId != null && hostId.length <= 128 ? hostId : null,
    );
    server.listen(
      (request) {
        unawaited(
          broker._request(request).catchError((Object _) async {
            try {
              request.response.statusCode = HttpStatus.forbidden;
              await request.response.close();
            } catch (_) {}
          }),
        );
      },
      onError: (_) => unawaited(
        broker.close(reason: LiveTerminalWindowCloseReason.transportLost),
      ),
    );
    broker._timer = Timer(
      readyTimeout,
      () => unawaited(
        broker.close(reason: LiveTerminalWindowCloseReason.startupFailed),
      ),
    );
    return broker;
  }

  Future<void> _request(HttpRequest request) async {
    // Browser origins cannot attach to this endpoint, including localhost web
    // pages. Capability material never appears in URLs, argv, disk or errors.
    final authorization =
        request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final supplied = authorization.startsWith('Bearer ')
        ? authorization.substring(7)
        : '';
    final valid =
        !_disposed &&
        !_claimed &&
        request.method == 'GET' &&
        request.connectionInfo?.remoteAddress.isLoopback == true &&
        request.headers.value(HttpHeaders.hostHeader) == '127.0.0.1:$port' &&
        request.headers.value('origin') == _origin &&
        request.uri.path == '/live/$sessionId' &&
        !request.uri.hasQuery &&
        (request.headers.value('sec-websocket-protocol') ?? '')
            .split(',')
            .map((v) => v.trim())
            .contains(_protocol) &&
        _equalCapability(supplied, _capability) &&
        WebSocketTransformer.isUpgradeRequest(request);
    if (!valid) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    _claimed = true;
    try {
      final socket = await WebSocketTransformer.upgrade(
        request,
        protocolSelector: (_) => _protocol,
        compression: CompressionOptions.compressionOff,
        maxPayloadLength: _maxInputBytes + 1024,
      );
      if (_disposed) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 10);
      // This subscription/snapshot/send block is synchronous. Dart's event
      // loop cannot interleave an SSH write between these operations.
      final feed = _output = TerminalAttachFeed.mirrored(
        terminal,
        onChunk: _sendOutput,
        onDone: () => unawaited(close()),
        onError: (_) => unawaited(
          close(reason: LiveTerminalWindowCloseReason.transportLost),
        ),
      );
      final snapshot = feed.snapshot;
      _lastSent = snapshot.sequence;
      _lastAcknowledged = _lastSent;
      socket.add(
        jsonEncode({
          'type': 'init',
          'title': title,
          'columns': snapshot.columns,
          'rows': snapshot.rows,
          'sequence': _lastSent,
          'truncated': snapshot.truncated,
          'history': snapshot.history,
          'can_open_files': _onOpenFiles != null,
          if (hostId case final hostId?) 'host_id': hostId,
          if (_initialPlacement case final placement?)
            'placement': placement.toJson(),
        }),
      );
      socket.listen(
        _message,
        onDone: () => unawaited(
          close(reason: LiveTerminalWindowCloseReason.transportLost),
        ),
        onError: (_) => unawaited(
          close(reason: LiveTerminalWindowCloseReason.transportLost),
        ),
        cancelOnError: true,
      );
    } catch (_) {
      await close();
    }
  }

  void _sendOutput(MirroredTerminalChunk chunk) {
    if (_disposed || _socket == null) return;
    final encoded = jsonEncode({
      'type': 'output',
      'sequence': chunk.sequence,
      'data': chunk.data,
    });
    final bytes = utf8.encode(encoded).length;
    if (!_backlog.tryAdd(chunk.sequence, bytes)) {
      unawaited(
        close(reason: LiveTerminalWindowCloseReason.transportLost),
      ); // Disconnect a stalled receiver; never block SSH.
      return;
    }
    _lastSent = chunk.sequence;
    _socket!.add(encoded);
  }

  void _message(dynamic message) {
    if (_disposed ||
        message is! String ||
        utf8.encode(message).length > _maxInputBytes + 1024) {
      unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost));
      return;
    }
    if (!_input.countMessage()) {
      unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost));
      return;
    }
    try {
      final data = jsonDecode(message);
      if (data is! Map<String, dynamic>) throw const FormatException();
      switch (data['type']) {
        case 'tab_merge_request':
          if (!_clientReady) throw const FormatException();
          tabMerge.receive(
            data,
            send: (reply) => _socket?.add(jsonEncode(reply)),
            onMerged: () => close(reason: LiveTerminalWindowCloseReason.merged),
          );
        case 'window_geometry_reply':
          if (!_clientReady || !_geometry.receive(data)) throw const FormatException();
        case 'ready':
          if (_clientReady || data['sequence'] != _lastAcknowledged) {
            throw const FormatException();
          }
          _clientReady = true;
          _sshInput = terminal.onOutput;
          _ptyResize = terminal.onResize;
          terminal.onOutput = null;
          terminal.onResize = null;
          _ownsTerminalCallbacks = true;
          _socket?.add(
            jsonEncode({'type': 'owner', 'after_sequence': terminal.sequence}),
          );
          _timer?.cancel();
          if (!_ready.isCompleted) _ready.complete(true);
          _onReady?.call();
        case 'ack':
          final sequence = data['sequence'];
          if (sequence is! int ||
              sequence < _lastAcknowledged ||
              sequence > _lastSent) {
            throw const FormatException();
          }
          _lastAcknowledged = sequence;
          _backlog.acknowledge(sequence);
        case 'input':
          if (!_clientReady || data['data'] is! String) {
            throw const FormatException();
          }
          final input = data['data'] as String;
          final bytes = utf8.encode(input).length;
          if (_input.admit(bytes, commitOverRate: true) !=
              TerminalInputVerdict.accepted) {
            throw const FormatException();
          }
          _sshInput?.call(input);
        case 'resize':
          final columns = data['columns'], rows = data['rows'];
          final width = data['pixel_width'], height = data['pixel_height'];
          if (columns is! int ||
              rows is! int ||
              width is! int ||
              height is! int ||
              columns < 2 ||
              columns > 500 ||
              rows < 1 ||
              rows > 300 ||
              width < 0 ||
              width > 16384 ||
              height < 0 ||
              height > 16384) {
            throw const FormatException();
          }
          terminal.resize(columns, rows, width, height);
          if (_ownsTerminalCallbacks) {
            _ptyResize?.call(columns, rows, width, height);
          }
        case 'open_files':
          if (!_clientReady) throw const FormatException();
          final protocol = switch (data['protocol']) {
            null || 'sftp' => SshTransferProtocol.sftp,
            'scp' => SshTransferProtocol.scp,
            _ => throw const FormatException(),
          };
          _onOpenFiles?.call(protocol);
        case 'close':
          if (!_clientReady) throw const FormatException();
          _socket?.add(jsonEncode({'type': 'close_ack'}));
          unawaited(close(reason: LiveTerminalWindowCloseReason.user));
        default:
          throw const FormatException();
      }
    } catch (_) {
      unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost));
    }
  }

  Future<void> close({
    LiveTerminalWindowCloseReason reason =
        LiveTerminalWindowCloseReason.parentClosed,
  }) async {
    if (_disposed) return _closed.future;
    _geometry.close();
    tabMerge.close();
    _disposed = true;
    _timer?.cancel();
    if (!_ready.isCompleted) _ready.complete(false);
    try {
      await _output?.cancel();
    } catch (_) {}
    try {
      await _socket
          ?.close(WebSocketStatus.normalClosure, 'Terminal window closed.')
          .timeout(const Duration(seconds: 2), onTimeout: () {});
    } catch (_) {}
    if (_ownsTerminalCallbacks) {
      terminal.onOutput ??= _sshInput;
      terminal.onResize ??= _ptyResize;
      _ownsTerminalCallbacks = false;
    }
    try {
      await _server.close(force: true);
    } catch (_) {}
    if (!_closed.isCompleted) _closed.complete();
    if (!_outcome.isCompleted) _outcome.complete(reason);
    try {
      _onClosed?.call(reason);
    } catch (_) {}
  }
}

/// Owns only the Process.start child supplied by the caller. Socket loss never
/// kills it; explicit owner revocation does, even if the socket was lost first.
///
/// A workspace window that shows a moved tab is a whole Atermius window with
/// tabs of its own. Revoking the tab only ends the mirror, on which that
/// window takes the tab off its tab bar: [keepsRunning] says the process is
/// such a window. A process that never got that far (it did not connect for
/// the tab) is ended as before.
class OwnedLiveTerminalChild {
  OwnedLiveTerminalChild({
    required Process process,
    required Future<void> Function() stopBroker,
    required Future<void> Function() onProcessExit,
    this.exitTimeout = const Duration(seconds: 3),
    bool Function()? keepsRunning,
  }) : _process = process,
       _keepsRunning = keepsRunning,
       // Keep the callback private while allowing scoped lifecycle tests.
       // ignore: prefer_initializing_formals
       _stopBroker = stopBroker {
    exited = process.exitCode.then<void>((_) {
      _hasExited = true;
      if (!_released.isCompleted) _released.complete();
      unawaited(onProcessExit().catchError((Object _) {}));
    });
  }
  final Process _process;
  final Future<void> Function() _stopBroker;
  final bool Function()? _keepsRunning;
  final Duration exitTimeout;
  final _released = Completer<void>();
  late final Future<void> exited;

  /// The window no longer shows the session: its process ended, or it is a
  /// workspace window that let go of the tab and goes on without it.
  Future<void> get released => _released.future;
  bool _hasExited = false;
  Future<void>? _closing;
  Future<void> closeOwner() => _closing ??= _closeOwner();
  Future<void> _closeOwner() async {
    try {
      await _stopBroker();
    } finally {
      if (!_hasExited && (_keepsRunning?.call() ?? false)) {
        if (!_released.isCompleted) _released.complete();
      } else {
        if (!_hasExited) _process.kill();
        // A timeout is a failure, never a false report that a plaintext window
        // disappeared. The manager retains its lifetime record until real exit.
        await exited.timeout(exitTimeout);
      }
    }
  }
}

/// Starts a workspace window (the same executable, started like a new
/// window) that shows [terminal] as one of its tabs. The session, its Host
/// and its credentials stay in this process.
Future<LiveTerminalWindowHandle> openLiveTerminalWindow({
  required MirroredTerminal terminal,
  required String title,
  VoidCallback? onReady,
  ValueChanged<LiveTerminalWindowCloseReason>? onClosed,
  ValueChanged<SshTransferProtocol>? onOpenFiles,
  SavedWindowPlacement? initialPlacement,
  String? workspace,
  String? hostId,
  WindowTabReceiver? receiver,
  Duration readyTimeout = const Duration(seconds: 30),
}) async {
  if (!supportsLiveTerminalWindows) {
    throw UnsupportedError('Live terminal windows require a desktop.');
  }
  final broker = await LiveTerminalBroker.bind(
    terminal: terminal,
    title: title,
    onReady: onReady,
    onClosed: receiver == null ? null : onClosed,
    onOpenFiles: onOpenFiles,
    initialPlacement: receiver == null ? initialPlacement : null,
    hostId: hostId,
    readyTimeout: readyTimeout,
  );
  Process? process;
  try {
    if (receiver != null) {
      final accepted = await receiver(WindowTabLaunch(terminal: broker.launch));
      if (!accepted)
        throw StateError('The target window no longer accepts this tab.');
      return LiveTerminalWindowHandle(
        tabMerge: broker.tabMerge,
        capturePlacement: broker.capturePlacement,
        applyPlacement: broker.applyPlacement,
        ready: broker.ready,
        closed: broker.closed,
        outcome: broker.outcome,
        close: broker.close,
        port: broker.port,
        sessionId: broker.sessionId,
      );
    }
    final executable = File(Platform.resolvedExecutable);
    process = await Process.start(
      executable.path,
      liveTerminalWindowArguments(
        port: broker.port,
        sessionId: broker.sessionId,
        workspace: workspace,
      ),
      workingDirectory: executable.parent.path,
      environment: windowLaunchEnvironment(
        Platform.environment,
        capability: {_capabilityEnv: broker.launch.capability},
      ),
      includeParentEnvironment: false,
    );
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final owned = OwnedLiveTerminalChild(
      process: process,
      stopBroker: broker.close,
      onProcessExit: () =>
          broker.close(reason: LiveTerminalWindowCloseReason.transportLost),
      // A window that never connected is not a window the user can see yet.
      keepsRunning: () => broker.claimed,
    );
    final outcome = broker.outcome.then((reason) async {
      // Whatever ended the mirror, the other window is done with this tab
      // (and a process that never became a window is ended).
      try {
        await owned.closeOwner();
      } catch (_) {}
      if (reason == LiveTerminalWindowCloseReason.parentClosed ||
          reason == LiveTerminalWindowCloseReason.startupFailed) {
        // Do not notify the manager that an owner-revoked tab is gone until
        // the mirror to the other window is closed or its OS process
        // actually exited. closeOwner itself remains bounded.
        await owned.released;
      }
      try {
        onClosed?.call(reason);
      } catch (_) {}
      return reason;
    });
    unawaited(
      broker.ready.then((ready) async {
        if (!ready) {
          try {
            await owned.closeOwner();
          } catch (_) {}
        }
      }),
    );
    return LiveTerminalWindowHandle(
      tabMerge: broker.tabMerge,
      capturePlacement: broker.capturePlacement,
      applyPlacement: broker.applyPlacement,
      ready: broker.ready,
      closed: outcome.then<void>((_) {}),
      outcome: outcome,
      processExited: owned.released,
      close: owned.closeOwner,
      port: broker.port,
      sessionId: broker.sessionId,
    );
  } catch (_) {
    process?.kill();
    await broker.close();
    rethrow;
  }
}

class _LiveTerminalClient extends LiveTerminalWindowClient {
  @override
  late final WindowTabMergeClient tabMerge = WindowTabMergeClient(
    (message) => _socket.add(jsonEncode(message)),
  );
  _LiveTerminalClient(this._socket) {
    _subscription = _socket.listen(
      _message,
      onDone: _disconnected,
      onError: (_) => _disconnected(),
      cancelOnError: true,
    );
  }
  final WebSocket _socket;
  final _initialized = Completer<SavedWindowPlacement?>();
  final _closeAcknowledged = Completer<void>();
  final _done = Completer<void>();
  late final StreamSubscription<dynamic> _subscription;

  /// The tab's terminal once the workspace made the tab.
  Terminal? _terminal;

  /// What the session printed before this window asked ([_history]) and
  /// while it was still starting ([_backlog]); both go to the tab's terminal
  /// when it is attached.
  List<String> _history = const [];
  final List<({int sequence, String data})> _backlog = [];
  int _backlogChars = 0;
  int _columns = 80, _rows = 24;
  bool _connected = true,
      _remoteWrite = false,
      _confirmed = false,
      _disposed = false;
  bool _truncated = false;
  bool _canOpenFiles = false;
  bool _ownsReplies = false;
  int _ownershipAfterSequence = 0, _parsingSequence = 0;
  bool _notifierDisposed = false;
  String _title = 'SSH terminal';
  String? _hostId;
  int _sequence = 0;
  Timer? _resizeTimer;
  ({int columns, int rows, int width, int height})? _size;

  // Typed and pasted text on its way to the session, paced (see
  // [_inputBytesPerSecond]).
  final Queue<String> _pendingInput = Queue();
  Timer? _inputTimer;
  DateTime _inputWindow = DateTime.now();
  int _inputWindowBytes = 0, _inputWindowMessages = 0;

  @override
  bool get connected => _connected;
  @override
  String get title => _title;
  @override
  String? get hostId => _hostId;
  @override
  bool get historyTruncated => _truncated;
  @override
  bool get canOpenFiles => _canOpenFiles;
  @override
  Future<void> get done => _done.future;

  void _message(dynamic message) {
    if (message is! String || utf8.encode(message).length > _maxFrameBytes) {
      unawaited(close());
      return;
    }
    try {
      final data = jsonDecode(message);
      if (data is! Map<String, dynamic>) throw const FormatException();
      if (data['type'] == 'init' && !_initialized.isCompleted) {
        final history = data['history'],
            columns = data['columns'],
            rows = data['rows'],
            sequence = data['sequence'],
            hostId = data['host_id'];
        if (history is! List ||
            history.any((chunk) => chunk is! String) ||
            columns is! int ||
            rows is! int ||
            columns < 1 ||
            columns > 500 ||
            rows < 1 ||
            rows > 300 ||
            sequence is! int ||
            sequence < 0 ||
            data['title'] is! String ||
            (hostId != null && (hostId is! String || hostId.length > 128))) {
          throw const FormatException();
        }
        _title = data['title'] as String;
        _hostId = hostId as String?;
        _truncated = data['truncated'] == true;
        _canOpenFiles = data['can_open_files'] == true;
        _sequence = sequence;
        _columns = columns;
        _rows = rows;
        _history = history.cast<String>().toList(growable: false);
        final placement = data['placement'];
        _initialized.complete(
          placement == null
              ? null
              : SavedWindowPlacement.fromJson(
                  Map<String, Object?>.from(placement as Map),
                ),
        );
        notifyListeners();
      } else if (data['type'] == 'tab_merge_reply' && _confirmed) {
        if (!tabMerge.receive(data)) throw const FormatException();
      } else if (data['type'] == 'window_geometry_request' && _confirmed) {
        unawaited(
          handleWindowGeometryRequest(data)
              .then((reply) {
                if (_connected) _socket.add(jsonEncode(reply));
              })
              .catchError((Object _) {
                unawaited(close());
              }),
        );
      } else if (data['type'] == 'owner' && _confirmed) {
        final cutoff = data['after_sequence'];
        if (cutoff is! int || cutoff < _sequence) throw const FormatException();
        _ownershipAfterSequence = cutoff;
        _ownsReplies = true;
      } else if (data['type'] == 'close_ack' && _confirmed) {
        if (!_closeAcknowledged.isCompleted) _closeAcknowledged.complete();
      } else if (data['type'] == 'output' && _initialized.isCompleted) {
        final sequence = data['sequence'], output = data['data'];
        if (sequence is! int ||
            sequence != _sequence + 1 ||
            output is! String) {
          throw const FormatException();
        }
        final terminal = _terminal;
        if (terminal == null) {
          // The workspace is still starting. Keep the output in order and
          // acknowledge it, so a busy session is not taken for a stalled
          // window meanwhile.
          _backlogChars += output.length;
          if (_backlogChars > _maxBacklogChars) throw const FormatException();
          _backlog.add((sequence: sequence, data: output));
        } else {
          _write(terminal, sequence, output);
        }
        _sequence = sequence;
        _socket.add(jsonEncode({'type': 'ack', 'sequence': sequence}));
      } else {
        throw const FormatException();
      }
    } catch (_) {
      unawaited(close());
    }
  }

  /// Output of the session. What the terminal answers while it parses it
  /// (cursor position reports and the like) is only passed on once this
  /// window answers for the session; see [input].
  void _write(Terminal terminal, int sequence, String output) {
    _remoteWrite = true;
    _parsingSequence = sequence;
    try {
      terminal.write(output);
    } finally {
      _remoteWrite = false;
    }
  }

  @override
  void attach(Terminal terminal) {
    if (_terminal != null || _disposed || !_initialized.isCompleted) return;
    _terminal = terminal;
    _remoteWrite = true;
    try {
      terminal.resize(_columns, _rows);
      if (_truncated) terminal.write('\x1bc');
      for (final chunk in _history) {
        terminal.write(chunk);
      }
    } finally {
      _remoteWrite = false;
    }
    _history = const [];
    final backlog = List.of(_backlog);
    _backlog.clear();
    _backlogChars = 0;
    for (final item in backlog) {
      _write(terminal, item.sequence, item.data);
    }
  }

  @override
  void input(String text) {
    if (text.isEmpty ||
        !_connected ||
        !_confirmed ||
        (_remoteWrite &&
            !(_ownsReplies && _parsingSequence > _ownershipAfterSequence))) {
      return;
    }
    for (var start = 0; start < text.length;) {
      var end = (start + _inputPieceChars).clamp(0, text.length);
      // Never split a surrogate pair between two pieces.
      if (end < text.length &&
          end > start + 1 &&
          text.codeUnitAt(end - 1) >= 0xd800 &&
          text.codeUnitAt(end - 1) <= 0xdbff) {
        end--;
      }
      _pendingInput.addLast(text.substring(start, end));
      start = end;
    }
    _sendInput();
  }

  void _sendInput() {
    _inputTimer?.cancel();
    _inputTimer = null;
    while (_connected && _pendingInput.isNotEmpty) {
      final now = DateTime.now();
      if (now.difference(_inputWindow) >= const Duration(milliseconds: 1100)) {
        _inputWindow = now;
        _inputWindowBytes = 0;
        _inputWindowMessages = 0;
      }
      final bytes = utf8EncodedLength(_pendingInput.first);
      if (_inputWindowMessages > 0 &&
          (_inputWindowBytes + bytes > _inputBytesPerSecond ||
              _inputWindowMessages >= 256)) {
        _inputTimer = Timer(
          const Duration(milliseconds: 1100) - now.difference(_inputWindow),
          _sendInput,
        );
        return;
      }
      _inputWindowBytes += bytes;
      _inputWindowMessages++;
      _socket.add(
        jsonEncode({'type': 'input', 'data': _pendingInput.removeFirst()}),
      );
    }
  }

  @override
  void resize(
    int columns,
    int rows, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) {
    if (_remoteWrite || !_connected) return;
    _size = (
      columns: columns.clamp(2, 500),
      rows: rows.clamp(1, 300),
      width: pixelWidth.clamp(0, 16384),
      height: pixelHeight.clamp(0, 16384),
    );
    // Until the session is this window's, its size stays what it was.
    if (!_confirmed) return;
    _resizeTimer?.cancel();
    _resizeTimer = Timer(const Duration(milliseconds: 40), _sendSize);
  }

  void _sendSize() {
    _resizeTimer?.cancel();
    _resizeTimer = null;
    final size = _size;
    if (!_connected || !_confirmed || size == null) return;
    _socket.add(
      jsonEncode({
        'type': 'resize',
        'columns': size.columns,
        'rows': size.rows,
        'pixel_width': size.width,
        'pixel_height': size.height,
      }),
    );
  }

  @override
  void openFiles([SshTransferProtocol protocol = SshTransferProtocol.sftp]) {
    if (_connected && _confirmed && _canOpenFiles) {
      _socket.add(jsonEncode({'type': 'open_files', 'protocol': protocol.name}),
      );
    }
  }

  @override
  void confirmReady() {
    if (_confirmed || !_connected || !_initialized.isCompleted) return;
    _confirmed = true;
    _socket.add(jsonEncode({'type': 'ready', 'sequence': _sequence}));
    // The tab was laid out before it was confirmed: give the session the
    // size it has here.
    _sendSize();
  }

  void _disconnected() {
    if (!_connected) return;
    _connected = false;
    tabMerge.close();
    _resizeTimer?.cancel();
    _inputTimer?.cancel();
    _pendingInput.clear();
    if (!_initialized.isCompleted) {
      _initialized.completeError(
        const SocketException('Terminal window unavailable.'),
      );
    }
    if (!_done.isCompleted) _done.complete();
    if (!_disposed) notifyListeners();
  }

  @override
  Future<void> requestUserClose() async {
    if (_disposed) return;
    if (_connected && _confirmed) {
      _socket.add(jsonEncode({'type': 'close'}));
      try {
        await _closeAcknowledged.future.timeout(
          const Duration(milliseconds: 700),
        );
      } catch (_) {}
    }
    await close();
  }

  @override
  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    _resizeTimer?.cancel();
    _inputTimer?.cancel();
    await _socket.close().timeout(const Duration(seconds: 1), onTimeout: () {});
    await _subscription.cancel();
    _disconnected();
    _history = const [];
    _backlog.clear();
    if (!_notifierDisposed) dispose();
  }

  @override
  void dispose() {
    if (!_notifierDisposed) {
      _notifierDisposed = true;
      super.dispose();
    }
    unawaited(close());
  }
}

/// Connects this window to the tab it was started for and moves the window
/// to where the tab was dropped. The tab's content waits in the client
/// until a workspace attaches a terminal.
Future<LiveTerminalWindowClient> connectLiveTerminalWindow(
  LiveTerminalWindowLaunch launch, {
  Future<void> Function(SavedWindowPlacement placement, bool Function() current,
  )?
  place,
}) async {
  if (!_validId(launch.sessionId) ||
      !_validCapability(launch.capability) ||
      launch.port < 1 ||
      launch.port > 65535) {
    throw const FormatException('Invalid terminal window launch.');
  }
  // Environment proxy settings must never route this local capability or
  // terminal content off-device. The upgraded socket owns its transport.
  final direct = HttpClient()..findProxy = (_) => 'DIRECT';
  late final WebSocket socket;
  var upgraded = false;
  try {
    socket = await WebSocket.connect(
      'ws://127.0.0.1:${launch.port}/live/${launch.sessionId}',
      protocols: [_protocol],
      headers: {
        'Origin': _origin,
        'Authorization': 'Bearer ${launch.capability}',
      },
      compression: CompressionOptions.compressionOff,
      customClient: direct,
      maxPayloadLength: _maxFrameBytes,
    ).timeout(const Duration(seconds: 10));
    upgraded = true;
  } finally {
    direct.close(force: !upgraded);
  }
  final client = _LiveTerminalClient(socket);
  try {
    final placement = await client._initialized.future.timeout(
      const Duration(seconds: 10),
    );
    if (placement != null) {
      if (place != null) {
        await place(placement, () => client.connected);
      } else {
        await WindowGeometry.instance.restorePlacement(
          placement,
          isCurrent: () => client.connected,
        );
      }
    }
    return client;
  } catch (_) {
    await client.close();
    rethrow;
  }
}
