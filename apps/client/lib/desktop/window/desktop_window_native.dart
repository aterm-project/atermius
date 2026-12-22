import '../../platform/window_launch_environment.dart';
import '../../domain/models.dart' show HostProtocol;
import '../../domain/window_placement.dart';
import '../../platform/window_geometry.dart';
import '../../platform/window_geometry_rpc.dart';
import '../../platform/window_tab_merge.dart';
import '../../platform/window_tab_transfer_contract.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../terminal/live_terminal_window_contract.dart';
import '../../terminal/live_terminal_window_native.dart'
    show OwnedLiveTerminalChild, linuxTabWindowsForTesting;
import '../desktop_clipboard_sync.dart';
import '../desktop_frame_feed.dart';
import '../desktop_audio.dart';
import '../desktop_devices.dart';
import '../desktop_session.dart';
import '../direct/connection.dart';
import 'desktop_window_contract.dart';
import '../../l10n/l10n.dart';

// A detached desktop window is a renderer process. The parent keeps the RDP/VNC
// session, Host record and credentials; the child receives framebuffer updates
// and returns input over a capability-guarded loopback WebSocket, using the
// same rules as live terminal windows.
const _origin = 'atermius://desktop-window';
const _protocol = 'atermius-desktop-v1';
const _capabilityEnv = 'ATERMIUS_DESKTOP_WINDOW_CAPABILITY';
// Each input byte can occupy six ASCII bytes in a JSON string (\u0001).
// The session enforces its UTF-8 text limit after decoding the envelope.
const _maxInputBytes = 6 * desktopClipboardMaxBytes + 128;
const _maxOutstandingBytes = 96 * 1024 * 1024;
const _maxOutstandingFrames = 6;
const _frameHeader = 32;
const _maxFrameBytes = 8192 * 4096 * 4 + _frameHeader;
const formatBgra = 0, formatRgba = 1;

bool get supportsDesktopWindows =>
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
  for (var i = 0; i < expected.length; i++) {
    difference |= supplied.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return difference == 0;
}

// A whole desktop that was moved out of a tab is shown by a workspace window
// (started like `--new-window`) as one of its tabs; a monitor window stays a
// renderer of its own. The tab arguments keep the `--desktop-window-` prefix
// the macOS runner passes on, but not the `--desktop-window-port=` one that
// gives a renderer window its own icon and taskbar group on Windows.
const _portArgument = '--desktop-window-port=';
const _sessionArgument = '--desktop-window-session=';
const _tabPortArgument = '--desktop-window-tab-port=';
const _tabSessionArgument = '--desktop-window-tab-session=';
const _tabWorkspaceArgument = '--desktop-window-tab-workspace=';

DesktopWindowLaunch? detectDesktopWindow(
  List<String> arguments, {
  Map<String, String>? environment,
}) {
  List<String> values(String name) => [
    for (final argument in arguments)
      if (argument.startsWith(name)) argument.substring(name.length),
  ];
  final ports = values(_portArgument), sessions = values(_sessionArgument);
  final tabPorts = values(_tabPortArgument);
  final tabSessions = values(_tabSessionArgument);
  final workspaces = values(_tabWorkspaceArgument);
  final renderer = ports.isNotEmpty || sessions.isNotEmpty;
  final tab =
      tabPorts.isNotEmpty || tabSessions.isNotEmpty || workspaces.isNotEmpty;
  if (!renderer && !tab) return null;
  if (renderer == tab ||
      (tab ? tabPorts : ports).length != 1 ||
      (tab ? tabSessions : sessions).length != 1 ||
      workspaces.length > 1) {
    throw const FormatException('Invalid desktop window launch.');
  }
  final port = int.tryParse((tab ? tabPorts : ports).single);
  final sessionId = (tab ? tabSessions : sessions).single;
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
    throw const FormatException('Invalid desktop window launch.');
  }
  return DesktopWindowLaunch(
    port: port,
    sessionId: sessionId,
    capability: capability,
    tab: tab,
    workspace: workspace,
  );
}

/// The arguments the window for [spec] is started with.
List<String> desktopWindowArguments({
  required DesktopWindowSpec spec,
  required int port,
  required String sessionId,
}) => spec.isTab
    ? [
        '--new-window',
        '$_tabPortArgument$port',
        '$_tabSessionArgument$sessionId',
        if (spec.workspace case final workspace?)
          '$_tabWorkspaceArgument$workspace',
      ]
    : ['$_portArgument$port', '$_sessionArgument$sessionId'];

Map<String, Object?>? _rectJson(ui.Rect? r) => r == null
    ? null
    : {
        'x': r.left.round(),
        'y': r.top.round(),
        'width': r.width.round(),
        'height': r.height.round(),
      };

ui.Rect? _rectFrom(Object? v) {
  if (v == null) return null;
  if (v is! Map) throw const FormatException();
  final x = v['x'], y = v['y'], w = v['width'], h = v['height'];
  if (x is! int || y is! int || w is! int || h is! int) {
    throw const FormatException();
  }
  if (w < 1 || h < 1 || w > 32766 || h > 32766 || x.abs() > 32766 || y.abs() > 32766) {
    throw const FormatException();
  }
  return ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble(),
  );
}

Uint8List encodeDesktopFrame({
  required int sequence,
  required int width,
  required int height,
  required int x,
  required int y,
  required int regionWidth,
  required int regionHeight,
  required int format,
  required Uint8List pixels,
}) {
  final out = Uint8List(_frameHeader + pixels.length);
  ByteData.sublistView(out)
    ..setUint32(0, sequence, Endian.little)
    ..setUint32(4, width, Endian.little)
    ..setUint32(8, height, Endian.little)
    ..setUint32(12, x, Endian.little)
    ..setUint32(16, y, Endian.little)
    ..setUint32(20, regionWidth, Endian.little)
    ..setUint32(24, regionHeight, Endian.little)
    ..setUint32(28, format, Endian.little);
  out.setRange(_frameHeader, out.length, pixels);
  return out;
}

/// Parent-side endpoint. It never owns, reconnects, or closes the session.
class DesktopWindowBroker {
  final tabMerge = WindowTabMergeOwner();
  DesktopWindowBroker._(
    this._server,
    this.session,
    this.spec,
    this.sessionId,
    this._capability,
    this._onReady,
  );
  final HttpServer _server;
  final DesktopSession session;
  final DesktopWindowSpec spec;
  final String sessionId, _capability;
  final VoidCallback? _onReady;
  final _geometry = WindowGeometryRpcOwner();
  final _ready = Completer<bool>();
  final _outcome = Completer<LiveTerminalWindowCloseReason>();
  WebSocket? _socket;
  StreamSubscription<DesktopFrame>? _frames;
  bool _claimed = false, _disposed = false, _clientReady = false;

  /// A window connected for the session (whether or not it got to show it).
  bool get claimed => _claimed;
  bool _needFull = false, _snapshotting = false;
  Timer? _timer;

  // Snapshot, frame acks and input validation (shared with remote desktop
  // attach). Input this window has pressed on the shared session is
  // released on every teardown (user close, crash, transport loss,
  // revocation) so a dying child can never leave Ctrl or a mouse button held
  // for the other views.
  late final DesktopFrameFeed _feed = DesktopFrameFeed(
    session,
    maxOutstandingFrames: _maxOutstandingFrames,
    maxOutstandingBytes: _maxOutstandingBytes,
  );
  int get port => _server.port;
  Future<bool> get ready => _ready.future;
  Future<LiveTerminalWindowCloseReason> get outcome => _outcome.future;
  DesktopWindowLaunch get launch => DesktopWindowLaunch(
    port: port,
    sessionId: sessionId,
    capability: _capability,
    tab: spec.isTab,
    workspace: spec.isTab ? spec.workspace : null,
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

  static Future<DesktopWindowBroker> bind({
    required DesktopSession session,
    required DesktopWindowSpec spec,
    VoidCallback? onReady,
    Duration readyTimeout = const Duration(seconds: 30),
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final broker = DesktopWindowBroker._(
      server,
      session,
      spec,
      _nonce(16),
      _nonce(32),
      onReady,
    );
    server.listen(
      (request) => unawaited(
        broker._request(request).catchError((Object _) async {
          try {
            request.response.statusCode = HttpStatus.forbidden;
            await request.response.close();
          } catch (_) {}
        }),
      ),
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
    session.addListener(broker._sessionChanged);
    session.audio.addListener(broker._soundChanged);
    session.devices.addListener(broker._devicesChanged);
    return broker;
  }

  Future<void> _request(HttpRequest request) async {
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
        request.uri.path == '/desktop/$sessionId' &&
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
    final socket = await WebSocketTransformer.upgrade(
      request,
      protocolSelector: (_) => _protocol,
      compression: CompressionOptions.compressionOff,
      maxPayloadLength: _maxInputBytes,
    );
    if (_disposed) {
      await socket.close();
      return;
    }
    _socket = socket;
    socket.pingInterval = const Duration(seconds: 10);
    socket.add(
      jsonEncode({
        'type': 'init',
        'windows_system_cursor': session.useWindowsSystemCursor,
        'title': spec.title.substring(0, spec.title.length.clamp(0, 256)),
        'viewport': _rectJson(spec.viewport),
        'cover': _rectJson(spec.coverMonitor),
        if (spec.hostId case final hostId? when hostId.length <= 128)
          'host_id': hostId,
        // Which of a multi-protocol Host's protocols the desktop uses.
        if (session.protocol case final protocol?)
          'host_protocol': protocol.name,
        if (spec.initialPlacement case final placement?)
          'placement': placement.toJson(),
        'follow': spec.viewport == null && session.followsWindowSize,
      }),
    );
    socket.listen(
      _message,
      onDone: () =>
          unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost)),
      onError: (_) =>
          unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost)),
      cancelOnError: true,
    );
  }

  void _sessionChanged() {
    if (_disposed || !_clientReady) return;
    final clipboard = _feed.clipboardChange();
    if (clipboard != null) {
      _socket?.add(jsonEncode({'type': 'clipboard', 'text': clipboard}));
    }
    _socket?.add(
      jsonEncode({
        'type': 'state',
        'windows_system_cursor': session.useWindowsSystemCursor,
        'state': session.state,
        'error': session.error,
        'follow': spec.viewport == null && session.followsWindowSize,
        // Whether the window may offer local clipboard text on its own.
        'clipboard_sync': session.clipboardSyncActive,
      }),
    );
    if (session.state == 'disconnected') {
      unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost));
    }
  }

  /// The window shows and changes the sound and devices of the session, which
  /// stay with its connection here.
  void _soundChanged() {
    if (_disposed || !_clientReady) return;
    final audio = session.audio;
    _socket?.add(
      jsonEncode({
        'type': 'sound',
        'state': audio.state.name,
        'muted': audio.muted,
        'volume': audio.volume,
      }),
    );
  }

  void _devicesChanged() {
    if (_disposed || !_clientReady) return;
    final devices = session.devices;
    _socket?.add(
      jsonEncode({
        'type': 'devices',
        'live': devices.live,
        'drives': [
          for (final drive in devices.drives)
            {
              'path': drive.path,
              'name': drive.name,
              'mapped': drive.mapped,
              'folder': drive.folder,
            },
        ],
        'usb': [
          for (final device in devices.usb)
            {
              'id': device.id,
              'name': device.name,
              'manufacturer': device.manufacturer,
              'redirected': device.redirected,
              'block': device.block.name,
            },
        ],
      }),
    );
  }

  Future<void> _changeDevice(Future<bool> change, String name) async {
    var done = false;
    try {
      done = await change;
    } catch (_) {}
    if (!done && !_disposed) {
      _socket?.add(
        jsonEncode({
          'type': 'notice',
          'text': currentL10n.desktopDevicesChangeFailed(name),
        }),
      );
    }
  }

  final List<DesktopFrame> _afterSnapshot = [];

  void _send(DesktopFrame frame) {
    if (_disposed || !_clientReady) return;
    if (_snapshotting) {
      // Updates painted after the snapshot was taken follow it, in order.
      if (_afterSnapshot.length < 64) {
        _afterSnapshot.add(frame);
      } else {
        _afterSnapshot.clear();
        _needFull = true;
      }
      return;
    }
    if (_needFull) return; // a full snapshot replaces everything pending
    if (!_feed.hasRoomFor(frame.bgra.length)) {
      // Never block the session for a slow window: skip and resynchronize
      // with one full snapshot once the child catches up.
      _needFull = true;
      return;
    }
    _emit(
      frame.width,
      frame.height,
      frame.x,
      frame.y,
      frame.regionWidth,
      frame.regionHeight,
      formatBgra,
      frame.bgra,
    );
  }

  void _emit(int w, int h, int x, int y, int rw, int rh, int format, Uint8List pixels) {
    final data = encodeDesktopFrame(
      sequence: _feed.nextSequence,
      width: w,
      height: h,
      x: x,
      y: y,
      regionWidth: rw,
      regionHeight: rh,
      format: format,
      pixels: pixels,
    );
    _feed.record(data.length);
    _socket?.add(data);
  }

  Future<void> _sendSnapshot() async {
    if (_snapshotting || _disposed) return;
    final snapshot = _feed.snapshot();
    _snapshotting = true;
    _needFull = false;
    _afterSnapshot.clear();
    try {
      final image = await snapshot;
      if (image == null || _disposed) return;
      _emit(
        image.width,
        image.height,
        0,
        0,
        image.width,
        image.height,
        formatRgba,
        image.rgba,
      );
    } finally {
      _snapshotting = false;
      final queued = List.of(_afterSnapshot);
      _afterSnapshot.clear();
      for (final frame in queued) {
        _send(frame);
      }
      if (_needFull && _feed.outstandingFrames == 0 && !_disposed) {
        unawaited(_sendSnapshot());
      }
    }
  }

  void _message(dynamic message) {
    if (_disposed || message is! String || message.length > _maxInputBytes) {
      unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost));
      return;
    }
    if (!_feed.admitMessage()) {
      unawaited(close(reason: LiveTerminalWindowCloseReason.transportLost));
      return;
    }
    try {
      final data = jsonDecode(message);
      if (data is! Map<String, dynamic>) throw const FormatException();
      switch (data['type']) {
        case 'tab_merge_request':
          if (!_clientReady || !spec.isTab) throw const FormatException();
          tabMerge.receive(
            data,
            send: (reply) => _socket?.add(jsonEncode(reply)),
            onMerged: () => close(reason: LiveTerminalWindowCloseReason.merged),
          );
        case 'window_geometry_reply':
          if (!_clientReady || !_geometry.receive(data)) throw const FormatException();
        case 'ready':
          if (_clientReady) throw const FormatException();
          _clientReady = true;
          _timer?.cancel();
          _frames = session.frameUpdates.listen(_send);
          _needFull = true;
          unawaited(_sendSnapshot());
          _sessionChanged();
          _soundChanged();
          _devicesChanged();
          if (!_ready.isCompleted) _ready.complete(true);
          _onReady?.call();
        case 'ack':
          _feed.acknowledge(data['sequence']);
          if (_needFull && _feed.outstandingFrames == 0) {
            unawaited(_sendSnapshot());
          }
        case 'sound':
          final muted = data['muted'], volume = data['volume'];
          if (!_clientReady || muted is! bool || volume is! num) {
            throw const FormatException();
          }
          final audio = session.audio;
          if (volume.toDouble() != audio.volume) {
            audio.setVolume(volume.toDouble());
          }
          audio.setMuted(muted);
        case 'drive':
          final path = data['path'], on = data['on'];
          if (!_clientReady || on is! bool) throw const FormatException();
          final drive = session.devices.drives
              .where((d) => d.path == path)
              .firstOrNull;
          if (drive != null) {
            unawaited(
              _changeDevice(session.devices.setDrive(drive, on), drive.name),
            );
          }
        case 'usb':
          final id = data['id'], on = data['on'];
          if (!_clientReady || on is! bool) throw const FormatException();
          final device = session.devices.usb
              .where((d) => d.id == id)
              .firstOrNull;
          if (device != null) {
            unawaited(
              _changeDevice(session.devices.setUsb(device, on), device.label),
            );
          }
        case 'key':
          if (!_clientReady) throw const FormatException();
          _feed.key(data['sym'], data['down']);
        case 'mouse':
          if (!_clientReady) throw const FormatException();
          _feed.mouse(data['x'], data['y'], data['buttons']);
        case 'wheel':
          if (!_clientReady) throw const FormatException();
          _feed.wheel(data['x'], data['y'], data['dx'], data['dy']);
        case 'paste':
          if (!_clientReady) throw const FormatException();
          final notice = _feed.paste(data['text']);
          if (notice != null) {
            _socket?.add(jsonEncode({'type': 'notice', 'text': notice}));
          }
        case 'clipboard_offer':
          // Local text the window read on focus. The parent's sync decides
          // (option, secrets, size, already sent), so the session's windows
          // and tab never send the same text twice.
          final text = data['text'];
          if (!_clientReady || text is! String) throw const FormatException();
          unawaited(
            session.clipboardSync.offerLocal(
              text,
              // Shown where the user copied (the window), not in the
              // hidden tab.
              notice: (message) => _socket?.add(
                jsonEncode({'type': 'notice', 'text': message})),
            ),
          );
        case 'size':
          final w = data['width'], h = data['height'];
          if (!_clientReady || w is! int || h is! int) {
            throw const FormatException();
          }
          // Only the whole-desktop window may drive automatic resizing, and
          // only when the Host is in automatic mode.
          if (spec.viewport == null && session.followsWindowSize) {
            session.send(['size', w.clamp(200, 8192), h.clamp(200, 8192)]);
          }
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
    if (_disposed) return;
    _geometry.close();
    tabMerge.close();
    _disposed = true;
    _timer?.cancel();
    _feed.releaseInput();
    session.removeListener(_sessionChanged);
    session.audio.removeListener(_soundChanged);
    session.devices.removeListener(_devicesChanged);
    if (!_ready.isCompleted) _ready.complete(false);
    try {
      await _frames?.cancel();
    } catch (_) {}
    try {
      await _socket
          ?.close(WebSocketStatus.normalClosure, 'Desktop window closed.')
          .timeout(const Duration(seconds: 2), onTimeout: () {});
    } catch (_) {}
    try {
      await _server.close(force: true);
    } catch (_) {}
    _feed.clearOutstanding();
    if (!_outcome.isCompleted) _outcome.complete(reason);
  }
}

typedef DesktopWindowProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments,
      Map<String, String> environment,
    );

Future<Process> _startProcess(
  String executable,
  List<String> arguments,
  Map<String, String> environment,
) => Process.start(
  executable,
  arguments,
  workingDirectory: File(executable).parent.path,
  environment: windowLaunchEnvironment(Platform.environment,capability:environment,
  ),
  includeParentEnvironment: false,
);

Future<LiveTerminalWindowHandle> openDesktopWindow({
  required DesktopSession session,
  required DesktopWindowSpec spec,
  VoidCallback? onReady,
  WindowTabReceiver? receiver,
  Duration readyTimeout = const Duration(seconds: 30),
  @visibleForTesting DesktopWindowProcessStarter? startProcess,
}) async {
  if (!supportsDesktopWindows && startProcess == null) {
    throw UnsupportedError('Desktop windows require the Windows client.');
  }
  final broker = await DesktopWindowBroker.bind(
    session: session,
    spec: receiver == null ? spec : DesktopWindowSpec(
      title: spec.title,
      workspace: spec.workspace,
      hostId: spec.hostId,
    ),
    onReady: onReady,
    readyTimeout: readyTimeout,
  );
  Process? process;
  try {
    if (receiver != null) {
      if (!spec.isTab ||
          !await receiver(WindowTabLaunch(desktop: broker.launch))) {
        throw StateError('The target window no longer accepts this tab.');
      }
      return LiveTerminalWindowHandle(
        tabMerge: broker.tabMerge,
        capturePlacement: broker.capturePlacement,
        applyPlacement: broker.applyPlacement,
        ready: broker.ready,
        closed: broker.outcome.then<void>((_) {}),
        outcome: broker.outcome,
        close: broker.close,
        port: broker.port,
        sessionId: broker.sessionId,
      );
    }
    process = await (startProcess ?? _startProcess)(
      Platform.resolvedExecutable,
      desktopWindowArguments(
        spec: spec,
        port: broker.port,
        sessionId: broker.sessionId,
      ),
      {_capabilityEnv: broker.launch.capability},
    );
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final owned = OwnedLiveTerminalChild(
      process: process,
      stopBroker: broker.close,
      onProcessExit: () =>
          broker.close(reason: LiveTerminalWindowCloseReason.transportLost),
      // A workspace window that showed the desktop as a tab goes on with
      // its other tabs; one that never connected is not a window yet.
      keepsRunning: spec.isTab ? () => broker.claimed : null,
    );
    final outcome = broker.outcome.then((reason) async {
      // A desktop renderer cannot outlive its mirror: on every outcome
      // (including the user's own close and transport loss) make sure the
      // process and its possibly borderless monitor window are gone. The
      // parent session is untouched; only the renderer ends. A workspace
      // window only loses the tab.
      try {
        await owned.closeOwner();
      } catch (_) {}
      await owned.released;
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

/// Child-side session: renders mirrored frames and forwards input. It has no
/// Host, credentials, certificate state or network connection of its own.
class MirroredDesktopSession extends DesktopSession {
  late final tabMerge = WindowTabMergeClient(
    (message) => _socket.add(jsonEncode(message)),
  );
  MirroredDesktopSession._(this._socket) {
    audio.addListener(_soundChosen);
  }
  final WebSocket _socket;
  bool _applyingSound = false;

  /// Mute and volume picked in this window go to the session's own window.
  void _soundChosen() {
    if (_applyingSound || _disposedSocket || !_confirmed) return;
    _socket.add(
      jsonEncode({
        'type': 'sound',
        'muted': audio.muted,
        'volume': audio.volume,
      }),
    );
  }

  void _applySound(Map<String, dynamic> data) {
    final state = DesktopSoundState.values.byName(data['state'] as String);
    _applyingSound = true;
    try {
      audio.setVolume((data['volume'] as num).toDouble());
      audio.setMuted(data['muted'] as bool);
      audio.state = state;
    } finally {
      _applyingSound = false;
    }
  }

  void _applyDevices(Map<String, dynamic> data) {
    devices.handler = data['live'] == true ? _deviceHandler : null;
    if (!devices.live) return;
    devices.publish(
      drives: [
        for (final d in (data['drives'] as List).cast<Map<String, dynamic>>())
          DesktopDrive(
            path: d['path'] as String,
            name: d['name'] as String,
            mapped: d['mapped'] as bool,
            folder: d['folder'] as bool,
          ),
      ],
      usb: [
        for (final d in (data['usb'] as List).cast<Map<String, dynamic>>())
          DesktopUsbDevice(
            id: d['id'] as String,
            name: d['name'] as String,
            manufacturer: d['manufacturer'] as String,
            redirected: d['redirected'] as bool,
            block: DesktopUsbBlock.values.byName(d['block'] as String),
          ),
      ],
    );
  }

  late final _deviceHandler = _MirrorDeviceHandler(this);

  bool _ask(Map<String, Object> message) {
    if (_disposedSocket || !_confirmed) return false;
    _socket.add(jsonEncode(message));
    return true;
  }
  final _initialized = Completer<SavedWindowPlacement?>();
  final _closeAck = Completer<void>();
  late final StreamSubscription<dynamic> _subscription;
  final _done = Completer<void>();
  String title = 'Remote desktop';

  /// The saved Host the desktop belongs to in the window it came from; only
  /// used to show the tab like that Host's other tabs.
  String? hostId;

  /// The protocol of [hostId] the desktop uses (RDP or VNC), when known.
  HostProtocol? hostProtocol;

  /// Completes when the mirror ended, whoever ended it.
  Future<void> get done => _done.future;
  ui.Rect? viewport, coverMonitor;
  bool _follow = false, _confirmed = false, _disposedSocket = false;
  bool _tab = false, _userClosing = false;
  bool _painting = false, _clipboardSync = false;
  final List<Uint8List> _queue = [];

  @override
  bool get followsWindowSize => _follow && viewport == null;

  @override
  bool get clipboardSyncActive =>
      _clipboardSync && _confirmed && !_disposedSocket && state == 'connected';

  /// The parent writes remote text to this device's clipboard.
  @override
  bool get writesLocalClipboard => false;

  /// The parent's sync decides about secrets ([offerClipboardText] goes
  /// through its offerLocal). This process never copies one and must not
  /// take or clear the parent's "a secret was copied" marker.
  @override
  bool Function(String text)? get clipboardSecretCheck => (_) => false;

  @override
  void offerClipboardText(String text) {
    if (utf8.encode(text).length > desktopClipboardMaxBytes) {
      throw FormatException(currentL10n.clipboardIsLimitedTo64Kib);
    }
    if (!_disposedSocket && _confirmed) {
      _socket.add(jsonEncode({'type': 'clipboard_offer', 'text': text}));
    }
  }

  void confirmReady() {
    if (_confirmed || _disposedSocket) return;
    _confirmed = true;
    _socket.add(jsonEncode({'type': 'ready'}));
  }

  void _message(dynamic message) {
    try {
      if (message is List<int>) {
        if (!_confirmed || message.length < _frameHeader || message.length > _maxFrameBytes) {
          throw const FormatException();
        }
        _queue.add(message is Uint8List ? message : Uint8List.fromList(message),
        );
        unawaited(_drain());
        return;
      }
      if (message is! String) throw const FormatException();
      final data = jsonDecode(message);
      if (data is! Map<String, dynamic>) throw const FormatException();
      if (data['type'] == 'init' || data['type'] == 'state') {
        _follow = data['follow'] == true;
        useWindowsSystemCursor = data['windows_system_cursor'] == true;
      }
      switch (data['type']) {
        case 'tab_merge_reply':
          if (!_confirmed || !tabMerge.receive(data))
            throw const FormatException();
        case 'window_geometry_request':
          if (!_confirmed || _disposedSocket) throw const FormatException();
          unawaited(handleWindowGeometryRequest(data).then((reply) {
            if (!_disposedSocket) _socket.add(jsonEncode(reply));
          }).catchError((Object _) { unawaited(_shutdown()); }),
          );
        case 'init':
          if (_initialized.isCompleted || data['title'] is! String) {
            throw const FormatException();
          }
          title = data['title'] as String;
          final host = data['host_id'];
          if (host != null && (host is! String || host.length > 128)) {
            throw const FormatException();
          }
          hostId = host as String?;
          final protocol = data['host_protocol'];
          hostProtocol = HostProtocol.values
              .where((value) => value.name == protocol && !value.isTerminal)
              .firstOrNull;
          viewport = _rectFrom(data['viewport']);
          coverMonitor = _rectFrom(data['cover']);
          final placement = data['placement'];
          _initialized.complete(
            placement == null
                ? null
                : SavedWindowPlacement.fromJson(
                    Map<String, Object?>.from(placement as Map),
                  ),
          );
        case 'state':
          final s = data['state'];
          if (s is! String) throw const FormatException();
          _clipboardSync = data['clipboard_sync'] == true;
          error = data['error'] as String?;
          if (s == 'disconnected') state = 'disconnected';
          notifyListeners();
        case 'sound':
          _applySound(data);
        case 'devices':
          _applyDevices(data);
        case 'clipboard':
          final text = data['text'];
          if (text is! String) throw const FormatException();
          // The parent handles the system clipboard for every window.
          display.clipboard = text;
        case 'notice':
          final text = data['text'];
          if (text is String) onNotice?.call(text);
        case 'close_ack':
          if (!_closeAck.isCompleted) _closeAck.complete();
        default:
          throw const FormatException();
      }
    } catch (_) {
      unawaited(_shutdown());
    }
  }

  Future<void> _drain() async {
    if (_painting) return;
    _painting = true;
    try {
      while (_queue.isNotEmpty && !_disposedSocket) {
        final bytes = _queue.removeAt(0);
        final h = ByteData.sublistView(bytes, 0, _frameHeader);
        final sequence = h.getUint32(0, Endian.little);
        final w = h.getUint32(4, Endian.little), height = h.getUint32(8, Endian.little);
        final x = h.getUint32(12, Endian.little), y = h.getUint32(16, Endian.little);
        final rw = h.getUint32(20, Endian.little), rh = h.getUint32(24, Endian.little);
        final format = h.getUint32(28, Endian.little);
        if ((format != formatBgra && format != formatRgba) ||
            rw * rh * 4 != bytes.length - _frameHeader) {
          throw const FormatException();
        }
        final pixels = Uint8List.sublistView(bytes, _frameHeader);
        if (format == formatRgba) {
          // display.frame expects BGRA; swap R and B in place.
          for (var i = 0; i < pixels.length; i += 4) {
            final r = pixels[i];
            pixels[i] = pixels[i + 2];
            pixels[i + 2] = r;
          }
        }
        await display.frame(
          w,
          height,
          pixels,
          x: x,
          y: y,
          regionWidth: rw,
          regionHeight: rh,
        );
        if (state != 'connected') {
          state = 'connected';
          notifyListeners();
        }
        if (!_disposedSocket) {
          _socket.add(jsonEncode({'type': 'ack', 'sequence': sequence}));
        }
      }
    } catch (_) {
      unawaited(_shutdown());
    } finally {
      _painting = false;
    }
  }

  @override
  void send(List<Object> values) {
    if (_disposedSocket || !_confirmed) return;
    switch (values[0]) {
      case 'key':
        _socket.add(jsonEncode({'type': 'key', 'sym': values[1], 'down': values[2]}),
        );
      case 'mouse':
        _socket.add(
          jsonEncode({
            'type': 'mouse',
            'x': values[1],
            'y': values[2],
            'buttons': values[3],
          }),
        );
      case 'wheel':
        _socket.add(
          jsonEncode({
            'type': 'wheel',
            'x': values[1],
            'y': values[2],
            'dx': values[3],
            'dy': values[4],
          }),
        );
      case 'size':
        _socket.add(jsonEncode({'type': 'size', 'width': values[1], 'height': values[2]}),
        );
    }
  }

  @override
  void paste(String text, {bool automatic = false}) {
    if (utf8.encode(text).length > desktopClipboardMaxBytes) {
      throw FormatException(currentL10n.clipboardIsLimitedTo64Kib);
    }
    if (!_disposedSocket && _confirmed) {
      _socket.add(jsonEncode({'type': 'paste', 'text': text}));
      clipboardSync.sent(text);
    }
  }

  Future<void> requestUserClose() async {
    if (_disposedSocket || _userClosing) return;
    _userClosing = true;
    if (_confirmed) {
      _socket.add(jsonEncode({'type': 'close'}));
      try {
        await _closeAck.future.timeout(const Duration(milliseconds: 700));
      } catch (_) {}
    }
    await _shutdown();
  }

  /// A monitor window only stops rendering. As a tab of a workspace window,
  /// closing the tab ends the desktop in the window it came from, like
  /// closing the tab there would.
  @override
  Future<void> close() =>
      _tab && _confirmed ? requestUserClose() : _shutdown();

  Future<void> _shutdown() async {
    if (_disposedSocket) return;
    _disposedSocket = true;
    tabMerge.close();
    if (identical(_activeDesktopClient, this)) _activeDesktopClient = null;
    _queue.clear();
    try {
      await _socket.close().timeout(const Duration(seconds: 1), onTimeout: () {},
      );
    } catch (_) {}
    await _subscription.cancel();
    if (!_initialized.isCompleted) {
      _initialized.completeError(const SocketException('Desktop window unavailable.'),
      );
    }
    if (!_done.isCompleted) _done.complete();
    if (state != 'disconnected') {
      state = 'disconnected';
      error ??= currentL10n.theRemoteDesktopInTheMain;
      notifyListeners();
    }
  }
}

/// Asks the session's own window; it answers with the new lists, or with a
/// notice when it could not.
class _MirrorDeviceHandler implements DesktopDeviceHandler {
  _MirrorDeviceHandler(this._session);
  final MirroredDesktopSession _session;

  @override
  Future<bool> setDrive(DesktopDrive drive, bool mapped) async =>
      _session._ask({'type': 'drive', 'path': drive.path, 'on': mapped});

  @override
  Future<bool> setUsb(DesktopUsbDevice device, bool redirected) async =>
      _session._ask({'type': 'usb', 'id': device.id, 'on': redirected});

  @override
  Future<void> refresh() async {}
}

MirroredDesktopSession? _activeDesktopClient;

/// Close-guard hook for the child process (mirrors terminal windows).
Future<void> closeDesktopWindowClient() async {
  final client = _activeDesktopClient;
  _activeDesktopClient = null;
  try {
    await client?.requestUserClose().timeout(
      const Duration(seconds: 3),
      onTimeout: () {},
    );
  } catch (_) {}
}

Future<MirroredDesktopSession> connectDesktopWindow(
  DesktopWindowLaunch launch, {
  Future<void> Function(SavedWindowPlacement placement, bool Function() current,
  )?
  place,
}) async {
  if (!_validId(launch.sessionId) ||
      !_validCapability(launch.capability) ||
      launch.port < 1 ||
      launch.port > 65535) {
    throw const FormatException('Invalid desktop window launch.');
  }
  final direct = HttpClient()..findProxy = (_) => 'DIRECT';
  late final WebSocket socket;
  var upgraded = false;
  try {
    socket = await WebSocket.connect(
      'ws://127.0.0.1:${launch.port}/desktop/${launch.sessionId}',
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
  final client = MirroredDesktopSession._(socket).._tab = launch.tab;
  client._subscription = socket.listen(
    client._message,
    onDone: () => unawaited(client._shutdown()),
    onError: (_) => unawaited(client._shutdown()),
    cancelOnError: true,
  );
  try {
    final placement = await client._initialized.future.timeout(
      const Duration(seconds: 10),
    );
    if (placement != null) {
      if (place != null) {
        await place(placement, () => !client._disposedSocket);
      } else {
        await WindowGeometry.instance.restorePlacement(
          placement,
          isCurrent: () => !client._disposedSocket,
        );
      }
    }
    // A monitor window closes its mirror from the close guard. A tab of a
    // workspace window is closed like any other tab.
    if (!launch.tab) _activeDesktopClient = client;
    return client;
  } catch (_) {
    await client._shutdown();
    rethrow;
  }
}
