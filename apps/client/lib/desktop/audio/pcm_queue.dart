import 'dart:typed_data';

import 'pcm_player.dart';
import 'pcm_schedule.dart';

/// A native output that plays what it is given in order. The schedule
/// estimates how much it still holds.
abstract class QueuedPcmPlayer implements PcmPlayer {
  QueuedPcmPlayer({double Function()? clock}) {
    final watch = Stopwatch()..start();
    _now = clock ?? () => watch.elapsedMicroseconds / 1e6;
  }

  late final double Function() _now;
  final _schedule = PcmSchedule();
  int _rate = 0, _channels = 0;
  double _gain = 1;
  double get gain => _gain;

  /// Whether the output cannot change its own volume, so that samples are
  /// scaled here before they are queued.
  bool get scalesSamples;

  Future<bool> openDevice(int rate, int channels);
  void write(Uint8List pcm);

  /// Throws away everything queued.
  void flush();
  void applyGain(double gain) {}
  void closeDevice();

  @override
  Future<bool> open(int rate, int channels) async {
    _rate = rate;
    _channels = channels;
    final opened = await openDevice(rate, channels);
    if (opened) applyGain(_gain);
    return opened;
  }

  @override
  void add(Uint8List pcm) {
    if (_rate == 0 || (scalesSamples && _gain == 0)) return;
    final frame = 2 * _channels;
    final bytes = pcm.length - pcm.length % frame;
    if (bytes == 0) return;
    final next = _schedule.add(_now(), bytes / frame / _rate);
    if (next.flush) flush();
    if (next.silence > 0) {
      write(Uint8List((next.silence * _rate).round() * frame));
    }
    final whole = Uint8List.sublistView(pcm, 0, bytes);
    write(scalesSamples && _gain != 1 ? scalePcm16(whole, _gain) : whole);
  }

  @override
  void setGain(double gain) {
    if (gain == _gain) return;
    final wasSilent = _gain == 0;
    _gain = gain;
    if (scalesSamples && gain == 0 && !wasSilent && _rate != 0) {
      flush();
      _schedule.reset();
    }
    applyGain(gain);
  }

  @override
  void close() {
    _rate = 0;
    closeDevice();
  }
}

/// A copy of little-endian 16-bit samples at [gain] (0..1).
Uint8List scalePcm16(Uint8List pcm, double gain) {
  final input = ByteData.sublistView(pcm);
  final out = Uint8List(pcm.length);
  final output = ByteData.sublistView(out);
  for (var i = 0; i + 1 < pcm.length; i += 2) {
    output.setInt16(
      i,
      (input.getInt16(i, Endian.little) * gain).round(),
      Endian.little,
    );
  }
  return out;
}
