import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dartssh2/dartssh2.dart' show SSHSocket;

import '../../../l10n/l10n.dart';
import 'identity.dart';

const _version = 0x01000001;
const _maxPayload = 1 << 20;
const _invalid = FormatException('Invalid ADB packet');

/// A single bidirectional exec: stream, exactly one outstanding ADB write
/// per direction. Raw TCP, authenticated relay and remote-device egress all
/// expose the same byte interface. No arbitrary shell command interface.
final class AdbWire {
  AdbWire(this._socket) : _chunks = StreamIterator(_socket.stream);

  final SSHSocket _socket;
  final StreamIterator<Uint8List> _chunks;
  var _chunk = Uint8List(0);
  var _offset = 0;
  var _pending = Uint8List(0);
  var _peer = 0;
  var _max = 4096;
  bool _checksum = false;
  bool _closed = false;
  bool _platformTools = false;

  /// Android platform-tools has already authenticated this specific device.
  /// Select the transport on a fresh socket without connecting, disconnecting
  /// or otherwise changing any of the developer's ADB transports.
  Future<void> openLocal(String serial, Uint8List bundle) async {
    if (serial.isEmpty ||
        serial.length > 64 ||
        !RegExp(r'^[0-9a-fA-F.:\[\]]+$').hasMatch(serial)) {
      throw _invalid;
    }
    for (final request in [
      'host:transport:$serial',
      adbMirrorService(bundle),
    ]) {
      final bytes = utf8.encode(request);
      final length = bytes.length.toRadixString(16).padLeft(4, '0');
      _socket.sink.add([...ascii.encode(length), ...bytes]);
      if (ascii.decode(await _read(4)) != 'OKAY') throw _invalid;
    }
    _platformTools = true;
    await write(bundle);
  }

  Future<Uint8List> _read(int size) async {
    final result = Uint8List(size);
    var pos = 0;
    while (pos < size) {
      if (_offset == _chunk.length) {
        if (!await _chunks.moveNext()) throw _invalid;
        _chunk = _chunks.current;
        _offset = 0;
      }
      final n = min(size - pos, _chunk.length - _offset);
      result.setRange(pos, pos + n, _chunk, _offset);
      pos += n;
      _offset += n;
    }
    return result;
  }

  static int _sum(Uint8List data) => data.fold<int>(0, (a, b) => a + b);

  Future<({String command, int a, int b, Uint8List data})> _packet() async {
    final raw = await _read(24);
    final h = ByteData.sublistView(raw);
    int word(int i) => h.getUint32(i * 4, Endian.little);
    if (word(0) + word(5) != 0xffffffff || word(3) > _maxPayload) {
      throw _invalid;
    }
    final command = ascii.decode(raw.sublist(0, 4));
    final data = await _read(word(3));
    if ((_checksum || command == 'CNXN' && word(1) == _version - 1) &&
        word(4) != _sum(data)) {
      throw _invalid;
    }
    return (command: command, a: word(1), b: word(2), data: data);
  }

  void _send(String command, int a, int b, [List<int> bytes = const []]) {
    if (_closed) throw _invalid;
    final data = Uint8List(24 + bytes.length);
    final h = ByteData.sublistView(data);
    data.setRange(0, 4, ascii.encode(command));
    data.setRange(24, data.length, bytes);
    h.setUint32(4, a, Endian.little);
    h.setUint32(8, b, Endian.little);
    h.setUint32(12, bytes.length, Endian.little);
    if (_checksum || _peer == 0) {
      h.setUint32(16, _sum(Uint8List.sublistView(data, 24)), Endian.little);
    }
    h.setUint32(20, 0xffffffff - h.getUint32(0, Endian.little), Endian.little);
    _socket.sink.add(data);
  }

  Future<void> open({
    required Future<AdbIdentity> Function() identity,
    required void Function(String fingerprint) onApproval,
    required Uint8List bundle,
  }) async {
    if (bundle.isEmpty || bundle.length > _maxPayload) throw _invalid;
    _send('CNXN', _version, _maxPayload, ascii.encode('host::\x00'));
    AdbIdentity? key;
    for (var attempt = 0; ; attempt++) {
      final m = await _packet();
      if (m.command == 'STLS') throw StateError(currentL10n.adbTlsPort);
      if (m.command == 'CNXN') {
        if (m.a < _version - 1 ||
            m.b < 4096 ||
            m.data.length < 7 ||
            ascii.decode(m.data.sublist(0, 7)) != 'device:') {
          throw _invalid;
        }
        _max = min(m.b, 32768);
        _checksum = m.a == _version - 1;
        break;
      }
      if (m.command != 'AUTH' || m.a != 1 || m.b != 0 || m.data.length != 20) {
        throw _invalid;
      }
      if (attempt == 0) {
        key = await identity();
        _send('AUTH', 2, 0, key.signToken(m.data));
      } else if (attempt == 1 && key != null) {
        onApproval(key.fingerprint);
        _send(
          'AUTH',
          3,
          0,
          ascii.encode('${base64Encode(key.publicBytes)} Atermius@client\x00'),
        );
      } else {
        throw StateError(currentL10n.adbApprove);
      }
    }
    _send('OPEN', 1, 0, utf8.encode('${adbMirrorService(bundle)}\x00'));
    final opened = await _packet();
    if (opened.command != 'OKAY' ||
        opened.a == 0 ||
        opened.b != 1 ||
        opened.data.isNotEmpty) {
      throw _invalid;
    }
    _peer = opened.a;
    await write(bundle);
  }

  Future<bool> _next() async {
    final m = await _packet();
    if (m.a != _peer || m.b != 1) throw _invalid;
    if (m.command == 'OKAY' && m.data.isEmpty) return true;
    if (m.command != 'WRTE' || m.data.isEmpty || _pending.isNotEmpty) {
      throw _invalid;
    }
    _pending = m.data;
    return false;
  }

  Future<void> write(Uint8List bytes) async {
    if (_closed) throw _invalid;
    if (_platformTools) {
      _socket.sink.add(bytes);
      await _socket.flush();
      return;
    }
    for (int i = 0; i < bytes.length; i += _max) {
      _send(
        'WRTE',
        1,
        _peer,
        Uint8List.sublistView(bytes, i, min(i + _max, bytes.length)),
      );
      // A fast peer can begin its reply before acknowledging our last write.
      if (!await _next() && !await _next()) throw _invalid;
    }
  }

  Future<Uint8List> read(int length) async {
    if (length < 0 || length > 6 << 20) throw _invalid;
    if (_platformTools) return _read(length);
    final out = Uint8List(length);
    var position = 0;
    while (position < length) {
      if (_pending.isEmpty && await _next()) throw _invalid;
      final n = min(length - position, _pending.length);
      out.setRange(position, position + n, _pending);
      position += n;
      _pending = Uint8List.sublistView(_pending, n);
      if (_pending.isEmpty) _send('OKAY', 1, _peer);
    }
    return out;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
    unawaited(_chunks.cancel().catchError((Object _) {}));
  }
}

/// Fixed command with two values derived exclusively from the bundled
/// artifact. No screen content, host name or text input reaches the shell.
String adbMirrorService(Uint8List bundle) =>
    r'''exec:umask 077; d=$(mktemp -d /data/local/tmp/atermius.XXXXXXXX) || exit 1; trap 'rm -f "$d/mirror.jar"; rmdir "$d" 2>/dev/null' EXIT HUP; head -c '''
    '${bundle.length}'
    r''' > "$d/mirror.jar" && chmod 400 "$d/mirror.jar" && [ "$(sha256sum "$d/mirror.jar" | cut -d' ' -f1)" = "'''
    '${crypto.sha256.convert(bundle)}'
    r'''" ] && CLASSPATH="$d/mirror.jar" app_process / io.atermius.mirror.Mirror 2>/dev/null''';
