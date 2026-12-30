// Target side of attach.terminal (protocol §14.2, design §7.8, §8.4, I16):
// history then live without gap or duplicate, viewer cap and replacement,
// controller lease and takeover, input gating and caps, resize policy,
// SLOW_CONSUMER, session end, and that nothing here ever closes A's session.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/remote_access/attach/serial_ports_handler.dart';
import 'package:aterm_client/remote_access/attach/session_end_handler.dart';
import 'package:aterm_client/remote_access/attach/spawn_console_handler.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_handler.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/attach_fakes.dart';

Matcher _code(String code) =>
    throwsA(isA<RemoteAccessException>().having((e) => e.code, 'code', code));

Map<String, Object?> _attach(
  String session, {
  String mode = 'view',
  String encoding = 'utf8',
  int? columns,
  int? rows,
  int window = 262144,
}) => {
  'kind': RemoteChannelKind.attachTerminal,
  'session_id': session,
  'mode': mode,
  'encoding': encoding,
  'columns': ?columns,
  'rows': ?rows,
  'window': window,
};

Future<void> _settle() => pumpEventQueue(times: 20);

void main() {
  late FakeAttachHost host;
  late RemoteTerminalAttachments attachments;
  late TerminalAttachHandler handler;

  setUp(() {
    host = FakeAttachHost();
    attachments = RemoteTerminalAttachments(host: host);
    handler = TerminalAttachHandler(attachments);
  });

  tearDown(() => attachments.dispose());

  group('stream', () {
    for (final protocol in [
      RemoteSessionProtocol.ssh,
      RemoteSessionProtocol.telnet,
    ]) {
      test(
        'a dropped ${protocol.name} transport releases viewers while the tab stays open',
        () async {
          final session = host.add(FakeSession('s1', protocol: protocol));
          final channel = await loopOpen(
            handler,
            _attach('s1', mode: 'control'),
          );
          final other = await loopOpen(
            handler,
            _attach('s1'),
            requester: 'dev-c',
          );
          session.attachable = false;
          host.changed();
          expect(await channel.done, RemoteErrorCode.sessionNotAttachable);
          expect(await other.done, RemoteErrorCode.sessionNotAttachable);
          expect(attachments.viewerCount('s1'), 0);
          expect(session.closed, isFalse);
          session.attachable = true;
          host.changed();
          final again = await loopOpen(handler, _attach('s1', mode: 'control'));
          expect(again.info['controller'], 'you');
          await again.close();
        },
      );
    }

    test('history, then CTRL live, then live output: nothing lost or '
        'repeated around the sequence boundary', () async {
      final session = host.add(FakeSession('s1'));
      final expected = StringBuffer();
      void out(String text) {
        expected.write(text);
        session.terminal.write(text);
      }

      for (var i = 0; i < 50; i++) {
        out('before $i\r\n');
      }
      final acceptance = await handler.accept(inboundOpen(_attach('s1')));
      expect(acceptance.info['sequence'], 50);
      expect(acceptance.info['controller'], 'none');
      expect(acceptance.info['protocol'], 'ssh');
      // Output between ACCEPT and the stream start is queued, not lost.
      out('between\r\n');
      final ends = TestChannel.pair(
        kind: RemoteChannelKind.attachTerminal,
        open: _attach('s1'),
        accept: {...acceptance.info, 'window': acceptance.window},
      );
      final received = Received(ends.requester);
      unawaited(acceptance.run(ends.target));
      await _settle();
      for (var i = 0; i < 50; i++) {
        out('after $i\r\n');
      }
      await _settle();
      expect(received.history.length, acceptance.info['history_bytes']);
      final live = received.controls.firstWhere((c) => c['t'] == 'live');
      expect(live['sequence'], 50);
      expect(utf8.decode(received.bytes), expected.toString());
      expect(session.closed, isFalse);
    });

    test('history is bounded at 512 KiB', () async {
      final session = host.add(FakeSession('s1'));
      for (var i = 0; i < 300; i++) {
        session.terminal.write('${'y' * 4000}\r\n');
      }
      final acceptance = await handler.accept(inboundOpen(_attach('s1')));
      expect(
        acceptance.info['history_bytes'] as int,
        lessThanOrEqualTo(512 * 1024),
      );
    });

    test('a session that ends sends CTRL ended with the exit code, then '
        'CLOSE ended', () async {
      final session = host.add(FakeSession('s1'));
      final channel = await loopOpen(handler, _attach('s1'));
      final received = Received(channel);
      await _settle();
      session.terminal.write('bye\r\n');
      session.exit.complete(3);
      expect(await channel.done, RemoteAttachCloseCode.ended);
      final ended = received.controls.last;
      expect(ended, {'t': 'ended', 'exit_code': 3});
      expect(utf8.decode(received.bytes), contains('bye'));
      expect(attachments.viewerCount('s1'), 0);
    });

    test('a closed tab (mirror closed) ends every viewer', () async {
      final session = host.add(FakeSession('s1'));
      final a = await loopOpen(handler, _attach('s1'), requester: 'dev-b');
      final b = await loopOpen(handler, _attach('s1'), requester: 'dev-c');
      await _settle();
      await session.terminal.closeMirror();
      expect(await a.done, RemoteAttachCloseCode.ended);
      expect(await b.done, RemoteAttachCloseCode.ended);
    });
  });

  group('never closes the session', () {
    test(
      'detach, link loss and closing every channel leave it running',
      () async {
        final session = host.add(FakeSession('s1'));
        final detach = await loopOpen(
          handler,
          _attach('s1'),
          requester: 'dev-b',
        );
        late TestChannel target;
        await loopOpen(
          handler,
          _attach('s1'),
          requester: 'dev-c',
          onTarget: (t) => target = t,
        );
        await _settle();
        expect(attachments.viewerCount('s1'), 2);
        await detach.close(RemoteAttachCloseCode.detached);
        target.drop();
        await _settle();
        attachments.closeAll(RemoteErrorCode.remoteAccessOff);
        await _settle();
        expect(attachments.viewerCount('s1'), 0);
        expect(session.closed, isFalse);
        expect(host.closedSessions, isEmpty);
        // Still attachable afterwards.
        final again = await loopOpen(handler, _attach('s1'));
        expect(again.isClosed, isFalse);
      },
    );
  });

  group('viewers', () {
    test('a second attach from the same device replaces the first', () async {
      host.add(FakeSession('s1'));
      final first = await loopOpen(handler, _attach('s1'));
      final second = await loopOpen(handler, _attach('s1'));
      expect(await first.done, RemoteAttachCloseCode.replaced);
      expect(second.isClosed, isFalse);
      expect(attachments.viewerCount('s1'), 1);
    });

    test('a preview (design §7.8a) neither replaces nor counts as the '
        'device\'s viewer, and only another preview replaces it', () async {
      host.add(FakeSession('s1'));
      final viewer = await loopOpen(handler, _attach('s1'));
      final preview = await loopOpen(
        handler,
        _attach('s1'),
        tier: RemoteRequesterTier.preview,
      );
      await _settle();
      expect(viewer.isClosed, isFalse);
      expect(attachments.viewerCount('s1'), 1);
      expect(attachments.viewerDevices('s1'), {'dev-b'});
      final again = await loopOpen(
        handler,
        _attach('s1'),
        tier: RemoteRequesterTier.preview,
      );
      expect(await preview.done, RemoteAttachCloseCode.replaced);
      expect(again.isClosed, isFalse);
      expect(viewer.isClosed, isFalse);
    });

    test('a preview never gets the lease, even in control mode', () async {
      host.add(FakeSession('s1'));
      await expectLater(
        handler.accept(
          inboundOpen(
            _attach('s1', mode: 'control'),
            tier: RemoteRequesterTier.preview,
          ),
        ),
        _code(RemoteErrorCode.featureOff),
      );
    });

    test('previews do not take the 4 viewer places', () async {
      host.add(FakeSession('s1'));
      for (var i = 0; i < 4; i++) {
        await loopOpen(
          handler,
          _attach('s1'),
          requester: 'dev-$i',
          tier: RemoteRequesterTier.preview,
        );
      }
      for (var i = 0; i < 4; i++) {
        await loopOpen(handler, _attach('s1'), requester: 'dev-$i');
      }
      expect(attachments.viewerCount('s1'), 4);
    });

    test('at most 4 viewers per session', () async {
      host.add(FakeSession('s1'));
      for (var i = 0; i < 4; i++) {
        await loopOpen(handler, _attach('s1'), requester: 'dev-$i');
      }
      await expectLater(
        handler.accept(inboundOpen(_attach('s1'), requester: 'dev-9')),
        _code(RemoteErrorCode.channelLimit),
      );
    });

    test('unknown, unattachable and malformed OPENs are rejected', () async {
      host.add(FakeSession('s1'));
      host.add(FakeSession('s2', attachable: false));
      await expectLater(
        handler.accept(inboundOpen(_attach('nope'))),
        _code(RemoteErrorCode.sessionNotFound),
      );
      await expectLater(
        handler.accept(inboundOpen(_attach('s2'))),
        _code(RemoteErrorCode.sessionNotAttachable),
      );
      await expectLater(
        handler.accept(inboundOpen(_attach('s1', mode: 'admin'))),
        _code(RemoteErrorCode.protocolError),
      );
      await expectLater(
        handler.accept(inboundOpen(_attach('s1', encoding: 'latin1'))),
        _code(RemoteErrorCode.protocolError),
      );
      await expectLater(
        handler.accept(inboundOpen(_attach('s1', columns: 501, rows: 40))),
        _code(RemoteErrorCode.protocolError),
      );
    });
  });

  group('server-terminated links and the limited tier', () {
    test('no C4 kind runs on a server-terminated link', () async {
      host.add(FakeSession('s1'));
      final handlers = [
        handler,
        SpawnConsoleHandler(attachments),
        SerialPortsHandler(attachments),
        SessionEndHandler(attachments),
      ];
      for (final h in handlers) {
        await expectLater(
          h.accept(
            inboundOpen({
              'kind': h.kind,
              'session_id': 's1',
              'shell': true,
            }, serverTerminated: true),
          ),
          _code(RemoteErrorCode.unsupportedKind),
          reason: h.kind,
        );
      }
    });

    test(
      'limited grants attach view-only and cannot request control',
      () async {
        final session = host.add(FakeSession('s1'));
        await expectLater(
          handler.accept(
            inboundOpen(
              _attach('s1', mode: 'control'),
              tier: RemoteRequesterTier.limited,
            ),
          ),
          _code(RemoteErrorCode.featureOff),
        );
        final channel = await loopOpen(
          handler,
          _attach('s1'),
          tier: RemoteRequesterTier.limited,
        );
        final received = Received(channel);
        await _settle();
        await channel.sendControl({
          't': 'control',
          'action': 'request',
          'takeover': true,
        });
        await _settle();
        expect(received.controls.last['state'], 'denied');
        expect(received.controls.last['code'], RemoteErrorCode.featureOff);
        expect(attachments.remoteController('s1'), isFalse);
        await channel.send(Uint8List.fromList(utf8.encode('rm -rf /\r')));
        await _settle();
        expect(session.inputs, isEmpty);
      },
    );
  });

  group('controller lease', () {
    test('grant, busy, takeover and release', () async {
      final session = host.add(FakeSession('s1'));
      final b = await loopOpen(handler, _attach('s1', mode: 'control'));
      expect(b.info['controller'], 'you');
      expect(attachments.remoteController('s1'), isTrue);
      final c = await loopOpen(
        handler,
        _attach('s1', mode: 'control'),
        requester: 'dev-c',
      );
      // OPEN in control mode never takes over.
      expect(c.info['controller'], 'other');
      final atB = Received(b), atC = Received(c);
      await _settle();

      await c.sendControl({'t': 'control', 'action': 'request'});
      await _settle();
      expect(atC.controls.last, {
        't': 'control',
        'state': 'denied',
        'holder': 'other',
        'code': RemoteErrorCode.controlBusy,
      });

      await c.sendControl({
        't': 'control',
        'action': 'request',
        'takeover': true,
      });
      await _settle();
      expect(atC.controls.last['state'], 'granted');
      expect(atC.controls.last['holder'], 'you');
      expect(atB.controls.last['state'], 'revoked');
      expect(atB.controls.last['holder'], 'other');

      await b.send(Uint8List.fromList(utf8.encode('from b')));
      await c.send(Uint8List.fromList(utf8.encode('from c')));
      await _settle();
      expect(session.typed, 'from c');
      expect(atB.controls.last['code'], RemoteErrorCode.controlBusy);

      await c.sendControl({'t': 'control', 'action': 'release'});
      await _settle();
      expect(attachments.remoteController('s1'), isFalse);
      expect(atC.controls.last['state'], 'none');
      expect(atB.controls.last['state'], 'none');
      expect(atB.controls.last['holder'], 'none');
    });

    test('without the lease input is dropped and answered at most once a '
        'second', () async {
      final session = host.add(FakeSession('s1'));
      final b = await loopOpen(handler, _attach('s1'));
      final received = Received(b);
      for (var i = 0; i < 5; i++) {
        await b.send(Uint8List.fromList(utf8.encode('x')));
      }
      await _settle();
      expect(session.inputs, isEmpty);
      final denied = received.controls.where((c) => c['state'] == 'denied');
      expect(denied, hasLength(1));
      expect(denied.single['code'], RemoteErrorCode.controlBusy);
    });

    test('a controller that leaves frees the lease', () async {
      host.add(FakeSession('s1'));
      final b = await loopOpen(handler, _attach('s1', mode: 'control'));
      final c = await loopOpen(handler, _attach('s1'), requester: 'dev-c');
      final atC = Received(c);
      await _settle();
      await b.close(RemoteAttachCloseCode.detached);
      await _settle();
      expect(attachments.remoteController('s1'), isFalse);
      expect(atC.controls.last['holder'], 'none');
      await c.sendControl({'t': 'control', 'action': 'request'});
      await _settle();
      expect(atC.controls.last['state'], 'granted');
    });

    test('controller is "local" while A shows the tab', () async {
      host.add(FakeSession('s1', visible: true));
      final b = await loopOpen(handler, _attach('s1'));
      expect(b.info['controller'], 'local');
    });
  });

  group('input', () {
    test('a frame over 8 KiB closes the channel (PROTOCOL_ERROR)', () async {
      final session = host.add(FakeSession('s1'));
      final b = await loopOpen(handler, _attach('s1', mode: 'control'));
      // One 8 KiB + 1 payload in a single frame.
      late TestChannel target;
      final c = await loopOpen(
        handler,
        _attach('s1'),
        requester: 'dev-c',
        onTarget: (t) => target = t,
      );
      expect(c.isClosed, isFalse);
      await b.send(Uint8List(8 * 1024));
      await _settle();
      expect(session.typed.length, 8 * 1024);
      // TestChannel splits at 32 KiB, so 8 KiB + 1 stays one frame.
      await b.send(Uint8List(8 * 1024 + 1));
      expect(await b.done, RemoteErrorCode.protocolError);
      expect(session.closed, isFalse);
      expect(target.isClosed, isFalse);
    });

    test('over 64 KiB/s input is paced, never dropped', () {
      fakeAsync((async) {
        final session = host.add(FakeSession('s1'));
        late RemoteChannel b;
        loopOpen(
          handler,
          _attach('s1', mode: 'control'),
        ).then((value) => b = value);
        async.flushMicrotasks();
        for (var i = 0; i < 10; i++) {
          b.send(Uint8List.fromList(List.filled(8 * 1024, 0x61)));
        }
        async.flushMicrotasks();
        expect(session.typed.length, 64 * 1024);
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(session.typed.length, 80 * 1024);
      });
    });

    test('UTF-8 split across frames reaches the session intact', () async {
      final session = host.add(FakeSession('s1'));
      final b = await loopOpen(handler, _attach('s1', mode: 'control'));
      final bytes = utf8.encode('é世');
      await b.send(Uint8List.fromList(bytes.sublist(0, 1)));
      await b.send(Uint8List.fromList(bytes.sublist(1, 3)));
      await b.send(Uint8List.fromList(bytes.sublist(3)));
      await _settle();
      expect(session.typed, 'é世');
    });
  });

  group('resize policy', () {
    test('A\'s visible tab is authoritative; while hidden the controller\'s '
        'size applies', () async {
      final session = host.add(FakeSession('s1', visible: true));
      final b = await loopOpen(handler, _attach('s1', mode: 'control'));
      final c = await loopOpen(handler, _attach('s1'), requester: 'dev-c');
      final atC = Received(c);
      await _settle();
      await b.sendControl({'t': 'resize', 'columns': 120, 'rows': 40});
      await _settle();
      expect(session.resizes, isEmpty);
      session.visible = false;
      await c.sendControl({'t': 'resize', 'columns': 90, 'rows': 20});
      await _settle();
      expect(session.resizes, isEmpty, reason: 'not the controller');
      await b.sendControl({'t': 'resize', 'columns': 120, 'rows': 40});
      await _settle();
      expect(session.resizes, [(120, 40)]);
      // Every viewer learns the authoritative size.
      attachments.sessionResized('s1', 120, 40);
      await _settle();
      expect(atC.controls.last, {'t': 'size', 'columns': 120, 'rows': 40});
      await b.sendControl({'t': 'resize', 'columns': 9999, 'rows': 40});
      await _settle();
      expect(session.resizes, hasLength(1));
    });

    test('control mode OPEN with a size resizes only a hidden tab', () async {
      final hidden = host.add(FakeSession('s1'));
      final shown = host.add(FakeSession('s2', visible: true));
      await loopOpen(
        handler,
        _attach('s1', mode: 'control', columns: 132, rows: 43),
      );
      await loopOpen(
        handler,
        _attach('s2', mode: 'control', columns: 132, rows: 43),
      );
      expect(hidden.resizes, [(132, 43)]);
      expect(shown.resizes, isEmpty);
    });

    test(
      'the controller that takes the size has it over A\'s shown tab '
      'until A takes it back, it lets go of the lease, or it leaves',
      () async {
        final session = host.add(FakeSession('s1', visible: true));
        final b = await loopOpen(handler, _attach('s1', mode: 'control'));
        final c = await loopOpen(handler, _attach('s1'), requester: 'dev-c');
        await _settle();

        // Only the lease holder can take it.
        await c.sendControl({
          't': 'resize',
          'columns': 50,
          'rows': 20,
          'take': true,
        });
        await _settle();
        expect(attachments.sizeTaken('s1'), isFalse);
        expect(session.followed, isEmpty);

        await b.sendControl({
          't': 'resize',
          'columns': 60,
          'rows': 24,
          'take': true,
        });
        await _settle();
        expect(attachments.sizeTaken('s1'), isTrue);
        expect(session.followingViewer, isTrue);
        expect(session.resizes, isEmpty, reason: 'A\'s tab follows, scaled');
        // Its later sizes (a window drag) apply too, while A's tab is shown.
        await b.sendControl({'t': 'resize', 'columns': 70, 'rows': 26});
        await _settle();
        expect(session.followed, [(60, 24), (70, 26)]);

        // A's user took it back: B's sizes no longer apply to the shown tab.
        attachments.localTookSize('s1');
        await b.sendControl({'t': 'resize', 'columns': 80, 'rows': 30});
        await _settle();
        expect(session.followed, [(60, 24), (70, 26)]);
        expect(session.resizes, isEmpty);

        // Taken again, then C takes over the lease: A decides again.
        await b.sendControl({
          't': 'resize',
          'columns': 80,
          'rows': 30,
          'take': true,
        });
        await _settle();
        expect(session.followingViewer, isTrue);
        await c.sendControl({
          't': 'control',
          'action': 'request',
          'takeover': true,
        });
        await _settle();
        expect(attachments.sizeTaken('s1'), isFalse);
        expect(session.followingViewer, isFalse);

        // C takes it, then releases the lease.
        await c.sendControl({
          't': 'resize',
          'columns': 40,
          'rows': 16,
          'take': true,
        });
        await _settle();
        expect(session.followingViewer, isTrue);
        await c.sendControl({'t': 'control', 'action': 'release'});
        await _settle();
        expect(session.followingViewer, isFalse);

        // B gets the lease back, takes the size, and its channel goes.
        await b.sendControl({'t': 'control', 'action': 'request'});
        await b.sendControl({
          't': 'resize',
          'columns': 90,
          'rows': 28,
          'take': true,
        });
        await _settle();
        expect(session.followingViewer, isTrue);
        await b.close();
        await _settle();
        expect(session.followingViewer, isFalse);
        expect(attachments.sizeTaken('s1'), isFalse);
      },
    );
  });

  group('slow consumer', () {
    test('a viewer 512 KiB behind is dropped with SLOW_CONSUMER; the session '
        'and other viewers go on', () async {
      final session = host.add(FakeSession('s1'));
      final slow = await loopOpen(handler, _attach('s1'), requester: 'dev-b');
      final fast = await loopOpen(handler, _attach('s1'), requester: 'dev-c');
      final atSlow = Received(slow)..pause();
      final atFast = Received(fast);
      await _settle();
      final line = '${'z' * 1023}\n';
      for (var i = 0; i < 1100; i++) {
        session.terminal.write(line);
        if (i % 50 == 0) await _settle();
      }
      expect(await slow.done, RemoteErrorCode.slowConsumer);
      expect(fast.isClosed, isFalse);
      await _settle();
      expect(atFast.bytes.length, 1100 * 1024);
      expect(session.closed, isFalse);
      atSlow.resume();
    });

    test('output queued before the stream starts counts too', () async {
      final session = host.add(FakeSession('s1'));
      final acceptance = await handler.accept(inboundOpen(_attach('s1')));
      for (var i = 0; i < 600; i++) {
        session.terminal.write('${'q' * 1023}\n');
      }
      final channel = TestChannel(credit: 1 << 30);
      await acceptance.run(channel);
      expect(channel.closeReason, RemoteErrorCode.slowConsumer);
    });
  });

  test('an accepted channel whose run never starts is let go', () {
    fakeAsync((async) {
      host.add(FakeSession('s1'));
      handler.accept(inboundOpen(_attach('s1')));
      async.flushMicrotasks();
      expect(attachments.viewerCount('s1'), 1);
      async.elapse(const Duration(seconds: 31));
      expect(attachments.viewerCount('s1'), 0);
    });
  });

  group('raw serial attach', () {
    test('history from the raw ring and live bytes are byte-exact; raw input '
        'reaches the port', () async {
      final raw = FakeRawConsole();
      final session = host.add(
        FakeSession('s1', protocol: RemoteSessionProtocol.serial, raw: raw),
      );
      final all = List<int>.generate(256, (i) => i);
      raw.emit(all.sublist(0, 128));
      final channel = await loopOpen(
        handler,
        _attach('s1', mode: 'control', encoding: 'raw'),
      );
      expect(channel.info['protocol'], 'serial');
      final received = Received(channel);
      await _settle();
      raw.emit(all.sublist(128));
      await _settle();
      expect(received.bytes, all);
      expect(received.history, all.sublist(0, 128));
      await channel.send(Uint8List.fromList(all.sublist(0, 200)));
      await channel.send(Uint8List.fromList(all.sublist(200)));
      await _settle();
      expect(raw.written, all);
      expect(session.inputs, isEmpty);
    });
  });
}
