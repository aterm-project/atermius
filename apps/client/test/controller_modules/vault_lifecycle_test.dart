import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/vault/vault_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';

const _vault = VaultDescriptor(
  id: 'v',
  role: 'owner',
  activeKeyEpoch: '3',
  membershipVersion: '7',
  encryptedDisplayNameEnvelope: {'ciphertext': 'verified'},
  keyEnvelopes: [
    {'key_epoch': 3},
  ],
);

const _schedule = {
  'vault_id': 'v',
  'status': 'deleting',
  'can_write': false,
  'can_cancel': true,
  'requested_at': '2026-12-01T00:00:00Z',
  'purge_after': '2026-12-08T00:00:00Z',
};

void main() {
  test('lifecycle refresh preserves verified material and marks a missing Vault unavailable', () {
    final remote = VaultDescriptor.fromJson({..._schedule, 'role': 'owner'});
    final result = VaultLifecycle.mergeLifecycle([_vault], [remote]).single;
    expect(result.status, 'deleting');
    expect(result.canWrite, isFalse);
    expect(result.canCancel, isTrue);
    expect(result.membershipVersion, '7');
    expect(result.activeKeyEpoch, '3');
    expect(
      result.encryptedDisplayNameEnvelope,
      same(_vault.encryptedDisplayNameEnvelope),
    );
    expect(result.keyEnvelopes, same(_vault.keyEnvelopes));
    final missing = VaultLifecycle.mergeLifecycle([result], []).single;
    expect(missing.status, 'unavailable');
    expect(missing.canWrite, isFalse);
    expect(missing.canCancel, isFalse);
  });

  test('deletion requires owner access and an account-bound verifier', () {
    void check(VaultDescriptor vault, String user) {
      final request = VaultLifecycle.validateDeletion(
        vault: vault,
        cancel: false,
        username: user,
        password: 'example password',
        accountId: 'owner',
        isCurrentAccountName: (name) => name == 'owner',
      );
      expect(request.username, 'owner');
    }

    check(_vault, ' Owner ');
    expect(() => check(_vault, 'another'), throwsFormatException);
    expect(
      () => check(
        VaultDescriptor.fromJson({'vault_id': 'v', 'role': 'editor'}),
        'owner',
      ),
      throwsStateError,
    );
  });

  test('deletion and cancellation reject inconsistent server states', () {
    final scheduled = VaultLifecycle.validateResponse(
      _vault,
      _schedule,
      cancel: false,
    );
    for (final invalid in [
      {'vault_id': 'another'},
      {'can_write': true},
      {'can_cancel': false},
      {'purge_after': '2026-12-08T00:00:00'},
    ]) {
      expect(
        () => VaultLifecycle.validateResponse(_vault, {
          ..._schedule,
          ...invalid,
        }, cancel: false),
        throwsFormatException,
      );
    }
    const cancelled = {
      'vault_id': 'v',
      'status': 'active',
      'can_write': true,
      'can_cancel': false,
    };
    expect(
      () => VaultLifecycle.validateResponse(scheduled, {
        ..._schedule,
        ...cancelled,
      }, cancel: true),
      throwsFormatException,
    );
    final active = VaultLifecycle.validateResponse(
      scheduled,
      cancelled,
      cancel: true,
    );
    expect(active.canWrite, isTrue);
    expect(active.purgeAfter, isNull);
  });
}
