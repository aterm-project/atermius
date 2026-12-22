// Screenshots of the dialogs and cards around a terminal session.
import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/console/usb_serial_console.dart';
import 'package:aterm_client/console/usb_serial_port_id.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy_store.dart';
import 'package:aterm_client/mcp/mcp_service.dart';
import 'package:aterm_client/mcp/mcp_token_store.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/ui/cloud_ssh_collaboration.dart';
import 'package:aterm_client/ui/mcp_activity_panel.dart';
import 'package:aterm_client/ui/paste_safety_dialog.dart';
import 'package:aterm_client/ui/ssh_live_tools_sheet.dart';
import 'package:aterm_client/ui/ssh_user_info_dialog.dart';
import 'package:aterm_client/ui/terminal_link_dialog.dart';
import 'package:aterm_client/ui/usb_serial_console_dialog.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';
import 'terminal_fixture.dart';

class _Usb implements UsbSerialAccess {
  _Usb(this.adapters);
  final List<UsbSerialAdapter> adapters;

  @override
  Future<UsbSerialAdapterList> list() async =>
      UsbSerialAdapterList(usbHost: true, adapters: adapters);

  @override
  Future<bool> requestPermission({
    String? device,
    UsbSerialPortId? port,
  }) async => false;

  @override
  void rememberPick(UsbSerialPortId port, String device) {}
}

/// Answers the live tools with ordinary looking output.
class _Probe implements SshConnection {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError(
    'Command failed: ssh channel closed by remote host (exit 255)',
  );
}

const _adapters = [
  UsbSerialAdapter(
    device: '/dev/bus/usb/001/004',
    vendorId: 0x0403,
    productId: 0x6001,
    driver: 'FTDI',
    manufacturer: 'FTDI',
    product: 'FT232R USB UART',
  ),
  UsbSerialAdapter(
    device: '/dev/bus/usb/001/005',
    vendorId: 0x10c4,
    productId: 0xea60,
    driver: 'CP210x',
    manufacturer: 'Silicon Labs',
    product: 'CP2102N USB to UART Bridge Controller with a long name',
    ports: 2,
  ),
];

CloudSshRoster _roster() => const CloudSshRoster(
  controller: 'u1',
  you: 'u1',
  participants: [
    CloudSshParticipant(
      userId: 'u1',
      username: 'operations-lead',
      starter: true,
      canControl: true,
    ),
    CloudSshParticipant(
      userId: 'u2',
      username: 'a-colleague-with-a-very-long-account-name',
      starter: false,
      canControl: true,
    ),
  ],
  requests: [
    CloudSshRequest(id: 'r1', username: 'new-colleague', wantsControl: false),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  Future<void> dialog(
    WidgetTester tester,
    String name,
    UiVariant variant,
    void Function(BuildContext) open, {
    Future<void> Function()? act,
  }) async {
    late BuildContext context;
    final found = await reviewUi(
      tester,
      name: name,
      variant: variant,
      home: () => Scaffold(
        body: Builder(
          builder: (c) {
            context = c;
            return const SizedBox.expand();
          },
        ),
      ),
      act: () async {
        open(context);
        await settleUi(tester);
        await act?.call();
      },
    );
    expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
  }

  for (final index in [0, 1, 3, 4]) {
    final variant = uiVariants[index];

    testWidgets('link ${variant.name}', (tester) async {
      await dialog(tester, 'link', variant, (context) {
        showTerminalLink(
          context,
          Uri.parse(
            'https://192.0.2.21:8443/a/very/long/path/that/goes/on?query=1&token=abcdefghijklmnopqrstuvwxyz0123456789',
          ),
        );
      });
    });

    testWidgets('paste ${variant.name}', (tester) async {
      await dialog(tester, 'paste', variant, (context) {
        unawaited(
          confirmTerminalPaste(
            context,
            'sudo rm -rf /var/lib/postgresql/14/main && systemctl restart postgresql\n',
          ),
        );
      });
    });

    testWidgets('paste lines ${variant.name}', (tester) async {
      await dialog(tester, 'paste_lines', variant, (context) {
        unawaited(
          confirmTerminalPaste(
            context,
            [for (var i = 0; i < 40; i++) 'echo line $i'].join('\n'),
          ),
        );
      });
    });

    testWidgets('user info ${variant.name}', (tester) async {
      await dialog(tester, 'user_info', variant, (context) {
        unawaited(
          showSshUserInfo(
            context,
            longHost,
            SSHUserInfoRequest('Two-factor authentication', 'Enter the code.', [
              SSHUserInfoPrompt('Password: ', false),
              SSHUserInfoPrompt('Verification code: ', true),
            ]),
            Completer<void>().future,
          ),
        );
      });
    });

    testWidgets('usb ${variant.name}', (tester) async {
      await dialog(tester, 'usb', variant, (context) {
        unawaited(
          showUsbSerialConsoleDialog(context, access: _Usb(_adapters)),
        );
      });
    });

    testWidgets('usb empty ${variant.name}', (tester) async {
      await dialog(tester, 'usb_empty', variant, (context) {
        unawaited(
          showUsbSerialConsoleDialog(context, access: _Usb(const [])),
        );
      });
    });

    testWidgets('live tools error ${variant.name}', (tester) async {
      await dialog(tester, 'live_tools', variant, (context) {
        unawaited(
          showSshLiveToolsSheet(
            context,
            host: longHost,
            connection: _Probe(),
          ),
        );
      });
    });

    testWidgets('join ${variant.name}', (tester) async {
      await dialog(tester, 'join', variant, (context) {
        unawaited(
          showCloudSshJoinDialog(
            context,
            CloudSshApi(ApiClient(baseUrl: 'https://server.test'), 'v'),
            const CloudSshJoinable(
              sessionId: 's',
              hostId: 'h',
              starter: 'a-colleague-with-a-very-long-account-name',
              columns: 80,
              rows: 24,
              participants: 1,
            ),
          ),
        );
      });
    });

    testWidgets('participants ${variant.name}', (tester) async {
      final found = await reviewUi(
        tester,
        name: 'participants',
        variant: variant,
        home: () => Scaffold(
          body: ColoredBox(
            color: const Color(0xFF0F1425),
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: CloudSshParticipants(
                  roster: _roster(),
                  attachment: () => null,
                ),
              ),
            ),
          ),
        ),
        act: () async {
          await tester.tap(find.byKey(const ValueKey('session-participants')));
        },
      );
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });

    testWidgets('mcp activity ${variant.name}', (tester) async {
      final service = McpService(
        policyStore: MemoryMcpAccessPolicyStore(),
        tokenStore: MemoryMcpTokenStore(),
      );
      addTearDown(service.dispose);
      service.attach(
        McpWorkspace(
          scope: () => 'test',
          describe: () => const {},
          hosts: () => const [longHost],
          sessions: () => const [],
          connect: (_) async {},
          openConsole: () async {},
        ),
      );
      service.debugBeginCall('ssh_exec', {
        'session_id': 's1',
        'command': 'df -h && du -sh /var/lib/postgresql/* | sort -h | tail -20',
      }, source: 'codex')(true);
      service.debugBeginCall('ssh_exec', {
        'session_id': 's1',
        'command': 'systemctl restart nginx',
      })(false, error: 'access_revoked');
      service.debugBeginCall('session_focus', {'session_id': 's1'});
      await dialog(tester, 'mcp_activity', variant, (context) {
        unawaited(
          showModalBottomSheet<void>(
            context: context,
            builder: (_) => McpActivityPanel(
              service: service,
              onClose: () {},
              onOpenSettings: () {},
            ),
          ),
        );
      });
    });
  }
}
