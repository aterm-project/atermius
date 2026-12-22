import 'dart:io';

import 'pcm_player.dart';
import 'pcm_player_channel.dart';
import 'pcm_player_pulse.dart';
import 'pcm_player_waveout.dart';

PcmPlayer createPcmPlayer() {
  if (Platform.isWindows) return WaveOutPlayer();
  if (Platform.isLinux) return PulsePlayer();
  // Android AudioTrack, AVAudioEngine on macOS and iOS.
  return ChannelPcmPlayer();
}
