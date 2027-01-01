import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart' show SSHSocket;
import 'package:flutter/services.dart' show rootBundle;

import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../desktop_wheel.dart';
import '../connection.dart';
import 'identity.dart';
import 'wire.dart';

typedef AdbRelay = Future<SSHSocket> Function(HostRecord host);
typedef AdbConnector = Future<SSHSocket> Function();

/// Tree coordinates are pixels of the requested image. A protected or stale
/// result must never be treated as permission to fall back to acting on pixels.
class AndroidTree {
  const AndroidTree({
    this.rows = const [],
    this.protected = false,
    this.stale = false,
  });

  final List<Map<String, Object>> rows;
  final bool protected;
  final bool stale;

  factory AndroidTree.parse(
    Uint8List json,
    int width,
    int height,
    int scaledWidth,
    int scaledHeight,
  ) {
    final values = jsonDecode(utf8.decode(json));
    if (values is! List ||
        values.length > 120 ||
        scaledWidth <= 0 ||
        scaledHeight <= 0) {
      throw const FormatException('Invalid Android tree');
    }
    final rows = <Map<String, Object>>[];
    for (final item in values) {
      if (item
          case {
            'id': final int id,
            'parent': final int parent,
            'name': final String name,
            'role': final String role,
            'x': final int x,
            'y': final int y,
            'clickable': final bool clickable,
          }
          when id == rows.length &&
              parent >= -1 &&
              parent < id &&
              x >= 0 &&
              x < width &&
              y >= 0 &&
              y < height &&
              name.length <= 120 &&
              role.length <= 48 &&
              !(role.endsWith('EditText') && name.isNotEmpty)) {
        rows.add({
          'id': id,
          'parent': parent,
          'name': name,
          'role': role,
          'clickable': clickable,
          'x': x * scaledWidth ~/ width,
          'y': y * scaledHeight ~/ height,
        });
      } else {
        throw const FormatException('Invalid Android control');
      }
    }
    return AndroidTree(rows: rows);
  }
}

typedef _Reply = ({
  int kind,
  int generation,
  int width,
  int height,
  Uint8List data,
});

/// ADB supplies the same session surface as RDP and VNC. One request is in
/// flight at a time. A stalled view applies backpressure all the way to
/// Android, while input never waits behind a queue of captured frames.
final class AdbConnection implements DirectDesktopConnection {
  AdbConnection.connect(
    AdbConnector connect, {
    required String identityScope,
    String? platformSerial,
  }) {
    unawaited(_start(connect, identityScope, platformSerial));
  }

  final _events = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => _events.stream;
  final _wheel = DesktopWheelNotches(horizontal: false);
  Timer? _timer;
  AdbWire? _wire;
  bool _closed = false;
  int _width = 0, _height = 0, _generation = 0, _buttons = 0;
  int _outstanding = 0;
  int _inputFailures = 0;
  int _presented = 0;
  Future<void> _tail = Future.value();

  int get inputFailures => _inputFailures;
  Future<void> get inputDrained => _tail;

  Future<void> _start(
    AdbConnector connect,
    String scope,
    String? serial,
  ) async {
    try {
      final bundle = await rootBundle.load('assets/adb/mirror.jar');
      if (_closed) return;
      final socket = await connect();
      if (_closed) {
        socket.destroy();
        return;
      }
      _wire = AdbWire(socket);
      final data = Uint8List.sublistView(bundle);
      if (serial != null) {
        await _wire!
            .openLocal(serial, data)
            .timeout(const Duration(seconds: 12));
      } else {
        await _wire!
            .open(
              identity: () => AdbIdentity.load(scope),
              onApproval: (fingerprint) {
                if (!_closed) {
                  _events.add(
                    DesktopNotice('${currentL10n.adbApprove}\n$fingerprint'),
                  );
                }
              },
              bundle: data,
            )
            .timeout(const Duration(seconds: 60));
      }
      if (_closed) return;
      await _frame(first: true).timeout(const Duration(seconds: 12));
    } catch (error) {
      _fail(error);
    }
  }

  void _fail(Object error) {
    if (_closed) return;
    _events.addError(
      error is StateError ? error : StateError(currentL10n.adbConnectionFailed),
    );
    unawaited(close());
  }

  // Keep asynchronous writes in order, including key-up on cancellation.
  Future<T> _queue<T>(Future<T> Function() operation) {
    if (_closed || _outstanding >= 512) {
      final failure = StateError(currentL10n.adbInputFailed);
      _fail(failure);
      return Future.error(failure);
    }
    _outstanding++;
    final job = _tail.then((_) {
      if (_closed) throw StateError(currentL10n.adbConnectionFailed);
      return operation().timeout(const Duration(seconds: 12));
    });
    _tail = job
        .then<void>(
          (_) {},
          onError: (Object error) {
            _fail(error);
          },
        )
        .whenComplete(() {
          _outstanding--;
        });
    return job;
  }

  Future<_Reply> _reply() async {
    final header = ByteData.sublistView(await _wire!.read(13));
    final kind = header.getUint8(0);
    final generation = header.getUint32(1);
    final w = header.getUint16(5), h = header.getUint16(7);
    final length = header.getUint32(9);
    if (generation == 0 ||
        w < 1 ||
        h < 1 ||
        w > 2160 ||
        h > 2160 ||
        (kind != 70 &&
            (w != _width || h != _height || generation != _generation))) {
      throw const FormatException('Invalid Android display header');
    }
    final valid = switch (kind) {
      70 => length > 0 && length <= 6 << 20, // F: new JPEG
      67 => length > 0 && length <= 48 << 10, // C: bounded JSON tree
      78 || 65 || 80 || 85 || 83 || 69 => length == 0, // N A P U S E
      _ => false,
    };
    if (!valid) throw const FormatException('Invalid Android response');
    return (
      kind: kind,
      generation: generation,
      width: w,
      height: h,
      data: await _wire!.read(length),
    );
  }

  void _schedule(bool changed) {
    if (_closed) return;
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: changed ? 48 : 105), () {
      if (!_closed) _queue(() => _frame()).ignore();
    });
  }

  Future<void> _frame({bool first = false}) async {
    if (!first) await _wire!.write(Uint8List.fromList([70]));
    final reply = await _reply();
    if (_closed) return;
    if (!first && reply.kind == 78) {
      _schedule(false);
      return;
    }
    if (reply.kind != 70) throw const FormatException('Missing Android frame');
    if (!first && reply.generation != _generation) {
      _events.add(DesktopGeometryReset());
      _buttons = 0;
    }
    _width = reply.width;
    _height = reply.height;
    _generation = reply.generation;
    if (first) {
      _events.add(DesktopReady());
      _events.add(DesktopResizeStatus(serverResize: false));
    }
    final painted = Completer<void>();
    _events.add(
      DesktopFrame.jpeg(
        _width,
        _height,
        reply.data,
        onConsumed: () {
          if (!painted.isCompleted) painted.complete();
        },
      ),
    );
    await painted.future;
    _presented = _generation;
    _schedule(true);
  }

  Future<_Reply> _command(int type, int generation, int a, int b, int c) async {
    final request = ByteData(17)
      ..setUint8(0, type)
      ..setUint32(1, generation)
      ..setUint32(5, a)
      ..setUint32(9, b)
      ..setUint32(13, c);
    await _wire!.write(request.buffer.asUint8List());
    return _reply();
  }

  /// A strict MCP action must check the device even between display polls.
  Future<void> refresh() {
    _timer?.cancel();
    return _queue(() => _frame());
  }

  Future<AndroidTree> controls(int width, int height) {
    final expected = _generation;
    return _queue(() async {
      if (expected == 0 || expected != _generation) {
        return const AndroidTree(stale: true);
      }
      final reply = await _command(67, expected, 0, 0, 0);
      return switch (reply.kind) {
        80 => const AndroidTree(protected: true),
        83 => const AndroidTree(stale: true),
        85 => const AndroidTree(),
        67 => AndroidTree.parse(reply.data, _width, _height, width, height),
        _ => throw const FormatException('Invalid Android controls response'),
      };
    });
  }

  void _input(int kind, int a, int b, int c) {
    final expected = _presented;
    final failures = _inputFailures;
    _queue(() async {
      if (failures != _inputFailures) return;
      final reply = await _command(kind, expected, a, b, c);
      if (reply.kind == 65) return;
      if (reply.kind != 83 && reply.kind != 69) {
        throw const FormatException('Invalid Android input response');
      }
      _inputFailures++;
      if (!_closed) _events.add(DesktopNotice(currentL10n.adbInputFailed));
    }).ignore();
  }

  void _mouse(int x, int y, int buttons) {
    if (_buttons == 0 && buttons == 0) return; // A hover is not a tap.
    _buttons = buttons & 7;
    _input(77, x.clamp(0, _width - 1), y.clamp(0, _height - 1), buttons & 31);
  }

  @override
  void send(List<Object> command) {
    if (_closed || _generation == 0) return;
    switch (command) {
      case ['mouse', final int x, final int y, final int buttons]:
        _mouse(x, y, buttons);
      case ['wheel', final int x, final int y, final int dx, final int dy]:
        for (final bit in _wheel.add(dx, dy)) {
          _mouse(x, y, _buttons | bit);
          _mouse(x, y, _buttons);
        }
      case ['key', final int symbol, final int down]:
        _input(75, symbol, down, 0);
    }
  }

  @override
  void paste(String text) =>
      throw FormatException(currentL10n.clipboardTextIsTurnedOffFor);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _wire?.close();
    unawaited(_events.close());
  }
}
