import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'pcm_player.dart';
import 'pcm_schedule.dart';

PcmPlayer createPcmPlayer() => _WebAudioPlayer();

/// Web Audio: each chunk is a buffer scheduled against the audio clock.
/// Browsers keep a context suspended until the user has interacted with the
/// page; until then sound is dropped, never stored up.
class _WebAudioPlayer implements PcmPlayer {
  static const _gestures = ['pointerdown', 'keydown', 'touchend'];

  web.AudioContext? _context;
  web.GainNode? _gainNode;
  JSFunction? _wake;
  final _queued = <web.AudioBufferSourceNode>[];
  final _schedule = PcmSchedule();
  int _channels = 0;
  double _gain = 1;

  @override
  Future<bool> open(int rate, int channels) async {
    try {
      // At the stream's own rate, so that chunks join without resampling.
      final context = web.AudioContext(
        web.AudioContextOptions(sampleRate: rate),
      );
      final gain = context.createGain();
      gain.gain.value = _gain;
      gain.connect(context.destination);
      _context = context;
      _gainNode = gain;
      _channels = channels;
      final wake = ((web.Event _) => _resume()).toJS;
      _wake = wake;
      for (final type in _gestures) {
        web.document.addEventListener(type, wake, true.toJS);
      }
      _resume();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _resume() {
    final context = _context;
    if (context != null && context.state == 'suspended') {
      // Refused without a gesture; the next one tries again.
      context.resume().toDart.then((_) {}, onError: (Object _) {});
    }
  }

  @override
  void add(Uint8List pcm) {
    final context = _context, gain = _gainNode;
    if (context == null || gain == null) return;
    if (context.state != 'running') {
      _resume();
      return;
    }
    final frames = pcm.length ~/ (2 * _channels);
    if (frames == 0) return;
    try {
      final next = _schedule.add(
        context.currentTime,
        frames / context.sampleRate,
      );
      if (next.skip) return;
      final buffer = context.createBuffer(_channels, frames, context.sampleRate);
      final samples = ByteData.sublistView(pcm);
      for (var channel = 0; channel < _channels; channel++) {
        final data = Float32List(frames);
        for (var i = 0; i < frames; i++) {
          data[i] =
              samples.getInt16(2 * (i * _channels + channel), Endian.little) /
              32768;
        }
        buffer.copyToChannel(data.toJS, channel);
      }
      final source = context.createBufferSource()
        ..buffer = buffer
        ..connect(gain);
      source.onended = ((web.Event _) {
        _queued.remove(source);
      }).toJS;
      source.start(next.start);
      _queued.add(source);
    } catch (_) {
      // This chunk is lost; the desktop goes on.
    }
  }

  void _stopQueued() {
    for (final source in _queued) {
      try {
        source.stop();
      } catch (_) {}
    }
    _queued.clear();
  }

  @override
  void setGain(double gain) {
    _gain = gain;
    _gainNode?.gain.value = gain;
  }

  @override
  void close() {
    final context = _context, wake = _wake;
    _context = null;
    _gainNode = null;
    _wake = null;
    if (wake != null) {
      for (final type in _gestures) {
        web.document.removeEventListener(type, wake, true.toJS);
      }
    }
    _stopQueued();
    context?.close().toDart.then((_) {}, onError: (Object _) {});
  }
}
