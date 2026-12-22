import 'dart:async';

import 'package:aterm_client/desktop/desktop_audio.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/direct/rdp_audio.dart';
import 'package:aterm_client/desktop/rdp_features.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

class _Connection implements DirectDesktopConnection {
  final controller = StreamController<DesktopEvent>();
  final gains = <int>[];
  @override
  Stream<DesktopEvent> get events => controller.stream;
  @override
  Future<void> close() async {
    if (!controller.isClosed) await controller.close();
  }

  @override
  void send(List<Object> command) {
    if (command case ['audioGain', final int gain]) gains.add(gain);
  }

  @override
  void paste(String text) {}
}

const _engine = RdpFeatures(RdpFeatures.configV1 | RdpFeatures.audioOut);

HostRecord _host({
  HostProtocol protocol = HostProtocol.rdp,
  RdpAudioMode audio = RdpAudioMode.local,
}) {
  final host = HostRecord(
    id: 'win',
    name: 'Win',
    address: 'win.example',
    protocol: protocol,
  );
  if (protocol != HostProtocol.rdp) return host;
  return host.copyWith(
    manifest: RdpSettings(audio: audio).applyTo(host.manifest),
  );
}

void main() {
  group('the worker link', () {
    test('an engine without the exports is left alone', () {
      final link = RdpAudioLink()
        ..attach()
        ..gain = 0;
      expect(link.changed(), isNull);
    });

    test('a gain set before connecting reaches every new handle', () {
      final set = <int>[];
      final link = RdpAudioLink(setGain: set.add, gain: 250)..attach();
      expect(set, [250]);
      link.gain = 1400;
      link.attach(); // full again: a new handle needs nothing
      expect(set, [250, 1000]);
      link.gain = 0;
      link.attach(); // the graphics retry keeps the mute
      expect(set, [250, 1000, 0, 0]);
    });

    test('the state is told only when it changes', () {
      var engine = 0;
      final link = RdpAudioLink(readState: () => engine);
      expect(link.changed(), isNull);
      engine = 1;
      expect(link.changed(), DesktopSoundState.playing);
      expect(link.changed(), isNull);
      engine = 2;
      expect(link.changed(), DesktopSoundState.noDevice);
      engine = 0;
      expect(link.changed(), DesktopSoundState.unknown);
    });
  });

  group('the session', () {
    Future<(DesktopSession, List<_Connection>)> connect(
      HostRecord host, {
      RdpFeatures features = _engine,
      void Function(DesktopAudio)? before,
    }) async {
      final connections = <_Connection>[];
      final session = DesktopSession(
        directConnectionForTesting: (_) {
          final connection = _Connection();
          connections.add(connection);
          return connection;
        },
      )..rdpFeaturesForTesting = features;
      addTearDown(() async {
        await session.close();
        session.dispose();
      });
      before?.call(session.audio);
      await session.connectLocal(host);
      return (session, connections);
    }

    Future<void> deliver(_Connection connection, DesktopEvent event) async {
      connection.controller.add(event);
      await Future<void>.delayed(Duration.zero);
    }

    test('mute before connecting applies to the new connection', () async {
      final (_, connections) = await connect(
        _host(),
        before: (audio) => audio.setMuted(true),
      );
      expect(connections.single.gains, [0]);
    });

    test('nothing is sent to an engine that is already at full', () async {
      final (session, connections) = await connect(_host());
      expect(connections.single.gains, isEmpty);
      expect(session.audio.state, DesktopSoundState.unknown);
      session.audio.setVolume(0.5);
      session.audio.setMuted(true);
      session.audio.setMuted(false);
      expect(connections.single.gains, [500, 0, 500]);
    });

    test('the volume stays over a reconnect', () async {
      final (session, connections) = await connect(_host());
      session.audio.setVolume(0.3);
      connections.single.controller.addError(StateError('Disconnected'));
      await Future<void>.delayed(Duration.zero);
      await session.reconnect();
      expect(connections.last.gains, [300]);
      session.audio.setMuted(true);
      expect(connections.last.gains, [300, 0]);
      expect(connections.first.gains, [300]);
    });

    test('the engine reports whether sound plays', () async {
      final (session, connections) = await connect(_host());
      await deliver(
        connections.single,
        DesktopAudioState(DesktopSoundState.noDevice),
      );
      expect(session.audio.state, DesktopSoundState.noDevice);
      await deliver(
        connections.single,
        DesktopAudioState(DesktopSoundState.playing),
      );
      expect(session.audio.state, DesktopSoundState.playing);
    });

    for (final mode in [RdpAudioMode.remote, RdpAudioMode.off]) {
      test('sound ${mode.name} by the Host says so', () async {
        final (session, _) = await connect(_host(audio: mode));
        expect(session.audio.state, DesktopSoundState.disabledByHost);
      });
    }

    test('an engine without audio and VNC cannot play', () async {
      final (old, _) = await connect(
        _host(),
        features: const RdpFeatures(RdpFeatures.configV1),
      );
      expect(old.audio.state, DesktopSoundState.unsupported);
      final (vnc, _) = await connect(_host(protocol: HostProtocol.vnc));
      expect(vnc.audio.state, DesktopSoundState.unsupported);
    });
  });
}
