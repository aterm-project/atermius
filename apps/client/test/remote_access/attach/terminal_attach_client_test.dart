// RemoteAttachedConsole (design §9, "Terminal adapter on C"): view-only
// input gating, frames of at most 8 KiB at most 64 KiB/s, resize only with
// the lease, control requests, raw serial bytes, and close() = detach.
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/app_controller.dart' show TerminalTabSession;
import 'package:aterm_client/remote_access/attach/terminal_attach_client.dart';
import 'package:aterm_client/remote_access/attach/terminal_attach_handler.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/attach_fakes.dart';

TestChannel _channel({String controller = 'none', String protocol = 'ssh'}) =>
    TestChannel(
      info: {
        'window': 262144,
        'columns': 80,
        'rows': 24,
        'history_bytes': 0,
        'sequence': 0,
        'controller': controller,
        'protocol': protocol,
      },
      credit: 1 << 30,
    );

void main() {
  test('a tab attached to a terminal of another device takes the touch key '
      'bar; a plain console tab does not', () async {
    final tab = TerminalTabSession(id: 'attached', host: null);
    expect(tab.takesTerminalKeybar, isFalse);
    final console = RemoteAttachedConsole(_channel(), raw: false);
    tab.console = console;
    expect(tab.takesTerminalKeybar, isTrue);
    await console.close();
  });

  test('view only: input goes nowhere until the lease is granted', () async {
    final channel = _channel();
    final console = RemoteAttachedConsole(channel, raw: false);
    expect(console.control.value.holding, isFalse);
    console.input('ls\r');
    console.resize(100, 30);
    await pumpEventQueue();
    expect(channel.sent, isEmpty);

    final asking = console.requestControl();
    await pumpEventQueue();
    expect(channel.sentControls.last, {
      't': 'control',
      'action': 'request',
      'takeover': false,
    });
    channel.receiveControl({
      't': 'control',
      'state': 'granted',
      'holder': 'you',
    });
    await asking;
    expect(console.control.value.holding, isTrue);
    // The size asked while view-only goes out with the lease.
    expect(channel.sentControls.last, {
      't': 'resize',
      'columns': 100,
      'rows': 30,
    });
    console.input('ls\r');
    await pumpEventQueue();
    expect(utf8.decode(channel.sentBytes), 'ls\r');

    channel.receiveControl({
      't': 'control',
      'state': 'revoked',
      'holder': 'other',
    });
    expect(console.control.value.holding, isFalse);
    expect(console.control.value.holder, 'other');
    console.input('more');
    await pumpEventQueue();
    expect(utf8.decode(channel.sentBytes), 'ls\r');
  });

  test('denied control throws CONTROL_BUSY; takeover is asked '
      'explicitly', () async {
    final channel = _channel(controller: 'other');
    final console = RemoteAttachedConsole(channel, raw: false);
    final asking = console.requestControl();
    await pumpEventQueue();
    channel.receiveControl({
      't': 'control',
      'state': 'denied',
      'holder': 'other',
      'code': RemoteErrorCode.controlBusy,
    });
    await expectLater(
      asking,
      throwsA(
        isA<RemoteAccessException>().having(
          (e) => e.code,
          'code',
          RemoteErrorCode.controlBusy,
        ),
      ),
    );
    final again = console.requestControl(takeover: true);
    await pumpEventQueue();
    expect(channel.sentControls.last['takeover'], isTrue);
    channel.receiveControl({'t': 'control', 'state': 'granted'});
    await again;
    expect(console.control.value.holding, isTrue);
  });

  test('input is cut into 8 KiB frames and paced at 64 KiB/s', () {
    fakeAsync((async) {
      final channel = _channel(controller: 'you');
      final console = RemoteAttachedConsole(channel, raw: false);
      console.input('a' * (100 * 1024));
      async.flushMicrotasks();
      final frames = channel.sent.whereType<Uint8List>().toList();
      expect(frames.every((f) => f.length <= 8 * 1024), isTrue);
      expect(channel.sentBytes.length, 64 * 1024);
      async.elapse(const Duration(seconds: 1));
      expect(channel.sentBytes.length, 100 * 1024);
    });
  });

  test('what the terminal answers by itself while rendering is not '
      'sent', () async {
    final channel = _channel(controller: 'you');
    final console = RemoteAttachedConsole(channel, raw: false);
    console.renderingOutput = true;
    console.input('\x1b[?1;2c');
    console.renderingOutput = false;
    await pumpEventQueue();
    expect(channel.sent, isEmpty);
  });

  test('output decodes UTF-8 across frames; CTRL size, title and live are '
      'tracked', () async {
    final channel = _channel();
    final console = RemoteAttachedConsole(channel, raw: false);
    final text = StringBuffer();
    console.output.listen(text.write);
    final bytes = utf8.encode('héllo 世界');
    channel.receive(bytes.sublist(0, 2));
    channel.receive(bytes.sublist(2));
    channel.receiveControl({'t': 'live', 'sequence': 42});
    channel.receiveControl({'t': 'size', 'columns': 132, 'rows': 43});
    channel.receiveControl({'t': 'size', 'columns': 9000, 'rows': 43});
    channel.receiveControl({'t': 'title', 'text': 't' * 300});
    await pumpEventQueue();
    expect(text.toString(), 'héllo 世界');
    expect(console.liveSequence, 42);
    expect(console.size.value, (columns: 132, rows: 43));
    expect(console.title.value, hasLength(256));
  });

  test('raw serial: every byte value both ways, byte-exact', () async {
    final channel = _channel(controller: 'you', protocol: 'serial');
    final console = RemoteAttachedConsole(channel, raw: true);
    final raw = <int>[];
    console.rawOutput.listen(raw.addAll);
    console.output.listen((_) {});
    final all = List<int>.generate(256, (i) => i);
    channel.receive(all);
    await pumpEventQueue();
    expect(raw, all);
    expect(console.rawHistory().bytes, all);
    console.inputBytes(Uint8List.fromList(all));
    await pumpEventQueue();
    expect(channel.sentBytes, all);
  });

  test('close() detaches; an ended session reports its exit code', () async {
    final detached = _channel(controller: 'you');
    final console = RemoteAttachedConsole(detached, raw: false);
    await console.close();
    expect(detached.closeReason, RemoteAttachCloseCode.detached);
    expect(await console.exitCode, -1);

    final ending = _channel();
    final ended = RemoteAttachedConsole(ending, raw: false);
    ending.receiveControl({'t': 'ended', 'exit_code': 7});
    ending.drop(RemoteAttachCloseCode.ended);
    expect(await ended.exitCode, 7);
    expect(ended.closeReason, RemoteAttachCloseCode.ended);
  });

  test('a lost link fails a pending control request', () async {
    final channel = _channel();
    final console = RemoteAttachedConsole(channel, raw: false);
    final asking = console.requestControl();
    await pumpEventQueue();
    channel.drop();
    await expectLater(asking, throwsA(isA<RemoteAccessException>()));
    expect(console.closeReason, RemoteErrorCode.linkClosed);
  });

  test('against the target handler: type with the lease, detach leaves the '
      'session running', () async {
    final host = FakeAttachHost();
    final attachments = RemoteTerminalAttachments(host: host);
    final session = host.add(FakeSession('s1'));
    session.terminal.write('prompt\$ ');
    final channel = await loopOpen(TerminalAttachHandler(attachments), {
      'kind': RemoteChannelKind.attachTerminal,
      'session_id': 's1',
      'mode': 'control',
      'encoding': 'utf8',
      'window': 262144,
    });
    final console = RemoteAttachedConsole(channel, raw: false);
    final text = StringBuffer();
    console.output.listen(text.write);
    await pumpEventQueue();
    expect(text.toString(), r'prompt$ ');
    console.input('uptime\r');
    await pumpEventQueue();
    expect(session.typed, 'uptime\r');
    await console.close();
    await pumpEventQueue();
    expect(attachments.viewerCount('s1'), 0);
    expect(session.closed, isFalse);
    attachments.dispose();
  });
}
