import 'package:aterm_client/crypto/membership_rules.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _owner = '11111111-1111-4111-8111-111111111111';
const _manager = '22222222-2222-4222-8222-222222222222';
const _other = '33333333-3333-4333-8333-333333333333';
const _editor = '44444444-4444-4444-8444-444444444444';
const _viewer = '55555555-5555-4555-8555-555555555555';
const _new = '66666666-6666-4666-8666-666666666666';

Map<String, Object?> _entry(
  String userId,
  String role, {
  String state = 'active',
  Object? manager,
}) => {
  'user_id': userId,
  'role': role,
  'state': state,
  'encryption_key_fingerprint': 'fingerprint-$userId',
  if (manager != null) 'manager': manager,
};

/// A device ID names its account here: `device:<user>`.
String _device(String userId) => 'device:$userId';

class _Step {
  const _Step(this.signer, this.members, {this.epoch = 1, this.extra});

  final String signer;
  final List<Map<String, Object?>> members;
  final int epoch;
  final Map<String, Object?>? extra;
}

List<VerifiedMembership> _chain(List<_Step> steps) => [
  for (var index = 0; index < steps.length; index++)
    VerifiedMembership(
      version: index + 1,
      digest: 'digest-$index',
      signerDeviceId: _device(steps[index].signer),
      manifest: {
        'key_epoch': steps[index].epoch,
        'members': steps[index].members,
        'signer_device_id': _device(steps[index].signer),
        ...?steps[index].extra,
      },
    ),
];

List<MembershipSuccession> _validate(List<VerifiedMembership> chain) =>
    validateMembershipChainRules(
      chain: chain,
      signerUserId: (device) => device.substring('device:'.length),
    );

void _refused(List<_Step> steps, MembershipRuleViolation violation) => expect(
  () => _validate(_chain(steps)),
  throwsA(
    isA<MembershipRuleException>().having(
      (error) => error.violation,
      'violation',
      violation,
    ),
  ),
);

/// Version 2: the owner's manifest with two managers, an editor and a viewer.
final _team = [
  _entry(_owner, 'owner'),
  _entry(_manager, 'editor', manager: true),
  _entry(_other, 'editor', manager: true),
  _entry(_editor, 'editor'),
  _entry(_viewer, 'viewer'),
];

final _start = [
  _Step(_owner, [_entry(_owner, 'owner')]),
  _Step(_owner, _team),
];

/// [_team] with [userId] replaced, or removed when [entry] is null.
List<Map<String, Object?>> _with(
  String userId,
  Map<String, Object?>? entry, [
  List<Map<String, Object?>>? members,
]) => [
  for (final member in members ?? _team)
    if (member['user_id'] != userId) member else if (entry != null) entry,
];

/// The succession of [_owner] by [_manager].
List<Map<String, Object?>> _succeeded({
  Map<String, Object?>? former,
  Map<String, Object?>? successor,
}) => _with(
  _manager,
  successor ?? _entry(_manager, 'owner'),
  _with(_owner, former ?? _entry(_owner, 'editor', state: 'revoked')),
);

_Step _succession(
  List<Map<String, Object?>> members, {
  String signer = _manager,
  int epoch = 2,
  String from = _owner,
  String to = _manager,
  Map<String, Object?>? extra,
}) => _Step(
  signer,
  members,
  epoch: epoch,
  extra: {
    'succession': {'from_user_id': from, 'to_user_id': to},
    ...?extra,
  },
);

void main() {
  group('owner-signed steps', () {
    test('set and clear manager on active editors', () {
      expect(
        _validate(
          _chain([
            ..._start,
            _Step(_owner, _with(_manager, _entry(_manager, 'editor'))),
            _Step(_owner, _team),
          ]),
        ),
        isEmpty,
      );
    });

    test('refuse manager anywhere but true on an active editor', () {
      for (final bad in [
        _entry(_viewer, 'viewer', manager: true),
        _entry(_viewer, 'editor', state: 'revoked', manager: true),
        _entry(_viewer, 'editor', state: 'invited', manager: true),
        _entry(_viewer, 'editor', manager: false),
        _entry(_viewer, 'editor', manager: 'true'),
      ]) {
        _refused([
          ..._start,
          _Step(_owner, _with(_viewer, bad)),
        ], MembershipRuleViolation.invalidMember);
      }
      _refused([
        _Step(_owner, [_entry(_owner, 'owner', manager: true)]),
      ], MembershipRuleViolation.invalidMember);
    });

    test('a transfer to a manager drops the flag and nothing else', () {
      List<Map<String, Object?>> transferred(Map<String, Object?> successor) =>
          _with(
            _manager,
            successor,
            _with(_owner, _entry(_owner, 'editor')),
          );
      _Step step(List<Map<String, Object?>> members) => _Step(
        _owner,
        members,
        epoch: 2,
        extra: const {
          'ownership_transfer': {
            'from_user_id': _owner,
            'to_user_id': _manager,
          },
        },
      );
      _validate(
        _chain([..._start, step(transferred(_entry(_manager, 'owner')))]),
      );
      _refused([
        ..._start,
        step(
          _with(
            _owner,
            _entry(_owner, 'editor', manager: true),
            transferred(_entry(_manager, 'owner')),
          ),
        ),
      ], MembershipRuleViolation.transferChangedUnrelated);
    });
  });

  group('manager-signed steps', () {
    test('add, change and remove editors and viewers', () {
      _validate(
        _chain([
          ..._start,
          // Added without a new key.
          _Step(_manager, [..._team, _entry(_new, 'viewer')]),
          // Changed and removed with the next key.
          _Step(
            _manager,
            [
              ..._with(
                _viewer,
                _entry(_viewer, 'editor'),
                _with(_editor, _entry(_editor, 'editor', state: 'revoked')),
              ),
              _entry(_new, 'viewer'),
            ],
            epoch: 2,
          ),
          // Invited back without a new key.
          _Step(
            _other,
            [
              ..._with(_viewer, _entry(_viewer, 'editor')),
              _entry(_new, 'viewer'),
            ],
            epoch: 2,
          ),
        ]),
      );
    });

    test('nobody else who is not the owner can sign', () {
      for (final signer in [_editor, _viewer, _new]) {
        _refused([
          ..._start,
          _Step(signer, [..._team, _entry(_new, 'viewer')]),
        ], MembershipRuleViolation.notSigned);
      }
    });

    test('a manager cannot promote themselves or resign', () {
      for (final own in [
        _entry(_manager, 'owner'),
        _entry(_manager, 'editor'),
        _entry(_manager, 'viewer'),
      ]) {
        _refused(
          [..._start, _Step(_manager, _with(_manager, own), epoch: 2)],
          // Becoming owner makes two owners, or a transfer without metadata.
          own['role'] == 'owner'
              ? MembershipRuleViolation.ownerCount
              : MembershipRuleViolation.managerStep,
        );
      }
      // Replacing the owner outright.
      _refused([
        ..._start,
        _Step(
          _manager,
          _succeeded(),
          epoch: 2,
        ),
      ], MembershipRuleViolation.ownerChangedWithoutTransfer);
    });

    test('a manager removed or demoted in an earlier step cannot sign', () {
      for (final after in [
        _entry(_manager, 'editor', state: 'revoked'),
        _entry(_manager, 'viewer'),
        _entry(_manager, 'editor'),
      ]) {
        _refused([
          ..._start,
          _Step(_owner, _with(_manager, after), epoch: 2),
          _Step(
            _manager,
            [..._with(_manager, after), _entry(_new, 'viewer')],
            epoch: 2,
          ),
        ], MembershipRuleViolation.notSigned);
      }
    });

    test('a manager appointed in the step they sign is refused', () {
      _refused([
        ..._start,
        _Step(_editor, _with(_editor, _entry(_editor, 'editor', manager: true))),
      ], MembershipRuleViolation.notSigned);
      _refused([
        _Step(_owner, [_entry(_owner, 'owner')]),
        _Step(_manager, [
          _entry(_owner, 'owner'),
          _entry(_manager, 'editor', manager: true),
        ]),
      ], MembershipRuleViolation.notSigned);
    });

    test('the owner and managers cannot be changed, added or dropped', () {
      for (final members in [
        // Another manager.
        _with(_other, _entry(_other, 'editor')),
        _with(_other, _entry(_other, 'editor', state: 'revoked')),
        _with(_other, null),
        // A new manager.
        _with(_editor, _entry(_editor, 'editor', manager: true)),
        [..._team, _entry(_new, 'editor', manager: true)],
        // The owner.
        _with(_owner, {
          ..._entry(_owner, 'owner'),
          'encryption_key_fingerprint': 'replaced',
        }),
        // A second owner entry that is not active.
        [..._team, _entry(_new, 'owner', state: 'invited')],
        // A dropped editor.
        _with(_editor, null),
      ]) {
        _refused([
          ..._start,
          _Step(_manager, members, epoch: 2),
        ], MembershipRuleViolation.managerStep);
      }
    });

    test('no transfer, extra field or skipped or reused epoch', () {
      final added = [..._team, _entry(_new, 'viewer')];
      _refused([
        ..._start,
        _Step(
          _manager,
          added,
          extra: const {
            'ownership_transfer': {
              'from_user_id': _owner,
              'to_user_id': _manager,
            },
          },
        ),
      ], MembershipRuleViolation.transferRules);
      _refused([
        ..._start,
        _Step(_manager, added, extra: const {'policy': 'open'}),
      ], MembershipRuleViolation.managerStep);
      _refused([
        ..._start,
        _Step(_manager, [
          ..._team,
          {..._entry(_new, 'viewer'), 'note': 'x'},
        ]),
      ], MembershipRuleViolation.managerStep);
      _refused([
        ..._start,
        _Step(_manager, added, epoch: 3),
      ], MembershipRuleViolation.managerStep);
      // Removing someone keeps the old key.
      _refused([
        ..._start,
        _Step(
          _manager,
          _with(_editor, _entry(_editor, 'editor', state: 'revoked')),
        ),
      ], MembershipRuleViolation.managerStep);
      // Drops the signed Vault name.
      _refused([
        _start.first,
        _Step(_owner, _team, extra: const {'display_name_envelope': 'name'}),
        _Step(_manager, added),
      ], MembershipRuleViolation.managerStep);
    });
  });

  group('succession', () {
    test('a manager takes over and the fact is kept', () {
      for (final state in ['active', 'revoked']) {
        final facts = _validate(
          _chain([
            ..._start,
            _succession(
              _succeeded(former: _entry(_owner, 'editor', state: state)),
            ),
            // The successor now signs as owner.
            _Step(
              _manager,
              [
                ..._succeeded(
                  former: _entry(_owner, 'editor', state: state),
                ),
                _entry(_new, 'viewer'),
              ],
              epoch: 2,
            ),
          ]),
        );
        expect(facts.single.membershipVersion, 3);
        expect(facts.single.fromUserId, _owner);
        expect(facts.single.toUserId, _manager);
      }
    });

    test('only an earlier manager can succeed, and signs it themselves', () {
      // An editor who is not a manager.
      _refused([
        ..._start,
        _succession(
          _with(
            _editor,
            _entry(_editor, 'owner'),
            _with(_owner, _entry(_owner, 'editor')),
          ),
          signer: _editor,
          to: _editor,
        ),
      ], MembershipRuleViolation.succession);
      // Signed by another manager, or by the owner, on their behalf.
      for (final signer in [_other, _owner]) {
        _refused([
          ..._start,
          _succession(_succeeded(), signer: signer),
        ], MembershipRuleViolation.succession);
      }
      // Appointed in the same step, and as the first step.
      _refused([
        _Step(_owner, [_entry(_owner, 'owner')]),
        _succession([
          _entry(_owner, 'editor'),
          _entry(_manager, 'owner'),
        ]),
      ], MembershipRuleViolation.succession);
      _refused([
        _succession([
          _entry(_owner, 'editor'),
          _entry(_manager, 'owner'),
        ]),
      ], MembershipRuleViolation.succession);
    });

    test('from must be the previous active owner', () {
      // An owner entry that looks real but is revoked.
      final old = _entry(_new, 'owner', state: 'revoked');
      _refused([
        _start.first,
        _Step(_owner, [..._team, old]),
        _succession([..._succeeded(), old], from: _new),
      ], MembershipRuleViolation.succession);
    });

    test('nothing else changes', () {
      for (final members in [
        _succeeded(former: _entry(_owner, 'owner', state: 'revoked')),
        _succeeded(former: _entry(_owner, 'viewer')),
        _succeeded(former: _entry(_owner, 'editor', manager: true)),
        _succeeded(former: _entry(_owner, 'editor', state: 'invited')),
        _succeeded(
          successor: {
            ..._entry(_manager, 'owner'),
            'encryption_key_fingerprint': 'replaced',
          },
        ),
        _with(_other, _entry(_other, 'editor'), _succeeded()),
        _with(_editor, _entry(_editor, 'viewer'), _succeeded()),
        _with(_viewer, null, _succeeded()),
        [..._succeeded(), _entry(_new, 'viewer')],
      ]) {
        _refused([
          ..._start,
          _succession(members),
        ], MembershipRuleViolation.succession);
      }
    });

    test('next epoch, exact fields only', () {
      for (final step in [
        _succession(_succeeded(), epoch: 1),
        _succession(_succeeded(), epoch: 3),
        _succession(_succeeded(), extra: const {'policy': 'open'}),
        _succession(
          _succeeded(),
          extra: const {
            'ownership_transfer': {
              'from_user_id': _owner,
              'to_user_id': _manager,
            },
          },
        ),
        _succession(
          _succeeded(),
          extra: const {
            'succession': {
              'from_user_id': _owner,
              'to_user_id': _manager,
              'reason': 'x',
            },
          },
        ),
      ]) {
        _refused([..._start, step], MembershipRuleViolation.succession);
      }
    });

    test('a later manifest cannot repeat it', () {
      _refused([
        ..._start,
        _succession(_succeeded()),
        _succession(_succeeded()),
      ], MembershipRuleViolation.succession);
    });
  });

  test('a reordered chain is refused', () {
    final chain = _chain([
      ..._start,
      _Step(_manager, [..._team, _entry(_new, 'viewer')]),
    ]);
    expect(
      () => _validate([chain[0], chain[2], chain[1]]),
      throwsA(isA<MembershipRuleException>()),
    );
  });

  test('swapped versions of a signed history fail verification', () async {
    final sodium = await SodiumSumoInit.init();
    final crypto = VaultCrypto(sodium);
    final device = DeviceIdentity.create(sodium);
    addTearDown(device.dispose);
    final rows = <Map<String, dynamic>>[];
    String? previous;
    for (var version = 1; version <= 3; version++) {
      final grant = crypto.createMembershipGrant(
        vaultId: _new,
        membershipVersion: version,
        previousDigest: previous,
        manifest: {
          'key_epoch': 1,
          'members': [_entry(_owner, 'owner')],
          'signer_device_id': device.deviceId,
        },
        signer: device,
      );
      rows.add({...grant, 'signer_device_id': device.deviceId});
      previous = (await crypto.verifyMembershipChain(
        vaultId: _new,
        entries: rows,
        signerPublicKeys: {device.deviceId: device.signing.publicKey},
        expectedLatestVersion: version,
      )).last.digest;
    }
    final swapped = [
      rows[0],
      {...rows[2], 'membership_version': 2},
      {...rows[1], 'membership_version': 3},
    ];
    await expectLater(
      crypto.verifyMembershipChain(
        vaultId: _new,
        entries: swapped,
        signerPublicKeys: {device.deviceId: device.signing.publicKey},
        expectedLatestVersion: 3,
      ),
      throwsFormatException,
    );
  });
}
