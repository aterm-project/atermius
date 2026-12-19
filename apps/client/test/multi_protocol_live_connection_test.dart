// Opt in with ATERMIUS_MULTI_PROTOCOL_FIXTURE (JSON from a disposable local
// OpenSSH + TLS xrdp/guacd fixture). Never point this test at user hosts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final config = Platform.environment['ATERMIUS_MULTI_PROTOCOL_FIXTURE'];
  test(
    'one saved machine opens real SSH and RDP with independent sign-ins',
    () async {
      final fixture = jsonDecode(config!) as Map<String, dynamic>;
      final machine = HostRecord.fromJson(
        HostRecord(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Disposable multi-protocol fixture',
          address: fixture['address'] as String,
          protocol: HostProtocol.rdp,
          port: fixture['rdp_port'] as int,
          username: 'rdp-fixture',
          login: HostLogin(
            kind: AuthKind.password,
            password: fixture['rdp_password'] as String,
          ),
          rdpCertificateSha256: fixture['rdp_fingerprint'] as String,
          otherEndpoints: [
            HostEndpoint(
              protocol: HostProtocol.ssh,
              port: fixture['ssh_port'] as int,
              username: fixture['ssh_username'] as String,
              login: HostLogin(
                kind: AuthKind.password,
                password: fixture['ssh_password'] as String,
              ),
            ),
          ],
        ).toJson(),
      );
      expect(machine.validate(), isNull);
      final ssh = machine.forProtocol(HostProtocol.ssh);
      final connection =
          await SshService(
            api: null,
            deviceId: 'fixture',
            useRelay: false,
          ).connect(
            host: ssh,
            credential: CredentialRecord(
              id: 'fixture',
              name: 'SSH fixture',
              username: ssh.username,
              kind: AuthKind.password,
              secret: ssh.login!.password,
            ),
            verifyHostKey: (type, fingerprint) async =>
                fingerprint == fixture['ssh_fingerprint'],
          );
      addTearDown(connection.close);
      final result = await connection.executeRemoteCommand(
        'printf multi-protocol-ssh',
        cancellation: SshExecCancellation(),
      );
      expect(result.exitCode, 0);
      expect(result.stdout, 'multi-protocol-ssh');

      final desktop = DesktopSession();
      addTearDown(() async {
        await desktop.close();
        desktop.dispose();
      });
      final ready = Completer<void>();
      desktop.addListener(() {
        if (ready.isCompleted) return;
        if (desktop.state == 'connected') {
          ready.complete();
        } else if (desktop.error != null) {
          ready.completeError(StateError(desktop.error!));
        }
      });
      final rdp = machine
          .withDefaultProtocol(HostProtocol.ssh)
          .forProtocol(HostProtocol.rdp);
      expect(rdp.id, ssh.id);
      expect(rdp.login?.password, isNot(ssh.login?.password));
      await desktop.connectLocal(rdp, guacdPort: fixture['guacd_port'] as int);
      await ready.future.timeout(const Duration(seconds: 30));
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(desktop.display.size.width, greaterThan(320));
      final marker = File(fixture['marker_path'] as String);
      expect(await marker.exists(), isFalse);
      desktop.send(['mouse', 100, 100, 1]);
      desktop.send(['mouse', 100, 100, 0]);
      final command = 'printf multi-protocol-rdp > ${marker.path}';
      for (final rune in command.runes) {
        desktop.send(['key', rune, 1]);
        desktop.send(['key', rune, 0]);
      }
      desktop.send(['key', 0xff0d, 1]);
      desktop.send(['key', 0xff0d, 0]);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!await marker.exists() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await marker.readAsString(), 'multi-protocol-rdp');
      final screenshot = fixture['screenshot_path'] as String?;
      if (screenshot != null) {
        final png = await desktop.display
            .layer(0)
            .image!
            .toByteData(format: ui.ImageByteFormat.png);
        await File(screenshot).writeAsBytes(png!.buffer.asUint8List());
      }
      expect(machine.defaultProtocol, HostProtocol.rdp);
      expect(machine.forProtocol(HostProtocol.ssh).port, fixture['ssh_port']);
    },
    skip: config == null
        ? 'set ATERMIUS_MULTI_PROTOCOL_FIXTURE for disposable live services'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
