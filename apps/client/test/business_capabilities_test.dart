import 'package:aterm_client/api/api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const original = InstanceInfo(
    instanceId: 'i',
    serverSpaceId: 's',
    generation: 'g',
    protocolVersion: 1,
    setupRequired: false,
    signingPublicKey: 'pin',
    capabilities: [
      'business_entitlements_v1',
      'ciphertext_sync',
      'relay',
      'cloud_ssh',
      'remote_access',
      'terminal_join_v1',
      'cloud_ssh_join_v1',
    ],
  );
  test('hosted features reflect the account without mutating the instance', () {
    final free = original.forSubscription(0);
    expect(free.capabilities, ['business_entitlements_v1', 'ciphertext_sync']);
    expect(free.signingPublicKey, 'pin');
    expect(
      original.forSubscription(1).capabilities,
      containsAll(['relay', 'remote_access']),
    );
    expect(
      original.forSubscription(1).capabilities,
      isNot(contains('cloud_ssh')),
    );
    expect(original.forSubscription(2).capabilities, contains('cloud_ssh'));
    expect(
      original.forSubscription(2).capabilities,
      isNot(contains('terminal_join_v1')),
    );
    expect(original.forSubscription(3), same(original));
  });
  test('unmetered instances retain every advertised feature', () {
    const other = InstanceInfo(
      instanceId: 'i',
      serverSpaceId: 's',
      generation: 'g',
      protocolVersion: 1,
      setupRequired: false,
      capabilities: ['relay', 'cloud_ssh', 'remote_access'],
    );
    expect(other.forSubscription(0), same(other));
  });
}
