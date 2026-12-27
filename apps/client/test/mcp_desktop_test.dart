import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_call_summary.dart';
import 'package:aterm_client/mcp/mcp_protocol.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

class _RecordingDesktop extends DesktopSession {
  final sent = <List<Object>>[];
  @override
  bool ownsEndpoint(String? hostId, HostProtocol? protocol) =>
      hostId == 'h' && protocol == HostProtocol.rdp;

  @override
  void send(List<Object> values) {
    sent.add(values);
    super.send(values);
  }

  Future<void> paintFrame() => display.frame(
    128,
    64,
    Uint8List(128 * 64 * 4)..fillRange(0, 128 * 64 * 4, 255),
  );
}

void main() {
  useAppLocaleFixture('en');
  TestWidgetsFlutterBinding.ensureInitialized();
  late _RecordingDesktop desktop;
  late McpProtocol protocol;
  late McpAccessMode access;
  var seq = 0;
  setUp(() async {
    desktop = _RecordingDesktop()..state = 'connected';
    await desktop.paintFrame();
    access = McpAccessMode.readWrite;
    protocol = McpProtocol(
      validateAccess: () {},
      access: (id) => id == 'h' ? access : McpAccessMode.denied,
      workspace: McpWorkspace(
        scope: () => 'test',
        describe: () => {},
        hosts: () => [],
        connect: (_) async {},
        openConsole: () async {},
        sessions: () => [
          McpSession(
            id: 's',
            name: 'Test',
            kind: 'rdp',
            hostId: 'h',
            state: desktop.state,
            desktop: desktop,
            isAlive: () => true,
            focus: () {},
            close: () async {},
            input: (_) {},
          ),
        ],
      ),
    );
  });
  tearDown(() async {
    protocol.close();
    await desktop.close();
    desktop.dispose();
  });

  Future<Map> call(String name, [Map<String, dynamic> args = const {}]) async {
    final reply = await protocol.handle({
      'jsonrpc': '2.0',
      'id': ++seq,
      'method': 'tools/call',
      'params': {
        'name': name,
        'arguments': {'session_id': 's', ...args},
      },
    });
    return (reply.body!['result'] ?? reply.body!['error']) as Map;
  }

  Future<Map> frame() async =>
      (await call('desktop_frame', {'max_width': 64}))['structuredContent']
          as Map;
  Future<Map> act(Map view, List steps, {bool strict = false}) async =>
      (await call('desktop_act', {
            'frame_id': view['frame_id'],
            'steps': steps,
            'require_unchanged': strict,
            'settle_ms': 0,
          }))['structuredContent']
          as Map;
  const click = {'type': 'click', 'x': 63, 'y': 31};

  test('unpaired planner uses the caller and hides task arguments', () async {
    final result =
        (await call('desktop_task', {'goal': 'inspect'}))['structuredContent']
            as Map;
    expect(result['state'], 'needs_action');
    expect(result['engine'], 'caller');
    expect(result['frame_id'], isNotEmpty);
    expect(desktop.sent, isEmpty);
    expect(
      summarizeArguments('desktop_task', {'goal': 'private goal'}),
      isNot(contains('private')),
    );
    expect((await call('desktop_stop'))['structuredContent'], {
      'stopping': false,
    });
    expect(mcpRequiredAccess('desktop_task'), McpAccessMode.readWrite);
  });

  test('forbid cleartext remote planners and isolate workspace pairing', () {
    final key = 'a' * 64;
    String config(String url) => jsonEncode({'url': url, 'key': key});
    for (final url in [
      'ws://remote:123',
      'ws://127.0.0.1@other',
      'https://example.org',
      'wss://x?a=b',
    ]) {
      expect(
        () => SkydivePair.pair('test', config(url)),
        throwsFormatException,
      );
    }
    SkydivePair.pair('test', config('ws://127.0.0.1:18796'));
    expect(SkydivePair.active('test'), isTrue);
    expect(SkydivePair.active('other'), isFalse);
    SkydivePair.disconnect('test');
  });

  test(
    'native image and coordinates, unchanged frames, shortcuts and Unicode',
    () async {
      final result = await call('desktop_frame', {'max_width': 64});
      final view = result['structuredContent'] as Map;
      expect(view['width'], 64);
      expect(view['height'], 32);
      expect(view.containsKey('data'), isFalse);
      final image = (result['content'] as List).last as Map;
      expect(image['mimeType'], 'image/png');
      final bytes = base64Decode(image['data'] as String);
      expect(bytes.take(4), [137, 80, 78, 71]);
      expect(ByteData.sublistView(bytes).getUint32(16), 64);
      final unchanged = await call('desktop_frame', {
        'after_revision': view['revision'],
      });
      expect(unchanged['content'], hasLength(1));
      expect(unchanged['structuredContent']['changed'], false);
      final next = await act(view, [
        click,
        {'type': 'key', 'key': 'ctrl+a'},
        {'type': 'type', 'text': 'A中'},
      ]);
      expect(next['completed_steps'], 3);
      expect(next['frame_id'], isNot(view['frame_id']));
      expect(desktop.sent, [
        ['mouse', 126, 62, 1],
        ['mouse', 126, 62, 0],
        ['key', 0xffe3, 1],
        ['key', 97, 1],
        ['key', 97, 0],
        ['key', 0xffe3, 0],
        ['key', 0x01000041, 1],
        ['key', 0x01000041, 0],
        ['key', 0x01004e2d, 1],
        ['key', 0x01004e2d, 0],
      ]);
      expect((await act(view, [click]))['error'], 'stale_frame');
      expect(desktop.sent, hasLength(10));
    },
  );

  test('checks every nested field and all steps before input', () async {
    final view = await frame();
    for (final bad in [
      {'type': 'move', 'x': 64, 'y': 0},
      {'type': 'scroll', 'x': 1, 'y': 2, 'dy': 0},
      {'type': 'drag', 'x': 1, 'y': 2},
      {'type': 'type', 'text': 'x', 'ms': 5},
      {'type': 'key', 'key': 'ctrl+ctrl+x'},
    ]) {
      expect((await act(view, [click, bad]))['error'], 'invalid_step');
    }
    final invalid = await call('desktop_act', {
      'frame_id': view['frame_id'],
      'steps': [
        click,
        {'type': 'move', 'x': '1', 'y': 2},
      ],
    });
    expect(invalid['code'], -32602);
    expect(desktop.sent, isEmpty);
    expect(
      summarizeArguments('desktop_act', {
        'steps': [
          {'type': 'type', 'text': 'private'},
        ],
      }),
      'type',
    );
  });

  test(
    'rejects stale references after repaint in strict mode or human input',
    () async {
      final view = await frame();
      await desktop.paintFrame();
      expect((await act(view, [click], strict: true))['error'], 'stale_frame');
      desktop.send(['mouse', 4, 5, 0]);
      expect((await act(view, [click]))['error'], 'stale_frame');
      expect(desktop.sent, hasLength(1));
    },
  );

  test('denied and read-only scopes cannot observe or act', () async {
    final view = await frame();
    access = McpAccessMode.readOnly;
    expect((await frame())['error'], 'read_only');
    expect((await act(view, [click]))['error'], 'read_only');
    access = McpAccessMode.denied;
    expect((await frame())['error'], 'session_unavailable');
    expect(desktop.sent, isEmpty);
  });

  test(
    'revocation while dragging releases the button and skips subsequent steps',
    () async {
      final view = await frame();
      final pending = act(view, [
        {'type': 'drag', 'x': 0, 'y': 0, 'to_x': 50, 'to_y': 20},
        click,
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(desktop.sent.first, ['mouse', 0, 0, 1]);
      expect((await frame())['error'], 'busy');
      access = McpAccessMode.readOnly;
      protocol.revalidate();
      expect((await pending)['error'], 'access_revoked');
      expect(desktop.sent.last.last, 0);
      expect(desktop.sent, isNot(contains(['mouse', 126, 62, 1])));
    },
  );
}
