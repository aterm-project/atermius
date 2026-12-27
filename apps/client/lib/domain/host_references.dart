import 'dart:convert';

import '../l10n/l10n.dart';
import 'models.dart';

/// Validate the projected graph, including other routes that traverse the
/// edited Host. Unrelated damage in a different route must remain repairable.
String? validateHost(
  HostRecord host, {
  required List<HostRecord> hosts,
  required List<GroupRecord> groups,
  required List<CredentialRecord> credentials,
}) {
  if (host.groupId != null &&
      !groups.any((group) => group.id == host.groupId)) {
    return currentL10n.theSelectedGroupNoLongerExists;
  }
  // Every protocol of a multi-protocol Host keeps its own credential.
  for (final endpoint in host.endpoints) {
    final credentialId = endpoint.credentialId;
    if (credentialId != null &&
        !credentials.any((credential) => credential.id == credentialId)) {
      return currentL10n.theSelectedSshCredentialNoLonger;
    }
  }
  final projectedHosts = <String, HostRecord>{
    for (final candidate in hosts)
      if (candidate.id != host.id) candidate.id: candidate,
    host.id: host,
  };
  for (final source in projectedHosts.values) {
    var current = source;
    var routeTouchesEditedHost = source.id == host.id;
    var depth = 0;
    final seen = <String>{source.id};
    while (current.jumpHostId != null) {
      final nextId = current.jumpHostId!;
      if (nextId == host.id) routeTouchesEditedHost = true;
      if (nextId == current.id && routeTouchesEditedHost) {
        return currentL10n.aHostCantUseItselfAs;
      }
      if (++depth > maxJumpHostHops) {
        if (routeTouchesEditedHost) {
          return currentL10n.theJumpHostChainSupportsUp(maxJumpHostHops);
        }
        break;
      }
      if (!seen.add(nextId)) {
        if (routeTouchesEditedHost) {
          return currentL10n.theJumpHostChainCantForm;
        }
        break;
      }
      final next = projectedHosts[nextId];
      // A Jump Host is any Host that offers SSH; the route uses its SSH
      // view whatever its default protocol is.
      if (next != null &&
          !next.supports(HostProtocol.ssh) &&
          routeTouchesEditedHost) {
        return currentL10n.theJumpHostMustUseThe;
      }
      if (next == null) {
        if (routeTouchesEditedHost) {
          return currentL10n.theSelectedJumpHostNoLonger;
        }
        break;
      }
      current = next;
    }
  }
  return null;
}

String? jumpHostIssue(HostRecord source, Map<String, HostRecord> hostsById) {
  var current = source;
  var depth = 0;
  final seen = <String>{source.id};
  while (current.jumpHostId != null) {
    final nextId = current.jumpHostId!;
    if (nextId == current.id && current.id == source.id && depth == 0) {
      return currentL10n.aHostCantUseItselfAs;
    }
    if (++depth > maxJumpHostHops) {
      return currentL10n.theJumpHostChainSupportsUp(maxJumpHostHops);
    }
    if (!seen.add(nextId)) return currentL10n.theJumpHostChainCantForm;
    final next = hostsById[nextId];
    if (next == null) {
      return currentL10n.theJumpHostChainContainsA;
    }
    if (!next.supports(HostProtocol.ssh)) {
      return currentL10n.theJumpHostMustUseThe;
    }
    current = next;
  }
  return null;
}

String? validateGroup(
  GroupRecord group, {
  required List<GroupRecord> groups,
  required Set<String> credentialIds,
}) {
  final name = group.name.trim();
  if (name.isEmpty) return currentL10n.enterAGroupName;
  if (utf8.encode(name).length > 256) {
    return currentL10n.theGroupNameCantExceed256;
  }
  if (RegExp(r'[\u0000-\u001f\u007f]').hasMatch(name)) {
    return currentL10n.theGroupNameContainsUnsupportedControl;
  }
  if (group.color < 0 || group.color > 0x7fffffff) {
    return currentL10n.invalidGroupColor;
  }
  if (group.defaultCredentialId != null &&
      !credentialIds.contains(group.defaultCredentialId)) {
    return currentL10n.theDefaultSshCredentialNoLonger;
  }

  final duplicate = groups.any(
    (existing) =>
        existing.id != group.id &&
        existing.parentId == group.parentId &&
        normalizeGroupName(existing.name) == normalizeGroupName(name),
  );
  if (duplicate) return currentL10n.aGroupWithThisNameAlready;

  if (group.parentId != null) {
    final parentError = groupParentIssue(
      groupId: group.id,
      parentId: group.parentId,
      groups: groups,
    );
    if (parentError != null) return parentError;
  }
  return null;
}

String? groupParentIssue({
  required String groupId,
  required String? parentId,
  required List<GroupRecord> groups,
}) {
  if (parentId == null) return null;
  if (parentId.isEmpty) return currentL10n.invalidParentGroupChooseAValid;

  final byId = {for (final group in groups) group.id: group};
  final visited = <String>{groupId};
  var cursor = parentId;
  while (true) {
    if (!visited.add(cursor)) {
      return currentL10n.aGroupCantBeMovedInto;
    }
    final parent = byId[cursor];
    if (parent == null) {
      return currentL10n.theParentGroupNoLongerExists2;
    }
    final nextParentId = parent.parentId;
    if (nextParentId == null) return null;
    cursor = nextParentId;
  }
}
