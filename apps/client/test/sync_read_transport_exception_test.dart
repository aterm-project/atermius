import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _vaultId = '22222222-2222-4222-8222-222222222222';

void main() {
  test('a password-keyring GET retries a reset once, without replaying writes', () async {
    int calls = 0;
    final api = ApiClient(baseUrl: 'https://fixture.test', client: MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/auth/password-keyring');
      if (++calls == 1) throw http.ClientException('Software caused connection abort', request.url);
      return http.Response('{"keys":[]}', 200);
    }));
    addTearDown(api.close);
    expect(await api.readPasswordKeyringForLogin(), {'keys': []});
    expect(calls, 2);
  });

  test('unavailable keyring allows device envelope lookup, authorization failures still propagate', () async {
    for (final status in [0, 404, 401, 403]) {
      int calls = 0;
      final api = ApiClient(baseUrl: 'https://fixture.test', client: MockClient((request) async {
        calls++;
        if (status == 0) throw http.ClientException('reset', request.url);
        return http.Response('{"error":{"code":"TEST","message":"test"}}', status);
      }));
      addTearDown(api.close);
      if (status == 401 || status == 403) {
        await expectLater(api.readPasswordKeyringForLogin(), throwsA(isA<ApiException>()));
      } else {
        expect(await api.readPasswordKeyringForLogin(), isNull);
      }
      expect(calls, status == 0 ? 2 : 1);
    }
  });

  test('changes cannot advance an existing cursor without delivering events', () async {
    final api = ApiClient(
      client: MockClient((request) async => http.Response(
        '{"events":[],"next_cursor":"later","has_more":false,'
        '"server_generation":"generation"}',
        200,
      )),
      baseUrl: 'https://sync-read-classifier.test',
    );
    addTearDown(api.close);
    await expectLater(api.changes(_vaultId, cursor: 'earlier'), throwsFormatException);
    expect((await api.changes(_vaultId, cursor: 'later')).events, isEmpty);
  });

  test('a changes page must explicitly include its event list and paging state', () {
    const validPage = {
      'events': [],
      'next_cursor': 'cursor',
      'has_more': false,
      'server_generation': 'generation',
    };
    for (final field in ['events', 'next_cursor', 'has_more']) {
      final truncated = Map<String, dynamic>.of(validPage)..remove(field);
      expect(() => SyncPage.fromJson(truncated), throwsFormatException);
    }
    expect(
      () => SyncPage.fromJson({...validPage, 'has_more': true}),
      throwsFormatException,
    );
  });

  test(
    'only pre-response Vault sync GET transport failures are typed',
    () async {
      final client = MockClient((request) async {
        throw http.ClientException('connection unavailable', request.url);
      });
      final api = ApiClient(
        client: client,
        baseUrl: 'https://sync-read-classifier.test',
      );
      addTearDown(api.close);

      await expectLater(
        api.get('/api/v1/vaults/$_vaultId/changes'),
        throwsA(isA<SyncReadTransportUnavailableException>()),
      );
      await expectLater(
        api.get('/api/v1/devices'),
        throwsA(isA<SyncReadTransportUnavailableException>()),
      );
      await expectLater(
        api.get('/api/v1/auth/sessions'),
        throwsA(isA<http.ClientException>()),
      );
      await expectLater(
        api.push(_vaultId, const {}),
        throwsA(isA<http.ClientException>()),
      );
    },
  );

  test(
    'HTTP responses and ambiguous timeout errors are never typed offline',
    () async {
      final responseClient = MockClient(
        (_) async => http.Response(
          '{"error":{"code":"SERVICE_UNAVAILABLE","message":"retry"}}',
          503,
        ),
      );
      final responseApi = ApiClient(
        client: responseClient,
        baseUrl: 'https://sync-read-classifier.test',
      );
      addTearDown(responseApi.close);
      await expectLater(
        responseApi.get('/api/v1/vaults/$_vaultId/changes'),
        throwsA(
          isA<ApiException>()
              .having((error) => error.statusCode, 'statusCode', 503)
              .having((error) => error.code, 'code', 'SERVICE_UNAVAILABLE'),
        ),
      );

      final timeoutClient = MockClient((_) async {
        throw TimeoutException('response timing is ambiguous');
      });
      final timeoutApi = ApiClient(
        client: timeoutClient,
        baseUrl: 'https://sync-read-classifier.test',
      );
      addTearDown(timeoutApi.close);
      await expectLater(
        timeoutApi.get('/api/v1/vaults/$_vaultId/changes'),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'control-plane GET transport failures are retryable and writes stay ambiguous',
    () async {
      final offlineClient = MockClient((request) async {
        throw http.ClientException('connection unavailable', request.url);
      });
      final offlineApi = ApiClient(
        client: offlineClient,
        baseUrl: 'https://sync-read-classifier.test',
      );
      addTearDown(offlineApi.close);
      await expectLater(
        offlineApi.get('/api/v1/vaults'),
        throwsA(
          isA<ApiTransportException>()
              .having((error) => error.method, 'method', 'GET')
              .having((error) => error.path, 'path', '/api/v1/vaults'),
        ),
      );
      await expectLater(
        offlineApi.get('/api/v1/vaults/$_vaultId/membership'),
        throwsA(isA<ApiTransportException>()),
      );

      final timeoutClient = MockClient((_) async {
        throw TimeoutException('request timed out');
      });
      final timeoutApi = ApiClient(
        client: timeoutClient,
        baseUrl: 'https://sync-read-classifier.test',
      );
      addTearDown(timeoutApi.close);
      await expectLater(
        timeoutApi.get('/api/v1/devices'),
        throwsA(isA<ApiTransportException>()),
      );

      await expectLater(
        offlineApi.post('/api/v1/vaults', const {'vault_id': _vaultId}),
        throwsA(isA<http.ClientException>()),
      );
    },
  );

  test('control-plane response body errors and stalls are retryable', () async {
    final brokenBodyApi = ApiClient(
      client: _StreamedResponseClient(
        (_) => Stream<List<int>>.error(
          http.ClientException('connection reset while reading body'),
        ),
      ),
      baseUrl: 'https://sync-read-classifier.test',
    );
    addTearDown(brokenBodyApi.close);
    await expectLater(
      brokenBodyApi.get('/api/v1/vaults/$_vaultId/devices'),
      throwsA(
        isA<ApiTransportException>().having(
          (error) => error.path,
          'path',
          '/api/v1/vaults/$_vaultId/devices',
        ),
      ),
    );

    final stalledBodyApi = ApiClient(
      client: _StreamedResponseClient((_) => _neverEndingBody()),
      baseUrl: 'https://sync-read-classifier.test',
      controlPlaneResponseBodyTimeout: const Duration(milliseconds: 10),
    );
    addTearDown(stalledBodyApi.close);
    await expectLater(
      stalledBodyApi.get('/api/v1/vaults'),
      throwsA(isA<ApiTransportException>()),
    );

    final malformedApi = ApiClient(
      client: MockClient((_) async => http.Response('{"vaults":[{}]}', 200)),
      baseUrl: 'https://sync-read-classifier.test',
    );
    addTearDown(malformedApi.close);
    await expectLater(malformedApi.vaults(), throwsA(isA<TypeError>()));

    final ambiguousWriteApi = ApiClient(
      client: _StreamedResponseClient(
        (_) => Stream<List<int>>.error(
          http.ClientException('connection reset while reading body'),
        ),
      ),
      baseUrl: 'https://sync-read-classifier.test',
    );
    addTearDown(ambiguousWriteApi.close);
    await expectLater(
      ambiguousWriteApi.post('/api/v1/vaults', const {'vault_id': _vaultId}),
      throwsA(isA<http.ClientException>()),
    );
  });

  test(
    'stalled sync and refresh bodies are cancelled without replaying writes',
    () async {
      var cancels = 0;
      var requests = 0;
      final api = ApiClient(
        client: _StreamedResponseClient((_) {
          requests++;
          return StreamController<List<int>>(onCancel: () => cancels++).stream;
        }),
        baseUrl: 'https://sync-read-classifier.test',
        controlPlaneResponseBodyTimeout: const Duration(milliseconds: 10),
        responseBodyTimeout: const Duration(milliseconds: 10),
      );
      addTearDown(api.close);
      await expectLater(
        api.changes(_vaultId),
        throwsA(isA<TimeoutException>()),
      );
      await expectLater(api.refresh('token'), throwsA(isA<TimeoutException>()));
      await expectLater(
        api.push(_vaultId, const {}),
        throwsA(isA<TimeoutException>()),
      );
      expect(requests, 3);
      expect(cancels, 3);
    },
  );

  test(
    'auth, device, membership, epoch and CAS HTTP errors stay fail-closed',
    () async {
      const cases = <({int status, String code})>[
        (status: 401, code: 'AUTH_REQUIRED'),
        (status: 403, code: 'DEVICE_REVOKED'),
        (status: 403, code: 'VAULT_ACCESS_REVOKED'),
        (status: 409, code: 'KEY_EPOCH_OUTDATED'),
        (status: 409, code: 'MEMBERSHIP_VERSION_CONFLICT'),
        (status: 409, code: 'REVISION_CONFLICT'),
      ];
      for (final item in cases) {
        final client = MockClient(
          (_) async => http.Response(
            '{"error":{"code":"${item.code}","message":"rejected"}}',
            item.status,
          ),
        );
        final api = ApiClient(
          client: client,
          baseUrl: 'https://sync-read-classifier.test',
        );
        await expectLater(
          api.get('/api/v1/vaults/$_vaultId/changes'),
          throwsA(
            isA<ApiException>()
                .having((error) => error.statusCode, 'statusCode', item.status)
                .having((error) => error.code, 'code', item.code),
          ),
        );
        api.close();
      }
    },
  );

  test('malformed successful sync responses are never typed offline', () async {
    final client = MockClient((_) async => http.Response('{}', 200));
    final api = ApiClient(
      client: client,
      baseUrl: 'https://sync-read-classifier.test',
    );
    addTearDown(api.close);
    await expectLater(api.changes(_vaultId), throwsFormatException);
  });
}

class _StreamedResponseClient extends http.BaseClient {
  _StreamedResponseClient(this.bodyForRequest);

  final Stream<List<int>> Function(http.BaseRequest request) bodyForRequest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        bodyForRequest(request),
        200,
        request: request,
        headers: const {'content-type': 'application/json'},
      );
}

Stream<List<int>> _neverEndingBody() => Stream<List<int>>.multi((_) {});
