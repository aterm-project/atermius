import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/crypto/membership_rules.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/offline_vault_catalog.dart';
import 'package:aterm_client/vault/vault_hydrator.dart';
import 'package:aterm_client/vault/verified_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

VaultDescriptor _descriptor(String id, {String? team, String version = '1'}) =>
    VaultDescriptor(
      id: id,
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: version,
      organizationId: team,
      organizationName: team?.toUpperCase(),
    );

HydratedVaults _loaded(String id) {
  final result = HydratedVaults();
  final vault = _descriptor(id, team: 'team');
  result.descriptors.add(vault);
  result.names[id] = 'Vault $id';
  result.keys[id] = Uint8List(32);
  result.verifiedVaults[id] = CachedVault(vault, const [], const []);
  result.latest[id] = const VerifiedMembership(
    version: 1,
    digest: 'digest',
    signerDeviceId: 'device',
    manifest: {
      'members': [
        {'user_id': 'owner', 'role': 'owner', 'state': 'active'},
        {
          'user_id': 'manager',
          'role': 'editor',
          'state': 'active',
          'manager': true,
        },
        {
          'user_id': 'removed',
          'role': 'editor',
          'state': 'revoked',
          'manager': true,
        },
      ],
    },
  );
  result.successions[id] = const [
    MembershipSuccession(
      membershipVersion: 1,
      fromUserId: 'old',
      toUserId: 'owner',
    ),
  ];
  return result;
}

void main() {
  test('refresh discards manager rights, counts, history and names for removed Vaults', () {
    final catalog = VerifiedVaultCatalog()..publish(_loaded('a'));
    final previous = catalog.verified;
    expect(catalog.isShared('a'), isTrue);
    expect(
      catalog.authority('manager', null).isManager('a', 'manager'),
      isTrue,
    );
    expect(
      catalog.authority('removed', null).isManager('a', 'removed'),
      isFalse,
    );
    expect(catalog.successions('a').single.toUserId, 'owner');
    expect(catalog.successions('a').clear, throwsUnsupportedError);
    catalog.publish(_loaded('b'));
    expect(catalog.isShared('a'), isFalse);
    expect(
      catalog.authority('manager', null).isManager('a', 'manager'),
      isFalse,
    );
    expect(catalog.successions('a'), isEmpty);
    expect(catalog.nameOf('a'), isNull);
    expect(catalog.verified, isNot(same(previous)));
    expect(previous.keys, ['a']);
    expect(catalog.reconcileSelection(_descriptor('a')), isNull);
    expect(
      catalog.reconcileSelection(_descriptor('b')),
      same(catalog.descriptors.single),
    );
  });

  test(
    'removing unlocked data keeps only descriptors for the encrypted inbox',
    () {
      final catalog = VerifiedVaultCatalog()..publish(_loaded('a'));
      final initial = catalog.descriptors;
      expect(catalog.updateOrganizations(initial), isTrue);
      expect(catalog.organization('a')?.name, 'TEAM');
      expect(catalog.updateOrganizations(initial), isFalse);
      catalog.clearUnlocked();
      expect(catalog.descriptors, same(initial));
      expect(catalog.organization('a'), isNull);
      expect(catalog.nameOf('a'), isNull);
      expect(catalog.isShared('a'), isFalse);
      expect(catalog.verified, isEmpty);
      expect(catalog.successions('a'), isEmpty);
      expect(catalog.authority(null, null).isManager('a', 'manager'), isFalse);
    },
  );

  test(
    'adding and updating descriptors replaces snapshots used by delayed writes',
    () {
      final catalog = VerifiedVaultCatalog();
      final previous = catalog.descriptors;
      final a = _descriptor('a');
      catalog.addCreated(CachedVault(a, const [], const []), '  Personal  ');
      expect(catalog.nameOf('a'), 'Personal');
      expect(previous, isEmpty);
      final old = catalog.descriptors;
      catalog.replaceDescriptor(_descriptor('a', version: '2'));
      catalog.replaceDescriptor(_descriptor('b'));
      expect(old.single.membershipVersion, '1');
      expect(catalog.descriptors.map((v) => v.id), ['a', 'b']);
      expect(catalog.descriptors.first.membershipVersion, '2');
    },
  );

  test(
    'an invitation updates active membership and terminates sole ownership',
    () {
      final loaded = HydratedVaults()
        ..descriptors.add(_descriptor('v'))
        ..soloOwned.add('v');
      final catalog = VerifiedVaultCatalog()..publish(loaded);
      expect(catalog.hasSoleOwner('v'), isTrue);
      final updated = _descriptor('v', version: '2');
      catalog.invitationCommitted(updated, const [
        {'state': 'active'},
        {'state': 'active'},
        {'state': 'revoked'},
      ]);
      expect(catalog.hasSoleOwner('v'), isFalse);
      expect(catalog.isShared('v'), isTrue);
      expect(catalog.descriptors.single, same(updated));
      catalog.invitationCommitted(_descriptor('v', version: '3'), const [
        {'state': 'active'},
        {'state': 'revoked'},
      ]);
      expect(catalog.isShared('v'), isFalse);
    },
  );
}
