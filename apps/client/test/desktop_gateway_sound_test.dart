import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/desktop/audio/gateway_sound.dart';
import 'package:aterm_client/desktop/audio/pcm_player.dart';
import 'package:aterm_client/desktop/audio/pcm_queue.dart';
import 'package:aterm_client/desktop/audio/pcm_schedule.dart';
import 'package:aterm_client/desktop/desktop_audio.dart';
import 'package:aterm_client/desktop/desktop_display.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/guacamole_protocol.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

class _Player implements PcmPlayer {
  _Player({this.device = true});
  final bool device;
  (int, int)? format;
  final chunks = <List<int>>[];
  final gains = <double>[];
  bool closed = false;

  @override
  Future<bool> open(int rate, int channels) async {
    format = (rate, channels);
    return device;
  }

  @override
  void add(Uint8List pcm) => chunks.add(pcm.toList());
  @override
  void setGain(double gain) => gains.add(gain);
  @override
  void close() => closed = true;
}

/// A native output on a clock the test moves.
class _Queued extends QueuedPcmPlayer {
  _Queued(this.time) : super(clock: () => time.first);
  final List<double> time;
  final writes = <Uint8List>[];
  int flushes = 0;

  @override
  bool get scalesSamples => true;
  @override
  Future<bool> openDevice(int rate, int channels) async => true;
  @override
  void write(Uint8List pcm) => writes.add(pcm);
  @override
  void flush() => flushes++;
  @override
  void closeDevice() {}
}

const _mime = 'audio/L16;rate=44100,channels=2';

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), true);
}

HostRecord _host(RdpAudioMode mode) => HostRecord(
  id: 'h',
  name: 'H',
  address: 'h',
  protocol: HostProtocol.rdp,
  manifest: RdpSettings(audio: mode).applyTo(null),
);

void main() {
  test('only the PCM guacd sends is understood', () {
    expect(parsePcmMimetype(_mime), (rate: 44100, channels: 2));
    expect(
      parsePcmMimetype('audio/L16;rate=8000,channels=1'),
      (rate: 8000, channels: 1),
    );
    for (final other in [
      'audio/L8;rate=44100,channels=2',
      'audio/L16',
      'audio/L16;rate=44100',
      'audio/L16;rate=44100,channels=6',
      'audio/L16;rate=999999,channels=2',
      'audio/L16;rate=4000,channels=2',
      'audio/L16;channels=2,rate=44100',
      'audio/L16;rate=44100,channels=2;x',
      'audio/ogg',
    ]) {
      expect(parsePcmMimetype(other), null, reason: other);
    }
  });

  test('streams are acknowledged, played, reopened and ended', () async {
    final audio = DesktopAudio(), sent = <List<Object>>[];
    final players = <_Player>[];
    final sound = GatewaySound(
      audio: audio,
      send: sent.add,
      createPlayer: () {
        players.add(_Player());
        return players.last;
      },
    );
    final chunk = base64Encode([1, 0, 2, 0]);
    expect(sound.take(['blob', '1', chunk]), false, reason: 'not opened');
    expect(sound.take(['audio', '1', _mime]), true);
    expect(sent.last, ['ack', 1, 'OK', 0]);
    await Future<void>.delayed(Duration.zero);
    expect(audio.state, DesktopSoundState.playing);
    expect(players.single.format, (44100, 2));
    expect(players.single.gains, [1.0]);
    expect(sound.take(['blob', '1', chunk]), true);
    expect(players.single.chunks, [
      [1, 0, 2, 0],
    ]);
    expect(sound.take(['blob', '1', '***']), true, reason: 'a bad chunk');
    expect(sent.last, ['ack', 1, 'OK', 0]);
    audio.setMuted(true);
    expect(players.single.gains.last, 0);
    // guacd reopens a stream it resets; the same format keeps the output.
    expect(sound.take(['end', '1']), true);
    expect(sound.take(['blob', '1', chunk]), false);
    expect(sound.take(['audio', '1', _mime]), true);
    expect(players, hasLength(1));
    expect(sound.take(['audio', '1', 'audio/L16;rate=22050,channels=1']), true);
    await Future<void>.delayed(Duration.zero);
    expect(players, hasLength(2));
    expect(players.first.closed, true);
    expect(players.last.format, (22050, 1));
    expect(players.last.gains, [0.0], reason: 'mute stays');
    // What it cannot play is the display's to refuse.
    expect(sound.take(['audio', '3', 'audio/ogg']), false);
    expect(sound.take(['blob', '3', chunk]), false);
    // A stream number used for a picture is no longer sound.
    expect(sound.take(['img', '1', '14', '0', 'image/png', '0', '0']), false);
    expect(sound.take(['blob', '1', chunk]), false);
    expect(sound.take(['sync', '1']), false);
    sound.close();
    expect(players.last.closed, true);
    expect(sound.take(['audio', '1', _mime]), false);
  });

  test('a device without sound output says so and keeps reading', () async {
    final audio = DesktopAudio(), sent = <List<Object>>[];
    final player = _Player(device: false);
    final sound = GatewaySound(
      audio: audio,
      send: sent.add,
      createPlayer: () => player,
    );
    sound.take(['audio', '1', _mime]);
    await Future<void>.delayed(Duration.zero);
    expect(audio.state, DesktopSoundState.noDevice);
    expect(sound.take(['blob', '1', 'AAAA']), true);
    expect(player.chunks, isEmpty);
    expect(player.closed, true);
  });

  test('sound that guacd never announced plays all the same', () async {
    for (final frame in [
      ['sync', '5'],
      ['nop'],
    ]) {
      final audio = DesktopAudio();
      final player = _Player();
      final sound = GatewaySound(
        audio: audio,
        send: (_) {},
        createPlayer: () => player,
      );
      expect(sound.take(['blob', '1', 'AAAA']), false, reason: 'a picture?');
      expect(sound.take(frame), false);
      expect(sound.take(['blob', '1', 'AAAA']), true);
      await Future<void>.delayed(Duration.zero);
      expect(audio.state, DesktopSoundState.playing);
      expect(sound.take(['blob', '1', 'AAAA']), true);
      expect(player.chunks, hasLength(1));
      sound.close();
    }
  });

  test('a picture on the first stream is not taken for sound', () {
    GatewaySound make() => GatewaySound(
      audio: DesktopAudio(),
      send: (_) {},
      createPlayer: _Player.new,
    );
    // Ended before the next frame.
    var sound = make();
    for (final v in [
      ['blob', '1', 'AAAA'],
      ['end', '1'],
      ['sync', '5'],
      ['blob', '1', 'AAAA'],
    ]) {
      expect(sound.take(v), false);
    }
    // Announced as a picture.
    sound = make();
    for (final v in [
      ['img', '1', '14', '0', 'image/png', '0', '0'],
      ['blob', '1', 'AAAA'],
      ['sync', '5'],
      ['blob', '1', 'AAAA'],
      ['sync', '6'],
      ['blob', '1', 'AAAA'],
    ]) {
      expect(sound.take(v), false);
    }
    // Any other stream.
    sound = make();
    for (final v in [
      ['blob', '3', 'AAAA'],
      ['sync', '5'],
      ['blob', '3', 'AAAA'],
    ]) {
      expect(sound.take(v), false);
    }
  });

  test('the schedule starts with a buffer and never falls far behind', () {
    final schedule = PcmSchedule(lead: 0.1, maxAhead: 0.35);
    var next = schedule.add(1, 0.1);
    expect(next.start, closeTo(1.1, 1e-9));
    expect((next.skip, next.silence), (false, 0.1));
    next = schedule.add(1.01, 0.1);
    expect(next.start, closeTo(1.2, 1e-9));
    expect((next.skip, next.silence), (false, 0));
    // 0.38 s would be queued: this chunk is left out, the queue plays on.
    expect(schedule.add(1.02, 0.1).skip, true);
    next = schedule.add(1.1, 0.1);
    expect(next.skip, false);
    expect(next.start, closeTo(1.3, 1e-9));
    // After a silence it starts afresh.
    next = schedule.add(9, 0.1);
    expect((next.skip, next.silence), (false, 0.1));
    expect(next.start, closeTo(9.1, 1e-9));
  });

  test('sound that arrives in bursts plays without holes', () {
    const chunk = 0.034;
    final schedule = PcmSchedule();
    var holes = 0, skipped = 0;
    var ahead = 0.0;
    // Chunks recorded from [from] to [to]; what falls into a stall arrives
    // together at its end.
    void play(double from, double to, {double every = 1, double stall = 0}) {
      holes = skipped = 0;
      for (var made = from; made < to; made += chunk) {
        final into = (made - from) % every;
        final now = into < stall ? made - into + stall : made;
        final next = schedule.add(now, chunk);
        if (next.silence > 0) holes++;
        if (next.skip) skipped++;
        if (!next.skip) ahead = next.start + chunk - now;
        expect(ahead, lessThanOrEqualTo(0.6 + 1e-9));
      }
    }

    play(1, 4, every: 1, stall: 0.35);
    expect(holes, lessThanOrEqualTo(2), reason: 'only until a stall is known');
    play(4, 34, every: 1, stall: 0.35);
    expect((holes, skipped), (0, 0));
    // A line that has become steady: sound moves back to the picture.
    play(34, 60);
    expect(holes, 0);
    expect(ahead, lessThan(0.2));
    expect(skipped, inInclusiveRange(1, 20));
    // Three seconds at once: a jump, and no more than the limit waits.
    play(60, 66, every: 6, stall: 3);
    expect(holes, 1);
  });

  test('a native output buffers, scales and empties when muted', () async {
    final time = [0.0];
    final player = _Queued(time);
    await player.open(10000, 1);
    final pcm = Uint8List.fromList([0xe8, 0x03, 0x18, 0xfc, 7]); // ±1000
    player.add(pcm);
    expect(player.writes.first, hasLength(2000), reason: '0.1 s of silence');
    expect(player.writes.last, pcm.sublist(0, 4), reason: 'whole frames');
    player.setGain(0.5);
    player.add(pcm);
    expect(player.writes.last, [0xf4, 0x01, 0x0c, 0xfe]);
    final written = player.writes.length;
    player.setGain(0);
    expect(player.flushes, 1);
    player.add(pcm);
    expect(player.writes, hasLength(written));
    player.setGain(1);
    player.add(pcm);
    expect(player.writes, hasLength(written + 2), reason: 'starts afresh');
  });

  test('sound does not wait for the picture', () async {
    final source = StreamController<List<String>>();
    final heard = <String>[], painted = <String>[];
    final painting = Completer<void>();
    final subscription =
        separateSound(source.stream, (v) {
          if (v.first != 'blob') return false;
          heard.add(v[1]);
          return true;
        }, limit: 4).asyncMap((v) async {
          await painting.future;
          painted.add(v[1]);
        }).listen((_) {});
    source
      ..add(['img', 'a'])
      ..add(['blob', '1'])
      ..add(['img', 'b'])
      ..add(['blob', '2']);
    await Future<void>.delayed(Duration.zero);
    expect(heard, ['1', '2']);
    expect(painted, isEmpty);
    // Far behind, the source is paused so that nothing piles up unbounded.
    for (var i = 0; i < 6; i++) {
      source.add(['img', '$i']);
    }
    await Future<void>.delayed(Duration.zero);
    expect(source.isPaused, true);
    painting.complete();
    await _until(() => painted.length == 8);
    expect(painted, ['a', 'b', '0', '1', '2', '3', '4', '5']);
    expect(source.isPaused, false);
    await subscription.cancel();
    expect(source.hasListener, false);
    await source.close();
  });

  test('a keep-alive of the gateway is answered', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final parser = GuacamoleParser(), received = <List<String>>[];
    Socket? peer;
    server.listen((socket) {
      peer = socket;
      socket.listen((bytes) {
        for (final v in parser.add(utf8.decode(bytes))) {
          received.add(v);
          if (v.first == 'select') {
            socket.write(guacamoleInstruction(['args', 'VERSION_1_5_0']));
          } else if (v.first == 'connect') {
            socket.write(guacamoleInstruction(['nop']));
          }
        }
      });
    });
    final session = DesktopSession();
    addTearDown(() async {
      peer?.destroy();
      await server.close();
      await session.close();
    });
    await session.connectLocal(
      _host(RdpAudioMode.off),
      guacdPort: server.port,
    );
    await _until(() => received.any((v) => v.first == 'nop'));
    expect(received.last, ['nop']);
  });

  test('a session the gateway ended does not blame the sign-in', () async {
    for (final (code, message) in [
      ('776', currentL10n.remoteDesktopConnectionClosed),
      ('523', currentL10n.remoteDesktopDisconnected),
      ('769', currentL10n.remoteDesktopConnectionFailedCodeLast('769')),
    ]) {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await expectLater(
        display.instruction(['error', 'ended', code]),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', message),
        ),
      );
    }
  });

  test('a local guacd is asked for sound as the Host says', () async {
    for (final (mode, mimetype, disabled, console, state) in [
      (RdpAudioMode.local, true, 'false', 'false', DesktopSoundState.playing),
      (
        RdpAudioMode.remote,
        false,
        'true',
        'true',
        DesktopSoundState.disabledByHost,
      ),
      (
        RdpAudioMode.off,
        false,
        'true',
        'false',
        DesktopSoundState.disabledByHost,
      ),
    ]) {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final parser = GuacamoleParser(), received = <List<String>>[];
      Socket? peer;
      unawaited(
        server.first.then((socket) {
          peer = socket;
          socket.listen((bytes) {
            for (final v in parser.add(utf8.decode(bytes))) {
              received.add(v);
              if (v.first == 'select') {
                socket.write(
                  guacamoleInstruction([
                    'args',
                    'VERSION_1_5_0',
                    'disable-audio',
                    'console-audio',
                  ]),
                );
              } else if (v.first == 'connect') {
                socket.write(guacamoleInstruction(['audio', 1, _mime]));
              }
            }
          });
        }),
      );
      final players = <_Player>[];
      final session = DesktopSession(
        pcmPlayerForTesting: () {
          players.add(_Player());
          return players.last;
        },
      );
      addTearDown(() async {
        peer?.destroy();
        await server.close();
        await session.close();
      });
      await session.connectLocal(_host(mode), guacdPort: server.port);
      List<String> first(String name) =>
          received.firstWhere((v) => v.first == name);
      await _until(
        () => received.any((v) => v.first == 'ack'),
      );
      expect(first('audio'), ['audio', if (mimetype) 'audio/L16'], reason: '$mode');
      expect(first('connect').sublist(2), [disabled, console], reason: '$mode');
      await _until(() => session.audio.state == state);
      if (mode == RdpAudioMode.local) {
        expect(first('ack'), ['ack', '1', 'OK', '0']);
        session.audio.setMuted(true);
        expect(players.single.gains.last, 0);
      } else {
        // Sound nobody asked for is refused like before.
        expect(first('ack'), ['ack', '1', 'Unsupported', '256']);
        expect(players, isEmpty);
      }
      peer?.destroy();
      await session.close();
      expect(session.audio.state, DesktopSoundState.unknown);
      expect(players.every((p) => p.closed), true);
      expect(session.audio.muted, mode == RdpAudioMode.local, reason: 'kept');
    }
  });
}
