/// Who may sign which step of a Vault's membership chain, and what that step
/// may change. Signatures, digests and the order of the signed history are
/// checked before this, by `VaultCrypto.verifyMembershipChain`; the rules are
/// described in protocol/API-CONTRACT.md ("Membership signing rules").
///
/// A Vault manager is a member entry
/// `{"role":"editor","state":"active","manager":true}`.
library;

import 'jcs.dart';
import 'vault_crypto.dart';

/// Why a chain was refused.
enum MembershipRuleViolation {
  noMembers,
  invalidMember,
  ownerCount,
  signerAbsent,
  versionOrder,
  transferOnOwnerManifest,
  ownerChangedWithoutTransfer,
  notSigned,
  transferMetadata,
  transferRules,
  transferChangedMembers,
  transferChangedUnrelated,
  managerStep,
  succession,
}

class MembershipRuleException extends FormatException {
  MembershipRuleException(this.violation)
    : super('Vault membership is not allowed: ${violation.name}');

  final MembershipRuleViolation violation;
}

/// A manager took over from the owner. The server asserts that the previous
/// owner's account was disabled, which this device cannot check, so the fact is
/// kept for the person to see.
class MembershipSuccession {
  const MembershipSuccession({
    required this.membershipVersion,
    required this.fromUserId,
    required this.toUserId,
  });

  final int membershipVersion;
  final String fromUserId;
  final String toUserId;
}

/// Body fields a step signed by a manager may carry. Owner-signed steps keep
/// accepting other fields, as before.
const _managerStepFields = {
  'key_epoch',
  'display_name_envelope',
  'members',
  'signer_device_id',
};
const _successionFields = {..._managerStepFields, 'succession'};

/// Member fields an entry that a manager adds or changes may carry.
const _plainMemberFields = {
  'user_id',
  'role',
  'state',
  'encryption_key_fingerprint',
};

typedef _Members = Map<String, Map<String, dynamic>>;

/// Checks the whole chain, oldest first, and returns the successions in it.
/// Throws [MembershipRuleException] for anything the rules do not allow.
///
/// [signerUserId] names the account of a signing device, or null when the
/// device is unknown.
List<MembershipSuccession> validateMembershipChainRules({
  required List<VerifiedMembership> chain,
  required String? Function(String deviceId) signerUserId,
}) {
  final parsed = chain.map(_parseMembers).toList(growable: false);
  final successions = <MembershipSuccession>[];
  for (var index = 0; index < chain.length; index++) {
    final membership = chain[index];
    final manifest = membership.manifest;
    if (membership.version != index + 1) {
      throw MembershipRuleException(MembershipRuleViolation.versionOrder);
    }
    final signer = signerUserId(membership.signerDeviceId);
    final members = parsed[index];
    final owner = _soleActiveOwner(members);
    if (signer == null ||
        !_canonicalUuid.hasMatch(signer) ||
        manifest['signer_device_id'] != membership.signerDeviceId) {
      throw MembershipRuleException(MembershipRuleViolation.signerAbsent);
    }
    final previous = index == 0 ? null : parsed[index - 1];
    final previousManifest = index == 0 ? null : chain[index - 1].manifest;

    if (manifest.containsKey('succession')) {
      if (previous == null) {
        throw MembershipRuleException(MembershipRuleViolation.succession);
      }
      successions.add(
        _checkSuccession(
          version: membership.version,
          signer: signer,
          previousManifest: previousManifest!,
          previous: previous,
          manifest: manifest,
          members: members,
        ),
      );
      continue;
    }

    final hasTransfer = manifest.containsKey('ownership_transfer');
    if (signer == owner) {
      if (hasTransfer) {
        throw MembershipRuleException(
          MembershipRuleViolation.transferOnOwnerManifest,
        );
      }
      if (previous != null && _soleActiveOwner(previous) != owner) {
        throw MembershipRuleException(
          MembershipRuleViolation.ownerChangedWithoutTransfer,
        );
      }
      continue;
    }
    // Only the previous manifest says who is a manager: nobody can appoint
    // themselves in the step they sign.
    if (previous != null && !hasTransfer && _isManager(previous[signer])) {
      _checkManagerStep(
        previousManifest: previousManifest!,
        previous: previous,
        manifest: manifest,
        members: members,
      );
      continue;
    }
    final transferValue = manifest['ownership_transfer'];
    if (previous == null || transferValue is! Map) {
      throw MembershipRuleException(MembershipRuleViolation.notSigned);
    }
    _checkOwnershipTransfer(
      transfer: Map<String, dynamic>.from(transferValue),
      signer: signer,
      owner: owner,
      previousManifest: previousManifest!,
      previous: previous,
      manifest: manifest,
      members: members,
    );
  }
  return successions;
}

final _canonicalUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

_Members _parseMembers(VerifiedMembership membership) {
  final raw = membership.manifest['members'];
  if (raw is! List || raw.isEmpty) {
    throw MembershipRuleException(MembershipRuleViolation.noMembers);
  }
  final members = <String, Map<String, dynamic>>{};
  for (final value in raw) {
    if (value is! Map) {
      throw MembershipRuleException(MembershipRuleViolation.invalidMember);
    }
    final member = Map<String, dynamic>.from(value);
    final userId = member['user_id'];
    final role = member['role'];
    final state = member['state'];
    if (userId is! String ||
        !_canonicalUuid.hasMatch(userId) ||
        members.containsKey(userId) ||
        role is! String ||
        !const {'owner', 'editor', 'viewer'}.contains(role) ||
        state is! String ||
        !const {'active', 'invited', 'revoked'}.contains(state) ||
        // Only `true`, and only on an active editor.
        (member.containsKey('manager') &&
            (member['manager'] != true ||
                role != 'editor' ||
                state != 'active'))) {
      throw MembershipRuleException(MembershipRuleViolation.invalidMember);
    }
    members[userId] = member;
  }
  return members;
}

String _soleActiveOwner(_Members members) {
  final owners = members.entries
      .where(
        (entry) =>
            entry.value['role'] == 'owner' && entry.value['state'] == 'active',
      )
      .map((entry) => entry.key)
      .toList(growable: false);
  if (owners.length != 1) {
    throw MembershipRuleException(MembershipRuleViolation.ownerCount);
  }
  return owners.single;
}

bool _isManager(Map<String, dynamic>? member) =>
    member != null &&
    member['role'] == 'editor' &&
    member['state'] == 'active' &&
    member['manager'] == true;

bool _same(Object? left, Object? right) =>
    canonicalJson(left) == canonicalJson(right);

Map<String, dynamic> _without(Map<String, dynamic> member, Set<String> keys) =>
    {...member}..removeWhere((key, _) => keys.contains(key));

bool _sameAccounts(_Members left, _Members right) =>
    left.length == right.length && left.keys.every(right.containsKey);

/// The body of a manager-signed step: known fields only, and the signed Vault
/// name is not dropped.
bool _managerBodyAllowed(
  Map<String, dynamic> previous,
  Map<String, dynamic> next,
  Set<String> fields,
) =>
    next.keys.every(fields.contains) &&
    (!previous.containsKey('display_name_envelope') ||
        next['display_name_envelope'] != null);

void _checkManagerStep({
  required Map<String, dynamic> previousManifest,
  required _Members previous,
  required Map<String, dynamic> manifest,
  required _Members members,
}) {
  Never refuse() =>
      throw MembershipRuleException(MembershipRuleViolation.managerStep);
  final previousEpoch = previousManifest['key_epoch'];
  final epoch = manifest['key_epoch'];
  if (!_managerBodyAllowed(previousManifest, manifest, _managerStepFields) ||
      previousEpoch is! int ||
      epoch is! int ||
      (epoch != previousEpoch && epoch != previousEpoch + 1) ||
      // Entries are revoked, never dropped.
      !previous.keys.every(members.containsKey)) {
    refuse();
  }
  final previousOwner = _soleActiveOwner(previous);
  for (final entry in members.entries) {
    final before = previous[entry.key];
    final after = entry.value;
    if (before != null && _same(before, after)) continue;
    // The owner and every manager, before or after, stay exactly as they were.
    if (entry.key == previousOwner ||
        _isManager(before) ||
        _isManager(after) ||
        after['role'] == 'owner' ||
        (before != null && before['role'] == 'owner') ||
        !after.keys.every(_plainMemberFields.contains)) {
      refuse();
    }
    // Changing someone who has access needs a new key, as the server's
    // rotation does. Adding or re-inviting someone does not.
    if (before != null &&
        before['state'] != 'revoked' &&
        epoch != previousEpoch + 1) {
      refuse();
    }
  }
}

MembershipSuccession _checkSuccession({
  required int version,
  required String signer,
  required Map<String, dynamic> previousManifest,
  required _Members previous,
  required Map<String, dynamic> manifest,
  required _Members members,
}) {
  Never refuse() =>
      throw MembershipRuleException(MembershipRuleViolation.succession);
  final value = manifest['succession'];
  if (value is! Map ||
      value.length != 2 ||
      !_managerBodyAllowed(previousManifest, manifest, _successionFields)) {
    refuse();
  }
  final from = value['from_user_id'];
  final to = value['to_user_id'];
  if (from is! String ||
      to is! String ||
      from == to ||
      from != _soleActiveOwner(previous) ||
      to != signer ||
      !_isManager(previous[to]) ||
      !_sameAccounts(previous, members)) {
    refuse();
  }
  final previousEpoch = previousManifest['key_epoch'];
  final epoch = manifest['key_epoch'];
  final former = members[from]!;
  final successor = members[to]!;
  if (previousEpoch is! int ||
      epoch is! int ||
      epoch != previousEpoch + 1 ||
      former['role'] != 'editor' ||
      !const {'active', 'revoked'}.contains(former['state']) ||
      former.containsKey('manager') ||
      !_same(
        _without(previous[from]!, const {'role', 'state'}),
        _without(former, const {'role', 'state'}),
      ) ||
      successor['role'] != 'owner' ||
      successor['state'] != 'active' ||
      successor.containsKey('manager') ||
      !_same(
        _without(previous[to]!, const {'role', 'manager'}),
        _without(successor, const {'role'}),
      )) {
    refuse();
  }
  for (final entry in previous.entries) {
    if (entry.key != from &&
        entry.key != to &&
        !_same(entry.value, members[entry.key])) {
      refuse();
    }
  }
  return MembershipSuccession(
    membershipVersion: version,
    fromUserId: from,
    toUserId: to,
  );
}

void _checkOwnershipTransfer({
  required Map<String, dynamic> transfer,
  required String signer,
  required String owner,
  required Map<String, dynamic> previousManifest,
  required _Members previous,
  required Map<String, dynamic> manifest,
  required _Members members,
}) {
  if (transfer.length != 2 ||
      !transfer.containsKey('from_user_id') ||
      !transfer.containsKey('to_user_id')) {
    throw MembershipRuleException(MembershipRuleViolation.transferMetadata);
  }
  final previousOwner = _soleActiveOwner(previous);
  final from = transfer['from_user_id'];
  final to = transfer['to_user_id'];
  final target = previous[to];
  final former = members[from];
  final successor = members[to];
  final previousEpoch = previousManifest['key_epoch'];
  final epoch = manifest['key_epoch'];
  if (from != previousOwner ||
      to != owner ||
      signer != previousOwner ||
      target == null ||
      target['state'] != 'active' ||
      !const {'editor', 'viewer'}.contains(target['role']) ||
      former == null ||
      former['role'] != 'editor' ||
      former['state'] != 'active' ||
      successor == null ||
      successor['role'] != 'owner' ||
      successor['state'] != 'active' ||
      previousEpoch is! int ||
      epoch is! int ||
      epoch != previousEpoch + 1) {
    throw MembershipRuleException(MembershipRuleViolation.transferRules);
  }
  if (!_sameAccounts(previous, members)) {
    throw MembershipRuleException(
      MembershipRuleViolation.transferChangedMembers,
    );
  }
  for (final entry in previous.entries) {
    // A new owner stops being a manager; nothing else may differ.
    final ignored = entry.key == from
        ? const {'role'}
        : entry.key == to
        ? const {'role', 'manager'}
        : const <String>{};
    if (!_same(
      _without(entry.value, ignored),
      _without(members[entry.key]!, ignored),
    )) {
      throw MembershipRuleException(
        MembershipRuleViolation.transferChangedUnrelated,
      );
    }
  }
}
