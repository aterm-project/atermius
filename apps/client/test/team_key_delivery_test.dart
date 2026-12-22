// Accepting delivered team Vault keys: each delivery stands on its own, the
// selected Vault is never touched, and the end of the session or a network
// failure aborts. The controller is an in-memory fake; HTTP is a MockClient.
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/cloud_access_crypto.dart';
import 'package:aterm_client/cloud/cloud_access_service.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

class _Account implements AccountProfile {
  @override
  String get accountId => 'account-1';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Instance implements InstanceInfo {
  @override
  String get instanceId => 'instance-1';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Anything not listed here (selecting a Vault above all, and
/// `acceptVaultInvitation`, which selects one) fails the test.
class _App implements AppController {
  _App(this.sodium, this.api, this.identity);

  @override
  final SodiumSumo sodium;
  @override
  final ApiClient api;
  @override
  final DeviceIdentity identity;
  @override
  final AccountProfile account = _Account();
  @override
  final InstanceInfo instance = _Instance();
  @override
  Object authScopeToken = 1;
  @override
  bool workspaceLocked = false;
  int reloads = 0;

  @override
  Future<void> waitForMembershipRefresh() async {}
  @override
  Future<void> refreshVaultMemberships() async => reloads++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _refused(int status, String code) => _json({
  'error': {'code': code, 'message': code},
}, status);

void main() {
  late SodiumSumo sodium;
  late DeviceIdentity identity;
  late _App app;
  late List<Map<String, dynamic>> deliveries;
  late List<String> accepted;
  late List<String> opened;

  /// What the server does for one token; null accepts it.
  late Future<http.Response?> Function(String token) onAccept;
  late int openedStatus;

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
    identity = DeviceIdentity.create(sodium);
  });

  Map<String, dynamic> delivery(String id, {String? sealed}) => {
    'delivery_id': id,
    'sealed_token':
        sealed ??
        sealTokenForDevice(
          sodium,
          'token-$id',
          Uint8List.fromList(identity.encryption.publicKey),
        ),
  };

  setUp(() {
    deliveries = [delivery('a'), delivery('b')];
    accepted = [];
    opened = [];
    onAccept = (_) async => null;
    openedStatus = 200;
    final client = ApiClient(
      baseUrl: 'https://api.example.test',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/cloud/key-deliveries')) {
          return _json({'deliveries': deliveries});
        }
        if (path == '/api/v1/invitations/accept') {
          final token = (jsonDecode(request.body) as Map)['token'] as String;
          final answer = await onAccept(token);
          if (answer != null) return answer;
          accepted.add(token);
          return _json({'vault_id': 'vault'});
        }
        if (path.endsWith('/opened')) {
          if (openedStatus != 200) return _refused(openedStatus, 'NOT_FOUND');
          opened.add(path.split('/')[5]);
          return _json(const <String, Object?>{});
        }
        return _refused(404, 'NOT_FOUND');
      }),
    )..accessToken = 'test-access';
    app = _App(sodium, client, identity);
  });

  Future<int> accept() => CloudAccessService(app).acceptDeliveries();

  test('accepts all and refreshes the Vault list once', () async {
    expect(await accept(), 2);
    expect(opened, ['a', 'b']);
    expect(app.reloads, 1);
  });

  test('a delivery that cannot be opened or is refused blocks no other', () async {
    deliveries = [
      delivery('broken', sealed: 'AAAA'),
      delivery('gone'),
      delivery('b'),
    ];
    onAccept = (token) async =>
        token == 'token-gone' ? _refused(410, 'INVITATION_EXPIRED') : null;
    expect(await accept(), 1);
    expect(accepted, ['token-b']);
    expect(opened, ['b']);
  });

  test('all failing rethrows the first failure', () async {
    onAccept = (token) async => _refused(
      410,
      token == 'token-a' ? 'INVITATION_EXPIRED' : 'OTHER',
    );
    await expectLater(
      accept(),
      throwsA(
        isA<ApiException>().having((e) => e.code, 'code', 'INVITATION_EXPIRED'),
      ),
    );
    expect(app.reloads, 0);
  });

  test('a delivery another window took is not an error', () async {
    onAccept = (_) async => _refused(409, 'INVITATION_USED');
    expect(await accept(), 0);
    expect(opened, ['a', 'b']);
    expect(app.reloads, 1);
  });

  test('accepted counts even when marking it opened fails', () async {
    openedStatus = 404;
    expect(await accept(), 2);
  });

  test('the end of the session aborts', () async {
    onAccept = (_) async {
      app.authScopeToken = 2;
      return null;
    };
    await expectLater(
      accept(),
      throwsA(
        isA<CloudAccessException>().having((e) => e.code, 'code', 'scope_changed'),
      ),
    );
    expect(accepted, ['token-a']);
    expect(opened, isEmpty);
    expect(app.reloads, 0);
  });

  test('a lock aborts', () async {
    onAccept = (_) async {
      app.workspaceLocked = true;
      return null;
    };
    await expectLater(accept(), throwsA(isA<CloudAccessException>()));
    expect(accepted, ['token-a']);
    expect(app.reloads, 0);
  });

  test('a network failure aborts', () async {
    var requests = 0;
    onAccept = (_) async {
      requests++;
      throw http.ClientException('offline');
    };
    await expectLater(accept(), throwsA(isNot(isA<CloudAccessException>())));
    expect(requests, 1);
  });
}
