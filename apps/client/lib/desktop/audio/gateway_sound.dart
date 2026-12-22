import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../desktop_audio.dart';
import 'pcm_player.dart';

/// `audio/L16;rate=44100,channels=2`, the form guacd sends; null for anything
/// else.
({int rate, int channels})? parsePcmMimetype(String mimetype) {
  final match = _pcm.firstMatch(mimetype);
  if (match == null) return null;
  final rate = int.parse(match[1]!);
  if (rate < 8000 || rate > 192000) return null;
  return (rate: rate, channels: int.parse(match[2]!));
}

final _pcm = RegExp(r'^audio/L16;rate=([0-9]{4,6}),channels=([12])$');

/// What is known about the first stream of a connection.
enum _FirstStream { silent, heard, goesOn, announced }

/// Instructions that open a stream for something other than sound.
const _naming = {'img', 'video', 'file', 'pipe', 'clipboard', 'argv'};

/// The sound streams of one gateway connection. guacd sends PCM in `audio`,
/// `blob` and `end` instructions and reopens the stream when the format
/// changes.
class GatewaySound {
  GatewaySound({
    required this.audio,
    required this.send,
    PcmPlayer Function()? createPlayer,
  }) : _createPlayer = createPlayer ?? createPcmPlayer;

  final DesktopAudio audio;
  final void Function(List<Object>) send;
  final PcmPlayer Function() _createPlayer;

  final _streams = <int>{};

  /// guacd (seen with 1.6.0) sometimes starts the sound while this client is
  /// still joining and then never announces it here, though every chunk
  /// arrives. It opens the sound before any other stream of a session, so the
  /// first stream is taken for sound when nothing announced it and it goes on
  /// from one frame to the next, which a picture never does.
  static const _first = 1, _firstFormat = (rate: 44100, channels: 2);
  var _firstStream = _FirstStream.silent;
  PcmPlayer? _player;
  ({int rate, int channels})? _format;
  bool _ready = false, _closed = false;

  /// Whether [instruction] belonged to sound and is done with. Everything else,
  /// including audio it cannot play, is the display's.
  bool take(List<String> instruction) {
    if (_closed) return false;
    final opcode = instruction[0];
    if (opcode == 'sync' || opcode == 'nop') {
      if (_firstStream == _FirstStream.heard) {
        _firstStream = _FirstStream.goesOn;
      }
      return false;
    }
    if (instruction.length < 2) return false;
    final names = _naming.contains(opcode);
    if (!names && opcode != 'audio' && opcode != 'blob' && opcode != 'end') {
      return false;
    }
    final index = int.tryParse(instruction[1]);
    if (index == _first && opcode != 'blob') {
      _firstStream = opcode == 'end'
          ? _FirstStream.silent
          : _FirstStream.announced;
    }
    if (names) {
      // A stream number that names something else now.
      _streams.remove(index);
      return false;
    }
    if (index == null) return false;
    if (opcode == 'audio') {
      final format = instruction.length == 3
          ? parsePcmMimetype(instruction[2])
          : null;
      if (format == null ||
          (!_streams.contains(index) && _streams.length >= 4)) {
        _streams.remove(index);
        return false;
      }
      _streams.add(index);
      _open(format);
      send(['ack', index, 'OK', 0]);
      return true;
    }
    if (!_streams.contains(index)) {
      if (index != _first || opcode != 'blob') return false;
      if (_firstStream == _FirstStream.silent) {
        _firstStream = _FirstStream.heard;
      }
      if (_firstStream != _FirstStream.goesOn) return false;
      _firstStream = _FirstStream.announced;
      _streams.add(index);
      _open(_firstFormat);
    }
    if (opcode == 'end') {
      _streams.remove(index);
      return true;
    }
    if (_ready && instruction.length == 3 && instruction[2].length <= 65536) {
      try {
        _player?.add(base64Decode(instruction[2]));
      } on FormatException {
        // One chunk of sound is not worth the session.
      }
    }
    send(['ack', index, 'OK', 0]);
    return true;
  }

  void _open(({int rate, int channels}) format) {
    if (_format == format) return;
    _format = format;
    _release();
    final player = _createPlayer();
    _player = player;
    unawaited(_start(player, format));
  }

  Future<void> _start(
    PcmPlayer player,
    ({int rate, int channels}) format,
  ) async {
    var opened = false;
    try {
      opened = await player.open(format.rate, format.channels);
    } catch (error) {
      debugPrint('Desktop sound output failed: $error');
    }
    // Replaced or closed while the device opened.
    if (_closed || !identical(_player, player)) {
      player.close();
      return;
    }
    if (!opened) {
      player.close();
      _player = null;
      audio.state = DesktopSoundState.noDevice;
      return;
    }
    _ready = true;
    audio.output = player.setGain;
    audio.state = DesktopSoundState.playing;
  }

  void _release() {
    final player = _player;
    if (player == null) return;
    _player = null;
    _ready = false;
    audio.output = null;
    player.close();
  }

  void close() {
    _closed = true;
    _streams.clear();
    _release();
  }
}

/// Hands sound to [sound] as it arrives and everything else to the returned
/// stream, so that sound never waits for the picture to be painted. The source
/// is only paused once [limit] instructions wait for the painter.
Stream<List<String>> separateSound(
  Stream<List<String>> instructions,
  bool Function(List<String>) sound, {
  int limit = 512,
}) {
  late final StreamController<List<String>> picture;
  StreamSubscription<List<String>>? source;
  var waiting = 0, paused = false;
  picture = StreamController<List<String>>(
    onListen: () {
      source = instructions.listen(
        (instruction) {
          if (sound(instruction)) return;
          picture.add(instruction);
          if (++waiting >= limit && !paused) {
            paused = true;
            source?.pause();
          }
        },
        onError: picture.addError,
        onDone: picture.close,
      );
    },
    onCancel: () => source?.cancel(),
  );
  return picture.stream.map((instruction) {
    if (--waiting <= limit ~/ 2 && paused) {
      paused = false;
      source?.resume();
    }
    return instruction;
  });
}
