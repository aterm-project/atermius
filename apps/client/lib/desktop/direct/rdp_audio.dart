import '../desktop_audio.dart';

/// Sound of one engine worker: keeps this device's gain for whichever engine
/// handle is current and tells when the engine's answer about sound changes.
/// Null functions are an engine built without them.
class RdpAudioLink {
  RdpAudioLink({this.setGain, this.readState, int gain = full}) : _gain = gain;

  /// Gain of an engine nobody told otherwise.
  static const full = 1000;

  /// `aterm_rdp_set_audio_gain` and `aterm_rdp_audio_state` of the handle.
  final void Function(int gain)? setGain;
  final int Function()? readState;

  int _gain;
  DesktopSoundState _state = DesktopSoundState.unknown;

  set gain(int value) {
    _gain = value.clamp(0, full);
    setGain?.call(_gain);
  }

  /// For a handle just created: before its channel opens.
  void attach() {
    if (_gain != full) setGain?.call(_gain);
  }

  /// The new state, or null while it is what was told before.
  DesktopSoundState? changed() {
    final read = readState;
    if (read == null) return null;
    final state = switch (read()) {
      1 => DesktopSoundState.playing,
      2 => DesktopSoundState.noDevice,
      _ => DesktopSoundState.unknown,
    };
    if (state == _state) return null;
    return _state = state;
  }
}
