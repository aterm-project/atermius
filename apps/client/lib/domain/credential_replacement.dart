/// Credentials to replace after somebody lost access to a shared Vault
/// (docs/TEAM-ADMIN-DESIGN.zh-CN.md §3 step 4).
///
/// "Changed since" needs no clock: every record version carries, inside its
/// signature, the membership version it was written under. A secret counts as
/// replaced only when it differs from the ones written while the person was a
/// member. Secrets are compared here and never leave this file's functions.
library;

import 'package:dartssh2/dartssh2.dart';

import '../crypto/vault_crypto.dart';
import 'models.dart';

/// One verified version of a record.
class VersionedRecord {
  const VersionedRecord({
    required this.plaintext,
    required this.membershipVersion,
    this.operation = 'update',
  });

  final Map<String, dynamic> plaintext;

  /// From the signed header of this version.
  final int membershipVersion;
  final String operation;

  String get id => plaintext['id'] as String;
}

/// The kept versions of a record, newest first. Null stands for a version this
/// device could not verify or open.
typedef RecordVersionsLoader = Future<List<VersionedRecord?>> Function(
  String recordId,
);

/// Where a person stands in a Vault's signed membership history.
class MembershipStanding {
  const MembershipStanding({required this.wasMember, this.lostAt});

  final bool wasMember;

  /// The membership version that took their access away. Null while the
  /// latest version still lists them.
  final int? lostAt;
}

MembershipStanding membershipStanding(
  List<VerifiedMembership> chain,
  String userId,
) {
  var wasMember = false;
  int? lostAt;
  for (final step in chain) {
    final present = (step.manifest['members'] as List).any(
      (member) =>
          member is Map &&
          member['user_id'] == userId &&
          member['state'] != 'revoked',
    );
    if (present) {
      wasMember = true;
      lostAt = null;
    } else if (wasMember) {
      lostAt ??= step.version;
    }
  }
  return MembershipStanding(wasMember: wasMember, lostAt: lostAt);
}

/// A Host that signs in with the credential of a row.
typedef ReplacementHost = ({String name, String address});

class ReplacementRow {
  const ReplacementRow({
    required this.vaultId,
    required this.recordId,
    required this.name,
    required this.kind,
    required this.hosts,
    this.protocol,
    this.lostAt,
    this.changed = false,
    this.addedLater = false,
  });

  final String vaultId;

  /// A credential record, or the Host that has its own login.
  final String recordId;

  /// Set when the row is a Host's own login, for that protocol of it.
  final HostProtocol? protocol;
  final String name;
  final AuthKind kind;
  final List<ReplacementHost> hosts;

  /// Null while the person still has access to the Vault.
  final int? lostAt;

  /// The secret was replaced after the person lost access.
  final bool changed;

  /// The record did not exist while the person had access.
  final bool addedLater;

  bool get isHost => protocol != null;

  /// Identifies this row for one person on this device.
  String tickKey(String userId) =>
      '$vaultId/$userId/$recordId/${protocol?.name ?? ''}';
}

/// What a secret is, in a form two versions can be compared by, or null when
/// that cannot be said. A private key is its public key: saving the same key
/// under another passphrase is not a replacement.
typedef _Secret = ({AuthKind kind, String? value});

_Secret? _secretOf(
  AuthKind kind,
  String? password,
  String? privateKey,
  String? passphrase,
) {
  if (kind == AuthKind.password) {
    if (password == null || password.isEmpty) return null;
    return (kind: kind, value: password);
  }
  if (privateKey == null || privateKey.isEmpty) return null;
  String? public;
  try {
    final keys = SSHKeyPair.fromPem(
      privateKey,
      SSHKeyPair.isEncryptedPem(privateKey) ? passphrase : null,
    );
    public = keys.first.toPublicKey().encode().join(',');
  } catch (_) {
    public = null;
  }
  return (kind: kind, value: public);
}

typedef _SecretOfRecord = _Secret? Function(Map<String, dynamic> plaintext);

_Secret? _credentialSecret(Map<String, dynamic> plaintext) {
  final record = CredentialRecord.fromJson(plaintext);
  return _secretOf(
    record.kind,
    record.secret,
    record.privateKey,
    record.passphrase,
  );
}

_SecretOfRecord _hostSecret(HostProtocol protocol) => (plaintext) {
  final login = HostRecord.fromJson(plaintext).endpointFor(protocol)?.login;
  return login == null
      ? null
      : _secretOf(
          login.kind,
          login.password,
          login.privateKey,
          login.passphrase,
        );
};

/// Whether the secret of [head] replaced what the person could have read, and
/// whether the record is newer than their access.
Future<({bool changed, bool addedLater})> _since(
  VersionedRecord head,
  int? lostAt,
  _SecretOfRecord secretOf,
  RecordVersionsLoader versions,
) async {
  const open = (changed: false, addedLater: false);
  if (lostAt == null || head.membershipVersion < lostAt) return open;
  final current = secretOf(head.plaintext)?.value;
  if (current == null) return open;
  final kind = secretOf(head.plaintext)!.kind;
  final seen = <_Secret>[];
  var reachedEarlier = false;
  var created = false;
  for (final version in await versions(head.id)) {
    if (version == null) {
      // A gap above the newest version they could read: that one is unknown.
      if (!reachedEarlier) return open;
      continue;
    }
    if (version.membershipVersion >= lostAt) {
      created = created || version.operation == 'create';
      continue;
    }
    reachedEarlier = true;
    final _Secret? secret;
    try {
      secret = secretOf(version.plaintext);
    } catch (_) {
      return open;
    }
    if (secret != null) seen.add(secret);
  }
  if (!reachedEarlier) return (changed: false, addedLater: created);
  if (seen.any((old) => old.value == null || old.value == current) ||
      !seen.any((old) => old.kind == kind)) {
    return open;
  }
  return (changed: true, addedLater: false);
}

/// The rows of one Vault from its current records: every credential record
/// with a secret, and every Host login kept in the Host itself.
Future<({List<ReplacementRow> rows, int unreadable})> replacementRows({
  required String vaultId,
  required List<VersionedRecord> records,
  required int? lostAt,
  required RecordVersionsLoader versions,
}) async {
  var unreadable = 0;
  final hosts = <(VersionedRecord, HostRecord)>[];
  final credentials = <(VersionedRecord, CredentialRecord)>[];
  final groups = <String, GroupRecord>{};
  for (final record in records) {
    try {
      switch (record.plaintext['type']) {
        case 'host':
          hosts.add((record, HostRecord.fromJson(record.plaintext)));
        case 'credential':
          credentials.add((
            record,
            CredentialRecord.fromJson(record.plaintext),
          ));
        case 'group':
          final group = GroupRecord.fromJson(record.plaintext);
          groups[group.id] = group;
      }
    } catch (_) {
      unreadable++;
    }
  }

  String? groupDefault(String? groupId) {
    final visited = <String>{};
    var id = groupId;
    while (id != null && visited.add(id)) {
      final group = groups[id];
      if (group == null) return null;
      if (group.defaultCredentialId != null) return group.defaultCredentialId;
      id = group.parentId;
    }
    return null;
  }

  final users = <String, List<ReplacementHost>>{};
  final rows = <ReplacementRow>[];
  for (final (record, host) in hosts) {
    for (final endpoint in host.endpoints) {
      final address = displayEndpoint(host.address, endpoint.port);
      final login = endpoint.login;
      if (login == null) {
        final id = endpoint.credentialId ?? groupDefault(host.groupId);
        if (id == null) continue;
        final list = users.putIfAbsent(id, () => []);
        final entry = (name: host.name, address: address);
        if (!list.contains(entry)) list.add(entry);
        continue;
      }
      final since = await _since(
        record,
        lostAt,
        _hostSecret(endpoint.protocol),
        versions,
      );
      rows.add(
        ReplacementRow(
          vaultId: vaultId,
          recordId: host.id,
          protocol: endpoint.protocol,
          name: host.isMultiProtocol
              ? '${host.name} (${endpoint.protocol.label})'
              : host.name,
          kind: login.kind,
          hosts: [(name: host.name, address: address)],
          lostAt: lostAt,
          changed: since.changed,
          addedLater: since.addedLater,
        ),
      );
    }
  }
  for (final (record, credential) in credentials) {
    final secret = credential.kind == AuthKind.password
        ? credential.secret
        : credential.privateKey;
    if (secret == null || secret.isEmpty) continue;
    final since = await _since(record, lostAt, _credentialSecret, versions);
    rows.add(
      ReplacementRow(
        vaultId: vaultId,
        recordId: credential.id,
        name: credential.name,
        kind: credential.kind,
        hosts: users[credential.id] ?? const [],
        lostAt: lostAt,
        changed: since.changed,
        addedLater: since.addedLater,
      ),
    );
  }
  rows.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return (rows: rows, unreadable: unreadable);
}
