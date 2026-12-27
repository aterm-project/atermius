import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/domain/host_credential.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ssh/cloud_ssh_windows.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(id: 'host', name: 'Shell', address: 'host.invalid');

CloudSshJoinable _window(int day, {bool direct = false}) => CloudSshJoinable(
  sessionId: 'window-$day',
  hostId: 'host',
  starter: 'starter',
  columns: 80,
  rows: 24,
  participants: 1,
  direct: direct,
  createdAt: DateTime.utc(2026, 1, day),
);

void main() {
  test('stable ID remains compatible with existing Server Sync windows', () {
    const expected = '196a5040-7edb-52ad-997c-a4702d12618d';
    expect(CloudSshWindows.sharedId('account', 'vault', 'host'), expected);
    expect(CloudSshWindows.sharedId('other', 'vault', 'host'), isNot(expected));
    expect(
      CloudSshWindows.sharedId('account', 'other', 'host'),
      isNot(expected),
    );
    expect(
      CloudSshWindows.sharedId('account', 'vault', 'other'),
      isNot(expected),
    );
  });

  test(
    'use the saved SSH endpoint and reject stale or device-only settings',
    () {
      HostRecord? saved = const HostRecord(
        id: 'host',
        name: 'Desktop',
        address: 'host.invalid',
        protocol: HostProtocol.rdp,
        otherEndpoints: [HostEndpoint(protocol: HostProtocol.ssh, port: 2222)],
      );
      String? certificate;
      final windows = CloudSshWindows(
        savedHost: (_) => saved,
        latestHost: (host) => host,
        resolveCredential: (host) => HostCredentialResolution(
          source: HostCredentialSource.groupDefault,
          credential: CredentialRecord(
            id: 'login',
            name: 'Login',
            username: 'user',
            certificate: certificate,
          ),
        ),
      );
      expect(windows.canStart(_host), isTrue);
      expect(windows.joinHost('host', 'Guest').port, 2222);
      certificate = 'certificate';
      expect(windows.canStart(_host), isFalse);
      certificate = null;
      saved = const HostRecord(
        id: 'host',
        name: 'Desktop',
        address: 'host.invalid',
        protocol: HostProtocol.rdp,
      );
      expect(windows.canStart(_host), isFalse);
      saved = _host.copyWith(jumpHostId: 'jump');
      expect(windows.canStart(_host), isFalse);
      saved = null;
      expect(windows.canStart(_host), isTrue);
      expect(windows.joinHost('host', 'Guest').name, 'Guest');
    },
  );

  test(
    'hosted and direct windows merge newest first, including single sources',
    () async {
      final hosted = _window(1);
      final direct = _window(2, direct: true);
      expect(
        await listJoinableSessions(
          hosted: () async => [hosted],
          direct: () async => [direct],
        ),
        [direct, hosted],
      );
      expect(await listJoinableSessions(direct: () async => [direct]), [
        direct,
      ]);
      expect(await listJoinableSessions(), isEmpty);
    },
  );

  test('disabled routes do not hide a successful response or suppress authentication errors', () async {
    const refused = ApiException(
      statusCode: 503,
      code: 'disabled',
      message: '',
    );
    const missing = ApiException(statusCode: 404, code: 'missing', message: '');
    const denied = ApiException(statusCode: 403, code: 'denied', message: '');
    final direct = _window(2, direct: true);
    expect(
      await listJoinableSessions(
        hosted: () async => throw missing,
        direct: () async => [direct],
      ),
      [direct],
    );
    expect(
      await listJoinableSessions(
        hosted: () async => [],
        direct: () async => throw refused,
      ),
      isEmpty,
    );
    await expectLater(
      listJoinableSessions(
        hosted: () async => throw missing,
        direct: () async => throw refused,
      ),
      throwsA(isA<ApiException>()),
    );
    await expectLater(
      listJoinableSessions(
        hosted: () async => throw denied,
        direct: () async => [direct],
      ),
      throwsA(same(denied)),
    );
  });
}
