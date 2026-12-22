import 'dart:typed_data';

export 'pcm_player_stub.dart'
    if (dart.library.io) 'pcm_player_io.dart'
    if (dart.library.js_interop) 'pcm_player_web.dart'
    show createPcmPlayer;

/// Sound output of this device for signed 16-bit little-endian PCM, as
/// Windows produces it and guacd forwards it. Nothing here may throw: a device
/// that fails only stays silent.
abstract class PcmPlayer {
  /// False when this device has no usable sound output. Called once.
  Future<bool> open(int rate, int channels);

  /// Plays whole frames without blocking; drops them when it cannot keep up.
  void add(Uint8List pcm);

  /// 0..1, applied at once; 0 also silences what is already queued.
  void setGain(double gain);

  void close();
}
