import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/vault/membership_commit.dart';
import 'package:aterm_client/vault/membership_rotation.dart';
import 'package:flutter_test/flutter_test.dart';

const vault = VaultDescriptor(
  id: 'v',
  role: 'editor',
  activeKeyEpoch: '4',
  membershipVersion: '7',
  encryptedDisplayNameEnvelope: {'a': 1, 'b': 2},
);
const response = {
  'vault_id': 'v',
  'active_key_epoch': 4,
  'membership_version': 7,
  'owner_user_id': 'new',
};
const member = {'user_id': 'new', 'role': 'owner', 'state': 'active'};

RotationExpectation expected(Uint8List key) => RotationExpectation(
  vaultId: 'v',
  userId: 'new',
  targetRole: 'owner',
  targetState: 'active',
  currentActorRole: 'editor',
  epoch: 4,
  version: 7,
  key: key,
  displayNameEnvelope: const {'b': 2, 'a': 1},
);

void main() {
  test(
    'rotation checks the reloaded descriptor, key and member as one result',
    () {
      final key = Uint8List.fromList([1, 2, 3]);
      bool matches({
        Uint8List? actual,
        Map<String, String> row = member,
        VaultDescriptor descriptor = vault,
      }) => expected(key).matches(
        descriptor: descriptor,
        loadedKey: actual ?? Uint8List.fromList(key),
        vaultMembers: [row],
      );
      expect(matches(), isTrue);
      expect(matches(actual: Uint8List(3)), isFalse);
      expect(matches(row: {...member, 'state': 'revoked'}), isFalse);
      expect(matches(row: {...member, 'role': 'editor'}), isFalse);
      for (final invalid in [
        {'role': 'owner'},
        {'vault_id': 'wrong'},
        {'active_key_epoch': 5},
        {'membership_version': 8},
        {
          'name_envelope': {'a': 1},
        },
      ]) {
        expect(
          matches(
            descriptor: VaultDescriptor.fromJson({
              ...response,
              'role': 'editor',
              'name_envelope': vault.encryptedDisplayNameEnvelope,
              ...invalid,
            }),
          ),
          isFalse,
        );
      }
    },
  );

  for (final scenario in [
    'confirmed',
    'lost',
    'unchanged',
    'mismatch',
    'offline',
    'superseded',
    'preparation',
  ]) {
    test(
      'rotation $scenario retires proposed material and never resubmits',
      () async {
        final key = Uint8List.fromList([1, 2, 3]);
        final calls = <String>[];
        final result = MembershipRotation.withRotationKey(key, (
          borrowed,
        ) async {
          if (scenario == 'preparation') throw StateError('preparation');
          return expected(borrowed).commit(
            ownerId: 'new',
            submit: () async {
              calls.add('submit');
              if (scenario == 'confirmed' || scenario == 'superseded') {
                return response;
              }
              throw StateError('lost');
            },
            readVaults: () async {
              calls.add('read');
              if (scenario == 'offline') throw StateError('offline');
              if (scenario == 'unchanged') {
                return const [
                  VaultDescriptor(
                    id: 'v',
                    role: 'owner',
                    activeKeyEpoch: '3',
                    membershipVersion: '6',
                  ),
                ];
              }
              return [vault];
            },
            verify: () async {
              expect(borrowed, [1, 2, 3]);
              calls.add('verify');
              return scenario != 'mismatch';
            },
            refreshMembers: () async {
              calls.add('refresh');
            },
            requireCurrent: (committed) {
              if (committed && scenario == 'superseded') {
                throw StateError('switched');
              }
            },
            onUnverified: (error) async {
              calls.add('retire');
              throw error;
            },
            trace: (_, [error]) {},
          );
        });
        switch (scenario) {
          case 'confirmed':
            expect(await result, RotationResult.confirmed);
            expect(calls, ['submit', 'verify']);
          case 'lost':
            expect(await result, RotationResult.recovered);
            expect(calls, ['submit', 'read', 'verify']);
          case 'unchanged':
            await expectLater(result, throwsStateError);
            expect(calls, ['submit', 'read', 'refresh']);
          case 'mismatch':
            await expectLater(result, throwsFormatException);
            expect(calls, ['submit', 'read', 'verify', 'retire']);
          case 'offline':
            await expectLater(result, throwsStateError);
            expect(calls, ['submit', 'read', 'retire']);
          case 'superseded':
            await expectLater(result, throwsStateError);
            expect(calls, ['submit']);
          case 'preparation':
            await expectLater(result, throwsStateError);
            expect(calls, isEmpty);
        }
        expect(key, everyElement(0));
      },
    );
  }
}
