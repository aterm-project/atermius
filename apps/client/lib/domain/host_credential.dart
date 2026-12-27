import '../l10n/l10n.dart';
import 'models.dart';

enum HostCredentialSource { hostOverride, groupDefault, none }

/// A resolved login and its source. Only [displayText] belongs in the editor.
class HostCredentialResolution {
  const HostCredentialResolution({
    required this.source,
    this.credentialId,
    this.credential,
    this.sourceGroupId,
    this.sourceGroupName,
    this.missingGroupId,
  });

  final HostCredentialSource source;
  final String? credentialId;
  final CredentialRecord? credential;
  final String? sourceGroupId;
  final String? sourceGroupName;
  final String? missingGroupId;

  bool get isResolved => credential != null;
  bool get hasCredentialReference => credentialId != null;
  bool get hasStaleReference =>
      missingGroupId != null || (credentialId != null && credential == null);

  String get displayText {
    if (credential != null) {
      final identity = '${credential!.name} · ${credential!.username}';
      return source == HostCredentialSource.hostOverride
          ? currentL10n.hostOverrideIdentity(identity)
          : currentL10n.inheritedFromValuevalueIdentity(
              sourceGroupName ?? currentL10n.groupDefault,
              identity,
            );
    }
    if (credentialId != null) {
      return source == HostCredentialSource.hostOverride
          ? currentL10n.hostOverrideIsUnavailableChooseInherit
          : currentL10n.groupDefaultIsUnavailableChooseA;
    }
    if (missingGroupId != null) {
      return currentL10n.theGroupInheritanceChainIsUnavailable;
    }
    return currentL10n.noEffectiveSshCredentialIsSet;
  }

  String get connectionError => credentialId != null
      ? currentL10n.theEffectiveSshCredentialIsUnavailable
      : missingGroupId != null
      ? currentL10n.theHostGroupInheritanceChainIs
      : currentL10n.noSshCredentialIsConfiguredChoose;
}

/// A missing explicit credential or nearest group default is a broken
/// reference. Never silently choose a different login farther up the tree.
HostCredentialResolution resolveCredentialReference({
  required String? hostCredentialId,
  required String? groupId,
  required Iterable<GroupRecord> groups,
  required Iterable<CredentialRecord> credentials,
}) {
  CredentialRecord? findCredential(String id) =>
      credentials.where((credential) => credential.id == id).firstOrNull;

  if (hostCredentialId != null) {
    return HostCredentialResolution(
      source: HostCredentialSource.hostOverride,
      credentialId: hostCredentialId,
      credential: findCredential(hostCredentialId),
    );
  }

  final byId = {for (final group in groups) group.id: group};
  final visited = <String>{};
  var currentId = groupId;
  while (currentId != null) {
    if (!visited.add(currentId)) {
      return HostCredentialResolution(
        source: HostCredentialSource.none,
        missingGroupId: currentId,
      );
    }
    final group = byId[currentId];
    if (group == null) {
      return HostCredentialResolution(
        source: HostCredentialSource.none,
        missingGroupId: currentId,
      );
    }
    final defaultCredentialId = group.defaultCredentialId;
    if (defaultCredentialId != null) {
      return HostCredentialResolution(
        source: HostCredentialSource.groupDefault,
        credentialId: defaultCredentialId,
        credential: findCredential(defaultCredentialId),
        sourceGroupId: group.id,
        sourceGroupName: group.name,
      );
    }
    currentId = group.parentId;
  }
  return const HostCredentialResolution(source: HostCredentialSource.none);
}
