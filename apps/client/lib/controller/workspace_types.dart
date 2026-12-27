import '../api/api_client.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../ssh/cloud_ssh.dart';

/// A controller operation whose captured account/server session or Vault
/// selection ended while it was awaiting. Nothing from it was applied to the
/// newer scope; key material it generated was wiped. [serverCommitted]
/// honestly reports that the server had already accepted the request (no
/// rollback is attempted or claimed).
class OperationScopeEndedException implements Exception {
  const OperationScopeEndedException({required this.serverCommitted});
  final bool serverCommitted;

  @override
  String toString() => serverCommitted
      ? currentL10n.cloudAccessErrorScopeEndedCommitted
      : currentL10n.theWorkspaceWasSwitchedTryAgain;
}

enum ClientStage { server, login, register, workspace }

enum AuditScope { account, activeVault }

enum WorkspacePage {
  hosts,
  groups,
  credentials,
  logs,
  forwarding,
  snippets,
  savedWorkspaces,
  terminal,
  sftp,
  sync,
  audit,
  devices,
  settings,

  /// Instance administration. Only offered to and reachable by accounts whose
  /// policy marks them as an instance administrator.
  admin,
}

enum VaultScopeFilter { all, personal, team }

typedef HomeVaultHosts = ({
  VaultDescriptor vault,
  List<HostRecord> hosts,
  List<GroupRecord> groups,
  List<CloudSshSession> sessions,
  List<CloudSshJoinable> joinable,
});
