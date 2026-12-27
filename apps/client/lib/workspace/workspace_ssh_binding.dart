import '../crypto/jcs.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../terminal/terminal_tab_session.dart';

/// Checks the target and every jump hop against the route and credentials
/// used to open this tab. Reads only SSH views, even for multi-protocol hosts.
class WorkspaceSshBinding {
  WorkspaceSshBinding({
    required this.sshHost,
    required this.jumpHostIds,
    required this.credentialFor,
    required this.fingerprint,
  });

  final HostRecord? Function(String id) sshHost;
  final Iterable<String> Function(HostRecord host, String? temporaryJumpHostId)
  jumpHostIds;
  final CredentialRecord? Function(HostRecord host) credentialFor;
  final Future<String> Function(CredentialRecord credential) fingerprint;

  Future<void> validate(TerminalTabSession tab, HostRecord targetHost) async {
    final ids = {targetHost.id};
    try {
      ids.addAll(jumpHostIds(targetHost, tab.temporaryJumpHostId));
    } on Object {
      throw StateError(currentL10n.theSshHostOrJumpHost);
    }
    final fingerprints = tab.connectionCredentialFingerprints;
    if (ids.length != fingerprints.length ||
        !ids.containsAll(fingerprints.keys)) {
      throw StateError(currentL10n.theSshHostOrJumpHost);
    }

    final credentials = <String, String>{};
    for (final id in ids) {
      final host = sshHost(id);
      if (host == null ||
          canonicalJson(host.toJson()) != tab.connectionHostSnapshots[id]) {
        throw StateError(currentL10n.theSshHostOrJumpHost);
      }
      final credential = credentialFor(host);
      if (credential == null) {
        throw StateError(currentL10n.theSshCredentialChangedReconnectThe);
      }
      credentials[id] = canonicalJson(credential.toJson());
      if (await fingerprint(credential) !=
          tab.connectionCredentialFingerprints[id]) {
        throw StateError(currentL10n.theSshCredentialOrHostSettings);
      }
    }

    // A later hop's asynchronous fingerprint can outlive a change to an
    // earlier hop. Recheck the whole route synchronously before returning.
    for (final id in ids) {
      final latest = sshHost(id);
      final credential = latest == null ? null : credentialFor(latest);
      if (latest == null ||
          canonicalJson(latest.toJson()) != tab.connectionHostSnapshots[id] ||
          credential == null ||
          canonicalJson(credential.toJson()) != credentials[id]) {
        throw StateError(currentL10n.theSshCredentialOrHostSettings);
      }
    }
  }
}
