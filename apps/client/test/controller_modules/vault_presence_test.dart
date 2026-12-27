import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/vault/device_activity.dart';
import 'package:aterm_client/vault/vault_presence.dart';
import 'package:flutter_test/flutter_test.dart';

class _DeviceApi extends Fake implements ApiClient {
  final reports = <Map<String, Object?>>[];
  final firstSent = Completer<void>();
  final firstResponse = Completer<void>();
  int reads = 0;

  @override
  Future<void> reportDeviceActivity(Map<String, Object?> activity) async {
    reports.add(activity);
    if (reports.length == 1) {
      firstSent.complete();
      await firstResponse.future;
    }
  }

  @override
  Future<VaultPresenceSnapshot> vaultPresence(String vaultId) async {
    reads++;
    return const VaultPresenceSnapshot(devices: [], ttlSeconds: 90);
  }
}

const _auth = AuthSession(
  accountId: 'owner',
  accessToken: 'test',
  expiresIn: 60,
  refreshToken: 'test',
  deviceId: 'desktop',
  vaults: [],
);

void main() {
  test(
    'a listener calling refresh again shares the first directory read',
    () async {
      final api = _DeviceApi();
      late VaultPresence presence;
      Future<void>? second;
      var changes = 0;
      presence = VaultPresence(
        client: () => api,
        selectedVault: () => 'vault',
        sessionScope: () => 'scope',
        canHeartbeat: () => true,
        interval: const Duration(seconds: 30),
        describeError: (error) => error.toString(),
        onChanged: () {
          changes++;
          if (changes == 1) second = presence.refresh(renewLease: false);
        },
      );
      await presence.refresh(renewLease: false);
      await second;
      expect(changes, 2);
      expect(api.reads, 1);
      expect(presence.loading, isFalse);
      expect(presence.error, isNull);
    },
  );

  for (final stop in [false, true]) {
    test('a queued rename follows the first report, stop=$stop', () async {
      final api = _DeviceApi();
      var name = 'before';
      final activity = DeviceActivity(
        current: () => (client: api, auth: _auth),
        controlAuthenticated: () => false,
        deviceName: () => name,
        refreshSession: () async => false,
        payload: () async => {'platform': 'desktop'},
      );
      addTearDown(activity.stop);
      activity.nameChanged();
      activity.start();
      await api.firstSent.future;
      name = 'after';
      activity.nameChanged();
      final pending = activity.pending;
      expect(api.reports, hasLength(1));
      if (stop) activity.stop();
      api.firstResponse.complete();
      await pending;
      expect(api.reports.map((message) => message['device_name']), [
        'before',
        if (!stop) 'after',
      ]);
    });
  }

  test('a retired session cannot report a late device payload', () async {
    final api = _DeviceApi();
    final payload = Completer<Map<String, Object?>>();
    final activity = DeviceActivity(
      current: () => (client: api, auth: _auth),
      controlAuthenticated: () => false,
      deviceName: () => null,
      refreshSession: () async => false,
      payload: () => payload.future,
    );
    activity.start();
    final pending = activity.pending;
    activity.stop();
    api.firstResponse.complete();
    payload.complete({});
    await pending;
    expect(api.reports, isEmpty);
  });
}
