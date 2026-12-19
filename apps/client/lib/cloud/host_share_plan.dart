// Selected-Host sharing: what has to be copied into a dedicated sharing
// Vault so that exactly the selected Hosts (and the dependencies the owner
// explicitly approves) become visible to recipients — never the rest of the
// source Vault.
import '../domain/known_host.dart';
import '../domain/models.dart';

enum HostShareDependencyKind { jumpHost, credential, knownHost, group }

class HostShareDependency {
  const HostShareDependency({
    required this.kind,
    required this.id,
    required this.label,
    required this.requiredBy,
  });
  final HostShareDependencyKind kind;
  final String id;
  final String label;
  final String requiredBy;
}

enum HostShareBlockerKind { missingJumpHost, missingCredential, jumpLoop }

class HostShareBlocker {
  const HostShareBlocker(this.kind, this.hostName);
  final HostShareBlockerKind kind;
  final String hostName;
}

class HostSharePlan {
  const HostSharePlan({
    required this.selected,
    required this.jumpHosts,
    required this.credentials,
    required this.knownHosts,
    required this.droppedGroups,
    required this.blockers,
    this.sourceVaultId,
  });

  /// The Vault the plan was computed from (null in pure unit use).
  final String? sourceVaultId;
  final List<HostRecord> selected;

  /// Extra Hosts copied only because a selected Host jumps through them.
  final List<HostRecord> jumpHosts;
  final List<CredentialRecord> credentials;
  final List<KnownHostRecord> knownHosts;

  /// Groups are not copied; the copies are ungrouped in the sharing Vault.
  final List<String> droppedGroups;
  final List<HostShareBlocker> blockers;

  bool get canProceed => blockers.isEmpty && selected.isNotEmpty;

  /// Everything the owner must consent to before the copy happens.
  List<HostShareDependency> get dependencies => [
    for (final host in jumpHosts)
      HostShareDependency(
        kind: HostShareDependencyKind.jumpHost,
        id: host.id,
        label: host.name,
        requiredBy: _requiredBy(host.id, (h) => h.jumpHostId),
      ),
    for (final credential in credentials)
      HostShareDependency(
        kind: HostShareDependencyKind.credential,
        id: credential.id,
        label: credential.name,
        requiredBy: _requiredByHosts(
          (h) => h.endpoints.any((e) => e.credentialId == credential.id),
        ),
      ),
    for (final known in knownHosts)
      HostShareDependency(
        kind: HostShareDependencyKind.knownHost,
        id: known.id,
        label: '${known.host}:${known.port} ${known.algorithm}',
        requiredBy: known.host,
      ),
    for (final group in droppedGroups)
      HostShareDependency(
        kind: HostShareDependencyKind.group,
        id: group,
        label: group,
        requiredBy: '',
      ),
  ];

  String _requiredBy(String id, String? Function(HostRecord) ref) =>
      _requiredByHosts((h) => ref(h) == id);

  String _requiredByHosts(bool Function(HostRecord) uses) => [
    ...selected,
    ...jumpHosts,
  ].where(uses).map((h) => h.name).join(', ');

  /// Hosts in copy order (jump hosts first so references resolve).
  List<HostRecord> get copyOrder => [...jumpHosts.reversed, ...selected];
}

/// Resolves every reference of the selected Hosts inside the source Vault.
/// Unresolvable references block the share instead of leaving dangling
/// cross-Vault references.
HostSharePlan planHostShare({
  required List<HostRecord> selected,
  required List<HostRecord> vaultHosts,
  required List<CredentialRecord> vaultCredentials,
  required List<KnownHostRecord> vaultKnownHosts,
  required List<GroupRecord> vaultGroups,
  String? sourceVaultId,
}) {
  final byId = {for (final host in vaultHosts) host.id: host};
  final selectedIds = selected.map((h) => h.id).toSet();
  final jumpHosts = <HostRecord>[];
  final jumpIds = <String>{};
  final blockers = <HostShareBlocker>[];
  for (final host in selected) {
    var current = host;
    final seen = <String>{host.id};
    while (current.jumpHostId != null) {
      final next = byId[current.jumpHostId];
      if (next == null) {
        blockers.add(
          HostShareBlocker(HostShareBlockerKind.missingJumpHost, current.name),
        );
        break;
      }
      if (!seen.add(next.id)) {
        blockers.add(
          HostShareBlocker(HostShareBlockerKind.jumpLoop, host.name),
        );
        break;
      }
      if (!selectedIds.contains(next.id) && jumpIds.add(next.id)) {
        jumpHosts.add(next);
      }
      current = next;
    }
  }
  final all = [...selected, ...jumpHosts];
  final credentialsById = {for (final c in vaultCredentials) c.id: c};
  final credentials = <CredentialRecord>[];
  // A multi-protocol Host is copied whole: every protocol's credential.
  for (final host in all) {
    for (final endpoint in host.endpoints) {
      final id = endpoint.credentialId;
      if (id == null) continue;
      final credential = credentialsById[id];
      if (credential == null) {
        blockers.add(
          HostShareBlocker(HostShareBlockerKind.missingCredential, host.name),
        );
      } else if (!credentials.any((c) => c.id == id)) {
        credentials.add(credential);
      }
    }
  }
  final knownHosts = <KnownHostRecord>[
    for (final known in vaultKnownHosts)
      if (known.state == KnownHostState.trusted &&
          all.any((h) {
            // Host keys belong to the SSH endpoint, whatever the default is.
            final ssh = h.endpointFor(HostProtocol.ssh);
            return ssh != null &&
                h.address == known.host &&
                ssh.port == known.port;
          }))
        known,
  ];
  final groupsById = {for (final g in vaultGroups) g.id: g.name};
  final droppedGroups = <String>{
    for (final host in all)
      if (host.groupId != null) groupsById[host.groupId] ?? host.groupId!,
  }.toList();
  return HostSharePlan(
    selected: List.unmodifiable(selected),
    jumpHosts: List.unmodifiable(jumpHosts),
    credentials: List.unmodifiable(credentials),
    knownHosts: List.unmodifiable(knownHosts),
    droppedGroups: droppedGroups,
    blockers: List.unmodifiable(blockers),
    sourceVaultId: sourceVaultId,
  );
}

/// A stored Host's `endpoints` (the protocols besides its default) with
/// every `credential_id` remapped through [credentialIds].
Object? _remapEndpointCredentials(
  Object? endpoints,
  Map<String, String> credentialIds,
) {
  if (endpoints is! List) return endpoints;
  return [
    for (final endpoint in endpoints)
      if (endpoint is Map)
        {
          ...Map<String, Object?>.from(endpoint),
          if (endpoint['credential_id'] case final String id)
            'credential_id': credentialIds[id],
        }..removeWhere(
          (key, value) => key == 'credential_id' && value == null,
        )
      else
        endpoint,
  ];
}

/// Produces re-identified copies with references remapped inside the
/// sharing Vault. Groups are dropped; inline Host logins stay with the Host.
/// A multi-protocol Host keeps every protocol, each with its credential.
({List<HostRecord> hosts, List<CredentialRecord> credentials})
remapForSharingVault(HostSharePlan plan, String Function() newId) {
  final hostIds = {for (final host in plan.copyOrder) host.id: newId()};
  final credentialIds = {for (final c in plan.credentials) c.id: newId()};
  final credentials = [
    for (final c in plan.credentials)
      CredentialRecord.fromJson({...c.toJson(), 'id': credentialIds[c.id]}),
  ];
  final hosts = [
    for (final host in plan.copyOrder)
      HostRecord.fromJson({
        ...host.toJson(),
        'id': hostIds[host.id],
        'group_id': null,
        'jump_host_id': host.jumpHostId == null
            ? null
            : hostIds[host.jumpHostId],
        // The stored (default) protocol's credential: [host] may be a view.
        'credential_id': host.canonical.credentialId == null
            ? null
            : credentialIds[host.canonical.credentialId],
        'is_favorite': false,
        if (host.isMultiProtocol)
          'endpoints': _remapEndpointCredentials(
            host.toJson()['endpoints'],
            credentialIds,
          ),
      }),
  ];
  return (hosts: hosts, credentials: credentials);
}

/// Hosts outside the selection that jump through a selected Host. Moving the
/// selection out of the source Vault would leave them without their jump
/// Host, so a move is refused while this is not empty (a copy is fine).
List<HostRecord> hostsPinnedByJumpUsers({
  required List<HostRecord> selected,
  required List<HostRecord> vaultHosts,
}) {
  final ids = selected.map((h) => h.id).toSet();
  return [
    for (final host in vaultHosts)
      if (!ids.contains(host.id) &&
          host.jumpHostId != null &&
          ids.contains(host.jumpHostId))
        host,
  ];
}

bool _sameCredentialContent(CredentialRecord a, CredentialRecord b) {
  Map<String, Object?> body(CredentialRecord c) => {...c.toJson()}
    ..remove('id')
    ..remove('_manifest');
  final left = body(a), right = body(b);
  if (left.length != right.length) return false;
  for (final entry in left.entries) {
    if ('${entry.value}' != '${right[entry.key]}') return false;
  }
  return true;
}

/// Copies for an EXISTING target Vault (a team Vault the user can write).
///
/// Unlike [remapForSharingVault] this reuses what the target already has, so
/// that putting Hosts into the same team Vault one after another does not
/// pile up duplicates: a credential with identical content is referenced
/// instead of copied, a jump Host with the same endpoint and user is reused,
/// and a Host keeps its group when the target has a group of the same name.
({List<HostRecord> hosts, List<CredentialRecord> credentials})
remapForVaultTransfer(
  HostSharePlan plan,
  String Function() newId, {
  required List<GroupRecord> sourceGroups,
  required List<HostRecord> targetHosts,
  required List<CredentialRecord> targetCredentials,
  required List<GroupRecord> targetGroups,
}) {
  final credentialIds = <String, String>{};
  final credentials = <CredentialRecord>[];
  for (final credential in plan.credentials) {
    final existing = targetCredentials
        .where((c) => _sameCredentialContent(c, credential))
        .firstOrNull;
    if (existing != null) {
      credentialIds[credential.id] = existing.id;
      continue;
    }
    final id = newId();
    credentialIds[credential.id] = id;
    credentials.add(
      CredentialRecord.fromJson({...credential.toJson(), 'id': id}),
    );
  }
  final hostIds = <String, String>{};
  final reusedJumpHosts = <String>{};
  for (final jump in plan.jumpHosts) {
    // A Jump Host is used through its SSH endpoint: a target Host offering
    // SSH at the same address, port and user is the same Jump Host.
    final jumpSsh = jump.tryForProtocol(HostProtocol.ssh) ?? jump;
    final existing = targetHosts.where((h) {
      final ssh = h.tryForProtocol(jumpSsh.protocol);
      return ssh != null &&
          ssh.address == jumpSsh.address &&
          ssh.port == jumpSsh.port &&
          ssh.username == jumpSsh.username;
    }).firstOrNull;
    if (existing != null) {
      hostIds[jump.id] = existing.id;
      reusedJumpHosts.add(jump.id);
    } else {
      hostIds[jump.id] = newId();
    }
  }
  for (final host in plan.selected) {
    hostIds[host.id] = newId();
  }
  final sourceGroupNames = {for (final g in sourceGroups) g.id: g.name};
  String? targetGroup(String? sourceGroupId) {
    final name = sourceGroupNames[sourceGroupId];
    if (name == null) return null;
    return targetGroups.where((g) => g.name == name).firstOrNull?.id;
  }

  final hosts = [
    for (final host in plan.copyOrder)
      if (!reusedJumpHosts.contains(host.id))
        HostRecord.fromJson({
          ...host.toJson(),
          'id': hostIds[host.id],
          'group_id': targetGroup(host.groupId),
          'jump_host_id': host.jumpHostId == null
              ? null
              : hostIds[host.jumpHostId],
          // The stored (default) protocol's credential: [host] may be a view.
          'credential_id': host.canonical.credentialId == null
              ? null
              : credentialIds[host.canonical.credentialId],
          'is_favorite': false,
          if (host.isMultiProtocol)
            'endpoints': _remapEndpointCredentials(
              host.toJson()['endpoints'],
              credentialIds,
            ),
        }),
  ];
  return (hosts: hosts, credentials: credentials);
}
