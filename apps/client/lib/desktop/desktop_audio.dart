import 'package:flutter/foundation.dart';

/// Why a session has no sound here, or that it has.
enum DesktopSoundState {
  /// Nothing is known yet: not connected, or the path cannot tell.
  unknown,

  /// Sound of the remote computer plays on this device.
  playing,

  /// The Host is set to leave the sound on the remote computer or off.
  disabledByHost,

  /// This device has no sound output.
  noDevice,

  /// This connection path or client cannot carry sound.
  unsupported,
}

/// Sound of one remote desktop session, whichever path it takes: the built-in
/// engine or a gateway stream. The session owns it; the path that plays sets
/// [state] and [output]; buttons use the rest. Mute and volume are of this
/// session on this device: never saved to the Host, kept over a reconnect.
class DesktopAudio extends ChangeNotifier {
  DesktopSoundState _state = DesktopSoundState.unknown;
  DesktopSoundState get state => _state;
  set state(DesktopSoundState value) {
    if (_state == value || _disposed) return;
    _state = value;
    notifyListeners();
  }

  bool _muted = false;
  bool get muted => _muted;

  double _volume = 1;

  /// 0..1; kept while muted.
  double get volume => _volume;

  /// What the player should apply now.
  double get gain => _muted ? 0 : _volume;

  void Function(double gain)? _output;

  /// Set by the player of the current connection; null when it ended. The
  /// current gain is applied at once.
  set output(void Function(double gain)? value) {
    _output = value;
    value?.call(gain);
  }

  void setMuted(bool value) {
    if (_muted == value || _disposed) return;
    _muted = value;
    _apply();
  }

  /// Moving the volume up from silence also unmutes.
  void setVolume(double value) {
    final next = value.clamp(0.0, 1.0).toDouble();
    if (_disposed || (_volume == next && !(_muted && next > 0))) return;
    _volume = next;
    if (next > 0) _muted = false;
    _apply();
  }

  void _apply() {
    _output?.call(gain);
    notifyListeners();
  }

  bool _disposed = false;
  @override
  void dispose() {
    _disposed = true;
    _output = null;
    super.dispose();
  }
}
