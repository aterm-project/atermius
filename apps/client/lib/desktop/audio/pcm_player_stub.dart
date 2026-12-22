import 'dart:typed_data';

import 'pcm_player.dart';

PcmPlayer createPcmPlayer() => _NoPlayer();

class _NoPlayer implements PcmPlayer {
  @override
  Future<bool> open(int rate, int channels) async => false;
  @override
  void add(Uint8List pcm) {}
  @override
  void setGain(double gain) {}
  @override
  void close() {}
}
