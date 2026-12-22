import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../desktop_audio.dart';
import '../desktop_wheel.dart';
import '../rdp_features.dart';
import '../rdp_acceleration.dart';
import '../rdp_storage.dart';
import '../rdp_storage_io.dart';
import '../rdp_file_clipboard.dart';
import 'connection.dart';
import 'rdp_audio.dart';
import 'rdp_file_transfer_io.dart';
import 'rdp_graphics.dart';
import 'rdp_pump.dart';
import '../../l10n/l10n.dart';

// Windows packages ship the engine beside the executable. Android APKs, macOS
// app bundles and iOS frameworks ship their native FreeRDP engine in the app's
// packaged library directory and are detected by loading it. Other native
// platforms retain their existing gateway path until their own engine
// packaging is enabled.
bool get bundledRdpAvailable =>
    Platform.isWindows ||
    Platform.environment.containsKey('ATERMIUS_RDP_LIBRARY') ||
    ((Platform.isAndroid || Platform.isMacOS || Platform.isIOS) &&
        _nativeEngineLoads);

bool? _nativeEngine;
bool get _nativeEngineLoads => _nativeEngine ??= () {
  try {
    final library = DynamicLibrary.open(_libraryPath);
    // Packaged mobile/Apple engines set an app-private HOME before FreeRDP starts.
    return library.providesSymbol('aterm_rdp_create_ex') &&
        library.providesSymbol('aterm_rdp_set_home');
  } catch (_) {
    return false;
  }
}();

/// App-private directory used as the engine's HOME/XDG_CONFIG_HOME on Android,
/// iOS and macOS so FreeRDP never relies on ambient process environment state.
Future<String> _engineHome() async {
  final directory = Directory(
    path.join((await getApplicationSupportDirectory()).path, 'rdp-engine'),
  );
  await directory.create(recursive: true);
  return directory.path;
}

String get _libraryPath =>
    Platform.environment['ATERMIUS_RDP_LIBRARY'] ??
    (Platform.isWindows
        ? path.join(
            path.dirname(Platform.resolvedExecutable),
            'atermius_rdp.dll',
          )
        : Platform.isMacOS
        ? path.normalize(
            path.join(
              path.dirname(Platform.resolvedExecutable),
              '..',
              'Frameworks',
              'libatermius_rdp.dylib',
            ),
          )
        : Platform.isIOS
        ? 'atermius_rdp.framework/atermius_rdp'
        : 'libatermius_rdp.so');

RdpFeatures? _features;

/// Capabilities of the installed engine; [RdpFeatures.none] for an engine that
/// predates per-Host options or when no engine is installed.
RdpFeatures rdpEngineFeatures() {
  if (_features != null) return _features!;
  if (!bundledRdpAvailable) return _features = RdpFeatures.none;
  try {
    final library = DynamicLibrary.open(_libraryPath);
    if (!library.providesSymbol('aterm_rdp_features') ||
        !library.providesSymbol('aterm_rdp_create_ex')) {
      return _features = RdpFeatures.none;
    }
    final read = library.lookupFunction<Uint32 Function(), int Function()>(
      'aterm_rdp_features',
    );
    return _features = RdpFeatures(read());
  } catch (_) {
    return _features = RdpFeatures.none;
  }
}

const _textureChannel = MethodChannel('atermius/rdp_texture');

typedef _PresentTexture = int Function(
  int,
  Pointer<Void>,
  Pointer<Uint8>,
  Pointer<Uint32>,
);

_PresentTexture? _loadTexturePresenter() {
  if (!Platform.isWindows) return null;
  final process = DynamicLibrary.executable();
  if (!process.providesSymbol('aterm_rdp_texture_present')) return null;
  return process.lookupFunction<
    Int32 Function(Int64, Pointer<Void>, Pointer<Uint8>, Pointer<Uint32>),
    _PresentTexture
  >('aterm_rdp_texture_present');
}

class RdpConnection
    implements DirectDesktopConnection, DesktopDeviceConnection {
  RdpConnection._();
  final _events = StreamController<DesktopEvent>();
  final _messages = ReceivePort();
  final _done = Completer<void>();
  SendPort? _commands;
  bool _closed = false;

  /// The last `['audioGain', 0..1000]` sent, also before the worker runs.
  int _audioGain = RdpAudioLink.full;
  int? _textureId;
  @override
  Stream<DesktopEvent> get events => _events.stream;

  /// [config] is the `aterm_rdp_create_ex` text from
  /// `RdpSettings.toNativeConfig`; empty uses the original engine defaults.
  static RdpConnection connect(
    String host,
    int port,
    String username,
    String password,
    String pin, {
    String config = '',
  }) {
    final connection = RdpConnection._();
    connection._messages.listen(connection._message);
    final library = _libraryPath;
    unawaited(() async {
      try {
        await validateRdpDriveConfig(config);
        final home = (Platform.isAndroid || Platform.isIOS || Platform.isMacOS)
            ? await _engineHome()
            : '';
        if (connection._closed) {
          connection._message(null);
          return;
        }
        List<int>? texture;
        final options = rdpGraphicsOptions(
          Platform.environment,
          isWindows: Platform.isWindows,
          enabled: RdpAcceleration.instance.active,
        );
        if (options.texture != null) {
          try {
            if (_loadTexturePresenter() != null) {
              texture = await _textureChannel.invokeListMethod<int>('create');
              connection._textureId = texture?.firstOrNull;
            }
          } on PlatformException catch (error) {
            developer.log('Texture registration failed', error: error);
          } on MissingPluginException {
            // A standalone engine or an older runner still uses BGRA images.
          }
        }
        if (connection._closed) {
          connection._message(null);
          return;
        }
        await Isolate.spawn(
          _rdpWorker,
          [
            connection._messages.sendPort,
            library,
            host,
            port,
            username,
            password,
            pin,
            config,
            home,
            texture,
            options.texture,
            options.graphics,
            connection._audioGain,
          ],
          onExit: connection._messages.sendPort,
          errorsAreFatal: true,
        );
      } catch (error) {
        if (!connection._closed) {
          connection._events.addError(
            StateError(
              error is RdpStorageException
                  ? error.message
                  : currentL10n.couldntStartTheRdpEngineCheck,
            ),
          );
        }
        connection._message(null);
      }
    }());
    return connection;
  }

  void _disposeTexture() {
    final id = _textureId;
    _textureId = null;
    if (id != null) {
      unawaited(
        _textureChannel
            .invokeMethod<void>('dispose', id)
            .catchError(
              (Object error) =>
                  developer.log('Texture teardown failed', error: error),
            ),
      );
    }
  }

  void _message(dynamic value) {
    if (value is SendPort) {
      _commands = value;
      if (_closed) _commands!.send(['close']);
      // A change between the start of the worker and now.
      value.send(['audioGain', _audioGain]);
      return;
    }
    if (value == null) {
      _endDeviceRequests();
      _messages.close();
      _disposeTexture();
      if (!_done.isCompleted) _done.complete();
      unawaited(_events.close());
      return;
    }
    if (_closed) return;
    final message = value as List;
    switch (message[0]) {
      case 'device':
        _deviceRequests
            .remove(message[1] as int)
            ?.complete(message[2] as bool);
      case 'ready':
        _events.add(DesktopReady());
      case 'system':
        final packed = message[1] as int;
        _events.add(
          DesktopServerSystem(
            packed >> 24 & 0xff,
            packed >> 16 & 0xff,
            packed & 0xffff,
          ),
        );
      case 'frame':
        if (message[8] == null) _disposeTexture();
        _events.add(
          DesktopFrame(
            message[1] as int,
            message[2] as int,
            (message[7] as TransferableTypedData).materialize().asUint8List(),
            textureId: message[8] as int?,
            x: message[3] as int,
            y: message[4] as int,
            regionWidth: message[5] as int,
            regionHeight: message[6] as int,
            onConsumed: () => _commands?.send(['frameAck']),
          ),
        );
      case 'touchSupport':
        _events.add(DesktopTouchSupport(message[1] as bool));
      case 'clipboard':
        _events.add(DesktopClipboard(message[1] as String));
      case 'pasteRefused':
        _events.add(DesktopClipboardRefused());
      case 'cursor':
        _events.add(
          DesktopCursor(
            DesktopCursorKind.values[message[1] as int],
            width: message[2] as int,
            height: message[3] as int,
            hotX: message[4] as int,
            hotY: message[5] as int,
            bgra: (message[6] as TransferableTypedData?)
                ?.materialize()
                .asUint8List(),
          ),
        );
      case 'pointerPosition':
        _events.add(
          DesktopPointerPosition(message[1] as int, message[2] as int),
        );
      case 'remoteFiles':
        _events.add(
          DesktopRemoteFiles(
            (message[1] as List).cast<String>(),
            message[2] as int,
            message[3] as int,
          ),
        );
      case 'transfer':
        _events.add(
          DesktopFileTransfer(
            done: message[1] as int,
            total: message[2] as int,
            bytes: message[3] as int,
            savedPaths: (message[4] as List?)?.cast<String>(),
            error: message[5] as String?,
          ),
        );
      case 'resizeStatus':
        _events.add(
          DesktopResizeStatus(
            serverResize: message[1] as bool,
            result: message[2] == null
                ? null
                : DesktopResizeResult.values.byName(message[2] as String),
          ),
        );
      case 'audioState':
        _events.add(
          DesktopAudioState(DesktopSoundState.values[message[1] as int]),
        );
      case 'notice':
        _events.add(DesktopNotice(message[1] as String));
      case 'certificate':
        _events.addError(RdpCertificateException(message[1] as String));
      case 'error':
        _events.addError(StateError(message[1] as String));
    }
  }

  @override
  void send(List<Object> command) {
    if (command case ['audioGain', final int gain]) _audioGain = gain;
    if (!_closed) _commands?.send(command);
  }

  final _deviceRequests = <int, Completer<bool>>{};
  int _deviceRequest = 0;

  Future<bool> _device(String operation, List<Object> values) {
    if (_closed || _commands == null) return Future.value(false);
    final id = ++_deviceRequest;
    final result = _deviceRequests[id] = Completer<bool>();
    send(['device', id, operation, ...values]);
    return result.future;
  }

  void _endDeviceRequests() {
    for (final request in _deviceRequests.values) {
      request.complete(false);
    }
    _deviceRequests.clear();
  }

  @override
  Future<bool> addDrive(String name, String path) =>
      _device('driveAdd', [name, path]);
  @override
  Future<bool> removeDrive(String name) => _device('driveRemove', [name]);
  @override
  Future<bool> addUsb(int vendor, int product, int fd) =>
      _device('usbAdd', [vendor, product, fd]);
  @override
  Future<bool> removeUsb(int vendor, int product) =>
      _device('usbRemove', [vendor, product]);

  @override
  void paste(String text) {
    if (utf8.encode(text).length > 65536) {
      throw FormatException(currentL10n.clipboardIsLimitedTo64Kib);
    }
    send(['paste', text]);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _endDeviceRequests();
    _commands?.send(['close']);
    // The worker owns native memory and will disconnect/free before exiting.
    // Do not kill it mid-FFI and orphan native networking threads.
    await _done.future.timeout(const Duration(seconds: 2), onTimeout: () {});
  }
}

/// Applies a `['wheel', x, y, dx, dy]` command (see [DesktopWheelUnits]) to
/// an RDP engine. [wheel] is the engine's high-resolution `aterm_rdp_wheel`,
/// null in an installed engine older than that export: such an engine gets
/// whole notches through the wheel bits of `aterm_rdp_mouse` ([mouse], with
/// the [buttons] held), counted by [notches]. Those bits are vertical only,
/// so [notches] must be built with `horizontal: false`.
void rdpWheel(
  List<dynamic> command, {
  required void Function(int x, int y, int dx, int dy)? wheel,
  required void Function(int x, int y, int buttons) mouse,
  required DesktopWheelNotches notches,
  required int buttons,
}) {
  final x = command[1] as int, y = command[2] as int;
  final dx = command[3] as int, dy = command[4] as int;
  if (wheel != null) {
    if (dx != 0 || dy != 0) wheel(x, y, dx, dy);
    return;
  }
  for (final bit in notches.add(dx, dy)) {
    // The engine treats wheel bits as momentary; no release packet follows.
    mouse(x, y, buttons | bit);
  }
}

const _eventFileRequest = 1, _eventFileData = 2;
const _eventBufferBytes = 8 * 1024 * 1024 + 64;
const _graphicsInfoWords = 14;

void _rdpWorker(List<dynamic> args) {
  final output = args[0] as SendPort;
  final commands = ReceivePort();
  output.send(commands.sendPort);
  _RdpNative? api;
  Pointer<Void> handle = nullptr;
  Timer? timer;
  bool closed = false, framePending = false;
  int revision = -1, clipboardRevision = 0, filesRevision = 0;
  int lastWidth = -1, lastHeight = -1;
  // Framebuffer changes the main isolate has not received yet, and the time
  // since the last BGRA frame (rate-limited while a texture shows the desktop).
  final dirty = RdpDirtyRegion();
  final packer = RdpBgraPacker();
  Stopwatch? sinceBgra;
  int cursorRevision = -1, pointerRevision = 0;
  bool canResize = false;
  bool? canTouch;
  // For engines without aterm_rdp_wheel ([rdpWheel]): the buttons held, and
  // wheel units counted into the vertical notches aterm_rdp_mouse can send.
  int buttons = 0;
  final wheelNotches = DesktopWheelNotches(horizontal: false);
  Pointer<Uint32> info = nullptr, clipRevision = nullptr, eventHeader = nullptr;
  Pointer<Uint32> pointerInfo = nullptr;
  Pointer<Uint32> graphicsInfo = nullptr;
  Pointer<Uint8> clipBuffer = nullptr, eventBuffer = nullptr;
  LocalFileOffer? offer;
  List<ClipboardFileEntry> remoteFiles = const [];
  RemoteFileDownload? download;
  void close() {
    if (closed) return;
    closed = true;
    timer?.cancel();
    commands.close();
    download?.cancel();
    offer?.close();
    if (handle != nullptr) api!.free(handle);
    args.fillRange(2, args.length, '');
    for (final pointer in [
      info,
      clipRevision,
      eventHeader,
      pointerInfo,
      graphicsInfo,
    ]) {
      if (pointer != nullptr) calloc.free(pointer);
    }
    for (final pointer in [clipBuffer, eventBuffer]) {
      if (pointer != nullptr) calloc.free(pointer);
    }
  }

  void withBytes(Uint8List bytes, void Function(Pointer<Uint8>) use) {
    final native = calloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    try {
      native.asTypedList(bytes.length).setAll(0, bytes);
      use(native);
    } finally {
      native.asTypedList(bytes.length).fillRange(0, bytes.length, 0);
      calloc.free(native);
    }
  }

  Pointer<Void> createHandle(String config) {
    final native = api!;
    if (config.isNotEmpty && native.createEx == null) {
      throw StateError(currentL10n.theRdpEngineIsTooOld);
    }
    final strings = [
      args[2],
      args[4],
      args[5],
      args[6],
      config,
    ].map((value) => (value as String).toNativeUtf8()).toList();
    try {
      return config.isEmpty
          ? native.create(
              strings[0],
              args[3] as int,
              strings[1],
              strings[2],
              strings[3],
            )
          : native.createEx!(
              strings[0],
              args[3] as int,
              strings[1],
              strings[2],
              strings[3],
              strings[4],
            );
    } finally {
      for (final string in strings) {
        string
            .cast<Uint8>()
            .asTypedList(string.length)
            .fillRange(0, string.length, 0);
        calloc.free(string);
      }
    }
  }

  bool reportGraphics({bool retryCheck = false}) {
    final read = api?.graphics;
    if (read == null ||
        graphicsInfo == nullptr ||
        read(handle, graphicsInfo, _graphicsInfoWords) != _graphicsInfoWords) {
      return false;
    }
    String hex(int word) => '0x${graphicsInfo[word].toRadixString(16)}';
    const backends = ['none', 'mf-software', 'mf-dxva', 'mf-dxgi-unconfirmed'];
    final backend = graphicsInfo[5];
    developer.log(
      'requested=${graphicsInfo[0]} advertised=${graphicsInfo[1]} '
      'caps=${hex(2)} flags=${hex(3)} codec=${hex(4)} '
      'decoder=${backend < backends.length ? backends[backend] : backend} '
      'hardwareSamples=${graphicsInfo[6]} softwareSamples=${graphicsInfo[7]} '
      'otherGpuSamples=${graphicsInfo[8]} outputPath=${graphicsInfo[9]} '
      'mfError=${hex(10)} d3dSetupError=${hex(11)} '
      'graphicsFailure=${hex(12)} frameRevision=${graphicsInfo[13]}',
      name: 'atermius.rdp.graphics',
    );
    return graphicsInfo[retryCheck ? 12 : 1] != 0;
  }

  try {
    api = _RdpNative(DynamicLibrary.open(args[1] as String));
    final config = args[7] as String;
    final home = args[8] as String;
    final texture = args[9] as List<int>?;
    final textureMode = args[10] as String?;
    final presenter = texture == null ? null : _loadTexturePresenter();
    int? textureId = texture?.first;
    int reportedPath = -1;
    if (home.isNotEmpty) {
      final setHome = api.setHome;
      final native = home.toNativeUtf8();
      try {
        if (setHome == null || setHome(native) != 1) {
          throw StateError(currentL10n.couldntStartTheRdpEngineCheck);
        }
      } finally {
        calloc.free(native);
      }
    }
    final graphics = args[11] as String?;
    final requested = api.graphics != null && graphics != null;
    final baseConfig = config.isEmpty
        ? 'version=1\naudio=2\nclipboard=1\n'
        : config;
    handle = createHandle(
      requested ? '$baseConfig\ngraphics=$graphics\n' : config,
    );
    if (handle == nullptr) {
      throw StateError(currentL10n.theRdpConfigurationIsInvalidOr);
    }
    // The closures read [handle] when called: retryLegacy replaces it.
    final setGain = api.setAudioGain, readAudio = api.audioState;
    final sound = RdpAudioLink(
      setGain: setGain == null ? null : (gain) => setGain(handle, gain),
      readState: readAudio == null ? null : () => readAudio(handle),
      gain: args[12] as int,
    )..attach();
    if (textureMode == 'dxva' && texture != null) {
      api.enableTexture?.call(handle, texture[1]);
    }
    if (requested) graphicsInfo = calloc<Uint32>(_graphicsInfoWords);
    var canRetryGraphics = requested && reportGraphics();
    if (!canRetryGraphics) args.fillRange(2, args.length, '');

    bool retryLegacy() {
      if (!canRetryGraphics || !reportGraphics(retryCheck: true)) return false;
      canRetryGraphics = false;
      api!.free(handle);
      handle = nullptr;
      try {
        handle = createHandle('$baseConfig\ngraphics=legacy\n');
        if (handle != nullptr) sound.attach();
        return handle != nullptr && api.connect(handle) == 1;
      } finally {
        args.fillRange(2, args.length, '');
      }
    }

    if (api.connect(handle) != 1 && !retryLegacy()) {
      if (handle == nullptr) {
        throw StateError(currentL10n.theRdpConfigurationIsInvalidOr);
      }
      final fingerprint = calloc<Uint8>(65);
      try {
        if (api.rejectedCertificate(handle, fingerprint, 65) == 64) {
          output.send(['certificate', fingerprint.cast<Utf8>().toDartString()]);
          close();
          return;
        }
      } finally {
        calloc.free(fingerprint);
      }
      final code = api.error(handle);
      throw StateError(
        code == 0x20008
            ? currentL10n.rdpTlsHandshakeFailed20008No
            : currentL10n.rdpConnectionFailedToradixstringCheckThe(
                code.toRadixString(16),
              ),
      );
    }
    info = calloc<Uint32>(8);
    pointerInfo = calloc<Uint32>(9);
    clipRevision = calloc<Uint32>();
    clipBuffer = calloc<Uint8>(131074);
    eventHeader = calloc<Uint32>(6);
    eventBuffer = calloc<Uint8>(_eventBufferBytes);
    output.send(['ready']);
    final serverOs = api.serverOs?.call(handle) ?? 0;
    if (serverOs != 0) output.send(['system', serverOs]);

    void transfer(
      int done,
      int total,
      int bytes, [
      List<String>? saved,
      String? error,
    ]) => output.send(['transfer', done, total, bytes, saved, error]);

    commands.listen((dynamic value) {
      if (closed) return;
      final command = value as List;
      switch (command[0]) {
        case 'close':
          close();
        case 'frameAck':
          framePending = false;
        case 'device':
          final id = command[1] as int;
          // The engine answers 0 while the channel is not up yet.
          void attempt(int tries) {
            if (closed) return;
            final result = api!.device(handle, command.sublist(2));
            if (result == 0 && tries < 20) {
              Timer(
                const Duration(milliseconds: 500),
                () => attempt(tries + 1),
              );
              return;
            }
            output.send(['device', id, result == 1]);
          }

          attempt(0);
        case 'audioGain':
          sound.gain = command[1] as int;
        case 'key':
          final down = command[2] as int;
          for (final (code, unicode) in rdpKeyEvents(command[1] as int)) {
            api!.key(handle, code, down, unicode ? 1 : 0);
          }
        case 'mouse':
          buttons = (command[3] as int) & 7;
          api!.mouse(
            handle,
            command[1] as int,
            command[2] as int,
            command[3] as int,
          );
        case 'wheel':
          final wheel = api!.wheel;
          rdpWheel(
            command,
            wheel: wheel == null
                ? null
                : (x, y, dx, dy) => wheel(handle, x, y, dx, dy),
            mouse: (x, y, mask) => api!.mouse(handle, x, y, mask),
            notches: wheelNotches,
            buttons: buttons,
          );
        case 'touch':
          api!.touch?.call(
            handle,
            command[1] as int,
            command[2] as int,
            command[3] as int,
            command[4] as int,
          );
        case 'size':
          final ok =
              api!.resize(handle, command[1] as int, command[2] as int) == 1;
          if (command.length > 3 && command[3] == true) {
            output.send([
              'resizeStatus',
              canResize,
              (ok
                      ? DesktopResizeResult.applied
                      : DesktopResizeResult.unsupported)
                  .name,
            ]);
          }
        case 'paste':
          final units = (command[1] as String).codeUnits;
          final bytes = calloc<Uint16>(units.length + 1);
          try {
            bytes.asTypedList(units.length).setAll(0, units);
            if (api!.paste(handle, bytes.cast(), units.length * 2) != 1) {
              // The session decides how to tell the user (an automatic offer
              // reports it only once).
              output.send(['pasteRefused']);
            }
          } finally {
            bytes.asTypedList(units.length).fillRange(0, units.length, 0);
            calloc.free(bytes);
          }
        case 'offerFiles':
          final offerFiles = api!.offerFiles;
          if (offerFiles == null) {
            output.send([
              'notice',
              currentL10n.theCurrentRdpEngineDoesntSupport,
            ]);
            return;
          }
          try {
            final next = LocalFileOffer.build(
              (command[1] as List).cast<String>(),
            );
            var accepted = false;
            withBytes(next.encode(), (list) {
              accepted =
                  offerFiles(
                    handle,
                    list,
                    next.entries.length * fileDescriptorSize + 4,
                  ) ==
                  1;
            });
            if (!accepted) {
              next.close();
              output.send([
                'notice',
                currentL10n.theTargetRdpSessionDoesntHave,
              ]);
              return;
            }
            offer?.close();
            offer = next;
            output.send([
              'notice',
              currentL10n.placedCountFilesOnTheRemote(
                next.entries.where((e) => !e.isDirectory).length,
              ),
            ]);
          } on FormatException catch (e) {
            output.send([
              'notice',
              currentL10n.couldntSendFilesMessage(e.message),
            ]);
          } on FileSystemException {
            output.send(['notice', currentL10n.couldntReadTheSelectedFiles]);
          }
        case 'downloadFiles':
          final requestFile = api!.requestFile;
          if (requestFile == null || remoteFiles.isEmpty || download != null) {
            output.send(['notice', currentL10n.theRemoteClipboardHasNoFiles]);
            return;
          }
          final total = remoteFiles.where((e) => !e.isDirectory).length;
          final job = RemoteFileDownload(
            entries: remoteFiles,
            target: command[1] as String,
            request: (stream, index, flags, position, size) =>
                !closed &&
                requestFile(handle, stream, index, flags, position, size) == 1,
            onProgress: (p) => transfer(p.doneFiles, p.totalFiles, p.bytes),
          );
          download = job;
          transfer(0, total, 0);
          job.start().then(
            (saved) {
              if (identical(download, job)) download = null;
              if (!closed) transfer(total, total, 0, saved);
            },
            onError: (Object error) {
              if (identical(download, job)) download = null;
              if (!closed) {
                transfer(
                  0,
                  total,
                  0,
                  null,
                  error is FileSystemException
                      ? error.message
                      : error is FormatException
                      ? error.message
                      : currentL10n.theRemoteFilesCouldntBeSaved,
                );
              }
            },
          );
        case 'cancelDownload':
          download?.cancel();
      }
    });

    void drainEvents() {
      final next = api!.nextEvent;
      if (next == null) return;
      for (var i = 0; i < 256; i++) {
        final length = next(
          handle,
          eventHeader,
          eventBuffer,
          _eventBufferBytes,
        );
        if (length < 0) return;
        if (length > _eventBufferBytes) {
          throw StateError('RDP event too large');
        }
        final type = eventHeader[0], stream = eventHeader[1];
        if (type == _eventFileRequest) {
          final position = ByteData.sublistView(eventBuffer.asTypedList(8))
              .getUint64(0, Endian.little);
          final data = offer?.serve(
            eventHeader[2],
            eventHeader[3],
            position,
            eventHeader[4],
          );
          if (data == null) {
            api.fileResponse!(handle, stream, 0, nullptr, 0);
          } else {
            withBytes(data, (bytes) {
              api!.fileResponse!(handle, stream, 1, bytes, data.length);
            });
          }
        } else if (type == _eventFileData) {
          final bytes = Uint8List.fromList(eventBuffer.asTypedList(length));
          download?.onData(stream, eventHeader[2] == 1, bytes);
        }
      }
    }

    void readRemoteFiles() {
      final read = api!.remoteFiles;
      if (read == null) return;
      final length = read(handle, nullptr, 0, clipRevision);
      if (clipRevision.value == filesRevision) return;
      filesRevision = clipRevision.value;
      download?.cancel();
      var entries = const <ClipboardFileEntry>[];
      if (length > 0 && length <= 4 + maxClipboardFiles * fileDescriptorSize) {
        final buffer = calloc<Uint8>(length);
        try {
          read(handle, buffer, length, clipRevision);
          if (clipRevision.value == filesRevision) {
            entries = decodeFileList(
              Uint8List.fromList(buffer.asTypedList(length)),
            );
          }
        } on FormatException {
          output.send(['notice', currentL10n.anUnsafeFileNameOnThe]);
        } finally {
          calloc.free(buffer);
        }
      }
      remoteFiles = entries;
      output.send([
        'remoteFiles',
        topLevelNames(entries),
        entries.where((e) => !e.isDirectory).length,
        entries.fold<int>(0, (sum, e) => sum + e.size),
      ]);
    }

    final graphicsLog = Stopwatch()..start();
    final drainClock = Stopwatch();
    int drainElapsed() => drainClock.elapsedMicroseconds;
    void tick() {
      var next = rdpTickPeriod;
      try {
        final native = api!, pending = native.pending;
        drainClock
          ..reset()
          ..start();
        // The closures read [handle] when called: retryLegacy replaces it.
        final drained = rdpDrain(
          poll: () => native.poll(handle),
          pending: pending == null ? null : () => pending(handle),
          elapsedMicroseconds: drainElapsed,
        );
        // Input is still queued: present this tick, then continue at once.
        if (drained.more) next = Duration.zero;
        if (drained.result != 1) {
          if (!retryLegacy()) {
            close();
            return;
          }
          // The new connection has independent frame, input and channel state.
          download?.cancel();
          download = null;
          offer?.close();
          offer = null;
          remoteFiles = const [];
          output.send(['remoteFiles', <String>[], 0, 0]);
          revision = lastWidth = lastHeight = cursorRevision = -1;
          clipboardRevision = filesRevision = pointerRevision = buttons = 0;
          dirty.reset();
          sinceBgra = null;
        }
        if (canRetryGraphics && graphicsLog.elapsedMilliseconds >= 5000) {
          graphicsLog.reset();
          reportGraphics();
        }
        drainEvents();
        final soundState = sound.changed();
        if (soundState != null) {
          output.send(['audioState', soundState.index]);
        }
        final touchSupported = api.canTouch?.call(handle) == 1;
        if (touchSupported != canTouch) {
          canTouch = touchSupported;
          output.send(['touchSupport', touchSupported]);
        }
        final readPointer = api.pointer;
        if (readPointer != null) {
          final pixels = readPointer(handle, pointerInfo);
          if (pointerInfo[0] != cursorRevision) {
            cursorRevision = pointerInfo[0];
            final kind = pointerInfo[1], w = pointerInfo[2], h = pointerInfo[3];
            if (kind > 2 ||
                (kind == 2 &&
                    (pixels == nullptr ||
                        w < 1 ||
                        h < 1 ||
                        w > 512 ||
                        h > 512 ||
                        pointerInfo[4] >= w ||
                        pointerInfo[5] >= h))) {
              throw const FormatException('Invalid RDP pointer shape');
            }
            output.send([
              'cursor',
              kind,
              w,
              h,
              pointerInfo[4],
              pointerInfo[5],
              kind == 2
                  ? TransferableTypedData.fromList([
                      Uint8List.fromList(pixels.asTypedList(w * h * 4)),
                    ])
                  : null,
            ]);
          }
          if (pointerInfo[6] != pointerRevision) {
            pointerRevision = pointerInfo[6];
            output.send(['pointerPosition', pointerInfo[7], pointerInfo[8]]);
          }
        }
        final resizable = api.canResize?.call(handle) == 1;
        if (resizable != canResize) {
          canResize = resizable;
          output.send(['resizeStatus', canResize, null]);
        }
        // An external texture is presented in every tick the desktop changed,
        // without waiting for the main isolate to apply the previous BGRA
        // frame. Without one the frame is only read when BGRA can go out, and
        // the engine keeps accumulating the dirty rectangle meanwhile.
        if ((textureId != null && presenter != null) || !framePending) {
          final frame = api.frameEx != null
              ? api.frameEx!(handle, info)
              : api.frame(handle, info);
          if (frame != nullptr) {
            final w = info[0], h = info[1], stride = info[2];
            if (w < 1 ||
                h < 1 ||
                w > 8192 ||
                h > 8192 ||
                w * h > 8192 * 4096 ||
                stride < w * 4 ||
                stride > 65536) {
              throw StateError(currentL10n.invalidRdpImageSize);
            }
            // This tick's change. aterm_rdp_frame_ex hands each dirty
            // rectangle out once: it goes to the texture now and stays in
            // [dirty] until a BGRA frame carries it.
            var x = 0, y = 0, rw = 0, rh = 0;
            if (info[3] != revision) {
              revision = info[3];
              rw = w;
              rh = h;
              if (api.frameEx != null && w == lastWidth && h == lastHeight) {
                x = info[4];
                y = info[5];
                rw = info[6];
                rh = info[7];
                if (x + rw > w || y + rh > h) {
                  x = 0;
                  y = 0;
                  rw = w;
                  rh = h;
                }
              }
              lastWidth = w;
              lastHeight = h;
              // The CPU upload path refuses an empty rectangle.
              if (rw > 0 && rh > 0 && textureId != null && presenter != null) {
                info[4] = x;
                info[5] = y;
                info[6] = rw;
                info[7] = rh;
                final surface = api.gpuFrame?.call(handle) ?? nullptr;
                final result = presenter(textureId!, surface, frame, info);
                if (result != reportedPath) {
                  developer.log(
                    'Texture path=$result (0 image, 1 CPU upload, 2 DXVA surface)',
                    name: 'atermius.rdp.graphics',
                  );
                  reportedPath = result;
                }
                // Keep producing BGRA for the tab preview, detach and attach
                // consumers, and for an immediate image fallback.
                if (result == 0) {
                  textureId = null;
                  api.disableTexture?.call(handle);
                }
              }
            }
            dirty.add(w, h, x, y, rw, rh);
            if (!framePending &&
                !dirty.isEmpty &&
                rdpBgraDue(
                  texture: textureId != null && presenter != null,
                  since: sinceBgra?.elapsed,
                )) {
              final region = dirty.take()!;
              // Copied now, so changes skipped since the last frame are
              // current in the primary buffer.
              final bytes = packer.pack(
                frame.asTypedList(stride * h),
                stride,
                region.x,
                region.y,
                region.width,
                region.height,
              );
              framePending = true;
              sinceBgra = Stopwatch()..start();
              output.send([
                'frame',
                w,
                h,
                region.x,
                region.y,
                region.width,
                region.height,
                TransferableTypedData.fromList([bytes]),
                textureId,
              ]);
            }
          }
        }
        // Read the revision alone first: an idle tick then copies no text.
        api.clipboard(handle, nullptr, 0, clipRevision);
        final length = clipRevision.value == clipboardRevision
            ? 0
            : api.clipboard(handle, clipBuffer, 131074, clipRevision);
        if (clipRevision.value != clipboardRevision &&
            length <= 131074 &&
            length.isEven) {
          clipboardRevision = clipRevision.value;
          final data = ByteData.sublistView(clipBuffer.asTypedList(length));
          final units = <int>[];
          for (var i = 0; i < length; i += 2) {
            final unit = data.getUint16(i, Endian.little);
            if (unit == 0) break;
            units.add(unit);
          }
          output.send(['clipboard', String.fromCharCodes(units)]);
        }
        readRemoteFiles();
      } catch (_) {
        output.send(['error', currentL10n.theRdpSessionDisconnected]);
        close();
      } finally {
        if (!closed) timer = Timer(next, tick);
      }
    }

    timer = Timer(rdpTickPeriod, tick);
  } catch (e) {
    output.send([
      'error',
      e is StateError ? e.message : currentL10n.theRdpEngineCantBeLoaded,
    ]);
    close();
  }
}

/// Set 1 scancodes, with bit 8 denoting an extended key (FreeRDP convention).
int? rdpScancode(int keysym) {
  const special = <int, int>{
    0xff08: 0x0e,
    0xff09: 0x0f,
    0xff0d: 0x1c,
    0xff8d: 0x11c,
    0xff1b: 0x01,
    0xffff: 0x153,
    0xff63: 0x152,
    0xff50: 0x147,
    0xff57: 0x14f,
    0xff51: 0x14b,
    0xff52: 0x148,
    0xff53: 0x14d,
    0xff54: 0x150,
    0xff55: 0x149,
    0xff56: 0x151,
    0xffe1: 0x2a,
    0xffe2: 0x36,
    0xffe3: 0x1d,
    0xffe4: 0x11d,
    0xffe9: 0x38,
    0xffea: 0x138,
    0xffeb: 0x15b,
    0xffec: 0x15c,
    0xffe5: 0x3a,
    0xff7f: 0x45,
    // Keys that only full keyboard mapping (keyboard_capture_keymaps.dart)
    // produces. Pause (0xff13) needs an E1-prefixed sequence the engine
    // cannot send, so it has no scancode and is dropped.
    0xff0b: 0x4c, // Clear (keypad 5 without Num Lock)
    0xff14: 0x46, // Scroll Lock
    0xff21: 0x29, // Kanji (Alt+半角/全角)
    0xff22: 0x7b, // Muhenkan
    0xff23: 0x79, // Henkan
    0xff27: 0x70, // Hiragana_Katakana
    0xff2a: 0x29, // Zenkaku/Hankaku
    0xff30: 0x3a, // Eisu_toggle (英数, the Caps Lock position)
    0xff31: 0x72, // Hangul (Han/Yeong)
    0xff34: 0x71, // Hangul_Hanja
    0xff61: 0x137, // Print Screen
    0xff67: 0x15d, // Menu (Application)
    0xff6a: 0x63, // Help
    0xffaa: 0x37, // keypad *
    0xffab: 0x4e, // keypad +
    0xffac: 0x7e, // keypad separator (JIS/ABNT keypad comma)
    0xffad: 0x4a, // keypad -
    0xffae: 0x53, // keypad .
    0xffaf: 0x135, // keypad /
    0xffb0: 0x52, // keypad 0
    0xffb1: 0x4f,
    0xffb2: 0x50,
    0xffb3: 0x51,
    0xffb4: 0x4b,
    0xffb5: 0x4c,
    0xffb6: 0x4d,
    0xffb7: 0x47,
    0xffb8: 0x48,
    0xffb9: 0x49, // keypad 9
    0xffbd: 0x59, // keypad =
    // XF86 media, browser and launch keys.
    0x1008ff11: 0x12e, // AudioLowerVolume
    0x1008ff12: 0x120, // AudioMute
    0x1008ff13: 0x130, // AudioRaiseVolume
    0x1008ff14: 0x122, // AudioPlay (play/pause)
    0x1008ff15: 0x124, // AudioStop
    0x1008ff16: 0x110, // AudioPrev
    0x1008ff17: 0x119, // AudioNext
    0x1008ff18: 0x132, // HomePage
    0x1008ff19: 0x16c, // Mail
    0x1008ff1b: 0x165, // Search
    0x1008ff1d: 0x121, // Calculator (launch app 2)
    0x1008ff26: 0x16a, // Back
    0x1008ff27: 0x169, // Forward
    0x1008ff28: 0x168, // Stop
    0x1008ff29: 0x167, // Refresh
    0x1008ff2f: 0x15f, // Sleep
    0x1008ff30: 0x166, // Favorites
    0x1008ff32: 0x16d, // AudioMedia (media select)
    0x1008ff33: 0x16b, // MyComputer (launch app 1)
  };
  if (special.containsKey(keysym)) return special[keysym];
  if (keysym >= 0xffbe && keysym <= 0xffc7) return 0x3b + keysym - 0xffbe;
  if (keysym == 0xffc8) return 0x57;
  if (keysym == 0xffc9) return 0x58;
  if (keysym >= 0xffca && keysym <= 0xffd4) return 0x64 + keysym - 0xffca;
  if (keysym == 0xffd5) return 0x76; // F24
  const rows = [
    ("1234567890-=", 2),
    ("qwertyuiop[]", 16),
    ("asdfghjkl;'", 30),
    ("zxcvbnm,./", 44),
  ];
  if (keysym < 128) {
    final char = String.fromCharCode(keysym).toLowerCase();
    for (final row in rows) {
      final i = row.$1.indexOf(char);
      if (i >= 0) return row.$2 + i;
    }
    if (char == ' ') return 0x39;
    if (char == '\\') return 0x2b;
    if (char == '`') return 0x29;
  }
  return null;
}

/// The character typed as RDP Unicode input for a keysym without a scancode,
/// or null. X11 function keysyms (0xff00-0xffff: Print 0xff61, Pause, the
/// keypad, ...), the ISO/dead-key and 3270 blocks below them and vendor
/// keysyms (XF86 media keys 0x1008ff00-) are not characters: they are dropped
/// instead of being typed as halfwidth/fullwidth forms or private-plane code
/// points.
int? rdpUnicodeRune(int keysym) {
  if (keysym >= 0xfd00 && keysym <= 0xffff) return null;
  // Above 24 bits only the Unicode keysyms (0x01000000 | code point) type.
  if (keysym > 0x00ffffff && keysym >> 24 != 0x01) return null;
  final rune = keysym & 0x00ffffff;
  return rune >= 32 && rune <= 0x10ffff ? rune : null;
}

/// The engine key events for one X11 keysym press or release: a set-1
/// scancode `(code, false)`, the UTF-16 units of a character `(unit, true)`,
/// or nothing for a key the remote cannot receive (Pause, unknown keysyms).
List<(int, bool)> rdpKeyEvents(int keysym) {
  final scan = rdpScancode(keysym);
  if (scan != null) return [(scan, false)];
  final rune = rdpUnicodeRune(keysym);
  if (rune == null) return const [];
  return [for (final unit in String.fromCharCode(rune).codeUnits) (unit, true)];
}

typedef _CreateNative = Pointer<Void> Function(
  Pointer<Utf8>,
  Int32,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _Create = Pointer<Void> Function(
  Pointer<Utf8>,
  int,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _CreateExNative = Pointer<Void> Function(
  Pointer<Utf8>,
  Int32,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _CreateEx = Pointer<Void> Function(
  Pointer<Utf8>,
  int,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _Buffer = int Function(Pointer<Void>, Pointer<Uint8>, int);
typedef _BufferNative = Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32);
typedef _Revisioned = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
);
typedef _RevisionedNative = Uint32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Uint32,
  Pointer<Uint32>,
);
typedef _Frame = Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint32>);
typedef _FileResponse = int Function(
  Pointer<Void>,
  int,
  int,
  Pointer<Uint8>,
  int,
);
typedef _RequestFile = int Function(Pointer<Void>, int, int, int, int, int);
typedef _NextEvent = int Function(
  Pointer<Void>,
  Pointer<Uint32>,
  Pointer<Uint8>,
  int,
);

/// `aterm_rdp_usb_list`: the USB devices of this Windows computer, or null
/// where the engine cannot list them.
String? rdpUsbList() {
  if (!bundledRdpAvailable) return null;
  final library = DynamicLibrary.open(_libraryPath);
  if (!library.providesSymbol('aterm_rdp_usb_list')) return null;
  final list = library
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Uint32),
        int Function(Pointer<Uint8>, int)
      >('aterm_rdp_usb_list');
  const capacity = 64 * 1024;
  final buffer = calloc<Uint8>(capacity);
  try {
    final length = list(buffer, capacity);
    return length < 0 || length > capacity
        ? null
        : utf8.decode(buffer.asTypedList(length), allowMalformed: true);
  } finally {
    calloc.free(buffer);
  }
}

class _RdpNative {
  /// Changes disks and USB devices of a running session: 1 done, 0 not ready
  /// yet, -1 failed or an engine without the export.
  int device(Pointer<Void> handle, List<dynamic> command) {
    switch (command[0]) {
      case 'driveAdd' || 'driveRemove':
        final add = command[0] == 'driveAdd';
        final symbol = add ? 'aterm_rdp_drive_add' : 'aterm_rdp_drive_remove';
        if (!_library.providesSymbol(symbol)) return -1;
        final name = (command[1] as String).toNativeUtf8(allocator: calloc);
        final path = add
            ? (command[2] as String).toNativeUtf8(allocator: calloc)
            : null;
        try {
          return add
              ? _library.lookupFunction<
                  Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
                  int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
                >(symbol)(handle, name, path!)
              : _library.lookupFunction<
                  Int32 Function(Pointer<Void>, Pointer<Utf8>),
                  int Function(Pointer<Void>, Pointer<Utf8>)
                >(symbol)(handle, name);
        } finally {
          calloc.free(name);
          if (path != null) calloc.free(path);
        }
      case 'usbAdd':
        if (!_library.providesSymbol('aterm_rdp_usb_add')) return -1;
        return _library.lookupFunction<
          Int32 Function(Pointer<Void>, Uint32, Uint32, Int32),
          int Function(Pointer<Void>, int, int, int)
        >('aterm_rdp_usb_add')(
          handle,
          command[1] as int,
          command[2] as int,
          command[3] as int,
        );
      case 'usbRemove':
        if (!_library.providesSymbol('aterm_rdp_usb_remove')) return -1;
        return _library.lookupFunction<
          Int32 Function(Pointer<Void>, Uint32, Uint32),
          int Function(Pointer<Void>, int, int)
        >('aterm_rdp_usb_remove')(
          handle,
          command[1] as int,
          command[2] as int,
        );
    }
    return -1;
  }

  final DynamicLibrary _library;
  _RdpNative(DynamicLibrary library)
    : _library = library,
      create = library.lookupFunction<_CreateNative, _Create>(
        'aterm_rdp_create',
      ),
      createEx = library.providesSymbol('aterm_rdp_create_ex')
          ? library.lookupFunction<_CreateExNative, _CreateEx>(
              'aterm_rdp_create_ex',
            )
          : null,
      connect = library
          .lookupFunction<
            Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('aterm_rdp_connect'),
      error = library
          .lookupFunction<
            Uint32 Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('aterm_rdp_error'),
      // Absent from engines built before system detection.
      serverOs = library.providesSymbol('aterm_rdp_server_os')
          ? library.lookupFunction<
              Uint32 Function(Pointer<Void>),
              int Function(Pointer<Void>)
            >('aterm_rdp_server_os')
          : null,
      rejectedCertificate = library.lookupFunction<_BufferNative, _Buffer>(
        'aterm_rdp_rejected_certificate',
      ),
      poll = library
          .lookupFunction<
            Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('aterm_rdp_poll'),
      // Absent from engines built before the worker drained input per tick.
      pending = library.providesSymbol('aterm_rdp_pending')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>),
              int Function(Pointer<Void>)
            >('aterm_rdp_pending')
          : null,
      graphics = library.providesSymbol('aterm_rdp_graphics')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>, Pointer<Uint32>, Uint32),
              int Function(Pointer<Void>, Pointer<Uint32>, int)
            >('aterm_rdp_graphics')
          : null,
      frame = library
          .lookupFunction<
            Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint32>),
            _Frame
          >('aterm_rdp_frame'),
      enableTexture = library.providesSymbol('aterm_rdp_enable_texture')
          ? library.lookupFunction<
              Void Function(Pointer<Void>, Int64),
              void Function(Pointer<Void>, int)
            >('aterm_rdp_enable_texture')
          : null,
      disableTexture = library.providesSymbol('aterm_rdp_disable_texture')
          ? library.lookupFunction<
              Void Function(Pointer<Void>),
              void Function(Pointer<Void>)
            >('aterm_rdp_disable_texture')
          : null,
      gpuFrame = library.providesSymbol('aterm_rdp_gpu_frame')
          ? library.lookupFunction<
              Pointer<Void> Function(Pointer<Void>),
              Pointer<Void> Function(Pointer<Void>)
            >('aterm_rdp_gpu_frame')
          : null,
      frameEx = library.providesSymbol('aterm_rdp_frame_ex')
          ? library.lookupFunction<
              Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint32>),
              _Frame
            >('aterm_rdp_frame_ex')
          : null,
      pointer = library.providesSymbol('aterm_rdp_pointer')
          ? library.lookupFunction<
              Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint32>),
              _Frame
            >('aterm_rdp_pointer')
          : null,
      key = library
          .lookupFunction<
            Int32 Function(Pointer<Void>, Uint32, Int32, Int32),
            int Function(Pointer<Void>, int, int, int)
          >('aterm_rdp_key'),
      mouse = library
          .lookupFunction<
            Int32 Function(Pointer<Void>, Int32, Int32, Uint32),
            int Function(Pointer<Void>, int, int, int)
          >('aterm_rdp_mouse'),
      canTouch = library.providesSymbol('aterm_rdp_can_touch')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>),
              int Function(Pointer<Void>)
            >('aterm_rdp_can_touch')
          : null,
      touch = library.providesSymbol('aterm_rdp_touch')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>, Int32, Int32, Int32, Int32),
              int Function(Pointer<Void>, int, int, int, int)
            >('aterm_rdp_touch')
          : null,
      wheel = library.providesSymbol('aterm_rdp_wheel')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>, Int32, Int32, Int32, Int32),
              int Function(Pointer<Void>, int, int, int, int)
            >('aterm_rdp_wheel')
          : null,
      resize = library
          .lookupFunction<
            Int32 Function(Pointer<Void>, Uint32, Uint32),
            int Function(Pointer<Void>, int, int)
          >('aterm_rdp_resize'),
      paste = library.lookupFunction<_BufferNative, _Buffer>('aterm_rdp_paste'),
      clipboard = library.lookupFunction<_RevisionedNative, _Revisioned>(
        'aterm_rdp_clipboard',
      ),
      offerFiles = library.providesSymbol('aterm_rdp_offer_files')
          ? library.lookupFunction<_BufferNative, _Buffer>(
              'aterm_rdp_offer_files',
            )
          : null,
      fileResponse = library.providesSymbol('aterm_rdp_file_response')
          ? library.lookupFunction<
              Int32 Function(
                Pointer<Void>,
                Uint32,
                Int32,
                Pointer<Uint8>,
                Uint32,
              ),
              _FileResponse
            >('aterm_rdp_file_response')
          : null,
      remoteFiles = library.providesSymbol('aterm_rdp_remote_files')
          ? library.lookupFunction<_RevisionedNative, _Revisioned>(
              'aterm_rdp_remote_files',
            )
          : null,
      requestFile = library.providesSymbol('aterm_rdp_request_file')
          ? library.lookupFunction<
              Int32 Function(
                Pointer<Void>,
                Uint32,
                Uint32,
                Uint32,
                Uint64,
                Uint32,
              ),
              _RequestFile
            >('aterm_rdp_request_file')
          : null,
      canResize = library.providesSymbol('aterm_rdp_can_resize')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>),
              int Function(Pointer<Void>)
            >('aterm_rdp_can_resize')
          : null,
      nextEvent = library.providesSymbol('aterm_rdp_next_event')
          ? library.lookupFunction<
              Int32 Function(
                Pointer<Void>,
                Pointer<Uint32>,
                Pointer<Uint8>,
                Uint32,
              ),
              _NextEvent
            >('aterm_rdp_next_event')
          : null,
      // Absent from engines built before sound could be muted.
      setAudioGain = library.providesSymbol('aterm_rdp_set_audio_gain')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>, Uint32),
              int Function(Pointer<Void>, int)
            >('aterm_rdp_set_audio_gain')
          : null,
      audioState = library.providesSymbol('aterm_rdp_audio_state')
          ? library.lookupFunction<
              Int32 Function(Pointer<Void>),
              int Function(Pointer<Void>)
            >('aterm_rdp_audio_state')
          : null,
      setHome = library.providesSymbol('aterm_rdp_set_home')
          ? library.lookupFunction<
              Int32 Function(Pointer<Utf8>),
              int Function(Pointer<Utf8>)
            >('aterm_rdp_set_home')
          : null,
      free = library
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('aterm_rdp_free');
  final _Create create;
  final _CreateEx? createEx;
  final int Function(Pointer<Void>) connect, error, poll;
  final int Function(Pointer<Void>)? serverOs;

  /// 1 while an engine event is signalled, so [poll] has input to handle;
  /// null in engines older than that export (see [rdpDrain]).
  final int Function(Pointer<Void>)? pending;
  final int Function(Pointer<Void>, Pointer<Uint32>, int)? graphics;
  final _Buffer rejectedCertificate, paste;
  final _Frame frame;
  final _Frame? frameEx;
  final void Function(Pointer<Void>, int)? enableTexture;
  final void Function(Pointer<Void>)? disableTexture;
  final Pointer<Void> Function(Pointer<Void>)? gpuFrame;
  final _Frame? pointer;
  final int Function(Pointer<Void>, int, int, int) key, mouse;
  final int Function(Pointer<Void>, int, int) resize;
  final _Revisioned clipboard;
  final _Buffer? offerFiles;
  final _FileResponse? fileResponse;
  final _Revisioned? remoteFiles;
  final _RequestFile? requestFile;
  final _NextEvent? nextEvent;
  final int Function(Pointer<Void>)? canResize, canTouch;
  final int Function(Pointer<Void>, int, int, int, int)? touch;

  /// High-resolution wheel (x, y, dx, dy); null in engines that only have
  /// the one-notch wheel bits of [mouse].
  final int Function(Pointer<Void>, int, int, int, int)? wheel;
  final int Function(Pointer<Utf8>)? setHome;
  final int Function(Pointer<Void>, int)? setAudioGain;
  final int Function(Pointer<Void>)? audioState;
  final void Function(Pointer<Void>) free;
}
