@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/adb/platform_tools.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_protocol.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

/// Opt-in read-only check against a real, already authorized platform-tools
/// device. Keep the device on a non-sensitive screen such as system settings.
/// No server, credentials, screenshots, node values or input in the test log.
void main() {
  useAppLocaleFixture('en');
  TestWidgetsFlutterBinding.ensureInitialized();
  final serial = Platform.environment['ATERMIUS_ADB_LOCAL_SERIAL'];
  test(
    'Android surface and MCP tree on an authorized device',
    () async {
      final target = Uri.parse('tcp://$serial');
      expect(localAdbSerial(target.host, target.port), serial);
      const id = 'android-ui-test';
      final desktop = DesktopSession();
      final connected = Completer<void>();
      desktop.addListener(() {
        if (connected.isCompleted) return;
        if (desktop.state == 'connected') connected.complete();
        if (desktop.state == 'disconnected') {
          connected.completeError(
            StateError('Failed to connect to the selected Android device'),
          );
        }
      });
      final protocol = McpProtocol(
        validateAccess: () {},
        access: (host) =>
            host == id ? McpAccessMode.readWrite : McpAccessMode.denied,
        workspace: McpWorkspace(
          scope: () => 'adb-read-only',
          describe: () => {},
          hosts: () => [],
          connect: (_) async {},
          openConsole: () async {},
          sessions: () => [
            McpSession(
              id: 's',
              name: 'Android',
              kind: 'adb',
              hostId: id,
              state: desktop.state,
              desktop: desktop,
              isAlive: () => desktop.state == 'connected',
              focus: () {},
              close: desktop.close,
              input: (_) => fail('unexpected terminal input'),
            ),
          ],
        ),
      );
      addTearDown(() async {
        protocol.close();
        await desktop.close();
        desktop.dispose();
      });
      await desktop.connectLocal(
        HostRecord(
          id: id,
          name: 'Android',
          address: target.host,
          port: target.port,
          protocol: HostProtocol.adb,
        ),
      );
      await connected.future.timeout(const Duration(seconds: 15));
      expect(desktop.display.frameRevision, greaterThan(0));
      expect(desktop.display.size.isEmpty, isFalse);
      expect(desktop.clipboardSyncActive, isFalse);
      expect(desktop.followsWindowSize, isFalse);
      final response = await protocol.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'desktop_task',
          'arguments': {
            'session_id': 's',
            'goal': 'controls',
            'observe_only': true,
          },
        },
      });
      final result = response.body!['result'] as Map;
      expect(result['isError'], isNot(true));
      final meta = result['structuredContent'] as Map;
      expect(meta['state'], 'done');
      expect(meta['engine'], 'android-ui');
      expect(meta['frames'], 0);
      expect(meta['completed_steps'], 0);
      expect((meta['controls'] as List).length, greaterThan(0));
      expect(
        (result['content'] as List).any((entry) => entry['type'] == 'image'),
        isFalse,
      );
      final call = McpCallContext(() {});
      final direct = await runLocalDesktopTask(
        desktop,
        'local-ui',
        'controls',
        true,
        call,
      );
      expect(direct['engine'], 'android-ui');
      expect(direct['state'], 'done');
      expect(call.pngBase64, isNull);
      expect(desktop.inputRevision, 0);
    },
    skip: serial == null
        ? 'Set ATERMIUS_ADB_LOCAL_SERIAL to an approved test device'
        : false,
  );
}
