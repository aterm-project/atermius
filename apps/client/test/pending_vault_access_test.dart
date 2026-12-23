import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('Vaults waiting for a key are read beside the usable ones', () async {
    var pending = true;
    final api = ApiClient(
      baseUrl: 'https://server.test',
      client: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'vaults': [],
            if (pending)
              'pending_vaults': [
                {
                  'vault_id': 'team',
                  'owner_username': 'owner@example.test',
                  'organization': {'org_id': 'org', 'name': 'Acme'},
                },
                {
                  'vault_id': 'direct',
                  'owner_username': 'owner@example.test',
                  'organization': null,
                },
              ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    expect(await api.vaults(), isEmpty);
    expect([for (final vault in api.pendingVaultAccess) vault.label], [
      'Acme',
      'owner@example.test',
    ]);
    // A server without the field, or nothing left to wait for.
    pending = false;
    await api.vaults();
    expect(api.pendingVaultAccess, isEmpty);
  });
}
