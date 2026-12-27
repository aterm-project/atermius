import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/vault/membership_authority.dart';
import 'package:aterm_client/vault/membership_managers.dart';
import 'package:aterm_client/vault/membership_rotation.dart';
import 'package:flutter_test/flutter_test.dart';

const owner = '11111111-1111-4111-8111-111111111111';
const manager = '22222222-2222-4222-8222-222222222222';
const viewer = '33333333-3333-4333-8333-333333333333';
const members = [
  {'user_id': owner, 'role': 'owner', 'state': 'active'},
  {'user_id': manager, 'role': 'editor', 'state': 'active', 'manager': true},
  {'user_id': viewer, 'role': 'viewer', 'state': 'active'},
];
const instance = InstanceInfo(
  instanceId: 'instance',
  serverSpaceId: 'space',
  generation: '1',
  protocolVersion: 1,
  setupRequired: false,
  capabilities: ['membership_roles_v2'],
);

VaultDescriptor vault(
  String role, {
  bool writable = true,
  String status = 'active',
}) => VaultDescriptor(
  id: 'v',
  role: role,
  activeKeyEpoch: '2',
  membershipVersion: '5',
  canWrite: writable,
  status: status,
);

void main() {
  test('manager access requires signed authority, capability and a writable editor', () {
    final signed = MembershipAuthority.fromSigned(
      const VerifiedMembership(
        version: 5,
        digest: 'digest',
        signerDeviceId: 'device',
        manifest: {'members': members},
      ),
    );
    expect(signed.owner, owner);
    expect(signed.managers, {manager});
    final authority = {'v': signed};
    final access = MembershipAuthority(authority, manager, instance);
    expect(access.canManage(vault('editor')), isTrue);
    expect(access.canManage(vault('viewer')), isFalse);
    expect(access.canManage(vault('editor', writable: false)), isFalse);
    expect(access.canManage(vault('editor', status: 'deleting')), isFalse);
    expect(
      MembershipAuthority(authority, manager, null).canManage(vault('editor')),
      isFalse,
    );
    expect(
      MembershipAuthority(
        authority,
        viewer,
        instance,
      ).canManage(vault('editor')),
      isFalse,
    );
    expect(
      MembershipAuthority(authority, owner, null).canManage(vault('owner')),
      isTrue,
    );
    expect(access.canManage(null), isFalse);
  });

  test(
    'manager step copies each entry and drops previous transition metadata',
    () {
      const previous = {
        'members': members,
        'key_epoch': 2,
        'ownership_transfer': {},
        'succession': {},
        'extra': 'retained',
      };
      Map<String, Object?>? change(String id, bool value) =>
          MembershipManagers.manifestFor(
            previous: previous,
            userId: id,
            manager: value,
            signerDeviceId: 'current',
          );
      expect(change(manager, true), isNull);
      expect(() => change(viewer, true), throwsStateError);
      expect(() => change('missing', true), throwsStateError);
      final next = change(manager, false)!;
      expect(next, {
        'members': [
          members.first,
          {'user_id': manager, 'role': 'editor', 'state': 'active'},
          members.last,
        ],
        'key_epoch': 2,
        'extra': 'retained',
        'signer_device_id': 'current',
      });
      expect(members[1]['manager'], true);
    },
  );

  test('owner transfer and manager succession differ only in the fate of the former owner', () {
    final roster = MembershipRotation.indexMembers(members);
    for (final change in [
      const MembershipRotation.transfer(manager),
      const MembershipRotation.succeed(manager),
    ]) {
      final actor = change.succession ? manager : owner;
      change.validateActor(
        vault(change.succession ? 'editor' : 'owner'),
        actor,
        actingManager: change.succession,
      );
      final next = change.nextMembers(
        signedMembers: members,
        membersByUser: roster,
        signedOwner: owner,
        accountId: actor,
        actingManager: change.succession,
        targetRole: change.nextRole(roster)!,
      );
      expect(next[0], {
        'user_id': owner,
        'role': 'editor',
        'state': change.succession ? 'revoked' : 'active',
      });
      expect(next[1], {'user_id': manager, 'role': 'owner', 'state': 'active'});
      expect(next[2], members[2]);
      expect(
        () =>
            change.validateActor(vault('viewer'), viewer, actingManager: false),
        throwsStateError,
      );
    }
  });

  test('reject duplicate or inconsistent rosters and keep a no-op at its current version', () {
    final change = MembershipRotation.changeRole(viewer, 'viewer');
    final roster = MembershipRotation.indexMembers(members);
    expect(change.nextRole(roster), isNull);
    expect(
      () => MembershipRotation.indexMembers([...members, members.first]),
      throwsFormatException,
    );
    expect(
      () => MembershipRotation.changeRole(manager, 'owner'),
      throwsFormatException,
    );
    expect(
      () => const MembershipRotation.revoke(owner).nextRole(roster),
      throwsStateError,
    );
    for (final invalid in [
      members.take(2).toList(),
      [
        ...members.take(2),
        {...members.last, 'role': 'editor'},
      ],
      [...members, members.last],
    ]) {
      expect(
        () => change.nextMembers(
          signedMembers: invalid,
          membersByUser: roster,
          signedOwner: owner,
          accountId: owner,
          actingManager: false,
          targetRole: 'viewer',
        ),
        throwsFormatException,
      );
    }
  });
}
