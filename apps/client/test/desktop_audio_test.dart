import 'package:aterm_client/desktop/desktop_audio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('mute keeps the volume and reaches a player that comes later', () {
    final audio = DesktopAudio();
    addTearDown(audio.dispose);
    final applied = <double>[];
    audio.setVolume(.4);
    audio.setMuted(true);
    audio.output = applied.add;
    expect(applied, [0]);
    audio.setMuted(false);
    expect(applied, [0, .4]);
    expect(audio.volume, .4);
  });

  test('raising the volume while muted unmutes', () {
    final audio = DesktopAudio()..setMuted(true);
    addTearDown(audio.dispose);
    audio.setVolume(1);
    expect(audio.muted, isFalse);
    expect(audio.gain, 1);
  });
}
